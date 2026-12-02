import AgentControl
import AI
import ARCHEngine
import Events
import Foundation
import Testing
@testable import Agent

private struct PluginScopeRunClient: AIClient {
    func stream(_ request: AIRequest) -> AsyncThrowingStream<AIEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: AIError.cancelled) }
    }
}

@MainActor @Suite struct PluginAgentToolScopeTests {
    private let pluginID = "org.example.browser"

    private func grant(_ fixture: PluginGrantFixture, _ choice: AgentPluginGrantChoice = AgentPluginGrantChoice()) async throws -> AgentService {
        let service = await fixture.makeService()
        #expect(await service.setPluginGrant(choice, pluginID: pluginID, name: "Plugin Browser", personaID: fixture.host.personas[0].id,
                                            spaceID: fixture.host.spaces(in: fixture.host.personas[0].id)[0].id))
        return service
    }

    private func call(_ name: String, _ arguments: [String: AgentJSON] = [:], service: AgentService, fixture: PluginGrantFixture,
                      accessID: UUID) async -> AgentToolResult {
        await service.callPluginTool(AgentToolCall(name: name, arguments: arguments), accessID: accessID, pluginID: pluginID,
                                     name: "Plugin Browser", personaID: fixture.host.personas[0].id, searchesHistory: false)
    }

    private func rows(_ result: AgentToolResult, _ key: String) -> [AgentJSON] {
        guard case .array(let rows)? = result.structured?[key] else { return [] }
        return rows
    }

    @Test func defaultsExposeOnlyTheOriginalSpaceAndNoExtraTools() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = try await grant(fixture)
        let access = UUID()
        let spaces = await call("list_spaces", service: service, fixture: fixture, accessID: access)
        #expect(rows(spaces, "spaces").count == 1)
        #expect(rows(spaces, "spaces").first?["name"]?.stringValue == fixture.host.spaces(in: fixture.host.personas[0].id)[0].name)
        for name in ["search_history", "watch_events", "agent_run"] {
            let result = await call(name, service: service, fixture: fixture, accessID: access)
            #expect(result.status == .refused)
        }
        let approval = await call("request_approval", ["summary": "Submit this form", "kind": "submit"], service: service, fixture: fixture, accessID: access)
        #expect(approval.status == .refused)
        #expect(service.approvals.pending.isEmpty)
    }

    @Test func personaAndSpaceSelectionsIntersectAndNeverIncludeUnselectedSpaces() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let home = fixture.host.personas[0].id, work = fixture.host.personas[1].id
        let homeSpace = fixture.host.spaces(in: home)[0], workSpace = fixture.host.spaces(in: work)[0]
        var choice = AgentPluginGrantChoice()
        choice.persona = .selected([home, work])
        choice.spaces = .selected([workSpace.id])
        let service = try await grant(fixture, choice)
        let access = UUID()
        let result = await call("list_spaces", service: service, fixture: fixture, accessID: access)
        #expect(rows(result, "spaces").map { $0["name"]?.stringValue } == [workSpace.name])
        choice.persona = .own
        choice.spaces = .selected([homeSpace.id, workSpace.id])
        #expect(await service.setPluginGrant(choice, pluginID: pluginID, name: "Plugin Browser", personaID: home, spaceID: homeSpace.id))
        let narrowed = await call("list_spaces", service: service, fixture: fixture, accessID: UUID())
        #expect(rows(narrowed, "spaces").map { $0["name"]?.stringValue } == [homeSpace.name])
    }

    @Test func allScopesFollowNewPlacesWhileSelectedScopesStayFixed() {
        let host = PluginGrantHost()
        let home = host.personas[0].id, work = host.personas[1].id
        let homeSpace = host.spaces(in: home)[0]
        var allChoice = AgentPluginGrantChoice()
        allChoice.persona = .all
        allChoice.spaces = .all
        let all = AgentPluginGrant(pluginID: pluginID, name: "Plugin Browser", personaID: home, spaceID: homeSpace.id,
                                   choice: allChoice, grantedAt: Date())
        var selectedChoice = allChoice
        selectedChoice.persona = .selected([home, work])
        let selected = AgentPluginGrant(pluginID: pluginID, name: "Plugin Browser", personaID: home, spaceID: homeSpace.id,
                                        choice: selectedChoice, grantedAt: Date())
        let added = AgentPersonaInfo(id: UUID(), name: "Added")
        let addedSpace = AgentSpaceInfo(id: UUID(), name: "New Space")
        host.personas.append(added)
        host.spacesByPersona[added.id] = [addedSpace]
        #expect(all.runtimeGrant(accessID: UUID(), in: host)?.allowedSpaces(in: host).contains(addedSpace) == true)
        #expect(selected.runtimeGrant(accessID: UUID(), in: host)?.allowedSpaces(in: host).contains(addedSpace) == false)
        let other = AgentSpaceInfo(id: UUID(), name: "Another Space")
        host.spacesByPersona[work, default: []].append(other)
        #expect(selected.runtimeGrant(accessID: UUID(), in: host)?.allowedSpaces(in: host).contains(other) == true)
    }

    @Test func deletedOrMovedSelectedSpacesDoNotWidenTheGrant() {
        let host = PluginGrantHost()
        let home = host.personas[0].id, work = host.personas[1].id
        let own = host.spaces(in: home)[0]
        var choice = AgentPluginGrantChoice()
        choice.spaces = .selected([own.id])
        let grant = AgentPluginGrant(pluginID: pluginID, name: "Plugin Browser", personaID: home, spaceID: own.id,
                                     choice: choice, grantedAt: Date())
        host.spacesByPersona[home]?.removeAll { $0.id == own.id }
        host.spacesByPersona[work, default: []].append(own)
        #expect(grant.resolvedScope(in: host) == nil)
        choice.spaces = .selected([])
        let empty = AgentPluginGrant(pluginID: pluginID, name: "Plugin Browser", personaID: home,
                                     spaceID: host.spaces(in: home)[0].id, choice: choice, grantedAt: Date())
        #expect(empty.resolvedScope(in: host) == nil)
    }

    @Test func automaticApprovalsAreGrantedAndLoggedOnlyForTheConfiguredPlugin() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        var choice = AgentPluginGrantChoice()
        choice.level = .actInAgentTabs
        choice.approvals = .automatic
        let service = try await grant(fixture, choice)
        let access = UUID()
        let result = await call("request_approval", ["summary": "Submit this form", "kind": "submit"], service: service, fixture: fixture, accessID: access)
        #expect(result.status == .ok)
        #expect(service.approvals.pending.isEmpty)
        #expect(service.activity.entries.contains {
            $0.clientName == "Plugin Browser" && $0.tool == "plugin_approval" && $0.decision == .auto && $0.outcome == "approvedByPluginGrant"
        })
        let other = await service.callPluginTool(AgentToolCall(name: "request_approval", arguments: ["summary": "Submit this form", "kind": "submit"]),
                                                 accessID: UUID(), pluginID: "org.example.other", name: "Other", personaID: fixture.host.personas[0].id, searchesHistory: false)
        #expect(other.status == .refused)
        let outsideCard = AgentApproval(ownerID: UUID(), clientName: "Outside Client", isOutsideClient: true, kind: .requested("submit"),
                                        isSensitive: true, offers: [.allowOnce, .deny], action: "Submit", createdAt: Date(), deadline: Date().addingTimeInterval(60))
        service.approvals.open(outsideCard) { _ in }
        #expect(service.approvals.isPending(outsideCard.id))
        #expect(await service.approvals.answer(outsideCard.id, with: .deny))
    }

    /// An automatic grant never leaves the plugin waiting for the user: a question ends at once as not answered, logged as the grant's, and opens no card.
    @Test func automaticApprovalsEndQuestionsAtOnceWithoutACard() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        var choice = AgentPluginGrantChoice()
        choice.level = .actInAgentTabs
        choice.approvals = .automatic
        let service = try await grant(fixture, choice)
        let result = await call("ask_user", ["question": "Which size?"], service: service, fixture: fixture, accessID: UUID())
        #expect(result.status == .timeout && result.code == "notAnswered")
        #expect(service.approvals.pending.isEmpty)
        #expect(service.activity.entries.contains {
            $0.tool == "plugin_approval" && $0.decision == .timedOut && $0.outcome == "notAnsweredByPluginGrant"
        })
    }

    @Test func askingForApprovalStillWaitsWithoutAutomaticApproval() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        var choice = AgentPluginGrantChoice()
        choice.level = .actInAgentTabs
        let service = try await grant(fixture, choice)
        let access = UUID()
        let task = Task { await call("request_approval", ["summary": "Submit this form", "kind": "submit"], service: service, fixture: fixture, accessID: access) }
        for _ in 0..<100 where service.approvals.pending.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let card = try #require(service.approvals.pending.first)
        #expect(card.ownerID == access)
        #expect(await service.approvals.answer(card.id, with: .deny))
        let first = await task.value
        if first.status == .approvalPending, let handle = first.approval {
            let final = await call("approval_wait", ["approval": .string(handle)], service: service, fixture: fixture, accessID: access)
            #expect(final.status == .denied)
        } else { #expect(first.status == .denied) }
    }

    @Test func historySearchUsesOnlyAllowedPersonasAndKeepsSiteExclusions() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let work = fixture.host.personas[1].id
        var choice = AgentPluginGrantChoice()
        choice.persona = .selected([work])
        choice.spaces = .all
        choice.scopes.searchHistory = true
        let service = try await grant(fixture, choice)
        fixture.host.history[work] = [AgentHistoryPage(url: URL(string: "https://allowed.example/story")!, title: "Example"),
                                      AgentHistoryPage(url: URL(string: "https://excluded.example/secret")!, title: "Secret example")]
        let result = await call("search_history", ["query": "example"], service: service, fixture: fixture, accessID: UUID())
        #expect(result.status == .ok)
        #expect(fixture.host.historySearchPersonas == [work])
        #expect(result.text.contains("allowed.example") && !result.text.contains("excluded.example"))
    }

    @Test(arguments: AgentPluginGrantChoice.Level.allCases)
    func onlyActInAllTabsCanCloseAnInScopeUserTab(_ level: AgentPluginGrantChoice.Level) async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        var choice = AgentPluginGrantChoice()
        choice.level = level
        choice.approvals = .automatic
        let service = try await grant(fixture, choice)
        let access = UUID()
        let tab = AgentTabInfo(id: UUID(), spaceID: fixture.spaceID, title: "Scoped page", url: URL(string: "https://example.org"),
                               isLoading: false, engine: .webKit)
        fixture.host.tabs.append(tab)
        let listed = await call("list_tabs", service: service, fixture: fixture, accessID: access)
        let handle = try #require(rows(listed, "tabs").first?["handle"]?.stringValue)
        let read = await call("read_text", ["tab": .string(handle)], service: service, fixture: fixture, accessID: access)
        #expect(read.status == .ok)
        let closed = await call("close_tab", ["tab": .string(handle)], service: service, fixture: fixture, accessID: access)
        #expect((closed.status == .ok) == (level == .actInAllTabs))
        #expect(fixture.host.closed.contains(tab.id) == (level == .actInAllTabs))
    }

    @Test func movedTabsAndGuessedHandlesCannotEscapeScope() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = try await grant(fixture)
        let access = UUID()
        let tab = AgentTabInfo(id: UUID(), spaceID: fixture.spaceID, title: "Scoped page", url: URL(string: "https://example.org"),
                               isLoading: false, engine: .webKit)
        let otherSpace = fixture.host.spaces(in: fixture.personaID)[1].id
        let other = AgentTabInfo(id: UUID(), spaceID: otherSpace, title: "Other page", url: URL(string: "https://outside.example"),
                                 isLoading: false, engine: .webKit)
        fixture.host.tabs = [tab, other]
        let listed = await call("list_tabs", service: service, fixture: fixture, accessID: access)
        #expect(rows(listed, "tabs").count == 1)
        let handle = try #require(rows(listed, "tabs").first?["handle"]?.stringValue)
        let state = try #require(service.pluginAccesses[access]?.state)
        let forged = state.handles.tabs.handle(for: other.id)
        let denied = await call("read_text", ["tab": .string(forged)], service: service, fixture: fixture, accessID: access)
        #expect(denied.status == .refused)
        fixture.host.beforeReturningContent = { fixture.host.tabs[0].spaceID = otherSpace }
        let moved = await call("read_text", ["tab": .string(handle)], service: service, fixture: fixture, accessID: access)
        #expect(moved.status != .ok)
        #expect(!moved.text.contains("Page text"))
    }

    @Test func taskTargetsFollowTheGrantAcrossPersonas() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        var choice = AgentPluginGrantChoice()
        choice.scopes.startTasks = true
        let service = try await grant(fixture, choice)
        let access = UUID()
        let own = AgentTabInfo(id: UUID(), spaceID: fixture.spaceID, title: "Own page", url: URL(string: "https://example.org"),
                               isLoading: false, engine: .webKit)
        let other = AgentTabInfo(id: UUID(), spaceID: fixture.host.spaces(in: fixture.host.personas[1].id)[0].id,
                                 title: "Other page", url: URL(string: "https://other.example"), isLoading: false, engine: .webKit)
        fixture.host.tabs = [own, other]
        _ = await call("list_tabs", service: service, fixture: fixture, accessID: access)
        let state = try #require(service.pluginAccesses[access]?.state)
        let forged = state.handles.tabs.handle(for: other.id)
        let denied = await call("agent_run", ["prompt": "Read this page", "tabs": [.string(forged)], "tools": ["read_text"], "tabAccess": "page"],
                                service: service, fixture: fixture, accessID: access)
        #expect(denied.status == .refused && denied.code == AgentRule.p17.rawValue)
        choice.persona = .all
        choice.spaces = .all
        #expect(await service.setPluginGrant(choice, pluginID: pluginID, name: "Plugin Browser", personaID: fixture.personaID, spaceID: fixture.spaceID))
        var requestedModel = false
        service.runService = AgentRunner(host: fixture.host, client: PluginScopeRunClient(), resolve: { _, _ in
            requestedModel = true
            return []
        }, provider: { _ in nil }, allowsAI: { _ in true }, reserve: { _, _ in true })
        let mixed = await call("agent_run", ["prompt": "Read both pages", "tools": ["read_text"], "tabAccess": "page"],
                               service: service, fixture: fixture, accessID: UUID())
        // Both tabs pass the grant checks and reach model selection; the fixture supplies no model.
        #expect(requestedModel && mixed.status == .refused && mixed.code == "noModel")
    }

    @Test func eventScopeWorksWithoutOutsideClientsAndFiltersOtherPlaces() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        var choice = AgentPluginGrantChoice()
        choice.scopes.watchEvents = true
        let service = try await grant(fixture, choice)
        let access = UUID()
        let bus = BrowserEventBus()
        service.attach(events: bus)
        _ = await call("watch_events", ["timeout_ms": 0], service: service, fixture: fixture, accessID: access)
        let home = fixture.host.personas[0].id, work = fixture.host.personas[1].id
        let homeSpaces = fixture.host.spaces(in: home), workSpace = fixture.host.spaces(in: work)[0]
        for (persona, space, site) in [(home, homeSpaces[0].id, "allowed.example"), (home, homeSpaces[1].id, "other-space.example"), (work, workSpace.id, "other-persona.example")] {
            let tab = BrowserTabRef(id: UUID(), personaID: persona, spaceID: space, kind: .open, engine: .webKit, url: URL(string: "https://\(site)/private?q=secret"))
            bus.post(.tabOpened(tab: tab, openerTabID: nil))
        }
        let result = await call("watch_events", ["timeout_ms": 0, "after": 0], service: service, fixture: fixture, accessID: access)
        #expect(result.status == .ok)
        #expect(rows(result, "events").count == 1)
        #expect(result.text.contains("allowed.example"))
        #expect(!result.text.contains("other-space.example") && !result.text.contains("other-persona.example") && !result.text.contains("secret"))
    }
}

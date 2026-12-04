// Mention candidates use the same scope and document checks as explicit panel sharing.
import AgentControl
import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct TabMentionCandidateTests {
    @Test(arguments: [AgentAccessLevel.readOnly, .askBeforeActing, .actInAgentTabs, .alwaysAllow])
    func draftCandidatesFollowRangeAndPrioritizeTheCurrentTabWithoutModeRestrictions(_ mode: AgentAccessLevel) throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let fixture = try tabs(in: harness)
        let draft = fixture.draft
        draft.mode = mode
        draft.tabRange = .space
        #expect(service.mentionCandidates(for: draft).map(\.id) == [fixture.current.id, fixture.first.id])
        draft.tabRange = .persona
        #expect(service.mentionCandidates(for: draft).map(\.id) == [fixture.current.id, fixture.first.id, fixture.otherSpace.id])
        draft.tabRange = .allPersonas
        #expect(service.mentionCandidates(for: draft).map(\.id) == [fixture.current.id, fixture.first.id, fixture.otherSpace.id, fixture.otherPersona.id])
        #expect(service.mentionCandidates(for: draft, excluding: [fixture.current.id, fixture.otherPersona.id]).map(\.id) == [fixture.first.id, fixture.otherSpace.id])
        // A host may report the same live tab in several views. It appears only once.
        harness.host.userTabPersonas[fixture.current.id] = nil
        #expect(service.mentionCandidates(for: draft).filter { $0.id == fixture.current.id }.count == 1)
        draft.usesAgentsPersona = true
        #expect(service.mentionCandidates(for: draft).isEmpty)
    }

    @Test func candidatesKeepUnloadedDocumentsAndPagesOnAnySiteAndExcludeOwnersAndBlankTabs() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let fixture = try tabs(in: harness)
        fixture.draft.tabRange = .space
        harness.host.tabs[0].isLoaded = false
        harness.host.tabs[1].isLoading = true
        let excluded = page("Excluded", in: fixture.draft.spaceID, address: "https://excluded.example/")
        let internalPage = page("Settings", in: fixture.draft.spaceID, address: "arch://settings")
        var agent = page("Owned", in: fixture.draft.spaceID)
        agent.agentOwnerID = UUID()
        var blank = page("Blank", in: fixture.draft.spaceID)
        blank.url = nil
        for tab in [excluded, internalPage, agent, blank] {
            harness.host.tabs.append(tab)
            harness.host.userTabIDs.insert(tab.id)
            harness.host.userTabPersonas[tab.id] = fixture.draft.personaID
        }
        // A site excluded from AI and an engine's internal page are candidates like any other page.
        #expect(service.mentionCandidates(for: fixture.draft).map(\.id) == [fixture.current.id, fixture.first.id, excluded.id, internalPage.id])
        #expect(service.reviewedMentions([fixture.first, fixture.current], for: fixture.draft)?.map(\.id) == [fixture.first.id, fixture.current.id])
    }

    @Test(arguments: ["reload", "address", "closed", "scope", "owner", "reusedID"])
    func aDraftRechecksEveryChosenDocumentBeforeSubmission(_ change: String) throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let fixture = try tabs(in: harness)
        fixture.draft.tabRange = .space
        let choices = [fixture.current, fixture.first]
        switch change {
        case "reload": harness.host.tabs[0].documentID = UUID()
        case "address": harness.host.tabs[0].url = URL(string: "https://docs.example/new")
        case "closed": harness.host.userTabIDs.remove(fixture.first.id)
        case "scope": harness.host.tabs[0].spaceID = fixture.otherSpace.spaceID
        case "owner": harness.host.tabs[0].agentOwnerID = UUID()
        default:
            var replacement = page("Replacement", in: fixture.draft.spaceID)
            replacement.id = fixture.first.id
            harness.host.tabs[0] = replacement
        }
        #expect(service.reviewedMentions(choices, for: fixture.draft) == nil)
        #expect(service.sessions.isEmpty && harness.runners.isEmpty)
    }

    @Test func aTitleChangeKeepsTheReviewedDocumentAndRepeatedMentionsShareItOnce() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let fixture = try tabs(in: harness)
        harness.host.tabs[0].title = "Updated title"
        let current = try #require(service.reviewedMentions([fixture.first, fixture.first], for: fixture.draft))
        #expect(current.count == 1 && current[0].title == "Updated title" && current[0].id == fixture.first.id)
    }

    @Test(arguments: [AgentTabRange.space, .persona, .allPersonas])
    func privateMentionsOnlyOfferTheirOwnOpenWindow(_ range: AgentTabRange) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let fixture = try tabs(in: harness)
        let privateID = UUID(), otherPrivateID = UUID()
        var own = page("Private", in: privateID), elsewhere = page("Another private window", in: otherPrivateID)
        own.isPrivate = true
        elsewhere.isPrivate = true
        harness.host.privateSessions = [privateID, otherPrivateID]
        for (tab, owner) in [(own, privateID), (elsewhere, otherPrivateID)] {
            harness.host.tabs.append(tab)
            harness.host.userTabIDs.insert(tab.id)
            harness.host.userTabPersonas[tab.id] = owner
        }
        fixture.draft.tabRange = .allPersonas
        #expect(!service.mentionCandidates(for: fixture.draft).contains { $0.isPrivate })
        let draft = AgentComposerContext(personaID: privateID, spaceID: privateID, place: "Private", tab: own, privateSessionID: privateID)
        draft.tabRange = range
        #expect(service.mentionCandidates(for: draft) == [own])
        #expect(service.reviewedMentions([elsewhere], for: draft) == nil)
        var request = AgentService.SessionStart(task: "Read private tabs", personaID: privateID, spaceID: privateID, attachedTabIDs: [], mode: .readOnly, model: nil, effort: nil)
        request.privateSessionID = privateID
        request.tabRange = range
        let session = try service.startSession(request)
        // A running session also reaches the Personas its tab range names, never another private window.
        let candidates = service.mentionCandidates(for: session)
        #expect(candidates.first == own && !candidates.contains { $0.id == elsewhere.id } && (range == .allPersonas || candidates == [own]))
        #expect(!service.shareMentions([elsewhere], with: session))
        harness.host.privateSessions.remove(privateID)
        #expect(service.mentionCandidates(for: draft).isEmpty)
        #expect(service.reviewedMentions([own], for: draft) == nil)
        #expect(service.mentionCandidates(for: session).isEmpty)
        #expect(!service.shareMentions([own], with: session))
    }

    @Test(arguments: [AgentAccessLevel.readOnly, .askBeforeActing, .actInAgentTabs, .alwaysAllow])
    func sessionMentionsValidateTheWholeSelectionBeforeSharing(_ mode: AgentAccessLevel) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let fixture = try tabs(in: harness)
        var request = AgentService.SessionStart(task: "Compare tabs", personaID: fixture.draft.personaID, spaceID: fixture.draft.spaceID, attachedTabIDs: [], mode: mode, model: nil, effort: nil)
        request.tabRange = .space
        let session = try service.startSession(request)
        #expect(service.mentionCandidates(for: session, currentTabID: fixture.current.id).map(\.id) == [fixture.current.id, fixture.first.id])
        harness.host.tabs[1].documentID = UUID()
        #expect(!service.shareMentions([fixture.first, fixture.current], with: session))
        #expect(session.handles.sharedTabIDs.isEmpty)
        harness.host.tabs[1] = fixture.current
        #expect(!service.shareMentions([fixture.first, fixture.otherPersona], with: session))
        #expect(session.handles.sharedTabIDs.isEmpty)
        #expect(service.shareMentions([fixture.first, fixture.current, fixture.first], with: session))
        #expect(session.handles.sharedTabIDs == [fixture.first.id, fixture.current.id])
        // An attached tab can be mentioned again in a later message without another grant.
        #expect(service.mentionCandidates(for: session).map(\.id) == [fixture.first.id, fixture.current.id])
        #expect(service.mentionCandidates(for: session, excluding: [fixture.first.id]).map(\.id) == [fixture.current.id])
        #expect(service.shareMentions([fixture.first], with: session))
        #expect(session.handles.sharedTabIDs == [fixture.first.id, fixture.current.id])
        service.stopSharing(fixture.first.id, with: session)
        #expect(service.mentionCandidates(for: session).map(\.id) == [fixture.first.id, fixture.current.id])
        await service.deleteSession(session.id)
        #expect(service.mentionCandidates(for: session).isEmpty)
        #expect(!service.shareMentions([fixture.first], with: session))
    }

    @Test func anAllPersonasStartSharesEveryReviewedMentionAndRejectsAnyStaleOne() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let fixture = try tabs(in: harness)
        var request = AgentService.SessionStart(task: "Compare both documents", personaID: fixture.draft.personaID, spaceID: fixture.draft.spaceID, attachedTabIDs: [fixture.first.id, fixture.otherPersona.id], mode: .readOnly, model: nil, effort: nil)
        request.tabRange = .allPersonas
        request.reviewedDocuments = [fixture.first, fixture.otherPersona]
        harness.host.tabs[3].documentID = UUID()
        #expect(throws: AgentService.SessionError.self) { try service.startSession(request) }
        #expect(service.sessions.isEmpty && harness.runners.isEmpty)
        harness.host.tabs[3] = fixture.otherPersona
        let session = try service.startSession(request)
        #expect(session.handles.sharedTabIDs == [fixture.first.id, fixture.otherPersona.id])
    }

    private func page(_ title: String, in space: UUID, address: String = "https://docs.example/article") -> AgentTabInfo {
        AgentTabInfo(id: UUID(), spaceID: space, title: title, url: URL(string: address), isLoading: false, engine: .webKit)
    }

    private func tabs(in harness: Harness) throws -> (draft: AgentComposerContext, first: AgentTabInfo, current: AgentTabInfo, otherSpace: AgentTabInfo, otherPersona: AgentTabInfo) {
        let persona = FakeHost.defaultPersona.id, otherPersona = FakeHost.workPersona.id
        let spaces = harness.host.spaces(in: persona)
        let home = try #require(spaces.first), elsewhere = try #require(spaces.last)
        let work = try #require(harness.host.spaces(in: otherPersona).first)
        let first = page("First document", in: home.id), current = page("Current document", in: home.id)
        let otherSpace = page("Other space", in: elsewhere.id), other = page("Other Persona", in: work.id)
        harness.host.tabs = [first, current, otherSpace, other]
        harness.host.userTabIDs = Set(harness.host.tabs.map(\.id))
        harness.host.userTabPersonas = [first.id: persona, current.id: persona, otherSpace.id: persona, other.id: otherPersona]
        let draft = AgentComposerContext(personaID: persona, spaceID: home.id, place: home.name, tab: current)
        draft.attachesTab = false
        return (draft, first, current, otherSpace, other)
    }
}

// The cookie and site storage tools of an in-app session (docs/agents.md, Tools ▸ Cookies and storage), through a fake host: the reads run in every mode; setting, deleting, copying, importing, and clearing follow the mode alone (Read Only refuses, Ask Before Acting asks once on the card, the other modes act); another Persona is reached only with a tab range that covers it.
import ARCHEngine
import AgentControl
import Foundation
import Testing
@testable import Agent

/// What the fake host's storage side holds and was asked to do.
@MainActor final class FakeStorageStore {
    var cookies: [UUID: [EngineCookie]] = [:]
    var calls: [String] = []
    var failsWrites = false
}

extension FakeHost: AgentStorageHost {
    static var storageStore = FakeStorageStore()

    func personaCookies(in personaID: UUID) async -> [EngineCookie] { Self.storageStore.cookies[personaID] ?? [] }

    func cookieStore(ofTab tabID: UUID) -> (id: UUID, isPrivate: Bool)? { (FakeHost.defaultPersona.id, false) }

    func setPersonaCookies(_ cookies: [EngineCookie], in personaID: UUID) async -> Bool {
        guard !Self.storageStore.failsWrites else { return false }
        for cookie in cookies {
            Self.storageStore.cookies[personaID, default: []].removeAll { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }
            Self.storageStore.cookies[personaID, default: []].append(cookie)
        }
        Self.storageStore.calls.append("set \(cookies.map { "\($0.name)@\($0.domain)" }.joined(separator: ","))")
        return true
    }

    func removePersonaCookies(in personaID: UUID, where shouldRemove: @escaping (EngineCookie) -> Bool) async -> Int {
        let count = Self.storageStore.cookies[personaID]?.filter(shouldRemove).count ?? 0
        Self.storageStore.cookies[personaID]?.removeAll(where: shouldRemove)
        Self.storageStore.calls.append("remove \(count)")
        return count
    }

    func clearSiteData(ofHost host: String, in personaID: UUID) async -> Bool {
        Self.storageStore.calls.append("clear \(host)")
        return true
    }

    func clearHTTPCache(in personaID: UUID) async -> [EngineKind] {
        Self.storageStore.calls.append("cache")
        return [.webKit]
    }
}

@MainActor @Suite(.serialized) struct StorageToolTests {
    private func start(_ service: AgentService, _ harness: Harness, mode: AgentAccessLevel) async throws -> (AgentSession, any AgentSessionTools) {
        service.setNewSessionMode(.actInAgentTabs)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Check my sign-ins", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: mode, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        try await waitUntil { session.model != nil }
        return (session, service.sessionTools(for: session))
    }

    private func call(_ tools: any AgentSessionTools, _ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
        await tools.run(AgentToolCall(name: name, arguments: arguments))
    }

    @Test func cookieToolsFollowTheSessionsModeAndRange() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeStorageStore()
        FakeHost.storageStore = store
        store.cookies[FakeHost.defaultPersona.id] = [
            EngineCookie(name: "sid", value: "a1", domain: ".example.com", isSecure: true, isHTTPOnly: true),
            EngineCookie(name: "pref", value: "dark", domain: "www.example.com"),
            EngineCookie(name: "other", value: "1", domain: "other.org"),
        ]
        store.cookies[FakeHost.workPersona.id] = []
        let (session, tools) = try await start(service, harness, mode: .readOnly)

        // Read Only lists and exports, HttpOnly cookies included, and changes nothing.
        let listed = await call(tools, "list_persona_cookies", ["site": "www.example.com"])
        #expect(listed.status == .ok && listed.text.contains("sid=a1") && listed.text.contains("HttpOnly") && listed.text.contains("pref=dark") && !listed.text.contains("other"))
        let exported = await call(tools, "export_cookies", ["site": "example.com"])
        #expect(exported.status == .ok && exported.structured?["count"] == 2)
        #expect(await call(tools, "set_persona_cookie", ["name": "x", "value": "1", "domain": "example.com"]).status != .ok)
        #expect(await call(tools, "clear_site_data", ["site": "example.com"]).status != .ok && store.calls.isEmpty)

        // Act in Agent Tabs changes at once, without a card.
        session.setMode(.actInAgentTabs)
        let set = await call(tools, "set_persona_cookie", ["name": "token", "value": "t", "domain": "api.example.com", "same_site": "lax", "expires": "2030-01-01T00:00:00Z"])
        #expect(set.status == .ok && service.approvals.pending.isEmpty)
        #expect(store.cookies[FakeHost.defaultPersona.id]?.first { $0.name == "token" }?.sameSite == .lax)
        let deleted = await call(tools, "delete_persona_cookies", ["domain": "other.org"])
        #expect(deleted.status == .ok && deleted.structured?["deleted"] == 1)
        #expect(await call(tools, "delete_persona_cookies").code == "invalidArguments")
        let imported = await call(tools, "import_cookies", ["json": #"[{"name":"n","value":"v","domain":".example.net","expirationDate":1900000000,"sameSite":"no_restriction"}]"#])
        #expect(imported.status == .ok && store.cookies[FakeHost.defaultPersona.id]?.first { $0.name == "n" }?.sameSite == .noRestriction)
        #expect(await call(tools, "import_cookies", ["json": "{}"]).code == "invalidCookies")
        #expect(await call(tools, "clear_http_cache").status == .ok && store.calls.last == "cache")
        // A Persona no engine can store cookies for reports so, not a stored cookie.
        store.failsWrites = true
        #expect(await call(tools, "set_persona_cookie", ["name": "x", "value": "1", "domain": "example.com"]).code == "notStored")
        store.failsWrites = false

        // Ask Before Acting asks once on the card; Allow clears the site's data.
        session.setMode(.askBeforeActing)
        let asking = Task { await call(tools, "clear_site_data", ["site": "https://example.com/account"]) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(card.action == "Clear the data of example.com in the Persona \u{201C}Default\u{201D}" && store.calls.last == "cache")
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.status == .ok && store.calls.last == "clear example.com")

        // Another Persona needs a tab range that reaches it; then cookies copy across Personas and sites.
        session.setMode(.alwaysAllow)
        #expect(await call(tools, "copy_cookies", ["site": "example.com", "to_persona": "Work"]).code == "personaNotFound")
        session.setTabRange(.allPersonas)
        let copied = await call(tools, "copy_cookies", ["site": "example.com", "to_persona": "Work", "to_site": "example.dev"])
        #expect(copied.status == .ok)
        let work = store.cookies[FakeHost.workPersona.id] ?? []
        #expect(Set(work.map(\.domain)) == [".example.dev", "www.example.dev", "api.example.dev"] && work.first { $0.name == "sid" }?.isHTTPOnly == true)
        #expect(await call(tools, "list_persona_cookies", ["persona": "work"]).text.contains("www.example.dev"))
    }

    @Test func cookieHelpersMatchClearSiteData() {
        let parent = EngineCookie(name: "a", value: "1", domain: ".example.com")
        let hostOnlyParent = EngineCookie(name: "b", value: "1", domain: "example.com")
        let sub = EngineCookie(name: "c", value: "1", domain: "shop.www.example.com")
        // The site receives its parent's domain cookies, not a parent's host-only ones, and its subdomains' cookies count as the site's.
        #expect(AgentToolHost.siteReceives(parent)("www.example.com"))
        #expect(!AgentToolHost.siteReceives(hostOnlyParent)("www.example.com"))
        #expect(AgentToolHost.siteReceives(sub)("www.example.com"))
        #expect(AgentToolHost.moved(parent, from: "example.com", to: "example.dev")?.domain == ".example.dev")
        // A parent domain's cookie the site receives goes along, as a domain cookie of the target; a cookie the site does not receive stays.
        #expect(AgentToolHost.moved(parent, from: "www.example.com", to: "example.dev")?.domain == ".example.dev")
        #expect(AgentToolHost.moved(parent, from: "www.example.com", to: "www.example.com") == parent)
        #expect(AgentToolHost.moved(hostOnlyParent, from: "www.example.com", to: "example.dev") == nil)
        if case .value(let file) = AgentToolHost.cookieFile("~/cookies.json") {
            #expect(file.path == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("cookies.json").path)
        } else {
            Issue.record("A cookie file in the home folder did not resolve.")
        }
        #expect(AgentToolHost.host(of: "https://Example.com/a?b") == "example.com")
        #expect(AgentToolHost.date("1900000000") == Date(timeIntervalSince1970: 1_900_000_000))
        guard case .success(let cookies) = AgentToolHost.cookies(fromJSON: #"{"cookies":[{"name":"n","value":"v","domain":"Example.com","httpOnly":true,"expires":"2030-01-01T00:00:00.000Z"}]}"#) else {
            Issue.record("The cookie export did not parse.")
            return
        }
        #expect(cookies.first?.domain == "example.com" && cookies.first?.isHTTPOnly == true && cookies.first?.expires != nil)
    }

    @Test func catalogClassesTheStorageTools() {
        let tools = Dictionary(uniqueKeysWithValues: AgentToolCatalog.storageTools.map { ($0.name, $0) })
        for name in ["list_persona_cookies", "export_cookies", "read_site_storage"] { #expect(tools[name]?.toolClass == .reads, "\(name)") }
        for name in ["set_persona_cookie", "delete_persona_cookies", "copy_cookies", "import_cookies", "set_site_storage", "clear_site_storage", "clear_site_data", "clear_http_cache"] {
            #expect(tools[name]?.toolClass == .interacts && tools[name]?.traits.contains(.waitsForUser) == true, "\(name)")
        }
        for name in ["delete_persona_cookies", "clear_site_storage", "clear_site_data"] { #expect(tools[name]?.traits.contains(.destructive) == true, "\(name)") }
    }
}

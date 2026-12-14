// Tests the agent's file uploads on a real WebKit page (docs/agents.md, Rules P7): a click that cannot go as trusted input, as in an agent tab no window shows, runs with the user's gesture, so that a page's upload button whose handler clicks a hidden file input, and a hidden file input itself, open the page's chooser, which waits for the agent's choose_files. A click in one of the user's tabs keeps the chooser for the client that clicked after the click's glow ends.
import AgentControl
import ARCHEngine
@testable import ARCHEngineWebKit
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct FileUploadTests {
    /// Hands the page's file chooser to the fixture's tool host, as `Browsing` hands an agent tab's chooser to the agents' service.
    private final class ChooserRouter: EngineWebContentsUIDelegate {
        let fixture: PageFixture
        private(set) var requests = 0

        init(_ fixture: PageFixture) {
            self.fixture = fixture
        }

        func webContents(_ webContents: any EngineWebContents, runFileChooser request: EngineFileChooserRequest, completion: @escaping ([URL]?) -> Void) {
            MainActor.assumeIsolated {
                requests += 1
                let chooser = AgentFileChooser(request: request, asker: "", answer: completion)
                fixture.toolHost.askAboutFileChooser(chooser, in: fixture.tabID, of: fixture.grant.id, state: fixture.state, client: AgentToolClient(grant: fixture.grant))
            }
        }
    }

    /// A clock the tests move by hand.
    private final class Clock {
        var date = Date()
    }

    private static let file: URL = {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-upload-receipt.txt")
        try? Data("receipt".utf8).write(to: file)
        return file
    }()

    private func logEntries(_ fixture: PageFixture) async throws -> [String] {
        (try await fixture.page.evaluate("window.log") as? [String]) ?? []
    }

    /// In an agent tab that no window shows, a click on the page's upload button runs with the user's gesture, the hidden file input its handler clicks opens the page's chooser for the agent, and choose_files gives the page the file.
    @Test func anUploadButtonOpensItsHiddenInputsChooserForTheAgentInATabNoWindowShows() async throws {
        let fixture = try await PageFixture("upload")
        let router = ChooserRouter(fixture)
        fixture.page.contents.uiDelegate = router
        let lines = await fixture.outline()
        let attach = try #require(fixture.ref("Attach", in: lines), "\(lines)")
        #expect(await fixture.call("choose_files", ["tab": "t1", "paths": [.string(Self.file.path)]]).code == "noFileChooser")
        let clicked = await fixture.call("click", ["tab": "t1", "ref": .string(attach)])
        #expect(clicked.status == .ok && clicked.structured?["inputKind"] == "dom", "\(clicked.text)")
        #expect(fixture.host.gestureScripts > 0)
        try await waitUntil { router.requests == 1 }
        let chosen = await fixture.call("choose_files", ["tab": "t1", "paths": [.string(Self.file.path)]])
        #expect(chosen.status == .ok && chosen.structured?["received"] == 1, "\(chosen.text)")
        for _ in 0 ..< 100 where try await logEntries(fixture).isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(try await logEntries(fixture) == ["document:\(Self.file.lastPathComponent)"])
    }

    /// The snapshot gives a hidden file input a ref, and a click on it opens the page's chooser with the user's gesture.
    @Test func aClickOnAHiddenFileInputOpensItsChooser() async throws {
        let fixture = try await PageFixture("upload")
        let router = ChooserRouter(fixture)
        fixture.page.contents.uiDelegate = router
        let lines = await fixture.outline()
        let photo = try #require(fixture.ref("Photo", in: lines), "\(lines)")
        #expect(lines.contains { $0.contains("[\(photo)]") && $0.contains("(click, then choose_files)") }, "\(lines)")
        let clicked = await fixture.call("click", ["tab": "t1", "ref": .string(photo)])
        #expect(clicked.status == .ok, "\(clicked.text)")
        try await waitUntil { router.requests == 1 }
        let chosen = await fixture.call("choose_files", ["tab": "t1", "paths": [.string(Self.file.path)]])
        #expect(chosen.status == .ok && chosen.structured?["received"] == 1, "\(chosen.text)")
        for _ in 0 ..< 100 where try await logEntries(fixture).isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(try await logEntries(fixture) == ["photo:\(Self.file.lastPathComponent)"])
    }

    /// In a user's tab shared for acting, an outside client's click keeps the page's chooser for that client for the tool wait, past the click's glow, in the document it clicked in; the chooser it opens at once reaches the client too.
    @Test func aClickInAUsersTabKeepsTheChooserForTheClientThatClicked() async throws {
        let fixture = try await PageFixture("upload", shared: true)
        let router = ChooserRouter(fixture)
        fixture.page.contents.uiDelegate = router
        let clock = Clock()
        let acting = AgentActingState(now: { clock.date }, schedulesExpiry: false)
        fixture.toolHost.acting = acting
        let lines = await fixture.outline()
        let clicked = await fixture.call("click", ["tab": "t1", "ref": .string(try #require(fixture.ref("Attach", in: lines)))])
        #expect(clicked.status == .ok, "\(clicked.text)")
        try await waitUntil { router.requests == 1 }
        #expect(await fixture.call("choose_files", ["tab": "t1", "paths": [.string(Self.file.path)]]).structured?["received"] == 1)
        let tab = try #require(fixture.host.tabs.first { $0.id == fixture.tabID })
        // Past the glow's three seconds, the click still names the client.
        clock.date += 10
        acting.expire()
        #expect(acting.actors(on: tab.id).isEmpty)
        #expect(acting.takeFileChooserClick(on: tab.id, documentID: tab.documentID) == fixture.grant.id)
        // A chooser takes the click, so a later one does not.
        #expect(acting.takeFileChooserClick(on: tab.id, documentID: tab.documentID) == nil)
    }

    /// The click's hold on the chooser ends at the tool wait, at another document, at the next click, and when the client's work stops.
    @Test func theClicksHoldOnTheChooserEnds() {
        let clock = Clock()
        let acting = AgentActingState(now: { clock.date }, schedulesExpiry: false)
        let tab = UUID(), document = UUID(), owner = UUID(), other = UUID()
        acting.expectFileChooser(on: tab, ownerID: owner, documentID: document)
        clock.date += TimeInterval(AgentLimits.toolWaitSeconds) + 1
        #expect(acting.takeFileChooserClick(on: tab, documentID: document) == nil)
        acting.expectFileChooser(on: tab, ownerID: owner, documentID: document)
        #expect(acting.takeFileChooserClick(on: tab, documentID: UUID()) == nil)
        acting.expectFileChooser(on: tab, ownerID: owner, documentID: document)
        acting.expectFileChooser(on: tab, ownerID: other, documentID: document)
        #expect(acting.takeFileChooserClick(on: tab, documentID: document) == other)
        acting.expectFileChooser(on: tab, ownerID: owner, documentID: document)
        acting.clear(ownerID: owner)
        #expect(acting.takeFileChooserClick(on: tab, documentID: document) == nil)
        acting.expectFileChooser(on: tab, ownerID: owner, documentID: document)
        acting.clear(tabID: tab)
        #expect(acting.takeFileChooserClick(on: tab, documentID: document) == nil)
    }

    /// An outside client whose grant is Always Allow gets the chooser of the user's tab its click opened, in place of the user's panel, and answers it with choose_files.
    @Test func anOutsideClientInAlwaysAllowGetsTheChooserOfAUsersTab() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .alwaysAllow)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        _ = try await client.callTool("list_spaces")
        let grant = try #require(service.grants.first)
        let tab = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Upload", url: URL(string: "https://upload.example/form"), isLoading: false, engine: .webKit)
        harness.host.tabs.append(tab)
        harness.host.userTabIDs.insert(tab.id)
        let listed = try await client.callTool("list_tabs", ["scope": "all"])
        guard case .array(let tabs) = try #require(listed.structured?["tabs"]) else {
            Issue.record("Expected a tab list.")
            return
        }
        let handle = try #require(tabs.first?["handle"]?.stringValue)
        // Nobody clicked: the chooser is the user's.
        #expect(service.fileChooserOwner(onUserTab: tab.id) == nil)
        // The client's click, as `AgentToolHost.act` records it, makes the chooser the client's.
        service.acting.expectFileChooser(on: tab.id, ownerID: grant.id, documentID: tab.documentID)
        let owner = try #require(service.fileChooserOwner(onUserTab: tab.id))
        #expect(owner == grant.id)
        let panel = FakeChooserPanel()
        harness.host.agentTabChoosesFiles?(owner, tab.id, AgentFileChooser(request: EngineFileChooserRequest(mode: .openFile, pageOrigin: tab.url), asker: "",
                                                                          answer: { panel.received.append($0) }))
        #expect(panel.received.isEmpty && service.approvals.pending.isEmpty)
        let chosen = try await client.callTool("choose_files", ["tab": .string(handle), "paths": [.string(Self.file.path)]])
        #expect(chosen.status == .ok && chosen.structured?["received"] == 1, "\(chosen.text)")
        #expect(panel.received == [[Self.file]] && panel.windows.isEmpty)
    }

    /// A chooser that the page opens in a user's tab after the click's glow ended goes to the in-app session whose click it follows, and a tab the session may not act in keeps it for the user.
    @Test func aLateChooserInAUsersTabReachesTheSessionThatClicked() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        service.setNewSessionMode(.alwaysAllow)
        let session = try service.startSession(AgentService.SessionStart(task: "Upload the receipt", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: .actInAgentTabs, model: nil, effort: nil))
        let tab = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Upload", url: URL(string: "https://upload.example/form"), isLoading: false, engine: .webKit)
        harness.host.tabs.append(tab)
        harness.host.userTabIDs.insert(tab.id)
        // Not shared for acting: the tab stays the user's even after a click is recorded.
        service.acting.expectFileChooser(on: tab.id, ownerID: session.id, documentID: tab.documentID)
        #expect(service.fileChooserOwner(onUserTab: tab.id) == nil)
        #expect(service.share(tab, with: session, acting: true))
        // No glow remains, but the click still names the session.
        #expect(service.acting.actors(on: tab.id).isEmpty)
        service.acting.expectFileChooser(on: tab.id, ownerID: session.id, documentID: tab.documentID)
        #expect(service.fileChooserOwner(onUserTab: tab.id) == session.id)
        // The click went to that chooser; a later one is the user's.
        #expect(service.fileChooserOwner(onUserTab: tab.id) == nil)
    }
}

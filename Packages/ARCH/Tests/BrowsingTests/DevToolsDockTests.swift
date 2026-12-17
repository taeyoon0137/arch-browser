// Where a window's dock puts developer tools that the engine shows in a view: beside the page on the shared side, or in a window of their own while they float, what every dock and window learn when the tools close, and the size docked tools show at in the page area.
import AppKit
import ARCHEngine
import ARCHTestSupport
import Combine
import Foundation
import Testing
@testable import Browsing

@MainActor
@Suite struct DevToolsDockTests {
    private let defaults = TemporaryDefaults()
    private let windows = DevToolsUndockedWindows(frameName: nil)
    private let titles = Just("Example").eraseToAnyPublisher()
    private var settings: DevToolsDockSettings { defaults.settings }

    private func makeDock() -> DevToolsDock {
        DevToolsDock(settings: settings, undockedWindows: windows)
    }

    @Test func openToolsDockOnTheSharedSide() {
        let dock = makeDock()
        let tools = FakeDevTools()
        dock.track(tools, titles: titles)
        #expect(dock.dockedSide == nil)
        tools.open()
        #expect(dock.view === tools.view)
        #expect(dock.dockedSide == .right)
        settings.side = .bottom
        #expect(dock.dockedSide == .bottom)
        #expect(windows.windows.isEmpty)
    }

    @Test func undockMovesTheSameViewIntoAWindowAndBack() throws {
        let dock = makeDock()
        let tools = FakeDevTools()
        dock.track(tools, titles: titles)
        tools.open()
        let view = try #require(tools.view)
        settings.side = .floating
        let window = try #require(windows.window(of: tools))
        #expect(view.superview === window.toolsContainer)
        #expect(window.title == "Developer Tools \u{2014} Example")
        #expect(dock.dockedSide == nil)
        settings.side = .left
        #expect(windows.window(of: tools) == nil)
        #expect(view.superview == nil)
        #expect(dock.view === view)
        #expect(dock.dockedSide == .left)
    }

    @Test func toolsThatOpenWhileUndockedOpenInAWindow() throws {
        settings.side = .floating
        let dock = makeDock()
        let tools = FakeDevTools()
        dock.track(tools, titles: titles)
        tools.open()
        let window = try #require(windows.window(of: tools))
        #expect(tools.view?.superview === window.toolsContainer)
        #expect(dock.dockedSide == nil)
        tools.finishClosing()
        #expect(windows.windows.isEmpty)
    }

    @Test func eachToolsWindowKeepsTheSurfaceOfItsOwnTools() throws {
        settings.side = .floating
        let first = FakeDevTools(), second = FakeDevTools()
        windows.setSurface(.systemBlue, for: first)
        windows.setSurface(.systemGreen, for: second)
        // Two docks, as two windows or two tabs: the second one's tools do not recolor the first one's window.
        let firstDock = makeDock(), secondDock = makeDock()
        firstDock.track(first, titles: titles)
        first.open()
        secondDock.track(second, titles: titles)
        second.open()
        #expect(try #require(windows.window(of: first)).backgroundColor == .systemBlue)
        #expect(try #require(windows.window(of: second)).backgroundColor == .systemGreen)
        // Tools that open again in another Space take its surface in the window they already have.
        windows.setSurface(.systemPink, for: first)
        #expect(try #require(windows.window(of: first)).backgroundColor == .systemPink)
    }

    @Test func theWindowsCloseButtonClosesTheToolsBeforeTheWindow() throws {
        settings.side = .floating
        let dock = makeDock()
        let tools = FakeDevTools()
        dock.track(tools, titles: titles)
        tools.open()
        let window = try #require(windows.window(of: tools))
        #expect(!windows.windowShouldClose(window))
        #expect(tools.closeRequests == 1)
        #expect(windows.window(of: tools) === window)
        tools.finishClosing()
        #expect(windows.window(of: tools) == nil)
        #expect(dock.view == nil)
    }

    @Test func floatingToolsKeepTheirWindowWhenAnotherTabIsSelected() {
        settings.side = .floating
        let dock = makeDock()
        let tools = FakeDevTools()
        let other = FakeDevTools()
        dock.track(tools, titles: titles)
        tools.open()
        dock.track(other, titles: titles)
        #expect(windows.window(of: tools) != nil)
        #expect(dock.view == nil)
        // Their tab is selected in no window, and their close still takes their window.
        tools.finishClosing()
        #expect(windows.window(of: tools) == nil)
    }

    @Test func floatingToolsAreFoundByTheirWindowAndDockFromItWhileTheirTabIsHidden() throws {
        settings.side = .floating
        let dock = makeDock()
        let tools = FakeDevTools()
        let other = FakeDevTools()
        dock.track(tools, titles: titles)
        tools.open()
        let window = try #require(windows.window(of: tools))
        dock.track(other, titles: titles)
        // The Developer menu finds the tools by their key window, not by the tab the dock follows.
        #expect(windows.devTools(in: window) === tools)
        #expect(windows.devTools(in: NSWindow()) == nil)
        #expect(windows.devTools(in: nil) == nil)
        // A side change alone leaves the tools of a hidden tab in their window. Chosen from that window, it docks them.
        settings.side = .right
        #expect(windows.window(of: tools) === window)
        windows.dock(tools)
        #expect(windows.devTools(in: window) == nil)
        #expect(tools.view?.superview == nil)
        #expect(tools.isOpen)
        dock.track(tools, titles: titles)
        #expect(dock.view === tools.view)
        #expect(dock.dockedSide == .right)
    }

    @Test func dockedToolsOfATabLeftBehindLeaveThePageAreaUntilItReturns() {
        let dock = makeDock()
        let tools = FakeDevTools()
        let other = FakeDevTools()
        dock.track(tools, titles: titles)
        tools.open()
        dock.track(other, titles: titles)
        #expect(dock.view == nil)
        other.open()
        #expect(dock.view === other.view)
        dock.track(tools, titles: titles)
        #expect(dock.view === tools.view)
        #expect(windows.windows.isEmpty)
    }

    @Test func theDockOfTheWindowATabMovesToLearnsOfItsToolsClosingAndOpening() {
        let first = makeDock()
        let second = makeDock()
        let tools = FakeDevTools()
        first.track(tools, titles: titles)
        tools.open()
        // The first window gives the tab up before the second shows it.
        first.track(nil, titles: titles)
        second.track(tools, titles: titles)
        #expect(second.view === tools.view)
        tools.finishClosing()
        #expect(second.view == nil)
        tools.open()
        #expect(second.view === tools.view)
        #expect(first.view == nil)
    }

    @Test func dockedToolsShowAtTheirSavedSizeOnlyWhileThePageKeepsItsRoom() {
        let page = DevToolsDock.minimumPageSize
        #expect(DevToolsDock.shownSize(480, in: 1200) == 480)
        // A size saved in a wider window, or dragged past the window's edge, leaves the page its least size.
        #expect(DevToolsDock.shownSize(1200, in: 900) == 900 - page)
        #expect(DevToolsDock.shownSize(5000, in: 900) == 900 - page)
        // The tools keep their own least size before the page does, and never grow past the room.
        #expect(DevToolsDock.shownSize(480, in: 300) == DevToolsDock.minimumSize)
        #expect(DevToolsDock.shownSize(480, in: 150) == 150)
        #expect(DevToolsDock.shownSize(480, in: -20) == 0)
        #expect(DevToolsDock.shownSize(50, in: 1200) == DevToolsDock.minimumSize)
    }

    @Test func theStripsButtonsDockUndockAndClose() throws {
        let dock = makeDock()
        let tools = FakeDevTools()
        dock.track(tools, titles: titles)
        tools.open()
        dock.choose(.bottom)
        #expect(settings.side == .bottom)
        #expect(dock.dockedSide == .bottom)
        dock.choose(.floating)
        let window = try #require(windows.window(of: tools))
        #expect(tools.view?.superview === window.toolsContainer)
        dock.choose(.left)
        #expect(windows.window(of: tools) == nil)
        #expect(dock.dockedSide == .left)
        dock.closeTools()
        #expect(tools.closeRequests == 1)
    }

    /// Window rule 2: a window that gave its tab to another keeps it selected behind the placeholder and keeps following the tab's tools, whose place its placeholder covers with their last look, but only the window that shows the page holds the tools' view, also when the placeholder's window opens or closes them, and only it searches the page and docks the tools of the page that replaces it.
    @Test func onlyTheWindowThatShowsATabDocksItsTools() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchDevToolsWindows-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let first = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let second = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let tab = session.openTab(url: URL(string: "https://example.org/tools"), in: space.id, select: false)
        let page = try #require(tab.webContents as? PageDouble)
        let tools = FakeDevTools()
        page.devTools = tools
        first.selectTab(tab.id)
        #expect(first.canShowDeveloperTools)
        first.toggleDeveloperTools()
        #expect(tools.isOpen && first.showsDevToolsDock && first.devToolsDock.view === tools.view)

        second.selectTab(tab.id)
        #expect(second.shows(tab) && !first.shows(tab) && first.selectedTabID == tab.id)
        #expect(second.showsDevToolsDock && second.devToolsDock.view === tools.view)
        // The placeholder's window keeps following the tools, for their place under its placeholder, but holds no view of theirs.
        #expect(!first.showsDevToolsDock && first.devToolsDock.view === tools.view)
        // The Developer menu in the placeholder's window acts on the tab's one set of tools, which stay beside the page in the window that shows it.
        #expect(first.canShowDeveloperTools && first.isShowingDeveloperTools)
        first.toggleDeveloperTools()
        #expect(tools.closeRequests == 1)
        tools.finishClosing()
        #expect(second.devToolsDock.view == nil && first.devToolsDock.view == nil)
        first.toggleDeveloperTools()
        #expect(tools.isOpen && second.devToolsDock.view === tools.view && !first.showsDevToolsDock)
        first.showFindBar()
        #expect(!first.isFindBarVisible)

        // A new page for the tab, as after an engine switch, docks its tools in the window that shows it.
        let replacement = PageDouble(url: tab.url)
        let newTools = FakeDevTools()
        replacement.devTools = newTools
        newTools.open()
        session.replaceWebContents(of: tab, with: replacement)
        #expect(second.devToolsDock.view === newTools.view && !first.showsDevToolsDock)
    }
}

/// Tools that open in a new view at once and close only when the test finishes closing them, as CEF reports a close on a later task.
private final class FakeDevTools: EngineDevTools {
    private(set) var view: NSView?
    var didChangeView: (() -> Void)?
    var isPlacedByApp: Bool { true }
    var isOpen: Bool { view != nil }
    private(set) var closeRequests = 0

    func open() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        didChangeView?()
    }

    func close() { closeRequests += 1 }

    func finishClosing() {
        view = nil
        didChangeView?()
    }

    func openConsoleView() { open() }
    func openInspectView() { open() }
    func openNetworkView() { open() }
}

/// Dock settings in defaults of their own for one test, removed with their file when the test ends.
private final class TemporaryDefaults {
    private let suite = TestDefaults()
    let settings: DevToolsDockSettings

    init() {
        settings = DevToolsDockSettings(defaults: suite.defaults)
    }
}

// Media menu state and actions without opening a browser, a menu, or a media window.
import AppKit
import ARCHEngine
import JavaScriptCore
import Testing
@testable import Browsing

@MainActor @Suite struct PageContextMenuMediaTests {
    private func menu(_ element: EngineContextMenuElement, engine: EngineKind = .webKit,
                      perform: @escaping (EngineContextMenuMediaAction) -> Void = { _ in }) -> (Tab, NSMenu) {
        let contents = UnloadedWebContents(url: URL(string: "https://example.org/"), title: "", engine: engine, state: nil)
        let tab = Tab(id: UUID(), webContents: contents, spaceID: nil, isPinned: false, personaID: UUID())
        let menu = NSMenu()
        element.media?.items(perform: perform).forEach(menu.addItem)
        tab.webContents(contents, willShowContextMenuFor: element, menu: menu)
        return (tab, menu)
    }

    private func titles(_ menu: NSMenu) -> [String] {
        menu.items.map { $0.isSeparatorItem ? "—" : $0.title }
    }

    private func symbols(_ menu: NSMenu) -> [Bool] {
        menu.items.filter { !$0.isSeparatorItem }.map { $0.image != nil }
    }

    /// WebKit's own media items, in its order, titles, and states (webkit-default.md, video and audio): Play, Mute, Show Controls, Loop, Enter Full Screen, Enter Picture in Picture, each with a symbol, on both engines, since both hand the same media items.
    @Test(arguments: [EngineKind.webKit, .chromium])
    func aVideoStreamKeepsItsControlsWithoutASourceAddress(engine: EngineKind) throws {
        let media = EngineContextMenuMedia(kind: .video, isPaused: true, isLooping: true, showsControls: false, canPictureInPicture: true, isMuted: true)
        var actions: [EngineContextMenuMediaAction] = []
        let (_, menu) = menu(EngineContextMenuElement(media: media), engine: engine) { actions.append($0) }
        #expect(titles(menu) == ["Play", "Mute", "Show Controls", "Loop", "Enter Full Screen", "Enter Picture in Picture"])
        #expect(menu.items.map(\.state) == [.off, .on, .off, .on, .off, .off])
        #expect(menu.items.allSatisfy { $0.isEnabled })
        #expect(symbols(menu).allSatisfy { $0 })
        for item in menu.items { _ = (item.target as AnyObject).perform(try #require(item.action), with: item) }
        #expect(actions == EngineContextMenuMediaAction.allCases)
    }

    @Test func nativeFlagsControlLabelsAndAvailability() throws {
        let media = try #require(EngineContextMenuMedia(report: ["kind": "video", "paused": false, "loop": false, "muted": false, "canMute": false,
            "controls": true, "pip": true, "canLoop": false, "canControls": false, "canPip": false, "error": true]))
        let (_, menu) = menu(EngineContextMenuElement(media: media))
        #expect(titles(menu) == ["Pause", "Mute", "Hide Controls", "Loop", "Enter Full Screen", "Exit Picture in Picture"])
        #expect(menu.items.map(\.isEnabled) == [false, false, false, false, false, true])
        #expect(EngineContextMenuMedia(report: ["kind": "image"]) == nil)
        // A report without the mute keys, as from an older helper, leaves Mute on and unchecked.
        let older = try #require(EngineContextMenuMedia(report: ["kind": "audio"]))
        #expect(older.canMute && !older.isMuted)
    }

    /// WebKit's address group: Copy Video Address, Open Video in New Window (a new tab in Arch), and Download Video, which downloads as Download Image does.
    @Test(arguments: [EngineKind.webKit, .chromium])
    func downloadVideoUsesTheClickedAddress(engine: EngineKind) throws {
        let address = URL(string: "https://example.org/clip.mp4")!
        let (tab, menu) = menu(EngineContextMenuElement(mediaURL: address, media: .init(kind: .video, canSave: true)), engine: engine)
        #expect(Array(titles(menu).suffix(4)) == ["—", "Copy Video Address", "Open Video in New Tab", "Download Video"])
        var opened: [URL] = []
        tab.openURLInNewTab = { opened.append($0) }
        let open = try #require(menu.items.first { $0.title == "Open Video in New Tab" })
        _ = (open.target as AnyObject).perform(try #require(open.action), with: open)
        #expect(opened == [address])
        let download = try #require(menu.items.first { $0.title == "Download Video" })
        _ = (download.target as AnyObject).perform(try #require(download.action), with: download)
        #expect(tab.takeUserDownloadRequest(for: MediaMenuDownload(contents: tab.webContents, url: address))?.savesPage == false)
    }

    @Test func blobStreamsDoNotOfferAnUnusableDownloadOrTab() {
        let (_, menu) = menu(EngineContextMenuElement(mediaURL: URL(string: "blob:https://example.org/stream"), media: .init(kind: .video, canSave: true)))
        #expect(!menu.items.contains { $0.title == "Download Video" || $0.title == "Open Video in New Tab" })
        #expect(menu.items.last?.title == "Copy Video Address")
    }

    /// WebKit gives audio the same media items as video, with Picture in Picture off.
    @Test func audioGetsTheSameItemsAsVideoWithoutPictureInPicture() {
        let (_, menu) = menu(EngineContextMenuElement(mediaURL: URL(string: "https://example.org/clip.mp3"), media: .init(kind: .audio, canPictureInPicture: true, canSave: true)))
        #expect(titles(menu) == ["Pause", "Mute", "Show Controls", "Loop", "Enter Full Screen", "Enter Picture in Picture", "—",
                                 "Copy Audio Address", "Open Audio in New Tab", "Download Audio"])
        #expect(menu.items.first { $0.title == "Enter Picture in Picture" }?.isEnabled == false)
    }

    @Test func previewKeepsTheSameMediaActionsWithoutDownloadItems() {
        let contents = UnloadedWebContents(url: URL(string: "https://example.org/"), title: "", engine: .webKit, state: nil)
        let preview = PagePreview(webContents: contents, personaID: UUID(), requestedEngine: .webKit, openedURL: contents.url!)
        let element = EngineContextMenuElement(media: .init(kind: .video, canPictureInPicture: true))
        let menu = NSMenu()
        element.media?.items { _ in }.forEach(menu.addItem)
        preview.webContents(contents, willShowContextMenuFor: element, menu: menu)
        #expect(titles(menu) == ["Pause", "Mute", "Show Controls", "Loop", "Enter Full Screen", "Enter Picture in Picture"])
    }

    private func hitTestContext() throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        class Element {
          constructor(parent = null) { this.parentElement = parent; this.isConnected = true; this.ownerDocument = doc; }
          getRootNode() { return doc; }
          getBoundingClientRect() { return this.box || { width: 640, height: 360 }; }
          matches() { return !!this.blocked; }
          contains(node) { for (; node; node = node.parentElement) if (node === this) return true; return false; }
        }
        class HTMLMediaElement extends Element {}
        class HTMLVideoElement extends HTMLMediaElement {}
        const doc = { pictureInPictureEnabled: true };
        doc.documentElement = new Element();
        doc.body = new Element(doc.documentElement);
        const player = new Element(doc.body), overlay = new Element(player), video = new HTMLVideoElement(player);
        const other = new HTMLVideoElement(doc.body), unrelated = new Element(doc.body);
        doc.elementsFromPoint = () => [overlay, video, player, doc.body];
        video.currentSrc = 'blob:https://example.org/stream'; video.paused = false; video.loop = true; video.controls = true;
        video.readyState = 4; video.requestPictureInPicture = () => {};
        const hitTest = \(EngineContextMenuMedia.hitTestFunction);
        """)
        try #require(context.exception == nil)
        return context
    }

    @Test func playerOverlayResolvesTheUnderlyingVideoWithoutReplacingNativeTargets() throws {
        let context = try hitTestContext()
        #expect(context.evaluateScript("hitTest.call(overlay, 20, 30, true, false) === video").toBool())
        #expect(context.evaluateScript("hitTest.call(video, 20, 30, false, false) === video").toBool())
        #expect(context.evaluateScript("hitTest.call(overlay, 20, 30, false, false) === null").toBool())
        context.evaluateScript("doc.elementsFromPoint = () => [overlay, other]")
        #expect(context.evaluateScript("hitTest.call(overlay, 20, 30, true, false) === null").toBool())
    }

    @Test func anUnrelatedOverlayLinkOrInvalidPointDoesNotBecomeAVideoMenu() throws {
        let context = try hitTestContext()
        #expect(context.evaluateScript("hitTest.call(unrelated, 20, 30, true, false) === null").toBool())
        #expect(context.evaluateScript("hitTest.call(overlay, NaN, 30, true, false) === null").toBool())
        context.evaluateScript("player.box = { width: 1600, height: 1200 }")
        #expect(context.evaluateScript("hitTest.call(overlay, 20, 30, true, false) === null").toBool())
        context.evaluateScript("player.box = null; overlay.blocked = true")
        #expect(context.evaluateScript("hitTest.call(overlay, 20, 30, true, false) === null").toBool())
        context.evaluateScript("video.isConnected = false")
        #expect(context.evaluateScript("hitTest.call(video, 20, 30, true, false) === null").toBool())
    }

    @Test func overlayReportsCarryPlaybackStateEvenForAnUnsavableStream() throws {
        let context = try hitTestContext()
        let report = context.evaluateScript("hitTest.call(overlay, 20, 30, true, true)").toDictionary()
        let media = try #require(EngineContextMenuMedia(report: report))
        #expect(media.kind == .video && !media.isPaused && media.isLooping && media.showsControls)
        #expect(media.canPictureInPicture && !media.canSave)
        #expect(report?["source"] as? String == "blob:https://example.org/stream")
        // A video reports whether it is muted, and Mute is off only for a video whose audio tracks the engine lists as none, as WebKit's is.
        #expect(!media.isMuted && media.canMute)
        context.evaluateScript("video.muted = true; video.audioTracks = { length: 0 }")
        let muted = try #require(EngineContextMenuMedia(report: context.evaluateScript("hitTest.call(video, 0, 0, false, true)").toDictionary()))
        #expect(muted.isMuted && !muted.canMute)
        context.evaluateScript("doc.pictureInPictureElement = video")
        #expect(context.evaluateScript("hitTest.call(video, 0, 0, false, true).pip").toBool())
    }

    @Test func aStreamWithoutAnAddressDoesNotExposeStaleTextActions() {
        let element = EngineContextMenuElement(selectedText: "previous selection", media: .init(kind: .video))
        #expect(EngineTextMenuItems.selection(of: element) == nil)
        let copy = NSMenuItem(title: "Copy", action: nil, keyEquivalent: "")
        copy.identifier = EngineContextMenuItem.copy
        let menu = NSMenu(); menu.addItem(copy)
        #expect(PageContextMenuSections(takingItemsOf: menu, for: element).editing.isEmpty)
    }

    private func context() throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        let calls = [];
        function setTimeout() { return 1; } function clearTimeout() {}
        class HTMLMediaElement {
          constructor(name) { this.name = name; this.isConnected = true; this.paused = true; this.loop = false; this.controls = false; this.muted = false;
            this.readyState = 4; this.ownerDocument = {}; }
          async play() { calls.push(this.name + ':play'); this.paused = false; }
          pause() { calls.push(this.name + ':pause'); this.paused = true; }
          async requestPictureInPicture() { calls.push(this.name + ':pip'); }
          async requestFullscreen() { calls.push(this.name + ':fullscreen'); }
        }
        const first = new HTMLMediaElement('first'), clicked = new HTMLMediaElement('clicked');
        const control = { parentElement: null, getRootNode: () => ({ host: clicked }) };
        """)
        try #require(context.exception == nil)
        return context
    }

    @Test func actionsUseTheClickedVideoIncludingANativeControlsChild() throws {
        let context = try context()
        for action in EngineContextMenuMediaAction.allCases {
            context.evaluateScript("(" + action.function + ").call(control)")
            try #require(context.exception == nil)
        }
        #expect(context.evaluateScript("JSON.stringify(calls)").toString() == "[\"clicked:play\",\"clicked:fullscreen\",\"clicked:pip\"]")
        #expect(context.evaluateScript("clicked.loop && clicked.controls && clicked.muted && !first.loop && !first.controls && !first.muted").toBool())
        context.evaluateScript("(" + EngineContextMenuMediaAction.playPause.function + ").call(clicked)")
        #expect(context.evaluateScript("calls.at(-1)").toString() == "clicked:pause")
    }

    @Test func aRemovedMediaNodeNeverTargetsAnotherVideo() throws {
        let context = try context()
        context.evaluateScript("clicked.isConnected = false")
        for action in EngineContextMenuMediaAction.allCases {
            context.evaluateScript("(" + action.function + ").call(clicked)")
            try #require(context.exception == nil)
        }
        #expect(context.evaluateScript("calls.length").toInt32() == 0)
        #expect(context.evaluateScript("!first.loop && !first.controls").toBool())
    }
}

private final class MediaMenuDownload: EngineDownloadItem {
    let sourceURL: URL
    let webContents: (any EngineWebContents)?
    let pageURL: URL? = nil
    var targetPath: URL?
    let state: EngineDownloadState = .inProgress
    let completedBytes: Int64 = 0
    let totalBytes: Int64 = 0
    init(contents: any EngineWebContents, url: URL) { webContents = contents; sourceURL = url }
    func pause() {}
    func resume() {}
    func cancel() {}
    func remove() {}
}

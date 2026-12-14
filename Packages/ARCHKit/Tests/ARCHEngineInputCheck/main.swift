// Run by scripts/check_engine_input.py inside its temporary app bundle, with CEF's normal helper apps: Chromium's trusted input (`ChromiumInput`) and frame scripts in a page whose view fills a window that is never ordered in, as the app's window for agent tabs that no window shows. The page comes from the script's server at 127.0.0.1 and holds a frame from localhost, another site, which Chromium puts in a process of its own.
import AppKit
import ARCHEngine
import ARCHEngineChromium
import CEFBridge
import Foundation

@MainActor final class InputCheck: NSObject, NSApplicationDelegate {
    var browser: (any EngineBrowser)?
    var page: (any EngineWebContents)?
    var window: NSWindow?
    var failures: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard Bundle.main.bundleIdentifier == "xyz.taeyoon.arch.engine-input-check", CommandLine.arguments.contains("--use-mock-keychain"),
              let index = CommandLine.arguments.firstIndex(of: "--page"), index + 1 < CommandLine.arguments.count, let address = URL(string: CommandLine.arguments[index + 1]) else {
            return finish(["Launch this check with scripts/check_engine_input.py."])
        }
        let frameworks = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks")
        guard let engine = ChromiumEngine(frameworkPath: frameworks.appendingPathComponent("Chromium Embedded Framework.framework").path,
                                          helperPath: frameworks.appendingPathComponent("Arch Helper.app/Contents/MacOS/Arch Helper").path) else {
            return finish(["The fixture bundle has no Chromium framework."])
        }
        do {
            let profile = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("profile", isDirectory: true)
            let app = try engine.makeApplication(configuration: EngineApplicationConfiguration(userDataDirectory: profile, cacheDirectory: profile))
            app.createBrowserContext(storageIdentifier: nil) { result in
                MainActor.assumeIsolated {
                    do {
                        let browser = app.createBrowser(context: try result.get())
                        self.browser = browser
                        let page = browser.createWebContents(EngineWebContentsConfiguration())
                        self.page = page
                        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: .borderless, backing: .buffered, defer: false)
                        window.isReleasedWhenClosed = false
                        self.window = window
                        window.contentView = page.view
                        if CommandLine.arguments.contains("--ordered") {
                            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
                            window.orderFrontRegardless()
                        }
                        page.navigationController.load(URLRequest(url: address))
                        Task { await self.run() }
                    } catch {
                        self.finish(["Could not create the Chromium context: \(error)"])
                    }
                }
            }
        } catch {
            finish(["Could not start Chromium: \(error)"])
        }
    }

    struct Event: Decodable {
        var type: String
        var trusted: Bool
        var target: String
        var button: Int?
        var buttons: Int?
        var key: String?
    }

    func run() async {
        guard let page, let input = page.input else { return finish(["The page has no input."]) }
        guard await waitFor({ await self.evaluate("document.documentElement.dataset.ready === '1'") == "true" }) else { return finish(["The page did not load."]) }
        var frame: EngineFrame?
        for _ in 0..<100 {
            let frames = await withCheckedContinuation { continuation in page.subframes { continuation.resume(returning: $0) } }
            if let found = frames.first(where: { $0.url?.host == "localhost" }), await evaluate("document.documentElement.dataset.ready === '1'", inFrame: found.id) == "true" {
                frame = found
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        check("subframes list the frame of another site, and a script runs there", frame != nil)

        func center(_ id: String) async -> CGPoint? {
            guard let text = await evaluate("(() => { const b = document.getElementById('\(id)').getBoundingClientRect(); return (b.left + b.width / 2) + ' ' + (b.top + b.height / 2) })()") else { return nil }
            let parts = text.split(separator: " ").compactMap { Double($0) }
            return parts.count == 2 ? CGPoint(x: parts[0], y: parts[1]) : nil
        }
        func events(_ frameID: String? = nil) async -> [Event] {
            let json = await evaluate("document.documentElement.dataset.events || '[]'", inFrame: frameID) ?? "[]"
            return (try? JSONDecoder().decode([Event].self, from: Data(json.utf8))) ?? []
        }
        func value(_ id: String, inFrame frameID: String? = nil) async -> String? {
            await evaluate("document.getElementById('\(id)').value", inFrame: frameID)
        }

        if let go = await center("go") {
            try? input.click(at: go, count: 1, modifiers: [])
            let ok = await waitFor { await events().contains { $0.type == "click" && $0.target == "go" } }
            let all = await events()
            check("a click reaches the main frame as trusted input", ok && all.filter { $0.target == "go" }.allSatisfy(\.trusted))
            try? input.click(at: go, count: 1, button: .secondary, modifiers: [])
            check("a click of the secondary button fires a trusted contextmenu", await waitFor { await events().contains { $0.type == "contextmenu" && $0.trusted && $0.button == 2 } })
        }
        if let field = await center("field") {
            try? input.click(at: field, count: 1, modifiers: [])
            _ = await waitFor { await events().contains { $0.type == "click" && $0.target == "field" } }
            do { try input.insertText("Hé 👍 가") } catch { check("text with an emoji goes: \(error)", false) }
            check("text outside the Basic Multilingual Plane arrives whole", await waitFor { await value("field") == "Hé 👍 가" })
            try? input.press(.character("a"), modifiers: [.command])
            check("Command-A reaches the page and selects the field's text",
                  await waitFor { await self.evaluate("(() => { const f = document.getElementById('field'); return String(f.selectionStart === 0 && f.selectionEnd === f.value.length && f.value.length > 0) })()") == "true" })
            try? input.press(.character("x"), modifiers: [.command])
            check("Command-X cuts the selection", await waitFor { await value("field") == "" })
            try? input.press(.character("z"), modifiers: [.command])
            check("Command-Z undoes the cut", await waitFor { await value("field") == "Hé 👍 가" })
        }
        if let area = await center("area") {
            try? input.click(at: area, count: 1, modifiers: [])
            _ = await waitFor { await events().contains { $0.type == "click" && $0.target == "area" } }
            try? input.insertText("one")
            try? input.press(.enter, modifiers: [.shift])
            try? input.insertText("two")
            check("Shift-Return between lines keeps the line break in a text area", await waitFor { await value("area") == "one\ntwo" })
        }
        if let editor = await center("editor") {
            try? input.click(at: editor, count: 1, modifiers: [])
            try? input.press(.character("a"), modifiers: [.command])
            // The page leaves Command-A to the bridge, which selects once the page has answered the key.
            _ = await waitFor { await self.evaluate("String(getSelection().toString() === 'plain')") == "true" }
            try? input.press(.character("b"), modifiers: [.command])
            check("Command-B makes the selection bold in an editable area", await waitFor { await self.evaluate("String(document.getElementById('editor').innerHTML.includes('<b>'))") == "true" })
        }
        if let handle = await center("handle") {
            do {
                try input.pressButton(.primary, at: handle, modifiers: [])
                // Chromium joins moves that come within one frame, as the agents' drag spaces its moves.
                for step in 1...5 {
                    try input.dragPointer(to: CGPoint(x: handle.x + Double(step) * 20, y: handle.y), button: .primary, modifiers: [])
                    try? await Task.sleep(for: .milliseconds(30))
                }
                try input.releaseButton(.primary, at: CGPoint(x: handle.x + 100, y: handle.y), modifiers: [])
            } catch { check("a drag goes: \(error)", false) }
            check("a drag's moves reach the page with the button held",
                  await waitFor { let all = await events(); return all.filter { $0.type == "mousemove" && $0.trusted && $0.buttons == 1 }.count >= 3 && all.contains { $0.type == "mouseup" && $0.trusted } })
        }
        if let frame, let box = await evaluate("(() => { const b = document.getElementById('frame').getBoundingClientRect(); return b.left + ' ' + b.top })()") {
            let origin = box.split(separator: " ").compactMap { Double($0) }
            let inner = await evaluate("(() => { const b = document.getElementById('innerGo').getBoundingClientRect(); return (b.left + b.width / 2) + ' ' + (b.top + b.height / 2) })()", inFrame: frame.id)
            let point = (inner ?? "").split(separator: " ").compactMap { Double($0) }
            if origin.count == 2, point.count == 2 {
                try? input.click(at: CGPoint(x: origin[0] + point[0], y: origin[1] + point[1]), count: 1, modifiers: [])
                check("a click at the main view's point reaches a button in the other site's frame as trusted input",
                      await waitFor { await events(frame.id).contains { $0.type == "click" && $0.target == "innerGo" && $0.trusted } })
                let field = await evaluate("(() => { const b = document.getElementById('inner').getBoundingClientRect(); return (b.left + b.width / 2) + ' ' + (b.top + b.height / 2) })()", inFrame: frame.id)
                let fieldPoint = (field ?? "").split(separator: " ").compactMap { Double($0) }
                if fieldPoint.count == 2 {
                    try? input.click(at: CGPoint(x: origin[0] + fieldPoint[0], y: origin[1] + fieldPoint[1]), count: 1, modifiers: [])
                    _ = await waitFor { await events(frame.id).contains { $0.type == "click" && $0.target == "inner" } }
                    try? input.insertText("in frame")
                    try? input.press(.enter, modifiers: [])
                    let keyed = await waitFor { await events(frame.id).contains { $0.type == "keydown" && $0.key == "Enter" && $0.trusted } }
                    let typed = await value("inner", inFrame: frame.id)
                    check("text and a key reach the focused field of the other site's frame (\(typed ?? "nil"))", keyed && typed == "in frame")
                }
            } else {
                check("the frame's boxes read", false)
            }
        }
        finish(failures)
    }

    func check(_ name: String, _ passed: Bool) {
        print((passed ? "PASS " : "FAIL ") + name)
        if !passed { failures.append(name) }
    }

    func waitFor(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<40 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    func evaluate(_ expression: String, inFrame frame: String? = nil) async -> String? {
        guard let page else { return nil }
        let script = "() => String(\(expression))"
        return await withCheckedContinuation { continuation in
            let done: (Result<String?, Error>) -> Void = { continuation.resume(returning: (try? $0.get()) ?? nil) }
            if let frame { page.executeJavaScript(script, inWorld: "arch.check", inFrame: frame, withUserGesture: false, completion: done) }
            else { page.executeJavaScript(script, inWorld: "arch.check", completion: done) }
        }
    }

    func finish(_ failures: [String]) {
        Timer.scheduledTimer(withTimeInterval: 0.01, repeats: false) { _ in
            MainActor.assumeIsolated {
                self.window?.contentView = nil
                self.browser?.closeAllWebContents()
                if !failures.isEmpty {
                    FileHandle.standardError.write(Data("\(failures.count) checks failed.\n".utf8))
                    ARCHCEFRuntime.shutdown()
                    exit(1)
                }
                print("Chromium delivered every input and frame script in a window that is never ordered in.")
                NSApp.terminate(nil)
            }
        }
    }
}

let application = ARCHCEFApplication.shared
let check = MainActor.assumeIsolated { InputCheck() }
application.setActivationPolicy(.prohibited)
application.delegate = check
application.run()

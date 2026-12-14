// An action popup's web view as an agent reads and acts in it: the page scripts' worlds and readable text that tabs use, its snapshot, and trusted input as AppKit events.
import AppKit
import ARCHEngine
import WebKit

/// The page of a WebKit action's popup, from `WKWebExtension.Action.popupWebView`.
@available(macOS 15.4, *)
final class WebKitExtensionPopupPage: EngineExtensionPopupPage {
    private let webView: WKWebView
    private weak var action: WKWebExtension.Action?
    private lazy var webKitInput = WebKitInput(webView: webView)

    init(webView: WKWebView, action: WKWebExtension.Action) {
        self.webView = webView
        self.action = action
    }

    var view: NSView { webView }
    var url: URL? { webView.url }
    var title: String { webView.title ?? "" }
    var input: (any EngineInput)? { webKitInput }

    /// Runs in the page script world of that name, with its channel script first, as a tab's page script runs; public evaluation carries WebKit's gesture.
    func executeJavaScript(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {
        let source = WebKitPageScripts.channelSource + "\n(() => { const result = \(WebKitPageScripts.call(script)); return typeof result === \"string\" ? result : null; })()"
        webView.evaluateJavaScript(source, in: nil, in: WebKitPageScripts.contentWorld(world)) { completion($0.map { $0 as? String }) }
    }

    func readableContent(limit: Int, completion: @escaping (Result<EngineReadableContent, Error>) -> Void) {
        webView.callAsyncJavaScript("return (\(EngineReadableContent.script))(limit);", arguments: ["limit": limit], in: nil, in: .world(name: "ARCHReadableContent")) { result in
            completion(Result { try EngineReadableContent(scriptResult: (try? result.get()) as? String) })
        }
    }

    func captureViewport(completion: @escaping (NSImage?) -> Void) {
        webView.takeSnapshot(with: nil) { image, _ in completion(image) }
    }

    func close() {
        action?.closePopup()
    }
}

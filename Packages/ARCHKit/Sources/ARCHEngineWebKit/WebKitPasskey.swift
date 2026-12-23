// Reports a page's passkey request (Web Authentication) as an `unavailable` step, since WebKit makes passkey requests for any website only in an app with Apple's browser passkey entitlement, which Arch does not have. WebKit has no public API that reports the request, so a script in the page's world holds the request while the app shows the step, and the answer either cancels it or lets WebKit make it.
import ARCHEngine
import WebKit

/// Holds each `navigator.credentials.get` or `create` call with a `publicKey` option until the app answers its step. A call with `mediation: "conditional"`, which waits for the user to pick a passkey in the page's own field, goes to WebKit as it is.
final class WebKitPasskeyScript: NSObject, WKScriptMessageHandler {
    static let world = WKContentWorld.world(name: "ARCHPasskey")
    static let handlerName = "archPasskey"

    /// Relays the page world's requests to the app and the app's answers back. Events carry strings, which pass between worlds.
    static let source = """
    (() => {
      const post = (body) => window.webkit.messageHandlers.\(handlerName).postMessage(body);
      document.addEventListener('__archpasskeyrequest', (event) => {
        const [id, kind] = String(event.detail).split(' ');
        post({ request: id, registration: kind === 'create' });
      });
      document.addEventListener('__archpasskeyabort', (event) => post({ abort: String(event.detail) }));
      window.__archPasskeyAnswer = (id, action) => document.dispatchEvent(new CustomEvent('__archpasskeyanswer', { detail: `${id} ${action}` }));
    })();
    """

    /// Runs in the page's world, where the page calls `navigator.credentials`.
    static let pageSource = """
    (() => {
      const prototype = window.CredentialsContainer && CredentialsContainer.prototype;
      if (!prototype) return;
      const apply = Reflect.apply, pending = new Map();
      // Each frame's document counts its own requests, so an id starts with the document's own random part, which keeps one frame's request, abort, and answer from meeting another's.
      const documentID = Math.random().toString(36).slice(2) + Date.now().toString(36);
      let next = 0;
      const notAllowed = () => new DOMException('The operation either timed out or was not allowed.', 'NotAllowedError');
      const wrap = (name) => {
        const original = prototype[name];
        if (typeof original !== 'function') return;
        prototype[name] = function (options) {
          if (!options || !options.publicKey || options.mediation === 'conditional') return apply(original, this, arguments);
          const self = this, args = arguments, signal = options.signal;
          if (signal && signal.aborted) return Promise.reject(signal.reason);
          return new Promise((resolve, reject) => {
            const id = `${documentID}-${++next}`;
            const end = () => { pending.delete(id); if (signal) signal.removeEventListener('abort', abort); };
            const abort = () => { end(); reject(signal.reason); document.dispatchEvent(new CustomEvent('__archpasskeyabort', { detail: id })); };
            pending.set(id, {
              pass: () => { end(); try { resolve(apply(original, self, args)); } catch (error) { reject(error); } },
              cancel: () => { end(); reject(notAllowed()); },
            });
            if (signal) signal.addEventListener('abort', abort);
            document.dispatchEvent(new CustomEvent('__archpasskeyrequest', { detail: `${id} ${name}` }));
          });
        };
      };
      document.addEventListener('__archpasskeyanswer', (event) => {
        const [id, action] = String(event.detail).split(' ');
        const entry = pending.get(id);
        if (entry) (action === 'pass' ? entry.pass : entry.cancel)();
      });
      addEventListener('pagehide', () => {
        for (const [id, entry] of pending) {
          entry.cancel();
          document.dispatchEvent(new CustomEvent('__archpasskeyabort', { detail: id }));
        }
      });
      wrap('get');
      wrap('create');
    })();
    """

    /// Adds the scripts and the handler once per content controller; popups share their opener's. The relay comes first, so it listens before the page can ask.
    static func install(in controller: WKUserContentController) {
        guard !controller.userScripts.contains(where: { $0.source == source }) else { return }
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        controller.addUserScript(WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        controller.add(WebKitPasskeyScript(), contentWorld: world, name: handlerName)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let contents = (message.webView as? WebKitWebView)?.contents else { return }
        if let id = body["request"] as? String {
            contents.passkeyRequested(id: id, isRegistration: body["registration"] as? Bool ?? false, frame: message.frameInfo)
        } else if let id = body["abort"] as? String {
            contents.passkeyAborted(id: id)
        }
    }
}

extension WebKitWebContents {
    func installPasskeyScript() {
        WebKitPasskeyScript.install(in: webView.configuration.userContentController)
    }

    /// Shows the request as an `unavailable` step for the site of the frame that asks, whatever the page names. A newer request cancels the one before. Without a delegate that shows the step, WebKit makes the request.
    func passkeyRequested(id: String, isRegistration: Bool, frame: WKFrameInfo) {
        if let previous = passkeyRequest { finishPasskeyRequest(previous.id, action: "cancel") }
        passkeyRequest = (id, frame)
        let step = EnginePasskeyStep(kind: .unavailable, isRegistration: isRegistration, relyingPartyID: frame.securityOrigin.host)
        let shown = uiDelegate?.webContents(self, showPasskeyStep: step) { [weak self] _ in self?.finishPasskeyRequest(id, action: "cancel") } ?? false
        if !shown { finishPasskeyRequest(id, action: "pass") }
    }

    /// The page gave up its request, so its step ends.
    func passkeyAborted(id: String) {
        guard passkeyRequest?.id == id else { return }
        passkeyRequest = nil
        uiDelegate?.webContentsDidEndPasskeyRequest(self)
    }

    /// Answers the page's held request: `cancel` rejects it as not allowed, and `pass` lets WebKit make it.
    private func finishPasskeyRequest(_ id: String, action: String) {
        guard let request = passkeyRequest, request.id == id else { return }
        passkeyRequest = nil
        webView.callAsyncJavaScript("__archPasskeyAnswer(id, action)", arguments: ["id": id, "action": action], in: request.frame, in: WebKitPasskeyScript.world)
    }
}

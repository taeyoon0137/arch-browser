// What the Chromium developer tools ask the user, apart from the page's own prompts: their dialogs and the access to a folder as window cards, and their file panels and the system's certificate sheet, all on the window that shows the tools.
// The user started each of these in the tools, so none goes to an agent or waits in the tab's prompts.
import AppKit
import ARCHEngine
import SecurityInterface

/// Answers every tools object's requests (`EngineDevToolsUIDelegate`). Requests end without the user when their tools close or Arch quits, and tools that no window shows get a no at once.
final class DevToolsRequests: NSObject, EngineDevToolsUIDelegate {
    static let shared = DevToolsRequests()

    /// A card or sheet that shows or waits.
    private struct Request {
        weak var devTools: (any EngineDevTools)?
        var isDialog = false
        /// Closes the card or sheet, whose own completion then answers the tools.
        let end: () -> Void
    }

    private var requests: [UUID: Request] = [:]
    /// The request of each certificate sheet, by its panel.
    private var certificateRequests: [ObjectIdentifier: UUID] = [:]

    /// Ends the requests of `devTools`, which closed.
    func end(for devTools: any EngineDevTools) {
        end { $0.devTools === devTools }
    }

    /// Ends every request, as when Arch quits, so that no sheet holds the quit.
    func endAll() {
        end { _ in true }
    }

    private func end(where matches: (Request) -> Bool) {
        let ending = requests.filter { matches($0.value) }
        ending.keys.forEach { requests[$0] = nil }
        ending.values.forEach { $0.end() }
    }

    // MARK: Cards

    func devTools(_ devTools: any EngineDevTools, runDialog dialog: EngineDevToolsDialog, completion: @escaping (Bool, String?) -> Void) {
        show(Self.card(for: dialog), for: devTools, isDialog: true) { answer in
            completion(answer?.isAction == true, answer?.fieldValues[WindowCard.textFieldID])
        }
    }

    func devToolsDidCancelDialog(_ devTools: any EngineDevTools) {
        end { $0.isDialog && $0.devTools === devTools }
    }

    func devTools(_ devTools: any EngineDevTools, requestAccessToFolder folder: URL, completion: @escaping (Bool) -> Void) {
        show(Self.folderCard(path: folder.path), for: devTools) { completion($0?.isAction == true) }
    }

    /// The tools' words under the tools' name.
    private static func card(for dialog: EngineDevToolsDialog) -> WindowCard {
        let title = localized("Developer Tools")
        let symbol = "hammer.fill"
        switch dialog {
        case let .alert(message):
            return WindowCard(title: title, message: message, symbol: symbol, buttons: [WindowCard.Button(id: WindowCard.actionID, title: localized("OK"))],
                              defaultButtonID: WindowCard.actionID, cancelButtonID: WindowCard.actionID)
        case let .confirm(message):
            return .confirm(title: title, message: message, action: localized("OK"), symbol: symbol)
        case let .prompt(message, defaultText):
            let field = WindowCard.Field(id: WindowCard.textFieldID, label: localized("Answer"), kind: .text(defaultText), showsLabel: !defaultText.isEmpty)
            return .confirm(title: title, message: message, action: localized("OK"), symbol: symbol, fields: [field])
        }
    }

    /// The folder's whole path, since the page can name the folder, without the characters that could break its line or turn its direction. Allow waits for the card to arm, as a page's permission does.
    private static func folderCard(path: String) -> WindowCard {
        let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
        var shown = String.UnicodeScalarView()
        shown.append(contentsOf: path.unicodeScalars.filter { !hidden.contains($0.properties.generalCategory) })
        return WindowCard(title: localized("Allow Developer Tools to change files in this folder?"),
                          message: localized("Developer Tools can read and change every file in \u{201C}\(String(shown))\u{201D}."), symbol: "folder.fill",
                          buttons: [WindowCard.Button(id: WindowCard.cancelID, title: localized("Don\u{2019}t Allow")),
                                    WindowCard.Button(id: WindowCard.actionID, title: localized("Allow"), needsArming: true)],
                          defaultButtonID: WindowCard.actionID, cancelButtonID: WindowCard.cancelID)
    }

    private func show(_ card: WindowCard, for devTools: any EngineDevTools, isDialog: Bool = false, completion: @escaping (WindowCardAnswer?) -> Void) {
        guard let window = devTools.view?.window else { return completion(nil) }
        MainActor.assumeIsolated {
            let id = UUID()
            let handle = WindowCards.show(card, on: window) { [weak self] answer in
                self?.requests[id] = nil
                completion(answer)
            }
            requests[id] = Request(devTools: devTools, isDialog: isDialog) { MainActor.assumeIsolated { handle.dismiss() } }
        }
    }

    // MARK: Sheets

    /// The window that takes a sheet for the tools, or nil while none shows them or it has another sheet.
    private func sheetWindow(of devTools: any EngineDevTools) -> NSWindow? {
        devTools.view?.window.flatMap { $0.attachedSheet == nil ? $0 : nil }
    }

    func devTools(_ devTools: any EngineDevTools, runFileChooser request: EngineFileChooserRequest, completion: @escaping ([URL]?) -> Void) {
        guard let window = sheetWindow(of: devTools) else { return completion(nil) }
        let panel = FileChooserPanel.makeForDeveloperTools(request)
        let id = UUID()
        requests[id] = Request(devTools: devTools) { panel.sheetParent?.endSheet(panel, returnCode: .cancel) }
        panel.beginSheetModal(for: window) { [weak self] response in
            self?.requests[id] = nil
            completion(response == .OK ? FileChooserPanel.chosenURLs(of: panel) : nil)
        }
    }

    func devTools(_ devTools: any EngineDevTools, showCertificates certificates: [Data]) {
        let certificates = certificates.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        guard !certificates.isEmpty, let window = sheetWindow(of: devTools) else { return }
        let panel = SFCertificatePanel()
        let id = UUID()
        requests[id] = Request(devTools: devTools) { panel.sheetParent?.endSheet(panel, returnCode: .cancel) }
        certificateRequests[ObjectIdentifier(panel)] = id
        panel.beginSheet(for: window, modalDelegate: self, didEnd: #selector(certificatePanelDidEnd(_:returnCode:contextInfo:)), contextInfo: nil, certificates: certificates, showGroup: true)
    }

    @objc private func certificatePanelDidEnd(_ panel: NSWindow, returnCode: Int, contextInfo: UnsafeMutableRawPointer?) {
        if let id = certificateRequests.removeValue(forKey: ObjectIdentifier(panel)) { requests[id] = nil }
        panel.orderOut(nil)
    }
}

extension URL {
    /// Whether the developer tools made this download themselves, as a screenshot: a blob of their own origin, which no page can make.
    var isMadeByDeveloperTools: Bool { absoluteString.lowercased().hasPrefix("blob:devtools://") }
}

// `hand_to_user`'s own end for a sign-in or verification step that names no done_when condition (docs/agents.md, Tools): the card ends as Done once the user has signed in, without waiting for the user's Done.
// The check runs on the tab's events, never at intervals: the host's reports of a commit, a load, or a change of address, and the page's own reports of a change of its content (`AgentPageSignal`). It is conservative, so that a step in the middle of a sign-in never ends early: it ends the card only after it saw the tab on a sign-in screen and then saw a finished page at another address that is none stay so through a short settle time.
import AgentControl
import Foundation

/// The page script's `signInFields`: how many visible password and one-time code fields the page and its same-origin frames show.
struct AgentSignInFields: Decodable {
    var url: String
    var fields: Int
}

/// What a handoff's sign-in check has seen of the tab so far (`AgentToolHost.checkSignIn`).
struct AgentSignInProgress: Equatable {
    /// The address, without its fragment, of the last sign-in screen the check saw; nil while it saw none.
    var signInAddress: String?

    /// Takes one read of the tab: its address, whether it still loads, and the sign-in fields it shows. Returns what ended the sign-in when, after a sign-in screen was seen, the tab shows a finished page at a web address other than the last sign-in screen's, which is no sign-in screen itself and shows no password or code field; nil otherwise. A read of a sign-in screen marks its address.
    mutating func read(url: URL?, isLoading: Bool, fields: Int) -> String? {
        guard let url, let address = Self.address(url) else { return nil }
        if fields > 0 || Self.looksLikeSignIn(url) {
            signInAddress = address
            return nil
        }
        guard let signInAddress, address != signInAddress, !isLoading else { return nil }
        return "the tab left the sign-in screen for \(url.host ?? address) and shows no password or code field"
    }

    /// A web address without its fragment, or nil for any other scheme.
    static func address(_ url: URL) -> String? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.fragment = nil
        return parts.string
    }

    /// Words that mark a sign-in, account-choosing, or verification screen in a path segment, with `-`, `_`, and `.` removed.
    static let signInPathWords = ["login", "logon", "signin", "signon", "signup", "auth", "challenge", "verif", "session", "password", "identifier", "accountchooser",
                                  "selectaccount", "checkpoint", "twofactor", "webauthn", "passkey", "consent", "register", "saml", "openid", "callback"]
    /// Path segments that are a sign-in screen's whole name.
    static let signInPathSegments: Set<String> = ["sso", "mfa", "2fa", "otp", "totp", "cas", "idp"]
    /// The first label of a host that serves sign-in screens.
    static let signInHostLabels: Set<String> = ["accounts", "account", "login", "signin", "auth", "sso", "id", "idp", "identity", "idmsa", "appleid", "secure", "oauth", "passport"]

    /// Whether the address names a sign-in, account-choosing, or verification screen by its host's first label or a path segment. It errs toward yes, since a yes keeps the handoff open.
    static func looksLikeSignIn(_ url: URL) -> Bool {
        if let label = url.host?.lowercased().split(separator: ".").first, signInHostLabels.contains(String(label)) { return true }
        for segment in url.path.lowercased().split(separator: "/") {
            let word = segment.filter { !"-_.".contains($0) }
            if signInPathSegments.contains(word) || signInPathWords.contains(where: { word.contains($0) }) { return true }
        }
        return false
    }
}

extension AgentToolHost {
    /// Whether a handoff ends by itself once the user has signed in: a sign-in or verification step whose call names no done_when condition, which the agent's own conditions replace.
    static func checksSignIn(reason: String, conditions: [AgentWatchCondition]) -> Bool {
        conditions.isEmpty && ["sign_in", "verification"].contains(reason)
    }

    /// How long a page that looks signed in must stay so before the check takes the sign-in as over: a later change within it, such as a redirect or a field that appears, starts the wait again.
    static let signInSettle: Duration = .milliseconds(300)

    /// Checks the handed tab each time its page may have changed, as the host reports a commit, a load, or a change of address and the page's `MutationObserver` reports a change of its content (`AgentPageSignal`), and answers the card Done once `AgentSignInProgress` finds the sign-in over and the page stays so through `signInSettle`; `reached` then holds what ended it.
    /// The call cancels the check once the card ends, however it ends; the check ends when the tab closes or the client may no longer read it. A read that fails for a moment, or one while the card waits for nothing, is tried again a watch interval later, or sooner at the page's next change.
    func checkSignIn(_ cardID: UUID, tab tabID: UUID, handle: String, reached: AgentHandOffReach, client: AgentToolClient, state: AgentGrantState) -> Task<Void, Never> {
        // The user acts in the tab meanwhile, so the check reads it without the agent's glow and controls there, as a watch does.
        var quiet = self
        quiet.actingOwnerID = nil
        let reader = quiet
        let retry = Duration.seconds(AgentLimits.watchDefaultIntervalSeconds)
        let signal = AgentPageSignal(host: host, tabID: tabID)
        // The first check reads the page the tab shows as the card opens.
        signal.wake()
        /// The tab as it is now, with its sign-in fields, or nil when the read failed or crossed a page change; `ended` when the tab closed or left the client.
        enum Read { case page(AgentTabInfo, fields: Int), failed, ended }
        func readTab() async -> Read {
            guard let current = reader.host.tabs(withIDs: [tabID]).first, reader.mayStillRead(current, client, state: state) else { return .ended }
            // A tab without its page has nothing to judge; a page that loads is judged by its address alone.
            guard current.isLoaded else { return .failed }
            guard !current.isLoading else { return .page(current, fields: 0) }
            switch await reader.pageScript(.signInFields, in: current, as: AgentSignInFields.self, handle: handle) {
            case .value(let reply):
                guard let now = reader.host.tabs(withIDs: [tabID]).first, now.documentID == current.documentID, now.url == current.url, URL(string: reply.url) == current.url else { return .failed }
                return .page(current, fields: reply.fields)
            case .outcome:
                return .failed
            }
        }
        return Task {
            defer { signal.end() }
            var progress = AgentSignInProgress()
            for await _ in signal.wakes {
                try? await Task.sleep(for: AgentPageSignal.settle)
                guard !Task.isCancelled else { return }
                // The card opens just after the check starts, and the first read must see the page the tab shows then, which may be the sign-in screen itself.
                guard approvals.isPending(cardID) else {
                    signal.wake(after: AgentPageSignal.settle)
                    continue
                }
                guard client.isCurrent else {
                    signal.wake(after: retry)
                    continue
                }
                let first: (AgentTabInfo, Int)
                switch await readTab() {
                case .ended: return
                case .failed:
                    signal.wake(after: retry)
                    continue
                case .page(let tab, let fields): first = (tab, fields)
                }
                guard progress.read(url: first.0.url, isLoading: first.0.isLoading, fields: first.1) != nil else { continue }
                // The page looks signed in: it must stay the same finished document, with no field, through the settle time, so that a redirect or a step that follows ends nothing.
                try? await Task.sleep(for: Self.signInSettle)
                guard !Task.isCancelled, approvals.isPending(cardID) else { return }
                switch await readTab() {
                case .ended: return
                case .failed:
                    signal.wake(after: retry)
                    continue
                case .page(let tab, let fields):
                    guard tab.documentID == first.0.documentID, let what = progress.read(url: tab.url, isLoading: tab.isLoading, fields: fields) else { continue }
                    guard !Task.isCancelled, approvals.isPending(cardID) else { return }
                    reached.what = what
                    if await !approvals.answer(cardID, with: .done("")) { reached.what = nil }
                    return
                }
            }
        }
    }
}

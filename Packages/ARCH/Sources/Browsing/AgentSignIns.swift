// The HTTP sign-ins that agents answer with answer_sign_in, which last for the agent's session at most (docs/agents.md, answer_sign_in).
import ARCHEngine
import Foundation

/// The user names and passwords that agents gave with `answer_sign_in`, by agent and protection space. The engine gets each answer without persistence (`URLCredential.Persistence.none`), so WebKit keeps none of them; the same space's later challenges in tabs where the same agent decides sign-ins get the same answer from here, without a card, until a challenge says it failed or the agent's session ends (`end(owner:)`). Chromium keeps every answer in its profile's HTTP authentication cache and sends it unasked with requests of any tab of the profile, so a profile that got an agent's answer forgets its sign-ins (`EngineBrowser.removeHTTPSignIns`) once a load of one of its tabs stops, the tab that used the answer first among them, and when the agent's session ends.
@MainActor final class AgentSignIns {
    /// A protection space by its parts, the same for each challenge of a space that an engine makes anew.
    private struct Space: Hashable {
        var host: String
        var port: Int
        var scheme: String?
        var proxyType: String?
        var realm: String?
        var method: String

        init(_ space: URLProtectionSpace) {
            host = space.host.lowercased()
            port = space.port
            scheme = space.protocol?.lowercased()
            proxyType = space.proxyType
            realm = space.realm
            method = space.authenticationMethod
        }
    }

    private var credentials: [UUID: [Space: URLCredential]] = [:]
    /// The browsers that got an agent's answer since they last forgot their sign-ins, with the agents whose answers they got.
    private var holders: [ObjectIdentifier: (browser: any EngineBrowser, owners: Set<UUID>)] = [:]
    /// The browser whose profile loads the tab's pages. The session sets it.
    var browser: ((Tab) -> (any EngineBrowser)?)?

    /// The agent's answer as the engine gets it: without persistence, so that the engine keeps nothing for later.
    static func credential(user: String, password: String) -> URLCredential {
        URLCredential(user: user, password: password, persistence: .none)
    }

    /// The agent's earlier answer for the space, or nil when it gave none in this session.
    func credential(for space: URLProtectionSpace, owner: UUID) -> URLCredential? {
        credentials[owner]?[Space(space)]
    }

    /// Keeps the agent's answer for the space until it fails or the agent's session ends.
    func remember(_ credential: URLCredential, for space: URLProtectionSpace, owner: UUID) {
        credentials[owner, default: [:]][Space(space)] = credential
    }

    /// Drops the agent's answer for a space whose challenge says it failed, so that the agent or the user answers again.
    func forget(_ space: URLProtectionSpace, owner: UUID) {
        credentials[owner]?[Space(space)] = nil
        if credentials[owner]?.isEmpty == true { credentials[owner] = nil }
    }

    /// Notes that the tab's profile got the agent's answer.
    func didAnswer(for owner: UUID, in tab: Tab) {
        guard let browser = browser?(tab) else { return }
        holders[ObjectIdentifier(browser as AnyObject), default: (browser, [])].owners.insert(owner)
    }

    /// A load of the tab stopped: its profile forgets the agents' answers it got, so that no other tab of the profile sends them. The request that used an answer keeps it, and a later challenge gets it again from here.
    func loadDidStop(in tab: Tab) {
        guard let browser = browser?(tab), let holder = holders.removeValue(forKey: ObjectIdentifier(browser as AnyObject)) else { return }
        holder.browser.removeHTTPSignIns {}
    }

    /// The agent's session ended: its answers go, and each profile that got one forgets its sign-ins.
    func end(owner: UUID) {
        credentials[owner] = nil
        for (key, holder) in holders where holder.owners.contains(owner) {
            holders[key] = nil
            holder.browser.removeHTTPSignIns {}
        }
    }

    /// Whether the agent has an answer kept, for tests.
    func hasCredentials(of owner: UUID) -> Bool {
        credentials[owner] != nil
    }
}

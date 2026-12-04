// The storage tools' browser side (docs/agents.md, Tools ▸ Cookies and storage): a Persona's cookies across its engines, stored as imported cookies are and deleted as Clear Site Data deletes them, Clear Site Data… itself, and the HTTP cache that Empty Caches and Reload empties.
import ARCHEngine
import Agent
import Foundation

extension BrowserAgentHost: AgentStorageHost {
    public func personaCookies(in personaID: UUID) async -> [EngineCookie] {
        await withCheckedContinuation { continuation in session.cookies(of: personaID) { continuation.resume(returning: $0) } }
    }

    public func setPersonaCookies(_ cookies: [EngineCookie], in personaID: UUID) async -> Bool {
        await withCheckedContinuation { continuation in session.setCookies(cookies, in: personaID) { continuation.resume(returning: $0) } }
    }

    public func cookieStore(ofTab tabID: UUID) -> (id: UUID, isPrivate: Bool)? {
        guard let tab = session.allTabs.first(where: { $0.id == tabID }) else { return nil }
        return tab.privateSessionID.map { ($0, true) } ?? (tab.personaID, false)
    }

    public func removePersonaCookies(in personaID: UUID, where shouldRemove: @escaping (EngineCookie) -> Bool) async -> Int {
        await withCheckedContinuation { continuation in session.removeCookies(in: personaID, where: shouldRemove) { continuation.resume(returning: $0) } }
    }

    public func clearSiteData(ofHost host: String, in personaID: UUID) async -> Bool {
        guard let site = SiteDataScope(url: URL(string: "https://\(host)")) else { return false }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in session.clearSiteData(of: site, in: personaID) { continuation.resume() } }
        return true
    }

    public func clearHTTPCache(in personaID: UUID) async -> [EngineKind] {
        await withCheckedContinuation { continuation in session.removeHTTPCaches(of: personaID) { continuation.resume(returning: $0) } }
    }
}

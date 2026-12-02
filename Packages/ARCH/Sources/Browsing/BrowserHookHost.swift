// The browser side of the hook registry (`docs/hooks.md`, Hook registry): the session's Personas and spaces for filters, its tabs as the bus describes them, and a closing tab's last name and address for close runs.
import Agent
import Combine
import Events
import Foundation
import Hooks

/// Adapts the session's tabs and places to the hook registry.
@MainActor public final class BrowserHookHost: HookBrowserHost {
    private unowned let session: BrowserSession
    public var placesDidChange: (() -> Void)?
    private var cancellables: Set<AnyCancellable> = []

    /// Watches Persona and space changes and notifies the hook registry after they settle.
    public init(session: BrowserSession) {
        self.session = session
        // On the next turn, once the session has finished a change that touches both lists, as deleting a Persona does.
        session.$personas.combineLatest(session.$spaces)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.placesDidChange?() } }
            .store(in: &cancellables)
    }

    public var places: [HookPersonaPlaces] {
        session.personas.map { persona in
            HookPersonaPlaces(id: persona.id, name: persona.name, spaces: session.spaces(in: persona.id).map { HookSpace(id: $0.id, name: $0.name) })
        }
    }

    /// Returns the event-facing facts for an open tab.
    public func tab(_ id: UUID) -> BrowserTabRef? {
        session.allTabs.first { $0.id == id && isReached($0) }.map(Self.ref)
    }

    /// Returns the Persona's sidebar tabs in order; the hook's filter selects tab kinds.
    public func tabs(inPersona id: UUID) -> [BrowserTabRef] {
        if session.hasPrivateSession(id) {
            return session.tabs.filter { $0.privateSessionID == id }.map(Self.ref)
        }
        return session.tabsInSidebarOrder.filter { $0.personaID == id && !$0.isPrivate }.map(Self.ref)
    }

    public func privatePlaces(in sessionID: UUID) -> Set<BrowserPlace>? {
        guard let origin = session.privateOrigin(of: sessionID) else { return nil }
        var places: Set<BrowserPlace> = [.persona(origin)]
        if let space = session.privateOriginSpace(of: sessionID) { places.insert(.space(space)) }
        return places
    }

    /// The session posts `tabClosed` while it still lists the tab, so during that delivery this is the closing tab's last name and committed address.
    public func closingTab(_ id: UUID) -> AgentRunClosedTab? {
        session.allTabs.first { $0.id == id && isReached($0) }.map { AgentRunClosedTab(name: $0.displayTitle, url: $0.committedURL) }
    }

    /// A tab outside private windows, or of a private window that the user opened, whose events reach only the user's hooks while they are allowed in private windows (`HookRegistry.attachPrivateWindows(_:)`).
    private func isReached(_ tab: Tab) -> Bool {
        tab.privateSessionID.map(session.hasPrivateSession) ?? true
    }

    /// The tab as `BrowserEventSource` describes it in events: with its committed address, not the address a WebKit navigation shows before it commits, so a run's documents and site checks follow the page the tab shows.
    static func ref(_ tab: Tab) -> BrowserTabRef {
        BrowserTabRef(id: tab.id, personaID: tab.personaID, spaceID: tab.spaceID, kind: BrowserEventSource.kind(of: tab), engine: tab.engineKind, url: tab.committedURL, documentID: tab.documentID)
    }
}

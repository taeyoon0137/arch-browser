// The browser host the grant tests reach through the tool host: two Personas with their spaces and the user's tabs in memory. It records each of the user's tabs the tool host asks it to navigate or close and leaves the tab as it is. The page, script, capture, and agent tab navigation calls those tests never make do nothing.
import AgentControl
import AppKit
import ARCHEngine
import Foundation
@testable import Agent

@MainActor final class FakeHost: AgentBrowserHost {
    var personas: [AgentPersonaInfo]
    var spacesByPersona: [UUID: [AgentSpaceInfo]]
    var tabs: [AgentTabInfo] = []
    var personasDidChange: (() -> Void)?
    var userDocumentDidEnd: ((_ tabID: UUID, _ documentID: UUID) -> Void)?
    var userTabAddressDidChange: ((_ tabID: UUID) -> Void)?
    var agentTabDidReport: ((_ ownerID: UUID, _ tabID: UUID, _ report: AgentTabReport) -> Void)?
    var agentTabMayLoad: ((_ ownerID: UUID, _ tabID: UUID, _ url: URL, _ kind: AgentLoadKind) -> Bool)?
    var agentTabMayDownload: ((_ ownerID: UUID, _ tabID: UUID, _ url: URL) -> Bool)?
    var agentTabChoosesFiles: ((_ ownerID: UUID, _ tabID: UUID, _ chooser: AgentFileChooser) -> Void)?
    var agentTabDecides: ((_ ownerID: UUID, _ tabID: UUID, _ step: AgentPolicyStep) -> AgentDecision)?
    var agentPanel: AgentPanelModel?
    /// The apps that open links, by scheme.
    var appNames: [String: String] = ["mailto": "Mail"]
    var userTabIDs: Set<UUID> = []
    var downloads: [UUID: [AgentDownloadInfo]] = [:]
    var history: [AgentHistoryPage] = []

    nonisolated static let defaultPersona = AgentPersonaInfo(id: UUID(uuidString: "D59DAF4B-E372-4AF9-890E-455B8B3860F3")!, name: "Default")
    nonisolated static let workPersona = AgentPersonaInfo(id: UUID(), name: "Work")

    init() {
        personas = [Self.defaultPersona, Self.workPersona]
        spacesByPersona = [
            Self.defaultPersona.id: [AgentSpaceInfo(id: UUID(), name: "Home"), AgentSpaceInfo(id: UUID(), name: "Reading")],
            Self.workPersona.id: [AgentSpaceInfo(id: UUID(), name: "Office")],
        ]
    }

    func spaces(in personaID: UUID) -> [AgentSpaceInfo] { spacesByPersona[personaID] ?? [] }

    func tabs(withIDs ids: Set<UUID>) -> [AgentTabInfo] { tabs.filter { ids.contains($0.id) } }

    func agentTabs(of ownerID: UUID) -> [AgentTabInfo] { tabs.filter { $0.agentOwnerID == ownerID } }
    func openAgentTabs() -> [AgentOpenTab] { tabs.compactMap { tab in tab.agentOwnerID.map { AgentOpenTab(id: tab.id, ownerID: $0, isInUse: false) } } }

    func openAgentTab(at url: URL, engine: EngineKind?, for owner: AgentTabOwner) -> AgentTabInfo? {
        let inPrivateSession = !owner.isPrivate && owner.privateSessionID != nil
        let isPrivate = owner.isPrivate || inPrivateSession
        let tab = AgentTabInfo(id: UUID(), spaceID: isPrivate ? nil : owner.spaceID, title: "", url: nil, isLoading: true, engine: engine ?? .webKit, agentOwnerID: owner.id, isPrivate: isPrivate)
        tabs.append(tab)
        return tab
    }

    func navigate(_ tabID: UUID, _ navigation: AgentNavigation) {}

    /// The user's tabs the tool host asked to navigate or close.
    var changedUserTabs: [UUID] = []

    func navigatePluginTab(_ tabID: UUID, _ navigation: AgentNavigation) -> Bool {
        changedUserTabs.append(tabID)
        return false
    }

    func closePluginTab(_ tabID: UUID) -> Bool {
        changedUserTabs.append(tabID)
        return false
    }

    func closeAgentTab(_ tabID: UUID) {
        tabs.removeAll { $0.id == tabID }
    }

    func readableContent(of tabID: UUID, limit: Int, completion: @escaping (Result<EngineReadableContent, any Error>) -> Void) {}

    func runPageScript(_ source: String, world: String, in tabID: UUID, completion: @escaping (Result<String?, any Error>) -> Void) {}

    func capture(_ tabID: UUID, fullPage: Bool, completion: @escaping (NSImage?) -> Void) {}

    /// The Persona of a user tab of another Persona than the default one; a tab not named here belongs to every Persona, as tests before tab ranges expect.
    var userTabPersonas: [UUID: UUID] = [:]

    func userTabs(in personaID: UUID) -> [AgentTabInfo] {
        tabs.filter { userTabIDs.contains($0.id) && $0.agentOwnerID == nil && (userTabPersonas[$0.id].map { $0 == personaID } ?? true) }
    }

    func showTab(_ tabID: UUID) {}

    func agentDownloads(of ownerID: UUID) -> [AgentDownloadInfo] { downloads[ownerID] ?? [] }

    func appName(forOpening url: URL) -> String? { url.scheme.flatMap { appNames[$0] } }

    func openExternally(_ url: URL) {}

    func searchHistory(_ query: String, limit: Int, in persona: UUID) async -> [AgentHistoryPage] {
        return Array(history.filter { $0.url.absoluteString.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query) }.prefix(limit))
    }

    func makeAgentsPersona() -> UUID {
        let persona = AgentPersonaInfo(id: UUID(), name: "Agents")
        personas.append(persona)
        spacesByPersona[persona.id] = [AgentSpaceInfo(id: UUID(), name: "Personal")]
        return persona.id
    }

    func setAgentOnlyPersona(_ id: UUID?) {}

    func windowForSheet() -> NSWindow? { nil }
}

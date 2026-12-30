// Onboarding's state over the browser session: the step, the import sources, the password managers' installs, and whether an agent model is connected.
import Agent
import AI
import AppKit
import Browsing
import Combine
import Import

/// What onboarding needs from the app shell, which owns the import controller and the menu bar.
public struct OnboardingActions {
    /// Shows the import sheet, File ▸ Import from Browser…, on onboarding's window.
    public var importFromBrowser: (NSWindow) -> Void
    /// The browser import's state, which the import step shows as it runs and once it ends.
    public var importState: AnyPublisher<BrowserImportState, Never>
    package var importBusy: AnyPublisher<Bool, Never> = Just(false).eraseToAnyPublisher()
    /// Closes the import sheet, or stops a running import before its next step.
    public var cancelImport: () -> Void
    /// Find's shortcut as the menu shows it, which pressed twice starts an agent task.
    public var findShortcut: () -> String
    /// Runs once when first-run onboarding ends, including a launch that skipped the introduction.
    public var didFinish: () -> Void

    public init(importFromBrowser: @escaping (NSWindow) -> Void, importState: AnyPublisher<BrowserImportState, Never>, cancelImport: @escaping () -> Void,
                findShortcut: @escaping () -> String, didFinish: @escaping () -> Void) {
        self.importFromBrowser = importFromBrowser
        self.importState = importState
        self.cancelImport = cancelImport
        self.findShortcut = findShortcut
        self.didFinish = didFinish
    }
}

/// A browser the import reads, as the import step lists it.
struct OnboardingImportSource: Identifiable, Hashable {
    let name: String
    let isOnThisMac: Bool
    var id: String { name }
}

@MainActor final class OnboardingModel: ObservableObject {
    @Published var flow = OnboardingFlow()
    /// Install in Every Persona: an install that lands in the current Persona is copied to the others.
    @Published var installsInEveryPersona = false
    /// Nil until the import step's first showing reads them off the main thread.
    @Published private(set) var importSources: [OnboardingImportSource]?
    /// What the browser import is doing, as the import step shows it.
    @Published private(set) var importStatus = BrowserImportStatus(.idle)
    @Published private(set) var importBusy = false
    var canImport: Bool { !importBusy && importStatus.canStart }
    /// The Personas whose copy of an extension failed, by Web Store identifier.
    @Published private(set) var failedCopies: [String: [String]] = [:]
    /// Bumped when a Persona's plugins change, so that the install states show the change.
    @Published private(set) var pluginRevision = 0
    /// The Web Store identifiers whose copies to the other Personas are running.
    @Published private(set) var copying: Set<String> = []
    /// Runs when the last pending or running copy finishes, so that the window controller can release a model whose window closed.
    var onCopiesDone: (() -> Void)?

    let session: BrowserSession
    let actions: OnboardingActions
    let isReplay: Bool
    private var pendingCopies = OnboardingPendingCopies()
    private var personasSubscription: AnyCancellable?
    private var pluginSubscriptions: [AnyCancellable] = []
    private var storeSheetSubscription: AnyCancellable?
    private var importStateSubscription: AnyCancellable?
    private var agentSettingsSubscription: AnyCancellable?

    init(session: BrowserSession, actions: OnboardingActions, isReplay: Bool) {
        self.session = session
        self.actions = actions
        self.isReplay = isReplay
        storeSheetSubscription = NotificationCenter.default.publisher(for: BrowserSession.webStoreInstallDidEndNotification).sink { [weak self] note in
            guard let storeID = note.userInfo?["storeID"] as? String, let persona = note.userInfo?["persona"] as? Persona.ID else { return }
            // After the plugins' own change, which publishes before it lands.
            DispatchQueue.main.async { self?.storeSheetDidEnd(storeID, in: persona) }
        }
        importStateSubscription = actions.importState.combineLatest(actions.importBusy).sink { [weak self] state, busy in
            self?.importBusy = busy
            self?.importStatus = BrowserImportStatus(state)
        }
        // The agent step's switch follows the setting, also when Settings changes it.
        if let agents = session.agents {
            agentSettingsSubscription = agents.$settings.map(\.keepsMacAwake).removeDuplicates()
                .combineLatest(agents.$state).dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
        }
    }

    // MARK: Import

    /// Reads which of the import's browsers keep data on this Mac, once.
    func loadImportSources() {
        guard importSources == nil else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let sources = BrowserSource.importSources().map { OnboardingImportSource(name: $0.name, isOnThisMac: $0.isOnThisMac) }
            DispatchQueue.main.async { [weak self] in self?.importSources = sources }
        }
    }

    /// Import from Browser…: the import's sheet on onboarding's window, while no import runs.
    func importFromBrowser(in window: NSWindow) {
        guard canImport else { return }
        actions.importFromBrowser(window)
    }

    // MARK: Passwords

    /// The front main window's Persona and space, where an install starts; nil while no main window is open.
    var installPlace: (persona: Persona.ID, space: Space)? {
        guard let window = session.lastMainWindow else { return nil }
        return (window.personaID, window.currentSpace)
    }

    /// The install place as the step names it (Persona rule 7), or nil while the default Persona is the only one.
    var installPlaceName: String? {
        guard let place = installPlace else { return nil }
        return BrowserSession.displayedPlace(ofPersona: place.persona, space: place.space, among: session.personas)
    }

    /// Whether there is another Persona to install in.
    var hasOtherPersonas: Bool {
        guard let place = installPlace else { return false }
        return !session.pluginCopyTargets(from: place.persona).isEmpty
    }

    /// Whether the extension is in the current Persona.
    func isInstalled(_ manager: OnboardingPasswordManager) -> Bool {
        guard let place = installPlace else { return false }
        return session.hasStoreExtension(manager.storeID, in: place.persona)
    }

    /// The other Personas that lack the extension.
    func otherPersonasLacking(_ manager: OnboardingPasswordManager) -> Int {
        guard let place = installPlace else { return 0 }
        return session.personasLacking(storeExtension: manager.storeID, besides: place.persona).count
    }

    /// Install: the Web Store sheet with its review in Settings ▸ Extensions for the current Persona, or, once it is there, the copies to the other Personas.
    func install(_ manager: OnboardingPasswordManager) {
        guard let place = installPlace else { return }
        guard session.hasStoreExtension(manager.storeID, in: place.persona) else {
            pendingCopies.request(manager.storeID, in: place.persona, inEveryPersona: installsInEveryPersona)
            session.installFromWebStore?(place.persona, place.space.id, manager.storeID)
            return
        }
        copy(manager.storeID, from: place.persona)
    }

    /// Follows the plugins of the install place's Persona and of the Personas a copy reaches, as the Personas change, once the password step shows.
    func watchPlugins() {
        guard personasSubscription == nil else { return }
        personasSubscription = session.$personas.sink { [weak self] _ in
            // `$personas` publishes before the change, so the Personas are read on the next turn.
            DispatchQueue.main.async { self?.followPlugins() }
        }
    }

    private func followPlugins() {
        guard let place = installPlace else { return pluginSubscriptions = [] }
        let personas = [place.persona] + session.pluginCopyTargets(from: place.persona).map(\.id)
        pluginSubscriptions = personas.map { persona in
            session.plugins(in: persona).$plugins.dropFirst().sink { [weak self] _ in
                // `$plugins` publishes before the change, so the states are read on the next turn.
                DispatchQueue.main.async { self?.pluginsDidChange() }
            }
        }
        pluginRevision += 1
    }

    private func pluginsDidChange() {
        pluginRevision += 1
        for (storeID, persona) in pendingCopies.due(isInstalled: { [session] in session.hasStoreExtension($0, in: $1) }) {
            copy(storeID, from: persona)
        }
    }

    /// A store sheet closed: an install that landed is copied, and a request whose sheet was cancelled or failed is forgotten.
    private func storeSheetDidEnd(_ storeID: String, in persona: Persona.ID) {
        pluginsDidChange()
        pendingCopies.drop(storeID, in: persona)
        if !hasCopyWork { onCopiesDone?() }
    }

    /// Whether a copy waits for its install to land or is running.
    var hasCopyWork: Bool {
        !pendingCopies.sources.isEmpty || !copying.isEmpty
    }

    private func copy(_ storeID: String, from persona: Persona.ID) {
        guard copying.insert(storeID).inserted else { return }
        Task {
            let failed = await session.copyStoreExtension(storeID, from: persona).failed
            let names = failed.map { failure in "\(session.personas.first { $0.id == failure.persona }?.name ?? "") (\(failure.reason))" }
            failedCopies[storeID] = names.isEmpty ? nil : names
            copying.remove(storeID)
            pluginRevision += 1
            if !hasCopyWork { onCopiesDone?() }
        }
    }

    // MARK: Agent

    /// Whether an agent model is connected, as the agent panel's composer decides.
    var hasAgentModel: Bool {
        session.agents?.agentModels().isEmpty == false
    }

    /// The agent step's Keep Mac Awake While Agents Work switch, over the agents' own setting.
    var keepAwake: OnboardingKeepAwakeChoice {
        OnboardingKeepAwakeChoice(settings: session.agents)
    }

    /// Settings ▸ AI ▸ Connections, where the user adds an API key or signs in to a command-line tool in the built-in terminal.
    func connectProvider() {
        session.showAgentModelSettings?(.providers)
    }
}

/// The agents' setting that onboarding's agent step changes; `AgentService` is it in the app.
@MainActor protocol OnboardingAgentSettings: AnyObject {
    var keepsMacAwake: Bool { get }
    var canChangeSettings: Bool { get }
    func setKeepsMacAwake(_ isOn: Bool)
}

extension AgentService: OnboardingAgentSettings {
    var keepsMacAwake: Bool { settings.keepsMacAwake }
}

/// Keep Mac Awake While Agents Work in onboarding's agent step: the same setting, in `agent.json`, as Settings ▸ AI ▸ Agent Tasks ▸ While Agents Work, read and saved through the same calls. On by default and marked Recommended (`AgentKeepAwake`).
@MainActor struct OnboardingKeepAwakeChoice {
    let settings: (any OnboardingAgentSettings)?

    var isOn: Bool { settings?.keepsMacAwake ?? false }
    /// Not while `agent.json`'s seal is being checked or could not be read, as in Settings.
    var canChange: Bool { settings?.canChangeSettings == true }

    func set(_ isOn: Bool) {
        guard canChange else { return }
        settings?.setKeepsMacAwake(isOn)
    }
}

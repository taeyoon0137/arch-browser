// The outside-client grant sheet opens on the front main window (docs/agents.md, Outside clients).
// It names the client and executable, explains when programs in its shell share access, and describes what the grant lets them read.
// Persona, space, access, extra scopes, and duration start at their safe defaults. Allow is the default button.
// Allow requires a tracked click or Return that passes `AgentPointerCheck`. A background notification contains no page content.
// An unanswered sheet closes as Don't Allow after the outside-client approval window the user chose in Settings ▸ Automation ▸ Other Programs.
import AgentControl
import AppKit
import SwiftUI
import UserNotifications

extension AgentAccessLevel {
    /// The level's name in the language Arch runs in, for the interface. `title` stays English for the agent channel and `arch-cli`, which have no string catalog.
    public var localizedTitle: String {
        switch self {
        case .readOnly: return localized("Read Only")
        case .askBeforeActing: return localized("Ask Before Acting")
        case .actInAgentTabs: return localized("Act in Agent Tabs")
        case .alwaysAllow: return localized("Always Allow")
        }
    }
}

/// Asks the user about an outside client's grant with a sheet on the front main window, and posts a notification while Arch is in the background.
@MainActor final class AgentGrantSheetPresenter: AgentGrantPrompting {
    private weak var host: (any AgentBrowserHost)?
    /// Each open sheet's way to close as an answer.
    private var openSheets: [UUID: (AgentGrantChoice?) -> Void] = [:]

    init(host: any AgentBrowserHost) {
        self.host = host
    }

    func ask(_ request: AgentGrantRequest) async -> AgentGrantChoice? {
        guard !Task.isCancelled, let parent = host?.windowForSheet() else { return nil }
        let id = UUID()
        // Cancelling the asking task closes its sheet as unanswered.
        return await withTaskCancellationHandler {
            await present(request, id: id, on: parent)
        } onCancel: {
            Task { @MainActor [weak self] in self?.openSheets[id]?(nil) }
        }
    }

    private func present(_ request: AgentGrantRequest, id: UUID, on parent: NSWindow) async -> AgentGrantChoice? {
        await withCheckedContinuation { continuation in
            var sheet: NSWindow?
            let finish: (AgentGrantChoice?) -> Void = { [weak self] choice in
                guard let self, self.openSheets.removeValue(forKey: id) != nil else { return }
                if Bundle.main.bundleURL.pathExtension == "app" {
                    let center = UNUserNotificationCenter.current()
                    center.removePendingNotificationRequests(withIdentifiers: [id.uuidString])
                    center.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
                }
                if let sheet { parent.endSheet(sheet) }
                continuation.resume(returning: choice)
            }
            let maximumHeight = max(1, (parent.screen?.visibleFrame.height ?? 900) - 80)
            let controller = NSHostingController(rootView: AgentGrantSheetView(request: request, bundle: host?.grantLocalizationBundle ?? .module,
                                                                               maximumHeight: maximumHeight, finish: finish))
            let window = NSWindow(contentViewController: controller)
            sheet = window
            openSheets[id] = finish
            if !NSApp.isActive { postNotification(id) }
            parent.beginSheet(window)
            DispatchQueue.main.asyncAfter(deadline: .now() + request.window) {
                MainActor.assumeIsolated { finish(nil) }
            }
        }
    }

    func cancelAll() {
        for finish in Array(openSheets.values) { finish(nil) }
    }

    /// Says only that a program asks, since notifications show on the lock screen. A bare build has no notification center.
    private func postNotification(_ id: UUID) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        Task { @MainActor [weak self] in
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true, self?.openSheets[id] != nil else { return }
            let content = UNMutableNotificationContent()
            content.title = localized("A program is asking to use Arch")
            content.body = localized("Open Arch to allow or deny it.")
            try? await center.add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil))
            if self?.openSheets[id] == nil {
                center.removePendingNotificationRequests(withIdentifiers: [id.uuidString])
                center.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
            }
        }
    }
}

/// Native options grouped by destination, capabilities, and lifetime; approval checks the click or Return's source.
struct AgentGrantSheetView: View {
    let request: AgentGrantRequest
    var bundle: Bundle = .module
    var maximumHeight: CGFloat = 820
    let finish: (AgentGrantChoice?) -> Void
    @State private var choice = AgentGrantChoice(spaces: .own)
    @State private var contentHeight: CGFloat?
    @State private var footerHeight: CGFloat = 32
    @State private var inputWasRejected = false

    private enum PersonaMode: Hashable { case agents, selected, all }
    private enum SpaceMode: Hashable { case own, selected, all }
    private var spaces: [AgentSpaceInfo] { request.spaces(of: choice.persona) }

    private func text(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: bundle) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    identity
                    scopeControls
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: AgentGrantContentHeightKey.self, value: proxy.size.height)
                })
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight ?? availableContentHeight, availableContentHeight))
            .onPreferenceChange(AgentGrantContentHeightKey.self) { contentHeight = $0 }
            footer
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: AgentGrantFooterHeightKey.self, value: proxy.size.height)
                })
                .onPreferenceChange(AgentGrantFooterHeightKey.self) { footerHeight = $0 }
        }
        .font(.system(size: 13))
        .toggleStyle(.checkbox)
        .padding(24)
        .frame(width: 560)
        .onChange(of: choice.persona) {
            if case .selected(let ids) = choice.spaces { choice.spaces = .selected(ids.intersection(spaces.map(\.id))) }
        }
    }

    // A scroll view has no intrinsic content height. Give it a measured height, bounded by the display,
    // and a nonzero first layout so the hosting controller never opens a header-only sheet.
    private var availableContentHeight: CGFloat { max(0, maximumHeight - 48 - 20 - footerHeight) }

    private var identity: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: request.client.executablePath))
                .resizable().frame(width: 48, height: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(text("Allow “\(request.client.shortName)” to use Arch?"))
                    .font(.system(size: 17, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(text("Choose where this client can browse and what it can do."))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                Text(request.client.shortenedPath)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(request.client.executablePath)
                    .textSelection(.enabled)
                if let host = request.client.host {
                    Text(text("Host: \(host)")).font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var scopeControls: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    row(text("Persona")) {
                        Picker(text("Persona"), selection: personaMode) {
                            Text(text("Agents (no sign-ins)")).tag(PersonaMode.agents)
                            Text(text("Choose Personas…")).tag(PersonaMode.selected)
                            Text(text("All Personas")).tag(PersonaMode.all)
                        }.labelsHidden()
                    }
                    if case .selected = choice.persona {
                        options {
                            ForEach(request.selectablePersonas) { persona in
                                Toggle(persona.name, isOn: personaSelected(persona.id))
                            }
                        }
                    }
                    Divider()
                    row(text("Space")) {
                        Picker(text("Space"), selection: spaceMode) {
                            Text(text("A new space for this client")).tag(SpaceMode.own)
                            Text(text("Choose Spaces…")).tag(SpaceMode.selected)
                            Text(text("All Spaces")).tag(SpaceMode.all)
                        }.labelsHidden()
                    }
                    if case .selected = choice.spaces {
                        options {
                            ForEach(spaces) { space in
                                Toggle(spaceTitle(space), isOn: spaceSelected(space.id))
                            }
                            if spaces.isEmpty { Text(text("No spaces available")).foregroundStyle(.secondary) }
                        }
                    } else if choice.spaces == .own {
                        Text(text("The new space belongs to \(destinationPersona)."))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }.padding(10)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    row(text("Access")) {
                        Picker(text("Access"), selection: $choice.level) {
                            ForEach(AgentAccessLevel.allCases, id: \.self) { Text($0.localizedTitle).tag($0) }
                        }.labelsHidden()
                    }
                    Divider()
                    Toggle(text("Search history"), isOn: $choice.scopes.searchHistory)
                    Text(text("Search history across the allowed Personas."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(.leading, 20)
                    Toggle(text("Start agent tasks"), isOn: $choice.scopes.startTasks)
                    Text(text("Up to \(AgentGrant.defaultRunsPerDay) runs a day using your connected AI providers."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(.leading, 20)
                    Toggle(text("Watch browser events"), isOn: $choice.scopes.watchEvents)
                    Text(text("See tab activity and sites within this scope, without titles or page content."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(.leading, 20)
                }.padding(10)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    row(text("Duration")) {
                        Picker(text("Duration"), selection: $choice.duration) {
                            Text(text("Once")).tag(AgentGrantChoice.Duration.once)
                            Text(text("Until Arch quits")).tag(AgentGrantChoice.Duration.untilQuit)
                            Text(text("For 1 day")).tag(AgentGrantChoice.Duration.day)
                            Text(text("Always")).tag(AgentGrantChoice.Duration.untilRevoked)
                        }.labelsHidden()
                    }
                    Text(choice.duration == .once
                         ? text("Once lasts for this client connection.")
                         : text("Revoke access in Settings ▸ Automation ▸ Other Programs at any time."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }.padding(10)
            }
            Text(riskText)
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let issue = Self.validationMessage(for: choice, request: request) {
                Text(text(issue)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if inputWasRejected {
                Text(text("Click Allow or press Return yourself. Automated clicks and key presses cannot grant access."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Spacer()
                AgentPointerButton(title: text("Don’t Allow"), keyEquivalent: "\u{1B}", requiresPointer: false) { finish(nil) }
                AgentPointerButton(title: asksForTouchID ? text("Allow…") : text("Allow"), requiresPointer: true,
                                   onRejected: { inputWasRejected = true }) { finish(choice) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(Self.validationMessage(for: choice, request: request) != nil)
            }
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func options<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content).padding(.leading, 82)
    }

    private var personaMode: Binding<PersonaMode> {
        Binding(get: {
            switch choice.persona { case .agents: .agents; case .all: .all; case .existing, .selected: .selected }
        }, set: { mode in
            switch mode {
            case .agents: choice.persona = .agents
            case .all: choice.persona = .all
            case .selected: choice.persona = .selected([])
            }
        })
    }

    private var spaceMode: Binding<SpaceMode> {
        Binding(get: {
            switch choice.spaces { case .all: .all; case .selected: .selected; default: .own }
        }, set: { mode in
            switch mode { case .own: choice.spaces = .own; case .all: choice.spaces = .all; case .selected: choice.spaces = .selected([]) }
        })
    }

    private func personaSelected(_ id: UUID) -> Binding<Bool> {
        Binding(get: { if case .selected(let ids) = choice.persona { ids.contains(id) } else { false } }, set: { selected in
            guard case .selected(var ids) = choice.persona else { return }
            if selected { ids.insert(id) } else { ids.remove(id) }
            choice.persona = .selected(ids)
        })
    }

    private func spaceSelected(_ id: UUID) -> Binding<Bool> {
        Binding(get: { if case .selected(let ids) = choice.spaces { ids.contains(id) } else { false } }, set: { selected in
            guard case .selected(var ids) = choice.spaces else { return }
            if selected { ids.insert(id) } else { ids.remove(id) }
            choice.spaces = .selected(ids)
        })
    }

    private func spaceTitle(_ space: AgentSpaceInfo) -> String {
        let persona = request.selectablePersonas.first { request.spacesForPersona($0.id).contains { $0.id == space.id } }?.name ?? text("Agents")
        return "\(persona) / \(space.name)"
    }

    private var destinationPersona: String {
        switch choice.persona {
        case .agents: return text("Agents")
        case .existing(let id): return request.selectablePersonas.first { $0.id == id }?.name ?? ""
        case .selected(let ids): return request.selectablePersonas.first { ids.contains($0.id) }?.name ?? text("the selected Persona")
        case .all: return request.selectablePersonas.first?.name ?? text("Agents")
        }
    }

    static func validationMessage(for choice: AgentGrantChoice, request: AgentGrantRequest) -> String.LocalizationValue? {
        let personas = Set(request.selectablePersonas.map(\.id))
        switch choice.persona {
        case .selected(let ids):
            if ids.isEmpty { return "Choose at least one Persona." }
            if !ids.isSubset(of: personas) { return "A selected Persona is no longer available. Choose another Persona." }
        case .existing(let id):
            if !personas.contains(id) { return "A selected Persona is no longer available. Choose another Persona." }
        case .all:
            if personas.isEmpty { return "Choose the Agents Persona to create a space." }
        case .agents: break
        }
        let spaces = Set(request.spaces(of: choice.persona).map(\.id))
        if case .selected(let ids) = choice.spaces {
            if ids.isEmpty { return "Choose at least one space." }
            if !ids.isSubset(of: spaces) { return "A selected space is no longer available in these Personas. Choose another space." }
        }
        if choice.spaces == .all, spaces.isEmpty, choice.persona != .agents {
            return "No spaces are available. Choose a new space for this client."
        }
        return nil
    }

    private var riskText: String {
        var notes = [choice.level == .askBeforeActing
            ? text("Pages may contain instructions that mislead agents. Sensitive actions still ask in Arch.")
            : text("Pages may contain instructions that mislead agents.")]
        if choice.persona != .agents { notes.append(text("This scope can use your existing sign-ins.")) }
        if request.client.isInterpreter { notes.append(text("This access also covers scripts run by this client.")) }
        if request.client.reachedThroughShell { notes.append(text("Programs in this shell can share this access.")) }
        if request.client.isBoundToProcess { notes.append(text("Access also ends when this client process exits.")) }
        if asksForTouchID { notes.append(text("Allowing requires Touch ID or your login password.")) }
        return notes.joined(separator: " ")
    }

    /// Allow asks for Touch ID only when the user turned that on in Settings and the choice needs it.
    private var asksForTouchID: Bool { request.asksForTouchID && choice.needsAuthentication }
}

private struct AgentGrantContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct AgentGrantFooterHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

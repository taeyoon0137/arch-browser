// Onboarding's window content on the browser sidebar's glass: the space's translucent behind-window material and tint across the whole window, with one centered column for the step's illustration, title, and controls above a row with Skip Setup, the step dots, Back, and Continue.
import AI
import AppKit
import Browsing
import Controls
import SwiftUI

/// The onboarding window's sizes, from the sidebar and the agent panel.
enum OnboardingMetrics {
    static let size = CGSize(width: 620, height: 560)
    /// The step column's width, centered in the window.
    static let columnWidth: CGFloat = 520
    /// Room above the column for the window's traffic lights, which float over the material.
    static let topInset: CGFloat = 56
    /// The agent panel's box corner radius and inset.
    static let boxRadius: CGFloat = 12
    static let boxPadding: CGFloat = 12
    static let titleSize: CGFloat = 24
    static let bodySize: CGFloat = 13
    static let supportingSize: CGFloat = 12
    static let illustrationSide: CGFloat = 64
    /// The narrowest Continue or Done label, so the default button keeps its width across steps.
    static let primaryLabelWidth: CGFloat = 64
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    /// Agent models appear as providers connect, so the agent step follows the AI settings.
    @ObservedObject private var settings = AIService.shared.settings
    /// The window that shows the view, where the import sheet attaches.
    let window: () -> NSWindow?
    let finish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Which way the last step change went, so that the next step slides in from that side.
    @State private var movesForward = true

    var body: some View {
        page
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Text, icons, and fills follow the appearance the theme picks for the sidebar, so they keep their contrast over a strong tint.
            .modifier(SidebarAppearance())
            .background(SpaceBackgroundView().ignoresSafeArea())
            .modifier(LastWindowSpaceTheme(session: model.session))
            .ignoresSafeArea()
    }

    // MARK: Page

    /// The step directly on the glass, with Back and Continue at its foot.
    private var page: some View {
        VStack(spacing: 0) {
            ZStack {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            illustration
                            content
                        }
                        // A fixed width, so that every step starts on the same leading edge whatever its content's width.
                        .frame(width: OnboardingMetrics.columnWidth, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .padding(.top, OnboardingMetrics.topInset)
                        .padding(.bottom, 20)
                    }
                    // A scroll bar, even one the system settings always show, would take room from the column and move it; the column scrolls without one.
                    .scrollIndicators(.never)
                    // The import's box sits below the fold of the import step, so each change of the import, and a return to the step while the box shows, scrolls the column until the whole box shows.
                    .onChange(of: model.importStatus) { _, status in
                        guard status.text != nil else { return }
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { proxy.scrollTo(Self.importStatusID, anchor: .bottom) }
                    }
                    .onAppear {
                        guard model.flow.step == .importing, model.importStatus.text != nil else { return }
                        proxy.scrollTo(Self.importStatusID, anchor: .bottom)
                    }
                }
                .id(model.flow.step)
                .transition(stepTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            footer
        }
    }

    /// Slide and fade toward the step's direction; Reduce Motion keeps only the fade.
    private var stepTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let distance: CGFloat = 28
        return .asymmetric(insertion: .offset(x: movesForward ? distance : -distance).combined(with: .opacity),
                           removal: .offset(x: movesForward ? -distance : distance).combined(with: .opacity))
    }

    private func move(forward: Bool, _ change: () -> Void) {
        movesForward = forward
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.3), change)
    }

    // MARK: Parts

    /// The step's image from the module's resources, or its symbol on a box tile until one is added; the welcome step shows the app icon.
    @ViewBuilder private var illustration: some View {
        let step = model.flow.step
        let side = OnboardingMetrics.illustrationSide
        if let image = Bundle.module.image(forResource: step.illustrationName) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(height: 96)
                .accessibilityHidden(true)
        } else if step == .welcome, let icon = NSApp.applicationIconImage {
            // The icon's artwork fills 824 of its 1,024-point canvas, so it is scaled up to fill the tiles' frame, which keeps its place.
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .scaleEffect(1024 / 824)
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        } else {
            Image(systemName: step.symbol)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: side, height: side)
                .archBox(cornerRadius: 14)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.flow.step {
        case .welcome: welcome
        case .importing: importing
        case .passwords: passwords
        case .agent: agent
        }
    }

    private func heading(_ title: String, _ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: OnboardingMetrics.titleSize, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.system(size: OnboardingMetrics.bodySize))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: OnboardingMetrics.supportingSize))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(localized("Welcome to Arch"), localized("Arch is a sidebar-first browser for the Mac, developed in the open on GitHub."))
            OnboardingCard {
                VStack(alignment: .leading, spacing: 12) {
                    row(symbol: "star", text: localized("If you like Arch, give it a star on GitHub. It helps others find it."),
                        button: localized("Star on GitHub"), url: OnboardingLinks.repository)
                    Divider()
                    row(symbol: "exclamationmark.bubble", text: localized("Found a problem or have an idea? Open an issue on GitHub."),
                        button: localized("Open an Issue"), url: OnboardingLinks.issues)
                }
            }
            Link(OnboardingLinks.repository.absoluteString.replacingOccurrences(of: "https://", with: ""), destination: OnboardingLinks.repository)
                .font(.system(size: OnboardingMetrics.supportingSize))
        }
    }

    private func row(symbol: String, text: String, button: String, url: URL) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .frame(width: 18)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(button) { NSWorkspace.shared.open(url) }
                .buttonStyle(.arch(.secondary))
        }
    }

    private var importing: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(localized("Bring Your Browsing Data"),
                    localized("Import bookmarks, spaces, history, and search shortcuts from another browser. Each profile goes to a Persona you choose or to a new one."))
            // Once an import has ended, its summary takes the sources' place, so that its lines have the room.
            if model.importStatus.details.isEmpty {
                OnboardingCard {
                    VStack(alignment: .leading, spacing: 8) {
                        if let sources = model.importSources {
                            ForEach(sources) { source in
                                HStack {
                                    Text(source.name)
                                    Spacer()
                                    Text(source.isOnThisMac ? localized("Found on this Mac") : localized("Not found"))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
            }
            HStack {
                Button(localized("Import from Browser\u{2026}")) {
                    if let window = window() { model.importFromBrowser(in: window) }
                }
                .buttonStyle(.arch(.secondary))
                .disabled(!model.importStatus.canStart)
                Spacer()
            }
            importStatus
            note(localized("You can merge Spaces and Personas later with Merge Space Into\u{2026} and Merge Persona Into\u{2026}, and move tabs to another Space with Move to Space."))
            note(localized("Open tabs, the reading list, cookies, site permissions, and extensions from the Web Store can come along too. Passwords, passkeys, cards, and addresses stay with the Passwords app or 1Password."))
        }
        .onAppear { model.loadImportSources() }
    }

    /// The import box's identifier, to which the column scrolls as the import changes.
    private static let importStatusID = "importStatus"
    /// The most the import box's summary lines take before they scroll inside the box, about fifteen lines, so the box always fits above the footer.
    private static let importDetailsMaxHeight: CGFloat = 300

    /// The browser import's step while it runs, with Cancel, and how it ended, in a box under Import from Browser….
    @ViewBuilder private var importStatus: some View {
        let status = model.importStatus
        if let text = status.text {
            OnboardingCard {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if status.showsProgress {
                            ProgressView()
                                .controlSize(.small)
                        } else if status.isFailure {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        Text(text)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if status.canCancel {
                            Button(localized("Cancel"), action: model.actions.cancelImport)
                                .buttonStyle(.arch(.secondary))
                        }
                    }
                    if !status.details.isEmpty {
                        // Short summaries show whole; a long one scrolls inside the box with a scroll bar, so no line is ever hidden.
                        ViewThatFits(in: .vertical) {
                            importDetails(status.details)
                            ScrollView {
                                importDetails(status.details)
                            }
                            .scrollIndicators(.visible)
                        }
                        .frame(maxHeight: Self.importDetailsMaxHeight)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(Self.importStatusID)
        }
    }

    /// The summary's lines and failures, one under another.
    private func importDetails(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: OnboardingMetrics.supportingSize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var passwords: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(localized("Passwords"),
                    localized("Arch has no password manager of its own, so your passwords stay in one place instead of being split across apps. Install the official extension of the one you use."))
            OnboardingCard {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(OnboardingPasswordManager.all.enumerated()), id: \.element.id) { index, manager in
                        if index > 0 { Divider() }
                        managerRow(manager)
                    }
                }
            }
            if model.hasOtherPersonas {
                Toggle(localized("Install in every Persona"), isOn: $model.installsInEveryPersona)
                    .toggleStyle(.checkbox)
            }
            if let place = model.installPlaceName {
                note(model.installsInEveryPersona && model.hasOtherPersonas
                     ? localized("Installs in the Persona of \u{201C}\(place)\u{201D}, then in your other Personas.")
                     : localized("Installs in the Persona of \u{201C}\(place)\u{201D}."))
            }
            note(localized("Until iCloud Passwords works in Arch, right-click a password field and choose AutoFill \u{25B8} Passwords\u{2026} to fill a password from the Passwords app."))
        }
        .onAppear { model.watchPlugins() }
    }

    private func managerRow(_ manager: OnboardingPasswordManager) -> some View {
        // Read so that the row follows the Personas' plugins.
        _ = model.pluginRevision
        let installed = model.isInstalled(manager)
        let lacking = model.otherPersonasLacking(manager)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: manager.name)
                    .font(.system(size: OnboardingMetrics.bodySize, weight: .semibold))
                Spacer()
                if !installed {
                    Button(localized("Install\u{2026}")) { model.install(manager) }
                        .buttonStyle(.arch(.secondary))
                        .disabled(model.installPlace == nil)
                } else if model.installsInEveryPersona, lacking > 0 {
                    Button(localized("Install in Other Personas")) { model.install(manager) }
                        .buttonStyle(.arch(.secondary))
                        .disabled(model.copying.contains(manager.storeID))
                } else {
                    Label(localized("Installed"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
            Text(manager.waitsForMacOSList
                 ? localized("macOS starts iCloud Passwords for Arch once Apple lists Arch among its browsers in a macOS update. Install the extension now, and it works after that update.")
                 : localized("1Password asks you to allow Arch the first time the extension connects."))
                .font(.system(size: OnboardingMetrics.supportingSize))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let failed = model.failedCopies[manager.storeID] {
                Text(localized("Couldn\u{2019}t install in \(AppLocale.list(failed)). Install it from Settings \u{25B8} Extensions."))
                    .font(.system(size: OnboardingMetrics.supportingSize))
                    .foregroundStyle(ArchColor.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var agent: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(localized("Connect an Agent"),
                    localized("An agent works in your tabs for you. Add an API key for a provider you subscribe to, or sign in to Claude Code or Codex in Arch\u{2019}s terminal."))
            OnboardingCard {
                HStack(spacing: 10) {
                    Image(systemName: model.hasAgentModel ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(model.hasAgentModel ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true)
                    Text(model.hasAgentModel ? localized("An agent model is connected.") : localized("No agent model is connected yet."))
                    Spacer(minLength: 8)
                    Button(localized("Connect a Provider\u{2026}")) { model.connectProvider() }
                        .buttonStyle(.arch(.secondary))
                }
            }
            // The user approved the row's wording and the Recommended mark on December 15 (docs/onboarding.md, step 4).
            OnboardingCard {
                Toggle(isOn: Binding(get: { model.keepAwake.isOn }, set: { model.keepAwake.set($0) })) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(localized("Keep Mac Awake While Agents Work"))
                            OnboardingRecommendedMark()
                        }
                        Text(localized("Your Mac doesn\u{2019}t sleep on its own while an agent works, so a long task can finish while you\u{2019}re away. The display can still turn off. You can change this in Settings \u{25B8} AI \u{25B8} Agent Tasks."))
                            .font(.system(size: OnboardingMetrics.supportingSize))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .disabled(!model.keepAwake.canChange)
            }
            note(localized("Once a model is connected, press \(model.actions.findShortcut()) twice to start an agent task."))
            note(localized("The agent panel opens when you finish, with tasks that help you set up Arch."))
        }
        .task(id: settings.agentModelSources) { await AIService.shared.refreshAgentModels() }
    }

    // MARK: Footer

    /// Skip Setup on the left as a quiet button, the step dots in the middle, and Back and Continue on the right; only Continue, or Done on the last step, is prominent.
    private var footer: some View {
        HStack(spacing: 8) {
            HStack {
                if !model.flow.isLastStep {
                    Button(localized("Skip Setup")) { finish() }
                        .buttonStyle(.arch(.quiet))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            stepDots
            HStack(spacing: 8) {
                if !model.flow.isFirstStep {
                    Button(localized("Back")) { move(forward: false) { model.flow.goBack() } }
                        .buttonStyle(.arch(.secondary))
                }
                Button {
                    move(forward: true) { model.flow.goForward() }
                    if model.flow.isFinished { finish() }
                } label: {
                    Text(model.flow.isLastStep ? localized("Done") : localized("Continue"))
                        .frame(minWidth: OnboardingMetrics.primaryLabelWidth)
                }
                .buttonStyle(.arch(.prominent))
                .keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    private var stepDots: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases, id: \.self) { step in
                Circle()
                    .fill(ArchColor.stepDot(isCurrent: step == model.flow.step))
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(localized("Step \(model.flow.step.rawValue + 1) of \(OnboardingStep.allCases.count)"))
    }
}

/// "Recommended" beside a choice onboarding suggests, small and in the accent color, so it reads as a hint rather than a control.
struct OnboardingRecommendedMark: View {
    var body: some View {
        Text(localized("Recommended"))
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(ArchColor.newBadgeFill))
            .accessibilityLabel(localized("Recommended"))
    }
}

/// A box on the glass, in place of a grouped form box.
private struct OnboardingCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .font(.system(size: OnboardingMetrics.bodySize))
            .padding(OnboardingMetrics.boxPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .archBox(cornerRadius: OnboardingMetrics.boxRadius)
    }
}

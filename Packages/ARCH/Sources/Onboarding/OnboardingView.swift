// Welcome fills the browser frame. Subsequent steps keep the same window and navigation.
import AI
import AppKit
import Browsing
import Controls
import SwiftUI

/// The standalone window size and the content shared by all steps.
enum OnboardingMetrics {
    static let standaloneSize = CGSize(width: 620, height: 560)
    /// The step column's width, centered in the window.
    static let columnWidth: CGFloat = 620
    /// Room above the column for the window's traffic lights, which float over the material.
    static let topInset: CGFloat = 56
    /// Inset choices and status messages from the edges of their group.
    static let boxRadius: CGFloat = 18
    static let boxPadding: CGFloat = 20
    static let titleSize: CGFloat = 36
    static let bodySize: CGFloat = 16
    static let supportingSize: CGFloat = 14
    static let illustrationSide: CGFloat = 88
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var introduction: OnboardingIntroduction
    @State private var pointer: CGPoint?
    @AppStorage(AppearanceSetting.defaultsKey) private var appearance = AppearanceSetting.system
    /// Agent models appear as providers connect, so the agent step follows the AI settings.
    @ObservedObject private var settings = AIService.shared.settings
    /// The window that shows the view, where the import sheet attaches.
    let window: () -> NSWindow?
    let finish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    /// Which way the last step change went, so that the next step slides in from that side.
    @State private var movesForward = true

    @State private var backgroundPaused = false
    @State private var themeTransitionEnd: CFTimeInterval = 0

    var body: some View {
        let ready = introduction.phase == .ready
        GeometryReader { window in
            let height = min(window.size.height, 600)
            VStack(spacing: 0) {
                page
                if !model.flow.isFirstStep {
                    navigationButtons
                        .padding(.vertical, 24)
                }
            }
            .frame(height: height)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                if ready {
                    HStack(spacing: 4) {
                        if !model.flow.isLastStep {
                            Button(localized("Skip Setup")) { finish() }
                                .buttonStyle(.arch(.quiet))
                        }
                        if !reduceMotion {
                            let label = backgroundPaused ? localized("Resume background motion") : localized("Pause background motion")
                            Button {
                                backgroundPaused.toggle()
                            } label: {
                                Image(systemName: backgroundPaused ? "play.fill" : "pause.fill")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.arch(.icon()))
                            .help(label)
                            .accessibilityLabel(label)
                        }
                    }
                    .padding(12)
                }
            }
            .disabled(!ready)
            .allowsHitTesting(ready)
            .accessibilityHidden(!ready)
            .onContinuousHover { event in
                guard ready, !reduceMotion, !backgroundPaused, model.flow.isFirstStep else { return }
                withAnimation(.easeOut(duration: 0.3)) {
                    if case let .active(point) = event { pointer = point } else { pointer = nil }
                }
            }
        }
        .background {
            SetupGlow(step: model.flow.step, pointer: pointer, paused: backgroundPaused)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
    }

    // MARK: Page

    private var page: some View {
        ZStack {
            GeometryReader { area in
                let first = model.flow.isFirstStep
                let top = max(OnboardingMetrics.topInset, (area.size.height - 392) / 2)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 20) {
                            if !first { illustration }
                            content
                        }
                        .frame(maxWidth: OnboardingMetrics.columnWidth)
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity)
                        .padding(.top, first ? OnboardingMetrics.topInset : top)
                        .padding(.bottom, first ? OnboardingMetrics.topInset : 20)
                        .frame(minHeight: first ? area.size.height : nil)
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
            }
            .id(model.flow.step)
            .transition(stepTransition)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    /// Keep replay steps in place so outgoing and incoming labels don't slide across one another.
    private var stepTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        if model.isReplay { return AnyTransition(.blurReplace) }
        let distance: CGFloat = 28
        return .asymmetric(insertion: .offset(x: movesForward ? distance : -distance).combined(with: .opacity),
                           removal: .offset(x: movesForward ? -distance : distance).combined(with: .opacity))
    }

    private func move(forward: Bool, _ change: () -> Void) {
        if model.isReplay {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15), change)
            return
        }
        movesForward = forward
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.3), change)
    }

    // MARK: Parts

    /// A setup step uses its bundled illustration or a symbol.
    @ViewBuilder private var illustration: some View {
        let step = model.flow.step
        let side = OnboardingMetrics.illustrationSide
        if let image = Bundle.module.image(forResource: step.illustrationName) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(height: OnboardingMetrics.illustrationSide)
                .accessibilityHidden(true)
        } else {
            Image(systemName: step.symbol)
                .font(.system(size: 62, weight: .semibold))
                .foregroundStyle(contrast == .increased ? Color.primary : Color.primary.opacity(0.72))
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.flow.step {
        case .welcome: welcome
        case .theme: theme
        case .importing: importing
        case .passwords: passwords
        case .agent: agent
        }
    }

    private func stepTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: OnboardingMetrics.titleSize, weight: .bold))
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(localized("Step \(model.flow.step.rawValue + 1) of \(OnboardingStep.allCases.count)"))
    }

    private func heading(_ title: String, _ message: String) -> some View {
        VStack(spacing: 10) {
            stepTitle(title)
            Text(message)
                .font(.system(size: OnboardingMetrics.bodySize))
                .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 12)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: OnboardingMetrics.supportingSize))
            .multilineTextAlignment(.center)
            .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Steps

    private var welcome: some View {
        let phase = introduction.phase
        return VStack(spacing: 28) {
            WelcomeMark()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    introduction.markMiddle = CGPoint(x: frame.midX, y: frame.midY)
                }
            VStack(spacing: 10) {
                stepTitle(localized("Welcome to Arch"))
                    .opacity(phase == .hidden ? 0 : 1)
                Text(localized("Start fresh or bring your bookmarks and history."))
                    .font(.system(size: OnboardingMetrics.bodySize))
                    .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                    .opacity(phase == .detail || phase == .ready ? 1 : 0)
            }
            navigationButtons
                .opacity(phase == .ready ? 1 : 0)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var theme: some View {
        VStack(spacing: 16) {
            heading(localized("Choose a Theme"), localized("System follows the appearance of your Mac."))
            HStack(alignment: .top, spacing: 16) {
                themeChoice(.light, localized("Light"))
                themeChoice(.dark, localized("Dark"))
                themeChoice(.system, localized("System"))
            }
            .frame(maxWidth: 540)
        }
    }

    private func themeChoice(_ choice: AppearanceSetting, _ title: String) -> some View {
        let selected = appearance == choice
        return Button {
            guard !selected else { return }
            let previous = NSApp.effectiveAppearance
            appearance = choice
            NSApp.appearance = choice.appearance
            if !reduceMotion, previous.name != NSApp.effectiveAppearance.name, let layer = window()?.contentView?.layer {
                // Reverse from the visible blend when the user changes their mind mid-fade.
                let now = CACurrentMediaTime()
                let transition = CATransition()
                transition.type = .fade
                let duration = 0.42
                let remaining = min(1, max(0, (themeTransitionEnd - now) / duration))
                transition.startProgress = Float(UnitCurve.easeInOut.value(at: remaining))
                transition.duration = duration * (1 - remaining)
                transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                themeTransitionEnd = now + transition.duration
                layer.add(transition, forKey: kCATransition)
            }
        } label: {
            VStack(spacing: 14) {
                ThemePreview(choice: choice)
                    .overlay {
                        RoundedRectangle(cornerRadius: 15)
                            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.16), lineWidth: selected ? 3 : 1)
                    }
                HStack(spacing: 6) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    Text(title)
                }
                .font(.system(size: OnboardingMetrics.bodySize, weight: .medium))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var importing: some View {
        VStack(spacing: 16) {
            heading(localized("Bring Your Browsing Data"),
                    localized("Choose which profiles and data to bring to Arch."))
            // Once an import has ended, its summary takes the sources' place, so that its lines have the room.
            if model.importStatus.details.isEmpty {
                OnboardingCard {
                    if let sources = model.importSources {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach([true, false], id: \.self) { found in
                                let names = sources.filter { $0.isOnThisMac == found }.map(\.name)
                                if !names.isEmpty {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(found ? localized("Found on this Mac") : localized("Not found"))
                                            .font(.system(size: OnboardingMetrics.supportingSize))
                                            .foregroundStyle(.secondary)
                                        Text(AppLocale.list(names))
                                            .fontWeight(.medium)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .accessibilityElement(children: .combine)
                                }
                            }
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            Button(localized("Import from Browser\u{2026}")) {
                if let window = window() { model.importFromBrowser(in: window) }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(!model.canImport)
            importStatus
            note(localized("Passwords and passkeys stay in your password manager."))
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
        VStack(spacing: 16) {
            heading(localized("Passwords"),
                    localized("Install the extension for the password manager you use."))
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
            note(localized("You can also right-click a password field and choose AutoFill \u{25B8} Passwords\u{2026}"))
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
                 ? localized("Requires a macOS update that adds support for Arch.")
                 : localized("Allow Arch the first time you connect."))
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
        VStack(spacing: 16) {
            heading(localized("Connect an Agent"),
                    localized("Sign in to Claude Code or Codex, or add an API key."))
            OnboardingCard {
                HStack(spacing: 10) {
                    Image(systemName: model.hasAgentModel ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(model.hasAgentModel ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true)
                    Text(model.hasAgentModel ? localized("Model connected") : localized("No model connected"))
                    Spacer(minLength: 8)
                    Button(localized("Connect a Provider\u{2026}")) { model.connectProvider() }
                        .buttonStyle(.arch(.secondary))
                }
            }
            // Keep the approved description available on hover.
            OnboardingCard {
                Toggle(isOn: Binding(get: { model.keepAwake.isOn }, set: { model.keepAwake.set($0) })) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(localized("Keep Mac Awake While Agents Work")).fontWeight(.medium)
                            OnboardingRecommendedMark()
                        }
                        Text(localized("Tasks keep running even if the display turns off."))
                            .font(.system(size: OnboardingMetrics.supportingSize))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .help(localized("Your Mac doesn\u{2019}t sleep on its own while an agent works, so a long task can finish while you\u{2019}re away. The display can still turn off. You can change this in Settings \u{25B8} AI \u{25B8} Agent Tasks."))
                .disabled(!model.keepAwake.canChange)
            }
            note(localized("After connecting, press \(model.actions.findShortcut()) twice to start a task."))
        }
        .task(id: settings.agentModelSources) { await AIService.shared.refreshAgentModels() }
    }

    // MARK: Navigation

    private var navigationButtons: some View {
        HStack(spacing: 12) {
            if !model.flow.isFirstStep {
                Button {
                    move(forward: false) { model.flow.goBack() }
                } label: {
                    navigationLabel(localized("Back"))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
            Button {
                move(forward: true) { model.flow.goForward() }
                if model.flow.isFinished { finish() }
            } label: {
                navigationLabel(model.flow.isLastStep ? localized("Done") : localized("Continue"))
                    .foregroundStyle(prominentLabelColor)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(Color.primary)
            .keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
    }

    // macOS replaces the primary tint with a neutral fill when the window is inactive.
    private var prominentLabelColor: Color {
        guard appearsActive else { return .primary }
        return scheme == .dark ? .black : .white
    }

    private func navigationLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .frame(minWidth: 100, minHeight: 24)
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

/// A miniature sidebar and page. System shows both appearances in the same window.
private struct ThemePreview: View {
    let choice: AppearanceSetting

    var body: some View {
        GeometryReader { area in
            window(dark: choice == .dark)
                .overlay {
                    if choice == .system {
                        window(dark: true)
                            .mask(alignment: .trailing) { Rectangle().frame(width: area.size.width / 2) }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 15))
        }
        .aspectRatio(1.5, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func window(dark: Bool) -> some View {
        GeometryReader { area in
            let ink = dark ? Color.white : .black
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 3) {
                        ForEach(0..<3) { _ in Circle().frame(width: 4, height: 4) }
                    }
                    ForEach(0..<3) { row in
                        Capsule().frame(height: 4).opacity(row == 0 ? 1 : 0.45)
                    }
                }
                .foregroundStyle(ink.opacity(0.36))
                .padding(.horizontal, 8)
                .padding(.top, 12)
                .frame(width: area.size.width * 0.3, height: area.size.height, alignment: .topLeading)
                .background(ink.opacity(0.07))
                Image(systemName: dark ? "moon.fill" : "sun.max.fill")
                    .font(.system(size: area.size.width * 0.16))
                    .foregroundStyle(ink.opacity(0.64))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(white: dark ? 0.17 : 0.99))
        }
    }
}

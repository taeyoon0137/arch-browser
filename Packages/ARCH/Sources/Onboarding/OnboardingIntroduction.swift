import AppKit
import AudioToolbox
import Controls
import SwiftUI

/// The desktop and Welcome share the same mark, light and center until the window takes over.
@MainActor final class OnboardingIntroduction: ObservableObject {
    enum Phase { case center, rise, title, detail, ready }
    @Published private(set) var phase = Phase.ready
    private var stage: NSPanel?
    private weak var window: NSWindow?
    private var monitor: Any?
    private var playback: Task<Void, Never>?
    private var sound: SystemSoundID?

    func begin(in window: NSWindow) {
        let workspace = NSWorkspace.shared
        guard !workspace.accessibilityDisplayShouldReduceMotion, !workspace.isVoiceOverEnabled,
              let screen = window.screen, screen.frame.contains(window.frame) else { return }

        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.transient, .ignoresCycle]
        let frame = window.frame
        let center = CGPoint(x: frame.midX - screen.frame.minX, y: screen.frame.maxY - frame.midY)
        // Prepare before starting the clock. The chord in ArchArrival coincides with landing.
        sound = Self.prepareSound()
        let start = Date()
        if let sound {
            AudioServicesPlaySystemSoundWithCompletion(sound) { [weak self] in
                Task { @MainActor in
                    if self?.sound == sound { self?.stopSound() }
                }
            }
        }
        panel.contentView = NSHostingView(rootView: IntroductionScene(start: start, center: center, size: frame.size))
        stage = panel
        self.window = window
        phase = .center
        window.alphaValue = 0
        window.parent?.alphaValue = 0
        panel.orderFront(nil)
        NotificationCenter.default.addObserver(self, selector: #selector(finish), name: NSApplication.didResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(finish), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard event.modifierFlags.isDisjoint(with: [.command, .control]),
                  event.type == .leftMouseDown || [36, 49, 53, 76].contains(event.keyCode) else { return event }
            // Consume the skip itself so Return cannot also advance the newly visible page.
            MainActor.assumeIsolated { self?.finish() }
            return nil
        }

        playback = Task { [weak self, weak window] in
            func wait(until time: Double) async throws {
                try await Task.sleep(for: .seconds(max(0, time + start.timeIntervalSinceNow)))
                try Task.checkCancellation()
            }
            do {
                let open = IntroductionScene.open
                try await wait(until: open)
                guard let window else { self?.finish(); return }
                window.order(.above, relativeTo: panel.windowNumber)
                await NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    window.animator().alphaValue = 1
                }
                try await wait(until: open + 0.2)
                withAnimation(.easeInOut(duration: 0.65)) { self?.phase = .rise }
                try await wait(until: open + 0.55)
                withAnimation(.easeOut(duration: 0.45)) { self?.phase = .title }
                try await wait(until: open + 1.05)
                withAnimation(.easeOut(duration: 0.45)) { self?.phase = .detail }
                try await wait(until: open + 1.55)
                withAnimation(.easeOut(duration: 0.35)) { self?.finishStage() }
            } catch { /* finish() already restored the window. */ }
        }
    }

    /// Play on the system effects output without opening an audio device in Arch.
    private static func prepareSound() -> SystemSoundID? {
        guard SoundEffects.areEnabled(),
              let url = Bundle.module.url(forResource: "ArchArrival", withExtension: "caf") else { return nil }
        var id: SystemSoundID = 0
        return AudioServicesCreateSystemSoundID(url as CFURL, &id) == noErr ? id : nil
    }

    private func stopSound() {
        guard let sound else { return }
        self.sound = nil
        AudioServicesDisposeSystemSoundID(sound)
    }

    @objc func finish() {
        stopSound()
        finishStage()
    }

    /// A natural handoff lets the recorded fade continue under Welcome.
    private func finishStage() {
        guard let stage else { return }
        playback?.cancel()
        playback = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self)
        phase = .ready
        window?.alphaValue = 1
        window?.parent?.alphaValue = 1
        stage.orderOut(nil)
        self.stage = nil
    }
}

struct WelcomeMark: View {
    static let side: CGFloat = 112

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .frame(width: Self.side, height: Self.side)
            .clipShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The three overlapping ovals from services/landing/assets/home.css, in the site's proportions.
struct WelcomeGlow: View {
    var spread: CGFloat = 0
    var opening = true
    @Environment(\.colorScheme) private var scheme

    private static let pink = Color(red: 245/255, green: 77/255, blue: 139/255)
    private static let violet = Color(red: 118/255, green: 32/255, blue: 224/255)

    var body: some View {
        ZStack {
            oval(Self.pink, [0.048, 0.038, 0.020, 0.006]).frame(width: 460, height: 220)
                .offset(x: 17, y: 86 + spread * 120)
            oval(Self.violet, [0.056, 0.044, 0.024, 0.006]).frame(width: 320, height: 400)
                .offset(x: 62 + spread * 300, y: 14 - spread * 140)
            oval(Self.pink, [0.072, 0.058, 0.030, 0.008]).frame(width: 380, height: 260)
                .offset(x: -56 - spread * 300, y: -38 + spread * 140)
        }
        .rotationEffect(.degrees(-14 + 38 * spread))
        .scaleEffect(1.45)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func oval(_ color: Color, _ stops: [Double]) -> some View {
        let intensity = scheme == .dark ? 2.0 : (opening ? 1.5 : 1.0)
        return Ellipse().fill(.ellipticalGradient(colors: (stops + [0]).map { color.opacity($0 * intensity) }, endRadiusFraction: 0.5))
    }
}

/// Keep one light behind the moving pages. Its slow drift is independent of step changes.
struct SetupGlow: View {
    let step: OnboardingStep
    let centered: Bool
    let pointer: CGPoint?
    let paused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var anchor: UnitPoint {
        switch step {
        case .welcome: return UnitPoint(x: 0.5, y: 0.36)
        case .theme: return UnitPoint(x: 0.37, y: 0.43)
        case .importing: return UnitPoint(x: 0.61, y: 0.34)
        case .passwords: return UnitPoint(x: 0.41, y: 0.49)
        case .agent: return UnitPoint(x: 0.56, y: 0.4)
        }
    }

    var body: some View {
        GeometryReader { area in
            let stationary = reduceMotion || paused
            let size = area.size
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let follow = step == .welcome && !stationary ? pointer ?? center : center
            let target = stationary ? UnitPoint(x: 0.5, y: 0.4) : anchor
            let focus = CGPoint(x: size.width * target.x + (follow.x - center.x) * 0.35,
                                y: size.height * target.y + (follow.y - center.y) * 0.35)
            WelcomeGlow(spread: centered ? 0 : 0.34, opening: step == .welcome)
                .scaleEffect(centered ? 1 : 1.65)
                .phaseAnimator(stationary || centered ? [false] : [false, true]) { light, away in
                    light.rotationEffect(.degrees(away ? 14 : 0))
                        .offset(x: away ? 95 : 0, y: away ? 56 : 0)
                } animation: { _ in .easeInOut(duration: 7) }
                .id(stationary)
                .position(centered ? center : focus)
                .animation(stationary ? nil : .easeInOut(duration: 1.1), value: step)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct IntroductionScene: View {
    static let markAppears = 1.25
    static let landing = 2.75
    static let open = landing + 1.2
    let start: Date
    let center: CGPoint
    let size: CGSize

    var body: some View {
        TimelineView(.animation) { frame in
            let t = frame.date.timeIntervalSince(start)
            let arrival = ease((t - 0.45) / (Self.landing - 0.45))
            let mark = ease((t - Self.markAppears) / (Self.landing - Self.markAppears))
            let grown = ease((t - Self.landing) / (Self.open - Self.landing))
            let fade = 1 - ease((t - Self.open - 0.1) / 1.2)
            ZStack {
                Color(nsColor: .windowBackgroundColor).opacity(0.88 * fade)
                WelcomeGlow(spread: 1 - arrival)
                    .scaleEffect(1.8 - 0.8 * arrival)
                    .position(center)
                    .opacity(fade)
                let shape = RoundedRectangle(cornerRadius: 26 - 8 * grown, style: .continuous)
                let pictured = 1 - ease((t - Self.open - 0.2) / 0.3)
                shape.fill(Color(nsColor: .windowBackgroundColor))
                    .overlay { WelcomeGlow().opacity(grown) }
                    .clipShape(shape)
                    .shadow(color: .black.opacity(0.18), radius: 32, y: 16)
                    .frame(width: size.width * grown, height: size.height * grown)
                    .position(center)
                    .opacity(pictured)
                WelcomeMark()
                    .scaleEffect(0.7 + 0.3 * mark)
                    .opacity(mark * pictured)
                    .blur(radius: 12 * (1 - mark))
                    .position(center)
            }
            .opacity(ease(t / 0.9))
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private func ease(_ fraction: Double) -> Double {
        UnitCurve.easeInOut.value(at: min(1, max(0, fraction)))
    }
}

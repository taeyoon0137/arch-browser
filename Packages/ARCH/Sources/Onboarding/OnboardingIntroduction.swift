import AppKit
import AudioToolbox
import Controls
import SwiftUI

/// The desktop's scene ends with the mark and the light exactly where Welcome has them, and the window takes over.
@MainActor final class OnboardingIntroduction: ObservableObject {
    enum Phase { case hidden, title, detail, ready }
    @Published private(set) var phase = Phase.ready
    /// The middle of Welcome's logo in its window, which the scene brings the logo to.
    var markMiddle: CGPoint?
    /// When the window had come up whole over the scene's picture of it, which may go only then.
    private var covered: Date?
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
        // Prepare before starting the clock. The chord in ArchArrival comes at 2.75 seconds, as the logo and the window settle into place.
        sound = Self.prepareSound()
        let start = Date()
        if let sound {
            AudioServicesPlaySystemSoundWithCompletion(sound) { [weak self] in
                Task { @MainActor in
                    if self?.sound == sound { self?.stopSound() }
                }
            }
        }
        panel.contentView = NSHostingView(rootView: IntroductionScene(start: start, screen: screen.frame.size, center: center, size: frame.size, markMiddle: { [weak self] in self?.markMiddle }, covered: { [weak self] in self?.covered }))
        stage = panel
        self.window = window
        phase = .hidden
        covered = nil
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
                self?.covered = Date()
                try await wait(until: open + 0.15)
                withAnimation(.easeOut(duration: 0.45)) { self?.phase = .title }
                try await wait(until: open + 0.65)
                withAnimation(.easeOut(duration: 0.45)) { self?.phase = .detail }
                try await wait(until: open + 1.35)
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

/// Arch's logo, as the website's first page shows it over the same light. `ArchLogo.png` is resources/assets/arch-logo.svg at four times this height.
struct WelcomeMark: View {
    static let height: CGFloat = 104
    fileprivate static let logo = Bundle.module.image(forResource: "ArchLogo") ?? NSImage()

    var body: some View {
        Image(nsImage: Self.logo)
            .resizable()
            .scaledToFit()
            .frame(height: Self.height)
            .accessibilityHidden(true)
    }
}

/// The logo on its way into Welcome: a black pointer with a white edge, as the system's is, whose color then comes in from the bottom like light.
private struct ArrivingMark: View {
    /// 0 is the black pointer and 1 the logo.
    let lit: Double
    /// The edge around the pointer, in points at the logo's full size.
    let edge: CGFloat

    var body: some View {
        let blur = 0.55
        // The light's front, in shares of the height from the top, from below the base to above the tip.
        let front = 1 - lit * (1 + blur)
        ZStack {
            ForEach(0..<24) { step in
                let angle = Double(step) / 24 * 2 * .pi
                shape(.white).offset(x: cos(angle) * edge, y: sin(angle) * edge)
            }
            .opacity(1 - min(1, lit * 1.6))
            // The black ends where the color is whole, or it would show around the logo's edge.
            shape(.black).mask {
                LinearGradient(colors: [.black, .clear], startPoint: UnitPoint(x: 0.5, y: front + blur), endPoint: UnitPoint(x: 0.5, y: front + blur + 0.05))
            }
            WelcomeMark().mask {
                LinearGradient(colors: [.clear, .black], startPoint: UnitPoint(x: 0.5, y: front), endPoint: UnitPoint(x: 0.5, y: front + blur))
            }
            // The front itself is the brightest.
            LinearGradient(colors: [.clear, .white.opacity(0.7 * sin(.pi * lit)), .clear], startPoint: UnitPoint(x: 0.5, y: front + blur * 0.2), endPoint: UnitPoint(x: 0.5, y: front + blur * 1.2))
                .mask { WelcomeMark() }
        }
        .fixedSize()
        .compositingGroup()
    }

    private func shape(_ color: Color) -> some View {
        Image(nsImage: WelcomeMark.logo).renderingMode(.template).resizable().scaledToFit()
            .frame(height: WelcomeMark.height).foregroundStyle(color)
    }
}

/// The website's pink and violet as one light of three very different sizes: a wide violet, a middle pink and a small bright pink that lies where they meet. Gathered, they lie behind the logo. Open, they fill `area` and run past its edges, so that none stands alone as a spot.
struct WelcomeGlow: View {
    /// 0 gathers the light behind the logo and 1 opens it over the area.
    var open: CGFloat = 0
    var area = CGSize.zero
    var opening = true
    /// The light wanders by the clock, so that the introduction and Welcome show it in the same place at the same moment.
    var drifts = false
    @Environment(\.colorScheme) private var scheme

    private struct Light: Identifiable {
        let id: Int
        let color: Color
        let strength: Double
        /// In points around the logo.
        let gathered: CGRect
        /// In shares of the area, around its center.
        let opened: CGRect
        /// Its lean in degrees.
        let turn: Double
        /// How far it wanders to each side, in shares of the area, and the seconds that a full round takes across and down. All differ, so the whole does not seem to repeat.
        let drift: CGSize
        let across: Double
        let down: Double
    }

    private static let pink = Color(red: 245/255, green: 77/255, blue: 139/255)
    private static let violet = Color(red: 118/255, green: 32/255, blue: 224/255)
    private static let lights = [
        Light(id: 0, color: violet, strength: 0.064, gathered: around(80, -30, 820, 620), opened: around(0.34, -0.26, 2.3, 2.1), turn: -24, drift: CGSize(width: -0.13, height: 0.12), across: 17, down: 13),
        Light(id: 1, color: pink, strength: 0.066, gathered: around(-80, 40, 560, 420), opened: around(-0.40, 0.26, 1.9, 1.5), turn: -32, drift: CGSize(width: 0.16, height: -0.15), across: 13, down: 10),
        Light(id: 2, color: pink, strength: 0.044, gathered: around(50, 50, 300, 190), opened: around(0.16, 0.20, 0.95, 0.60), turn: -38, drift: CGSize(width: -0.20, height: 0.16), across: 9, down: 11),
    ]
    /// A bell curve that reaches zero at the rim, so no light shows where it ends.
    private static let falloff = (0...10).map { step in
        let r = Double(step) / 10
        return exp(-4.2 * r * r) * (1 - r * r)
    }

    private static func around(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !drifts)) { frame in
            let now = frame.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(Self.lights) { light in
                    let from = light.gathered, to = light.opened
                    let intensity = light.strength * (scheme == .dark ? 2.0 : (opening ? 1.5 : 1.0))
                    let across = drifts ? sin(now / light.across * 2 * .pi) * open : 0
                    let down = drifts ? sin(now / light.down * 2 * .pi) * open : 0
                    Ellipse()
                        .fill(.ellipticalGradient(colors: Self.falloff.map { light.color.opacity($0 * intensity) }, endRadiusFraction: 0.5))
                        .frame(width: mix(from.width, to.width * area.width), height: mix(from.height, to.height * area.height))
                        .scaleEffect(1 + 0.1 * down)
                        .rotationEffect(.degrees(light.turn + 8 * across))
                        .offset(x: mix(from.midX, to.midX * area.width) + across * light.drift.width * area.width,
                                y: mix(from.midY, to.midY * area.height) + down * light.drift.height * area.height)
                }
            }
        }
        // The lights are larger than the area and must not size what holds them.
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func mix(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * open }
}

/// Keep one light behind the moving pages. Its slow drift is independent of step changes.
struct SetupGlow: View {
    let step: OnboardingStep
    let pointer: CGPoint?
    let paused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How far each step moves the light from where Welcome has it, in shares of the window.
    private var shift: CGSize {
        switch step {
        case .welcome: return .zero
        case .theme: return CGSize(width: -0.13, height: 0.07)
        case .importing: return CGSize(width: 0.11, height: -0.02)
        case .passwords: return CGSize(width: -0.09, height: 0.13)
        case .agent: return CGSize(width: 0.06, height: 0.04)
        }
    }

    var body: some View {
        GeometryReader { area in
            let stationary = reduceMotion || paused
            let size = area.size
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let follow = step == .welcome && !stationary ? pointer ?? center : center
            let moved = stationary ? .zero : shift
            WelcomeGlow(open: 1, area: size, opening: step == .welcome, drifts: !stationary)
                .id(stationary)
                .position(x: center.x + size.width * moved.width + (follow.x - center.x) * 0.35,
                          y: center.y + size.height * moved.height + (follow.y - center.y) * 0.35)
                .animation(stationary ? nil : .easeInOut(duration: 1.1), value: step)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The desktop behind the introduction, blurred by the system.
private struct DesktopBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .fullScreenUI
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// The desktop blurs, then the logo comes in from beyond the screen's lower right corner as a black pointer does, small and with its tip ahead, and stops at the center. It presses as for a click, and the window springs open from there. In the same move the logo grows, stands up, fills with color from its base and goes to its place in Welcome.
private struct IntroductionScene: View {
    static let markEnters = 0.8
    static let markStops = 1.8
    static let opens = 2.1
    /// The springs have come to rest: the logo is at its place in Welcome and the window has its full size.
    static let open = 3.1
    private static let windowSpring = Spring(duration: 0.8, bounce: 0.2)
    /// The logo is lighter than the window and swings a little further.
    private static let markSpring = Spring(duration: 0.78, bounce: 0.32)
    /// The turn that stands the logo's left side upright, as the agent's cursor has it.
    private static let pointerTilt = -24.5
    private static let pointerScale = 0.36
    /// A hand's move: a quick sweep and a long, slow aim.
    private static let reach = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.3, y: 0.3), endControlPoint: UnitPoint(x: 0.25, y: 1))
    let start: Date
    let screen: CGSize
    let center: CGPoint
    let size: CGSize
    let markMiddle: () -> CGPoint?
    let covered: () -> Date?

    var body: some View {
        TimelineView(.animation) { frame in
            let t = frame.date.timeIntervalSince(start)
            let arrival = ease((t - 0.45) / (Self.open - 0.45))
            let grown = spring(Self.windowSpring, at: t - Self.opens)
            let stands = spring(Self.markSpring, at: t - Self.opens)
            // The color comes in as the logo grows, not after it.
            let lit = UnitCurve.easeOut.value(at: min(1, max(0, (t - Self.opens) / 0.8)))
            let along = Self.reach.value(at: min(1, max(0, (t - Self.markEnters) / (Self.markStops - Self.markEnters))))
            // The press before the click lets go into the spring.
            let press = 1 - 0.18 * ease((t - Self.opens + 0.16) / 0.14) * (1 - min(1, stands))
            let fade = 1 - ease((t - Self.open - 0.1) / 1.2)
            ZStack {
                DesktopBlur().opacity(fade)
                Color(nsColor: .windowBackgroundColor).opacity(0.4 * fade)
                WelcomeGlow(open: 1 - arrival, area: screen, drifts: true)
                    .position(center)
                    .opacity(fade)
                let shape = RoundedRectangle(cornerRadius: 26 - 8 * grown, style: .continuous)
                let pictured = 1 - ease(covered().map { frame.date.timeIntervalSince($0) / 0.3 } ?? 0)
                shape.fill(Color(nsColor: .windowBackgroundColor))
                    .overlay { WelcomeGlow(open: grown, area: size, drifts: true) }
                    .clipShape(shape)
                    .shadow(color: .black.opacity(0.18), radius: 32, y: 16)
                    .frame(width: size.width * grown, height: size.height * grown)
                    .position(center)
                    .opacity(pictured)
                ArrivingMark(lit: lit, edge: 1.5 / Self.pointerScale)
                    .scaleEffect(Self.pointerScale + (1 - Self.pointerScale) * stands)
                    .scaleEffect(press)
                    .rotationEffect(.degrees(Self.pointerTilt * (1 - stands) - 32 * (1 - along)))
                    .opacity(pictured)
                    .position(markPosition(along: along, stands: stands))
            }
            .opacity(ease(t / 0.75))
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// Where the logo's middle is: on its sweep from outside the screen, low and then up into the center, and on to its place in Welcome.
    private func markPosition(along: Double, stands: Double) -> CGPoint {
        let from = CGPoint(x: screen.width + WelcomeMark.height, y: screen.height * 0.72)
        let low = CGPoint(x: center.x + (from.x - center.x) * 0.62, y: screen.height * 0.98)
        let under = CGPoint(x: center.x + (from.x - center.x) * 0.1, y: center.y + (screen.height - center.y) * 0.72)
        let back = 1 - along
        func sweep(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
            back * back * back * a + 3 * back * back * along * b + 3 * back * along * along * c + along * along * along * d
        }
        let pointer = CGPoint(x: sweep(from.x, low.x, under.x, center.x), y: sweep(from.y, low.y, under.y, center.y))
        guard stands > 0, let place = markMiddle() else { return pointer }
        return CGPoint(x: pointer.x + (place.x - size.width / 2) * stands, y: pointer.y + (place.y - size.height / 2) * stands)
    }

    private func spring(_ spring: Spring, at time: Double) -> Double {
        time <= 0 ? 0 : spring.value(target: 1.0, time: time)
    }

    private func ease(_ fraction: Double) -> Double {
        UnitCurve.easeInOut.value(at: min(1, max(0, fraction)))
    }
}

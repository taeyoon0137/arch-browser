// The onboarding's steps, the movement between them, whether it shows at launch, and the links it gives (`docs/onboarding.md`).
import Foundation

/// A page of onboarding, in the order it shows them.
public enum OnboardingStep: Int, CaseIterable, Sendable {
    case welcome
    case importing
    case passwords
    case agent

    /// The SF Symbol that stands in for the step's illustration until one is added (`illustrationName`).
    var symbol: String {
        switch self {
        case .welcome: return "hand.wave"
        case .importing: return "square.and.arrow.down.on.square"
        case .passwords: return "key"
        case .agent: return "sparkles"
        }
    }

    /// The name of the step's illustration in the module's resources. None ships; an image added under this name replaces the symbol.
    var illustrationName: String {
        switch self {
        case .welcome: return "OnboardingWelcome"
        case .importing: return "OnboardingImport"
        case .passwords: return "OnboardingPasswords"
        case .agent: return "OnboardingAgent"
        }
    }
}

/// Where the user is in onboarding. Every step can be left for the next one without acting, and Skip Setup ends onboarding from any step.
public struct OnboardingFlow: Equatable, Sendable {
    public private(set) var step: OnboardingStep
    /// Set once onboarding ends, by the last step's Done or by Skip Setup.
    public private(set) var isFinished = false

    public init(step: OnboardingStep = .welcome) {
        self.step = step
    }

    public var isFirstStep: Bool { step == OnboardingStep.allCases.first }
    public var isLastStep: Bool { step == OnboardingStep.allCases.last }

    /// The next step, or the end after the last one.
    public mutating func goForward() {
        guard !isFinished else { return }
        guard let next = OnboardingStep(rawValue: step.rawValue + 1) else {
            isFinished = true
            return
        }
        step = next
    }

    /// The step before, if any.
    public mutating func goBack() {
        guard !isFinished, let previous = OnboardingStep(rawValue: step.rawValue - 1) else { return }
        step = previous
    }

    /// Skip Setup: ends onboarding from any step.
    public mutating func skipRest() {
        isFinished = true
    }
}

/// Whether onboarding shows at launch, kept in Arch's defaults. It shows once, for a new profile; a profile that already had a saved session when the flag was first read is marked as shown without showing it, so updating Arch does not show it to an existing user. Help ▸ Welcome to Arch shows it again at any time.
public struct OnboardingRecord {
    static let shownKey = "ARCHOnboardingShown"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Whether to show onboarding at this launch, given whether the profile had a saved session before the session started. Either answer marks it as shown, so it never shows at a later launch.
    public func showsAtLaunch(hadSavedSession: Bool) -> Bool {
        guard !defaults.bool(forKey: Self.shownKey) else { return false }
        defaults.set(true, forKey: Self.shownKey)
        return !hadSavedSession
    }
}

/// The repository's pages that the welcome step links to.
public enum OnboardingLinks {
    /// The repository, where the user can star Arch.
    public static let repository = URL(string: "https://github.com/taeyoon0137/arch-browser")!
    /// The repository's issues, where the user reports a problem or asks for a feature.
    public static let issues = repository.appendingPathComponent("issues")
}

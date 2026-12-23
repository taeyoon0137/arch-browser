// Sound effects: short macOS system sounds for moments the user should notice (docs/features.md, row 42).
// Arch ships no audio files of its own. Settings ▸ General turns them off, and so does the system's "Play user interface sound effects", whose undocumented preference key Arch reads behind `flags://` (Private APIs).
import AppKit
import ARCHPrivateAPI

public enum SoundEffects {
    /// Settings ▸ General ▸ Play sound effects.
    public static let defaultsKey = "ARCHSoundEffects"
    /// On, since the sounds play only for moments the user does not see (`AgentSounds`) and the system's setting turns them off as it does other apps' interface sounds.
    public static let enabledByDefault = true
    /// System Settings' "Play user interface sound effects", which the global domain keeps; an absent key leaves it on. The key is undocumented, so Arch reads it only while `flags://` allows `featureID`.
    static let systemInterfaceSoundsKey = "com.apple.sound.uiaudio.enabled"
    static let apiID = "macOS.uiSoundEffectsPreference"
    static let featureID = "soundEffectsFollowSystem"

    /// Whether Arch's setting is on and, when `followsSystem`, the system's interface sounds are too. `UserDefaults.standard` reads the global domain too.
    public static func areEnabled(_ defaults: UserDefaults = .standard, followsSystem: Bool) -> Bool {
        guard (defaults.object(forKey: defaultsKey) as? NSNumber)?.boolValue ?? enabledByDefault else { return false }
        guard followsSystem else { return true }
        return (defaults.object(forKey: systemInterfaceSoundsKey) as? NSNumber)?.boolValue ?? true
    }

    /// Whether sound effects play now: Arch's setting alone where a flag is off or the key reads as something other than a switch, and with the system's setting where the flags allow it.
    @MainActor public static func areEnabled() -> Bool {
        areEnabled(.standard, followsSystem: followsSystem())
    }

    @MainActor static func register() {
        let flags = PrivateAPIFlags.shared
        flags.register(PrivateAPI(id: apiID, name: "Global preference com.apple.sound.uiaudio.enabled", framework: "macOS preferences") {
            // The key is absent until the user changes the setting; otherwise it holds a switch.
            let value = CFPreferencesCopyAppValue(systemInterfaceSoundsKey as CFString, kCFPreferencesAnyApplication)
            return value == nil || value is NSNumber
        })
        flags.register(PrivateAPIFeature(id: featureID, name: "Sound effects follow Play user interface sound effects", apiIDs: [apiID], area: .media))
    }

    /// Whether the system's Play user interface sound effects counts: while `flags://` allows the undocumented key.
    @MainActor public static func followsSystem() -> Bool {
        register()
        return PrivateAPIFlags.shared.allows(featureID)
    }

    /// Whether this process runs tests, as `LoginKeychainGuard.isTestProcess` tells: no test plays a real sound, since `NSSound.play` can wait on a run loop the test never turns.
    static let isTestProcess: Bool = {
        let process = ProcessInfo.processInfo
        let environment = process.environment
        return environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil || NSClassFromString("XCTestCase") != nil
            || ["xctest", "swiftpm-testing-helper"].contains(process.processName)
    }()

    /// Where sounds start. `NSSound.play` waits for the Mac's audio system, which can take minutes, so it never runs on the main thread.
    private static let queue = DispatchQueue(label: "ARCHSoundEffects", qos: .userInitiated)
    /// How late a sound may start. One that waited behind a stuck sound would come after its moment.
    private static let longestDelay: Duration = .seconds(2)

    /// Plays the sound file at `url`, or the system sound `name` without a file or when it does not play, at `volume`, from 0 to 1, when sound effects are on. A copy lets the same sound play again before the last one ends.
    @MainActor public static func play(_ name: NSSound.Name, preferring url: URL? = nil, volume: Float) {
        guard !isTestProcess, areEnabled() else { return }
        let asked = ContinuousClock.now
        queue.async {
            guard asked.duration(to: .now) < longestDelay else { return }
            if let url, let sound = NSSound(contentsOf: url, byReference: true) {
                sound.volume = volume
                if sound.play() { return }
            }
            guard let sound = NSSound(named: name)?.copy() as? NSSound else { return }
            sound.volume = volume
            sound.play()
        }
    }
}

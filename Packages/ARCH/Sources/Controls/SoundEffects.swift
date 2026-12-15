// Sound effects: short macOS system sounds for moments the user should notice (docs/features.md, row 42).
// Arch ships no audio files of its own. Settings ▸ General turns them off, and so does the system's "Play user interface sound effects".
import AppKit

public enum SoundEffects {
    /// Settings ▸ General ▸ Play sound effects.
    public static let defaultsKey = "ARCHSoundEffects"
    /// On, since the sounds play only for moments the user does not see (`AgentSounds`) and the system's setting turns them off as it does other apps' interface sounds.
    public static let enabledByDefault = true
    /// System Settings' "Play user interface sound effects", which the global domain keeps; an absent key leaves it on.
    static let systemInterfaceSoundsKey = "com.apple.sound.uiaudio.enabled"

    /// Whether both Arch's setting and the system's interface sounds are on. `UserDefaults.standard` reads the global domain too.
    public static func areEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        guard (defaults.object(forKey: defaultsKey) as? NSNumber)?.boolValue ?? enabledByDefault else { return false }
        return (defaults.object(forKey: systemInterfaceSoundsKey) as? NSNumber)?.boolValue ?? true
    }

    /// Whether this process runs tests, as `LoginKeychainGuard.isTestProcess` tells: no test plays a real sound, since `NSSound.play` can wait on a run loop the test never turns.
    static let isTestProcess: Bool = {
        let process = ProcessInfo.processInfo
        let environment = process.environment
        return environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil || NSClassFromString("XCTestCase") != nil
            || ["xctest", "swiftpm-testing-helper"].contains(process.processName)
    }()

    /// Plays a system sound by name at `volume`, from 0 to 1, when sound effects are on. A copy lets the same sound play again before the last one ends.
    @MainActor public static func play(_ name: NSSound.Name, volume: Float) {
        guard !isTestProcess, areEnabled(), let sound = NSSound(named: name)?.copy() as? NSSound else { return }
        sound.volume = volume
        sound.play()
    }

    /// Plays a sound file at `volume` when sound effects are on, as `play(_:volume:)` plays a named one. False when the file does not open as a sound, so the caller can play another.
    @MainActor @discardableResult
    public static func play(contentsOf url: URL, volume: Float) -> Bool {
        guard !isTestProcess, areEnabled() else { return true }
        guard let sound = NSSound(contentsOf: url, byReference: true) else { return false }
        sound.volume = volume
        return sound.play()
    }
}

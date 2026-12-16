// The sound effect for each moment an agent needs the user's notice (docs/agents.md, Sound effects): its task ended on its own, failed, or waits on a card.
// A turn the user stopped plays nothing. Nothing plays while Arch is active with that session's panel in its key window, and Arch plays the sounds at half volume while it is active elsewhere.
// Notifications for the same moments carry no sound of their own (`AgentAttention`), so a sound plays once.
import AppKit
import ARCHPrivateAPI
import Controls

/// A moment an agent needs the user's notice.
public enum AgentSoundMoment: Equatable, Sendable {
    case finished
    case failed
    case waiting
}

/// A system sound and the volume it plays at.
public struct AgentSoundCue: Equatable {
    public var name: NSSound.Name
    public var volume: Float
}

public enum AgentSounds {
    /// Distinct by pitch and length among the system's sounds: Glass rings highest and longest for a finished task, Funk is lowest for a failure, and Tink is the shortest tick for a card that waits.
    static func name(for moment: AgentSoundMoment) -> NSSound.Name {
        switch moment {
        case .finished: return "Glass"
        case .failed: return "Funk"
        case .waiting: return "Tink"
        }
    }

    /// The cue for `moment`: none while the user looks at the session, half volume while Arch is active elsewhere, and full volume while it is in the background.
    static func cue(for moment: AgentSoundMoment, appIsActive: Bool, viewsOwner: Bool) -> AgentSoundCue? {
        if appIsActive && viewsOwner { return nil }
        return AgentSoundCue(name: name(for: moment), volume: appIsActive ? 0.5 : 1)
    }

    /// Whether the key window shows the owner's session panel; the browser sets it, and without a browser no session counts as seen.
    @MainActor public static var viewsOwner: (UUID) -> Bool = { _ in false }

    /// Plays the cue for `moment` of `ownerID` when sound effects are on. A finished turn is a reply that arrived, so it plays the tone macOS plays for a received message where the flags allow it, and Glass otherwise.
    @MainActor static func play(_ moment: AgentSoundMoment, ownerID: UUID) {
        guard let cue = cue(for: moment, appIsActive: NSApp?.isActive ?? false, viewsOwner: viewsOwner(ownerID)) else { return }
        if moment == .finished, let tone = ReceivedMessageTone.url(), SoundEffects.play(contentsOf: tone, volume: cue.volume) { return }
        SoundEffects.play(cue.name, volume: cue.volume)
    }
}

/// The tone macOS plays for a received message, which lies in a private framework's resources, so a reply sounds as a message does. Behind `flags://` (Private APIs); where the file is missing or a flag is off, the public Glass plays instead.
enum ReceivedMessageTone {
    static let apiID = "toneLibrary.receivedMessage"
    static let featureID = "agentReplyMessageTone"
    static let path = "/System/Library/PrivateFrameworks/ToneLibrary.framework/Versions/A/Resources/AlertTones/ReceivedMessage.caf"

    @MainActor static func register() {
        let flags = PrivateAPIFlags.shared
        flags.register(PrivateAPI(id: apiID, name: "ToneLibrary AlertTones/ReceivedMessage.caf", framework: "ToneLibrary") {
            FileManager.default.isReadableFile(atPath: path)
        })
        flags.register(PrivateAPIFeature(id: featureID, name: "Received-message tone for agent replies", apiIDs: [apiID], area: .agents))
    }

    /// The tone's file while the flags allow it and it is on this Mac, else nil.
    @MainActor static func url() -> URL? {
        register()
        guard PrivateAPIFlags.shared.allows(featureID) else { return nil }
        return URL(fileURLWithPath: path)
    }
}

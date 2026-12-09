// The trackpad's feel when the user opens or closes something: a page bar that grows under the pointer or opens on a click, and a sidebar folder that expands or collapses. Call it only from the user's own pointer or click, never from a timer, a restore, or an animation.
import AppKit

public enum ArchHaptics {
    /// One generic tap, which AppKit keeps for feedback that is not an alignment or a pressure level, timed with the next drawing pass so it lands with the change on screen. A trackpad that the user is not touching, or a Mac without Force Touch, plays nothing.
    @MainActor public static func disclose() {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .drawCompleted)
    }
}

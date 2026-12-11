// A tab's sound state, kept apart from the tab so that a page whose sound starts and stops many times a second, as a call does, redraws only the views that show its sound and never the row around them, whose context menu would otherwise be rebuilt and close its open submenu.
import Combine
import Foundation

@MainActor public final class TabAudio: ObservableObject {
    /// How long the speaker stays on a row after the page goes quiet, so short pauses in speech do not make it blink.
    let quietHold: Duration

    /// Whether the page plays sound now, for the logic that keeps a tab loaded or picks the tab for Now Playing.
    @Published public private(set) var isAudible = false
    /// Output muting belongs to this tab's engine page, without changing site media settings.
    @Published public private(set) var isMuted = false
    /// Whether the page holds a call's audio: it uses the camera or the microphone, so its sound can come back at any moment.
    @Published public private(set) var holdsAudio = false
    /// Whether the speaker shows: at once when sound starts, throughout a call, and until the page has been quiet for `quietHold`.
    @Published public private(set) var showsSound = false
    private var quietTask: Task<Void, Never>?

    init(quietHold: Duration = .seconds(3)) {
        self.quietHold = quietHold
    }

    func update(isAudible: Bool, isMuted: Bool, holdsAudio: Bool = false) {
        if self.isMuted != isMuted { self.isMuted = isMuted }
        if self.isAudible != isAudible { self.isAudible = isAudible }
        if self.holdsAudio != holdsAudio { self.holdsAudio = holdsAudio }
        if isAudible || isMuted || holdsAudio {
            quietTask?.cancel()
            quietTask = nil
            if !showsSound { showsSound = true }
        } else if showsSound, quietTask == nil {
            let hold = quietHold
            quietTask = Task { [weak self] in
                try? await Task.sleep(for: hold)
                guard let self, !Task.isCancelled else { return }
                self.quietTask = nil
                if !self.isAudible && !self.isMuted && !self.holdsAudio { self.showsSound = false }
            }
        }
    }
}

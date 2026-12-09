// What wakes a watch's check (docs/agents.md, Watches): the page's own reports of a change of its text, and the host's reports of a change of the tab, instead of a check every interval.
// `armChangesSource` runs in the main frame's document in the world `arch.agent.changes` and keeps a `MutationObserver` there while a watch lasts. It is the one state the agents keep in a page besides the target check (agent decision 13); on Chromium without isolated worlds the page could reach it, and could at most send extra reports or end its own reports, after which the tab's address, load, and title changes still wake the watch.
import ARCHEngine
import Combine
import Foundation

extension AgentPageScripts {
    /// The world of the change reports, apart from the page script's, so that the tab tells them from the page script's replies.
    public static let changesWorld = "arch.agent.changes"

    /// Arms the change reports in the main frame's current document, once per document: a `MutationObserver` on the document and on each same-origin frame's document follows added and removed nodes, text, and the attributes that show or hide content, and sends `"changed"` through the channel 200 milliseconds after the first change of a burst, so that a busy page sends at most five reports a second. A frame's load, which replaces its document without a change in this one, reports too. Answers `"armed"`.
    public static let armChangesSource = #"""
    (channel) => {
      "use strict";
      const KEY = "__archAgentPageChanges";
      if (Object.getOwnPropertyDescriptor(globalThis, KEY)) return "armed";
      const SETTLE = 200;
      const OPTIONS = { subtree: true, childList: true, characterData: true, attributes: true,
        attributeFilter: ["class", "style", "hidden", "open", "aria-hidden", "inert"] };
      const observed = new WeakSet();
      let timer = 0;
      const observer = new MutationObserver(() => changed());
      const watchFrames = (doc) => {
        let frames = [];
        try { frames = doc.querySelectorAll("iframe, frame"); } catch (error) { return; }
        for (const frame of frames) {
          let inner = null;
          try { inner = frame.contentDocument; } catch (error) { inner = null; }
          if (inner) watch(inner);
        }
      };
      const watch = (doc) => {
        if (!doc || observed.has(doc)) return;
        observed.add(doc);
        try { observer.observe(doc, OPTIONS); } catch (error) { return; }
        watchFrames(doc);
      };
      const report = () => {
        timer = 0;
        // Frames added or loaded since the last report join the observer.
        watchFrames(document);
        try { channel.send("changed").catch(() => {}); } catch (error) {}
      };
      function changed() {
        if (!timer) timer = setTimeout(report, SETTLE);
      }
      // A frame's load event reaches the document in its capture phase, not the window.
      const loaded = (event) => {
        const name = event.target && event.target.localName;
        if (name === "iframe" || name === "frame") changed();
      };
      document.addEventListener("load", loaded, true);
      watch(document);
      const disarm = () => {
        observer.disconnect();
        clearTimeout(timer);
        timer = 0;
        document.removeEventListener("load", loaded, true);
        delete globalThis[KEY];
      };
      Object.defineProperty(globalThis, KEY, { configurable: true, value: Object.freeze({ disarm }) });
      return "armed";
    }
    """#

    /// Ends the change reports in the main frame's current document. Answers `"disarmed"`.
    public static let disarmChangesSource = #"() => { const reports = globalThis.__archAgentPageChanges; if (reports) reports.disarm(); return "disarmed"; }"#
}

/// Wakes one watch's check: the host's reports that the tab's page may have changed (`AgentBrowserHost.observePage(of:_:)`), a failed check's retry, and what the owner adds, such as Hand Back after a take-over.
/// Wakes that come while a check settles or runs collapse into one more check, so a page that changes often is read at most once per check.
@MainActor final class AgentPageSignal {
    /// How long a check waits after a wake for the rest of a burst of changes, as while a page loads.
    static let settle: Duration = .milliseconds(150)
    /// The least time from one check's start to the next, so that a page that keeps changing, as one that animates, is read about once a second and an idle page's first change is read at once.
    static let spacing: Duration = .seconds(1)

    let wakes: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    private var subscriptions: [AnyCancellable] = []
    private var retry: Task<Void, Never>?
    private var lastCheck: ContinuousClock.Instant?

    init(host: any AgentBrowserHost, tabID: UUID) {
        (wakes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        subscriptions.append(host.observePage(of: tabID) { [weak self] in self?.wake() })
    }

    func wake() {
        continuation.yield()
    }

    /// Wakes the check once after `delay`, for a check that failed for a moment and that no change of the page may wake, as while the page shows a dialog and answers no read. A later call replaces an earlier one.
    func wake(after delay: Duration) {
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.wake()
        }
    }

    /// Waits for a burst of changes to settle and for `spacing` since the previous check's start, then counts this check as started.
    func settleBeforeCheck() async {
        var wait = Self.settle
        if let lastCheck { wait = max(wait, Self.spacing - (ContinuousClock.now - lastCheck)) }
        try? await Task.sleep(for: wait)
        lastCheck = .now
    }

    /// Wakes the check for each value of `publisher` that `wakes` accepts, on the main actor.
    func follow<P: Publisher>(_ publisher: P, when wakes: @escaping @MainActor (P.Output) -> Bool) where P.Failure == Never {
        subscriptions.append(publisher.receive(on: DispatchQueue.main).sink { [weak self] value in
            MainActor.assumeIsolated {
                guard let self, wakes(value) else { return }
                self.wake()
            }
        })
    }

    /// Ends the reports and the retry; the check's loop then ends.
    func end() {
        subscriptions.forEach { $0.cancel() }
        subscriptions = []
        retry?.cancel()
        retry = nil
        continuation.finish()
    }
}

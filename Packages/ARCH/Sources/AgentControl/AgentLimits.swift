// The sizes and waits every client of the tool host meets (docs/agents.md, Tools ▸ Limits): how much one result carries, with an offset or a narrower call for the rest, and how long one call waits. None of them stops an agent's work: no count of tabs, calls, actions, or watches does. The tool catalog's schemas carry the per-call ones, so that a client sees them before it calls.
import Foundation

/// Limits shared by agent tools, sessions, approvals, and event streams.
public enum AgentLimits {
    /// A snapshot's characters when the call names no `max_chars`, and the most a call may ask for. A cut lands on an element boundary.
    public static let snapshotDefaultCharacters = 16_000
    public static let snapshotMaximumCharacters = 40_000
    /// `read_text`'s characters per call, from a read of the page's text of at most `readTextMaximumCharacters`.
    public static let readTextCharactersPerCall = 20_000
    /// How often an in-app session's watch on a tab (`watch_tab`) checks its tab, in seconds.
    public static let watchDefaultIntervalSeconds = 15
    /// The fewest minutes and the most days between two runs of a scheduled ping that repeats (`schedule_ping`).
    public static let pingMinimumIntervalMinutes = 5
    public static let pingMaximumIntervalDays = 365
    /// The default command timeout, which a call may replace with any positive whole number of seconds, and the output retained per command.
    public static let commandDefaultSeconds = 60
    public static let commandOutputBytes = 1 << 20
    /// A single UTF-8 field value, excluding the line ending a producer may append.
    public static let inputBytes = 4096
    public static let readTextMaximumCharacters = 400_000
    /// The text of any one result, in bytes (48 KB).
    public static let resultTextBytes = 48 * 1024
    /// A name a page gives in a result, such as its title, a link's scheme, or a download's file name, in characters; a longer one is cut and ends with an ellipsis.
    public static let pageNameCharacters = 300
    /// The most of a step's text, such as a file to write, that its card lays out, in characters; a longer one would hold up the window, so the card says that it shows only the first part.
    public static let cardTextCharacters = 100_000

    /// A screenshot's longest side in pixels, its JPEG quality, and its size in bytes (1 MB). A full page taller than `screenshotFullPageCSSHeight` CSS pixels is cut there.
    public static let screenshotLongestSide = 1_568
    public static let screenshotJPEGQuality = 0.8
    public static let screenshotBytes = 1024 * 1024
    public static let screenshotFullPageCSSHeight = 8_000

    /// The default wait for page loads and tools with an optional caller-selected timeout.
    public static let toolWaitSeconds = 30
    /// `search_history`'s results per call.
    public static let historyResults = 20

    /// How long an in-app session's approval stays open, how long the outside clients' cards and the grant and hook sheets stay open, and how soon an outside call that waits for the user answers, with `approvalPending` if the user has not: each the user's choice in Settings ▸ AI ▸ Agent Tasks and Settings ▸ Automation ▸ Other Programs among these, with its default.
    public static let inAppApprovalMinuteChoices = [5, 10, 30, 60]
    public static let inAppApprovalMinutes = 10
    public static let outsideApprovalMinuteChoices = [2, 5, 10, 30, 60]
    public static let outsideApprovalDefaultMinutes = 5
    public static let callAnswerSecondChoices = [15, 30, 45, 60, 120]
    public static let callAnswerSeconds = 45
    /// How long an in-app session's CLI waits for Arch's tool server to start, the user's choice among these with its default.
    public static let toolServerStartSecondChoices = [20, 60, 120]
    public static let toolServerStartSeconds = 20

    /// The events one `watch_events` call returns. Grant replay buffers, connection queues, and subscriptions have no count limit.
    public static let watchEventsPerCall = 100
}

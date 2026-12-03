// The first message of an in-app session (agent decision 12): a short preamble with the handles of the tabs the user attached, then the user's words. Session facts never go into the CLI's arguments, and the preamble names no title, address, or page text: the agent reads those through its tools, whose results Arch checks against the site exclusions and marks as untrusted.
import Foundation

/// Builds the first message of an in-app session.
enum AgentSessionPreamble {
    static func firstMessage(_ words: String, attachedTabHandles: [String]) -> String {
        let tabs: String
        switch attachedTabHandles.count {
        case 0: tabs = "The user attached no tab."
        case 1: tabs = "The user attached the tab \(attachedTabHandles[0]), which list_tabs with scope shared lists."
        default: tabs = "The user attached the tabs \(attachedTabHandles.joined(separator: ", ")), which list_tabs with scope shared lists."
        }
        return """
            <arch-session>
            This message starts a session in Arch. \(tabs) Call session_info first for the session context and any reader excerpt the user shared.
            </arch-session>

            \(words)
            """
    }

    /// The line before a user's message that names the tab selected in their window when they sent it. It names the handle alone, as the preamble does.
    static func viewedTab(_ handle: String) -> String {
        "<arch-context>The user is looking at the tab \(handle) as they send this; list_tabs with scope all lists it.</arch-context>\n\n"
    }
}

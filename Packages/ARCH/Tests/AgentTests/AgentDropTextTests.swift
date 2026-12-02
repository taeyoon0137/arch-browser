// The text a drop on the agent's fields appends (docs/agents.md, The agent panel): paths one per line and quoted when they have a space, addresses, text, and the separator before them.
import Foundation
import Testing
@testable import Agent

@Suite struct AgentDropTextTests {
    @Test func pathsOnePerLineQuotedWithSpaces() {
        let items: [AgentDropItem] = [.file(URL(fileURLWithPath: "/Users/a/notes.txt")), .file(URL(fileURLWithPath: "/Users/a/My Folder", isDirectory: true))]
        #expect(AgentDropText.draft("", appending: items) == "/Users/a/notes.txt\n'/Users/a/My Folder'")
        #expect(AgentDropText.draft("Read", appending: items) == "Read\n/Users/a/notes.txt\n'/Users/a/My Folder'")
    }

    @Test func singleQuoteInsideQuotedPath() {
        #expect(AgentDropText.path(URL(fileURLWithPath: "/tmp/it's here")) == "'/tmp/it'\\''s here'")
    }

    @Test func linksAndTextFollowASpace() {
        let link = URL(string: "https://example.org/a?b=1")!
        #expect(AgentDropText.draft("Open", appending: [.link(link)]) == "Open https://example.org/a?b=1")
        #expect(AgentDropText.draft("Summarize ", appending: [.text("this part")]) == "Summarize this part")
        #expect(AgentDropText.draft("Line\n", appending: [.file(URL(fileURLWithPath: "/tmp/x.png"))]) == "Line\n/tmp/x.png")
    }

    @Test func nothingUsableKeepsTheDraft() {
        #expect(AgentDropText.draft("Keep", appending: []) == "Keep")
        #expect(AgentDropText.draft("Keep", appending: [.text("")]) == "Keep")
    }
}

// The agent panel's texts and the result a step keeps (docs/agents.md, The agent panel): a bounded copy of a step's result for display, a step the user's Take Over cut off, readable names for every tool, tabs named by title or site instead of handles, and the policy's sentences in the catalog.
import AgentControl
import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct PanelInteractionTests {
    @Test func aStepKeepsItsResultTextWithinTheLimit() {
        let step = AgentStepText.step(for: AgentToolCall(name: "run_command"), result: AgentToolResult(status: .ok, text: "exit 0\nhello"), tabHandle: nil, tabID: nil, hostStep: "Ran a command")
        #expect(step.resultText == "exit 0\nhello")
        #expect(AgentStepText.shownResult("") == nil)
        // Three bytes a character: the copy ends at a whole character within the limit, with an ellipsis.
        let long = String(repeating: "가", count: AgentStepText.resultLimit)
        let kept = try! #require(AgentStepText.shownResult(long))
        #expect(kept.hasSuffix("\u{2026}"))
        #expect(kept.dropLast().utf8.count <= AgentStepText.resultLimit && kept.dropLast().utf8.count > AgentStepText.resultLimit - 3)
    }

    @Test func aStepCutOffByTakeOverSaysYouTookOver() {
        let read = AgentToolCall(name: "read_text")
        let tookOver = AgentToolResult(status: .refused, code: "stopped", text: "The user took over while this call was running. Request the step again when the user hands the session back.")
        #expect(AgentStepText.sentence(for: read, result: tookOver, localizes: false) == "Read the page text: you took over")
        let chose = AgentToolResult(status: .denied, text: "The user chose to do this step in t1 in Arch. Wait, then take a new snapshot.")
        #expect(AgentStepText.sentence(for: AgentToolCall(name: "click"), result: chose, hostStep: "Click \u{201C}Next\u{201D}", localizes: false) == "Click \u{201C}Next\u{201D}: you took over")
        // A turn that ended, or a rule, still reads as before.
        let ended = AgentToolResult(status: .refused, code: "stopped", text: "The turn this call belonged to ended, so Arch did not run it.")
        #expect(AgentStepText.sentence(for: read, result: ended, localizes: false) == "Read the page text: stopped with the turn")
        #expect(AgentStepText.sentence(for: read, result: AgentToolResult(status: .refused, code: "P17", text: "x"), localizes: false) == "Read the page text: refused by an Arch rule")
    }

    @Test func listTabsNamesItsScope() {
        let ok = AgentToolResult(status: .ok, text: "")
        #expect(AgentStepText.sentence(for: AgentToolCall(name: "list_tabs"), result: ok, localizes: false) == "Listed the agent tabs")
        #expect(AgentStepText.sentence(for: AgentToolCall(name: "list_tabs", arguments: ["scope": "shared"]), result: ok, localizes: false) == "Listed the tabs you shared")
        #expect(AgentStepText.sentence(for: AgentToolCall(name: "list_tabs", arguments: ["scope": "all"]), result: ok, localizes: false) == "Listed the tabs in reach")
    }

    @Test func everyToolReadsAsWordsNotItsIdentifier() {
        let failed = AgentToolResult(status: .error, text: "x")
        #expect(AgentStepText.sentence(for: AgentToolCall(name: "run_command"), result: failed, localizes: false) == "Requested a command run: failed")
        let names = AgentToolCatalog.tools.map(\.name) + ["rename_tab", "watch_events", "propose_hook"]
        for name in names where name != AgentStage.tool {
            let sentence = AgentStepText.sentence(for: AgentToolCall(name: name), result: failed, localizes: false)
            #expect(!sentence.contains("_"), "\(name): \(sentence)")
            #expect(sentence != "Unrecognized tool", "\(name)")
        }
    }

    @Test func cardsNameTheTabByTitleOrSite() {
        let tab = AgentTabInfo(id: UUID(), spaceID: nil, title: "Inbox", url: URL(string: "https://Mail.example.org/u/0"), isLoading: false, engine: .webKit)
        #expect(AgentCardText.naming("Open an address in t3", handle: "t3", tab: tab) == "Open an address in \u{201C}Inbox\u{201D}")
        // A Korean particle may follow the handle; a longer word, a file name, and quoted page text keep it.
        #expect(AgentCardText.naming("t3에서 주소 열기", handle: "t3", tab: tab) == "\u{201C}Inbox\u{201D}에서 주소 열기")
        #expect(AgentCardText.naming("Download \u{201C}t3\u{201D} in t3", handle: "t3", tab: tab) == "Download \u{201C}t3\u{201D} in \u{201C}Inbox\u{201D}")
        #expect(AgentCardText.naming("Open t31 and t3.zip", handle: "t3", tab: tab) == "Open t31 and t3.zip")
        var untitled = tab
        untitled.title = " "
        #expect(AgentCardText.naming("Open an address in t3", handle: "t3", tab: untitled) == "Open an address in mail.example.org")
        #expect(AgentCardText.naming("Open an address in t3", handle: "t3", tab: nil) == "Open an address in t3")
        var long = tab
        long.title = String(repeating: "a", count: 80)
        #expect(AgentCardText.tabTitle(long) == "\u{201C}" + String(repeating: "a", count: AgentCardText.titleLimit - 1) + "\u{2026}\u{201D}")
    }

    /// The card shows the policy's sentences in the language Arch runs in, so each current sentence has a Korean entry; a reworded sentence shows in English until it gets one.
    @Test func policySentencesHaveKoreanEntries() throws {
        let catalog = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Agent/Resources/Localizable.xcstrings").standardized
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        let sentences = AgentPolicy.table.map(\.sentence) + [AgentPolicy.secretWarning]
        for sentence in sentences {
            let korean = (strings[sentence]?["localizations"] as? [String: Any])?["ko"]
            #expect(korean != nil, "\(sentence)")
        }
        #expect(AgentCardText.policy("A sentence the catalog does not have.") == "A sentence the catalog does not have.")
    }

    /// The composer shows why a session could not start, so each of those messages has a Korean entry.
    @Test func sessionStartProblemsHaveKoreanEntries() throws {
        let catalog = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Agent/Resources/Localizable.xcstrings").standardized
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        for key in ["Arch cannot record the Agents Persona until it reads its agent settings.", "The Agents Persona has no space.", "The session's space was deleted.",
                    "The session ticket could not be created.", "The session's skills could not be written: %@"] {
            #expect((strings[key]?["localizations"] as? [String: Any])?["ko"] != nil, "\(key)")
        }
    }
}

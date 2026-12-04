// How the helper's renderer keeps a browser's page scripts current for its next documents. Running them needs the engine and the app, so these read the helper's source: a reload committed in a new frame made CEF create another browser object from the extra info of the browser's creation, and its first document ran those older scripts, which left the agents' network rules out of a reloaded Chromium page.
import Foundation
import Testing

@Suite struct ChromiumPageScriptHelperTests {
    private func helperSource() throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Sources/CEFBridge/CEFBridgeHelper.mm"), encoding: .utf8)
    }

    /// The text of the source from `start` up to `end`.
    private func section(_ source: String, from start: String, to end: String) throws -> Substring {
        let lower = try #require(source.range(of: start))
        let upper = try #require(source.range(of: end, range: lower.upperBound..<source.endIndex))
        return source[lower.lowerBound..<upper.lowerBound]
    }

    @Test func aNewObjectOfABrowserTakesTheScriptsOfTheOneItReplaces() throws {
        let created = try section(helperSource(), from: "void OnBrowserCreated(", to: "void OnBrowserDestroyed(")
        let current = try #require(created.range(of: "GetIdentifier() == browser->GetIdentifier()"))
        let extraInfo = try #require(created.range(of: "extra_info->GetList(kPageScriptsKey)"))
        // The current scripts come first; the extra info only for the browser's first object in the process.
        #expect(current.lowerBound < extraInfo.lowerBound)
        #expect(created.contains("current->scripts"))
    }

    @Test func anUpdateReachesEveryObjectOfTheBrowser() throws {
        let set = try section(helperSource(), from: "void SetPageScripts(", to: "void RunMissedPageScripts(")
        #expect(set.contains("entry.browser->GetIdentifier() == browser->GetIdentifier()"))
        #expect(set.contains("entry.fromCreation = false"))
        #expect(!set.contains("return;"))
    }

    @Test func aDocumentThatStartedWithTheExtraInfoRunsTheScriptsItMissed() throws {
        let source = try helperSource()
        let update = try section(source, from: "if (message->GetName() == kPageScriptsUpdate) {", to: "return true;")
        let missed = try #require(update.range(of: "RunMissedPageScripts(frame, scripts)"))
        let set = try #require(update.range(of: "SetPageScripts(browser"))
        #expect(missed.lowerBound < set.lowerBound)
        let run = try section(source, from: "void RunPageScripts(", to: "void RunPageScript(")
        #expect(run.contains("if (found->fromCreation)"))
        #expect(run.contains("creationDocuments_.push_back"))
        let runMissed = try section(source, from: "void RunMissedPageScripts(", to: "void RunPageScripts(")
        #expect(runMissed.contains("std::find(ran.begin(), ran.end(), script) == ran.end()"))
        #expect(runMissed.contains("creationDocuments_.erase(document)"))
        let released = try section(source, from: "void OnContextReleased(", to: "bool OnProcessMessageReceived(")
        #expect(released.contains("creationDocuments_"))
    }
}

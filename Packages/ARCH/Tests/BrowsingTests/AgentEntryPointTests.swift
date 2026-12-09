// The entry points that start an in-app agent session (docs/agents.md, In the browser ▸ Starting a session): the window's place, named "Persona / Space", with its selected tab unless a covered page hides it; the palette's Ask Agent row, offered for two or more words while a model can run a session and starting one with its tab attached on any site, a local file included, and with none when the tab shows no page; the question that Continue as Agent Task takes from the page reader and the question popover; and where an outside call's card shows: on its tab's page or over the window it opened in, never in the agent panel.
import Agent
import AI
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@MainActor @Suite struct AgentEntryPointTests {
    private static let page = URL(string: "https://example.com/plans")!

    @Test func askAgentNeedsTwoWordsOrMore() {
        #expect(Self.offer(text: "", canRunSession: true) == nil)
        #expect(Self.offer(text: "compare", canRunSession: true) == nil)
        #expect(Self.offer(text: "   compare \n", canRunSession: true) == nil)
        #expect(Self.offer(text: "https://example.com/plans", canRunSession: true) == nil)
        #expect(Self.offer(text: "compare plans", canRunSession: true)?.task == "compare plans")
        // The task is the text without the white space around it; white space inside it stays as typed.
        let offer = Self.offer(text: "  compare these\ttwo plans \n", canRunSession: true)
        #expect(offer?.task == "compare these\ttwo plans")
        #expect(Self.offer(text: "compare these two plans", canRunSession: true)?.title == "Ask Agent: \u{201C}compare these two plans\u{201D}")
    }

    @Test func askAgentNeedsAModelThatCanRunASession() {
        #expect(Self.offer(text: "compare these two plans", canRunSession: false) == nil)
    }

    @Test func aNewTaskKeepsItsTabAsADetachedCandidateAndDismissesCoveringSurfaces() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchAgentEntry-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let browser = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(browser.spaces.first)
        let window = BrowserWindowModel(session: browser, record: .init(id: UUID(), frame: nil, currentSpaceID: space.id,
                                                                      selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let tab = browser.openTab(url: Self.page, in: space.id, select: false)
        _ = browser.openTab(url: Self.page.appendingPathComponent("other"), in: space.id, select: false)
        window.selectTab(tab.id)
        window.isLibraryVisible = true
        window.showsAgentConversations = true
        window.showCommandPalette(.editCurrent)
        window.showTabSwitcher(backward: false)
        let outsideClient = UUID()
        window.showClientPanel(outsideClient)
        #expect(window.agentPanel == .client(outsideClient) && window.isLibraryVisible)
        #expect(window.commandPaletteMode == .editCurrent && window.isTabSwitcherVisible)
        window.showAgentComposer(text: "Compare the reviewed sources")
        guard case .composer(let draft) = window.agentPanel else { Issue.record("Expected a new task draft"); return }
        #expect(!window.isLibraryVisible && !window.showsAgentConversations && window.commandPaletteMode == nil && !window.isTabSwitcherVisible)
        #expect(window.selectedTab === tab)
        #expect(!draft.attachesTab && draft.tab?.id == tab.id && draft.tab?.documentID == tab.documentID)

        // The explicit history command still opens its sidebar even when it must create the first draft.
        let emptyWindow = BrowserWindowModel(session: browser, record: .init(id: UUID(), frame: nil, currentSpaceID: space.id,
                                                                           selectedTabID: nil, isSidebarVisible: true), kind: .main)
        emptyWindow.toggleAgentConversations()
        #expect(emptyWindow.agentPanel != nil && emptyWindow.showsAgentConversations)
    }

    @Test func theWindowsPlaceNamesThePersonaAndSpaceAndLeavesOutACoveredPage() {
        let work = Persona(name: "Work")
        let research = Space(name: "Research", personaID: work.id)
        let tab = Self.tab(url: Self.page)
        let context = BrowserWindowModel.agentComposerContext(in: research, personas: [Persona(name: "Home"), work], selectedTab: tab, isPageCovered: false, text: "compare plans")
        #expect(context.personaID == work.id)
        #expect(context.spaceID == research.id)
        #expect(context.place == "Work / Research")
        #expect(context.tab == tab)
        #expect(context.text == "compare plans")
        // An internal page or the preview covers the tab's page, so no tab goes with the task.
        #expect(BrowserWindowModel.agentComposerContext(in: research, personas: [work], selectedTab: tab, isPageCovered: true, text: "").tab == nil)
        // A space from before Personas belongs to the default one.
        let old = BrowserWindowModel.agentComposerContext(in: Space(name: "Inbox"), personas: [Persona(id: Persona.defaultID, name: "Default")], selectedTab: nil, isPageCovered: false, text: "")
        #expect(old.personaID == Persona.defaultID)
        #expect(old.place == "Default / Inbox")
    }

    @Test func sidebarAgentDraftBelongsToTheClickedTabAndRemainsEmptyUntilTheUserWrites() throws {
        let persona = Persona(name: "Research")
        let space = Space(name: "Articles", personaID: persona.id)
        var tab = Self.tab(url: Self.page)
        tab.spaceID = space.id
        let context = try #require(BrowserWindowModel.sidebarAgentDraft(for: tab, in: space, personas: [persona]))
        #expect(context.tab == tab && context.spaceID == space.id && context.personaID == persona.id)
        #expect(context.text.isEmpty && context.readerExcerpt == nil)
        var revised = tab
        revised.spaceID = UUID()
        #expect(BrowserWindowModel.sidebarAgentDraft(for: revised, in: space, personas: [persona]) == nil)
        revised = tab
        revised.agentOwnerID = UUID()
        #expect(BrowserWindowModel.sidebarAgentDraft(for: revised, in: space, personas: [persona]) == nil)
        revised = tab
        // An engine's internal page is a page the user shares as any other.
        revised.url = URL(string: "chrome://version")
        #expect(BrowserWindowModel.sidebarAgentDraft(for: revised, in: space, personas: [persona])?.tab == revised)
    }

    @Test func askAgentStartsInTheWindowsPlaceWithItsTabAttached() throws {
        let tab = Self.tab(url: Self.page)
        let context = Self.context(tab: tab)
        let offer = try #require(Self.offer(text: "compare these two plans", canRunSession: true))
        let start = context.sessionStart(task: offer.task, mode: .readOnly)
        #expect(start.task == "compare these two plans")
        #expect(start.personaID == context.personaID)
        #expect(start.spaceID == context.spaceID)
        #expect(start.attachedTabIDs == [tab.id])
        #expect(start.mode == .readOnly)
        // The `agent` route chooses the model, and the tool its effort.
        #expect(start.model == nil)
        #expect(start.effort == nil)
        #expect(!start.usesAgentsPersona)
    }

    @Test func askAgentAttachesAnySiteButNoMissingPage() {
        let page = Self.tab(url: Self.page)
        #expect(Self.context(tab: page).sessionStart(task: "compare these two plans", mode: .askBeforeActing).attachedTabIDs == [page.id])
        #expect(Self.context(tab: Self.tab(url: nil)).sessionStart(task: "compare these two plans", mode: .askBeforeActing).attachedTabIDs.isEmpty)
        #expect(Self.context(tab: nil).sessionStart(task: "compare these two plans", mode: .askBeforeActing).attachedTabIDs.isEmpty)
    }

    @Test func askAgentAttachesALocalFilePage() {
        let tab = Self.tab(url: URL(fileURLWithPath: "/tmp/plans.pdf"))
        let start = Self.context(tab: tab).sessionStart(task: "compare these two plans", mode: .askBeforeActing)
        #expect(start.attachedTabIDs == [tab.id])
    }

    @Test func continueAsAgentTaskTakesTheTypedQuestionOrElseTheLastOneAsked() {
        let summary = PageConversation.Exchange(prompt: "Summarize the page for the user.", title: "Summary", selectionSource: .wholePage)
        let first = PageConversation.Exchange(prompt: "Which plan is cheaper?", title: "Which plan is cheaper?", selectionSource: .current)
        let second = PageConversation.Exchange(prompt: "Does it include support?", title: "Does it include support?", selectionSource: .current)
        #expect(ContinueAsAgentTaskButton.task(draft: "  book the cheaper plan \n", exchanges: [summary, first]) == "book the cheaper plan")
        #expect(ContinueAsAgentTaskButton.task(draft: " ", exchanges: [summary, first, second]) == "Does it include support?")
        // A summary is Arch's own prompt, not the user's question.
        #expect(ContinueAsAgentTaskButton.task(draft: "", exchanges: [first, summary]) == "Which plan is cheaper?")
        #expect(ContinueAsAgentTaskButton.task(draft: "", exchanges: [summary]).isEmpty)
        #expect(ContinueAsAgentTaskButton.task(draft: "", exchanges: []).isEmpty)
    }

    @Test func anOutsideCardShowsOnItsTabsPageOrOverTheCardWindow() {
        let shownTab = UUID(), hiddenTab = UUID(), owner = UUID()
        func card(_ tabID: UUID?) -> AgentApproval {
            AgentApproval(ownerID: owner, clientName: "codex", isOutsideClient: true, kind: .question([]), isSensitive: false, offers: [.cancel("")],
                          action: "The agent asks you a question", tabID: tabID, createdAt: Date(), deadline: Date().addingTimeInterval(60))
        }
        let windowCard = card(nil), elsewhere = card(hiddenTab), onPage = card(shownTab)
        let shownElsewhere: (UUID) -> Bool = { $0 == shownTab }
        // A card about a tab of this window's panes stands on that page, before older cards that stand over the window.
        #expect(AgentOutsideCardLayer.shownCard(in: [windowCard, onPage], paneTabIDs: [shownTab], isShownElsewhere: shownElsewhere, isCardWindow: true)?.id == onPage.id)
        // A card about no tab, or a tab no window shows, stands over the card window only.
        #expect(AgentOutsideCardLayer.shownCard(in: [windowCard], paneTabIDs: [], isShownElsewhere: shownElsewhere, isCardWindow: true)?.id == windowCard.id)
        #expect(AgentOutsideCardLayer.shownCard(in: [elsewhere], paneTabIDs: [], isShownElsewhere: shownElsewhere, isCardWindow: true)?.id == elsewhere.id)
        #expect(AgentOutsideCardLayer.shownCard(in: [windowCard, elsewhere], paneTabIDs: [], isShownElsewhere: shownElsewhere, isCardWindow: false) == nil)
        // Another window that shows the tab holds its card.
        #expect(AgentOutsideCardLayer.shownCard(in: [onPage], paneTabIDs: [], isShownElsewhere: shownElsewhere, isCardWindow: true) == nil)
    }

    @Test func theExcerptOffersOnlyWhatTheReaderShowsForTheSamePage() throws {
        let id = UUID()
        let selection = AISelection(pageURL: Self.page, pageTitle: "Plans", text: "A particular clause")
        var exchange = PageConversation.Exchange(prompt: "Explain this", title: "Explain this", selectionSource: .current)
        let documentID = UUID()
        exchange.selectionDocumentID = documentID
        exchange.replyDocumentID = documentID
        exchange.selection = selection
        exchange.reply = "The reader’s explanation."
        exchange.replySourceURL = Self.page
        exchange.state = .finished(.completed)
        let excerpt = try #require(ContinueAsAgentTaskButton.excerpt(tabID: id, documentID: documentID, url: Self.page, exchange: exchange, selection: nil))
        #expect(excerpt.selection == selection.text)
        #expect(excerpt.reply == exchange.reply)
        #expect(ContinueAsAgentTaskButton.excerpt(tabID: id, documentID: UUID(), url: Self.page, exchange: exchange, selection: nil) == nil)
        #expect(ContinueAsAgentTaskButton.task(draft: "Check the older terms", exchanges: [exchange]) == "Check the older terms")
        let changed = Self.page.appendingPathComponent("other")
        #expect(ContinueAsAgentTaskButton.excerpt(tabID: id, documentID: documentID, url: changed, exchange: exchange, selection: nil) == nil)
        exchange.state = .stopped
        #expect(ContinueAsAgentTaskButton.excerpt(tabID: id, documentID: documentID, url: Self.page, exchange: exchange, selection: nil)?.reply == nil)
        // The popover offers the chosen text even before its first question.
        #expect(ContinueAsAgentTaskButton.excerpt(tabID: id, documentID: documentID, url: Self.page, exchange: nil, selection: selection)?.selection == selection.text)
        #expect(PageAssistant.matchesMenuSelection("One\nTwo", "One  \r\n  Two "))
        #expect(!PageAssistant.matchesMenuSelection("One", "Other"))
    }

    /// Ask Agent in the find bar: only while the open bar's search finds nothing on a page where AI is allowed; its task names the search and, from one word, is long enough for the palette's offer, which attaches the tab.
    @Test func findBarAsksAgentOnlyWhenTheSearchFindsNothing() throws {
        let task = try #require(BrowserWindowModel.findAgentTask(isFindBarVisible: true, numberOfMatches: 0, search: "  refunds ", pageAllowsAI: true))
        #expect(task.contains("refunds") && task != "refunds")
        #expect(BrowserWindowModel.findAgentTask(isFindBarVisible: true, numberOfMatches: 3, search: "refunds", pageAllowsAI: true) == nil)
        #expect(BrowserWindowModel.findAgentTask(isFindBarVisible: true, numberOfMatches: nil, search: "refunds", pageAllowsAI: true) == nil)
        #expect(BrowserWindowModel.findAgentTask(isFindBarVisible: false, numberOfMatches: 0, search: "refunds", pageAllowsAI: true) == nil)
        #expect(BrowserWindowModel.findAgentTask(isFindBarVisible: true, numberOfMatches: 0, search: "   ", pageAllowsAI: true) == nil)
        #expect(BrowserWindowModel.findAgentTask(isFindBarVisible: true, numberOfMatches: 0, search: "refunds", pageAllowsAI: false) == nil)
        let tab = Self.tab(url: Self.page)
        let context = Self.context(tab: tab)
        let offer = try #require(AskAgentOffer(text: task, canRunSession: true, context: context))
        #expect(offer.matches(context))
        #expect(context.sessionStart(task: offer.task, mode: .askBeforeActing).attachedTabIDs == [tab.id])
        #expect(AskAgentOffer(text: task, canRunSession: false, context: context) == nil)
    }

    private static func offer(text: String, canRunSession: Bool) -> AskAgentOffer? {
        AskAgentOffer(text: text, canRunSession: canRunSession, context: context(tab: nil))
    }

    private static func context(tab: AgentTabInfo?) -> AgentComposerContext {
        AgentComposerContext(personaID: UUID(), spaceID: UUID(), place: "Work / Research", tab: tab)
    }

    private static func tab(url: URL?) -> AgentTabInfo {
        AgentTabInfo(id: UUID(), spaceID: UUID(), title: "Plans", url: url, isLoading: false, engine: .webKit)
    }
}

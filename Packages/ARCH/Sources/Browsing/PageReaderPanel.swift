// The page reader: a panel beside the page that summarizes the selected tab's page and answers follow-up questions about it, with Continue as Agent Task beside its Ask. Each tab keeps its own conversation, also while the panel is closed or another tab is selected.
import Agent
import AI
import Controls
import SwiftUI

/// Places the reader beside the page while it is open and a provider can serve it. The page narrows to make room.
struct PageReaderColumn: View {
    /// The trailing column's width, shared by the page reader and the agent panel, which the user sets by dragging its leading edge.
    static let defaultWidth: CGFloat = 340
    static let minWidth: CGFloat = 340
    static let maxWidth: CGFloat = 640
    static let widthKey = "ARCHTrailingColumnWidth"
    static func clampedWidth(_ width: Double) -> CGFloat { min(max(CGFloat(width), minWidth), maxWidth) }

    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    /// The session's AI service and its settings, observed so that the column follows a provider that comes or goes.
    @ObservedObject private var service: AIService
    @ObservedObject private var settings: AISettingsStore

    init(session: BrowserSession) {
        _session = ObservedObject(wrappedValue: session)
        _service = ObservedObject(wrappedValue: session.ai)
        _settings = ObservedObject(wrappedValue: session.ai.settings)
    }

    var body: some View {
        if windowModel.isPageReaderVisible, service.isAvailable(.pageReader) {
            PageReaderPanel(assistant: session.pageAssistant, tab: windowModel.selectedTab)
                .modifier(TrailingColumnWidth())
                .modifier(DisplacedDim())
                // The page's own margin separates it from the panel.
                .padding(EdgeInsets(top: BrowserWindowView.pageMargin, leading: 0, bottom: BrowserWindowView.pageMargin, trailing: BrowserWindowView.pageMargin))
                .transition(.move(edge: .trailing))
        }
    }
}

/// The widest the trailing column may be in its window: what the window leaves after the sidebar, the page's least width, and the margins, so that a column dragged wide in a narrow window never pushes the page and the sidebar out of it. The window sets it; without a window it does not limit.
struct TrailingColumnRoomKey: EnvironmentKey {
    static let defaultValue: CGFloat = .infinity
}

extension EnvironmentValues {
    var trailingColumnRoom: CGFloat {
        get { self[TrailingColumnRoomKey.self] }
        set { self[TrailingColumnRoomKey.self] = newValue }
    }
}

extension PageReaderColumn {
    /// The page's least width beside the trailing column.
    static let pageLeastWidth: CGFloat = 320
}

/// Lays out the page reader or the agent panel at the trailing column's width, with a resize handle along its leading edge, in the page's margin beside it. Mirrors the sidebar's handle: the column's own content keeps every click.
struct TrailingColumnWidth: ViewModifier {
    /// The width, set by dragging the column's leading edge, the same in every window.
    @AppStorage(PageReaderColumn.widthKey) private var storedWidth = Double(PageReaderColumn.defaultWidth)
    @Environment(\.trailingColumnRoom) private var room

    /// A drag narrower than the window's room sets the width; one past the room shows the column as wide as the room and keeps a wider stored width, so the column returns to it when the window widens.
    private func resize(to requested: CGFloat) {
        let shown = max(PageReaderColumn.minWidth, room)
        guard requested > shown else { return storedWidth = Double(PageReaderColumn.clampedWidth(requested)) }
        if PageReaderColumn.clampedWidth(storedWidth) < shown { storedWidth = Double(PageReaderColumn.clampedWidth(shown)) }
    }

    func body(content: Content) -> some View {
        // The stored width is kept as the user set it; a narrow window shows the column only as wide as it has room for, and never narrower than its least width.
        let width = max(PageReaderColumn.minWidth, min(PageReaderColumn.clampedWidth(storedWidth), room))
        content
            .frame(width: width)
            .overlay(alignment: .leading) {
                SidebarResizeHandle(width: width, edge: .leading) { resize(to: $0) }
                    .frame(width: BrowserWindowView.pageMargin)
                    .offset(x: -BrowserWindowView.pageMargin)
            }
    }
}

/// Observes the assistant, which publishes a change when a tab's conversation goes, so a tab that moved to another site shows a new one.
private struct PageReaderPanel: View {
    @ObservedObject var assistant: PageAssistant
    @EnvironmentObject private var windowModel: BrowserWindowModel
    /// Observed for the selected tab's state, which this view reads through the window model.
    @EnvironmentObject private var selectedTabChanges: SelectedTabRelay
    let tab: Tab?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Page Reader", bundle: .module)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                SidebarIconButton(symbol: "xmark", label: localized("Hide Page Reader"), action: windowModel.togglePageReader)
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .frame(height: 40)
            Divider()
            if let tab {
                PageReaderTabView(assistant: assistant, tab: tab, conversation: assistant.readerConversation(for: tab))
                    // Each tab has its own draft and scroll position.
                    .id(tab.id)
            } else {
                PageReaderPlaceholder(text: localized("Open a page to read it here."))
            }
        }
        // The page's frame beside it, with the same faint shadow.
        .background(PageBackgroundView(isEmpty: false))
        .overlay(PageFrameShape().strokeBorder(ArchColor.frameEdge).allowsHitTesting(false))
    }
}

/// The selected tab's conversation and the field for the next question, or what keeps the reader from reading the page.
private struct PageReaderTabView: View {
    let assistant: PageAssistant
    @ObservedObject var tab: Tab
    @ObservedObject var conversation: PageConversation
    @ObservedObject private var settings = AIService.shared.settings
    @State private var draft = ""
    @FocusState private var isDraftFocused: Bool

    var body: some View {
        if let url = tab.url, PageAssistant.canRead(url) {
            if settings.allowsAI(on: url) {
                VStack(spacing: 0) {
                    exchanges(about: url)
                    Divider()
                    questionField
                }
            } else {
                PageAIOffNotice(url: url)
                    .padding(14)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        } else {
            PageReaderPlaceholder(text: localized("The page reader reads web pages and local files."))
        }
    }

    /// Follows the reply as it streams in.
    private func exchanges(about url: URL) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(conversation.exchanges) { exchange in
                        PageExchangeView(exchange: exchange, assistant: assistant, tab: tab, pageURL: url, startOver: { conversation.startOver(asking: exchange.id) }) { conversation.retry(exchange.id) }
                            .id(exchange.id)
                    }
                }
                .padding(14)
            }
            .onChange(of: conversation.exchanges.last?.reply) {
                if let last = conversation.exchanges.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
        .overlay {
            if conversation.exchanges.isEmpty {
                Button(localized("Summarize This Page")) { assistant.summarize(tab) }
            }
        }
    }

    private var questionField: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField(localized("Ask a question about this page"), text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($isDraftFocused)
                .onSubmit(send)
                .archField(isFocused: isDraftFocused)
            ContinueAsAgentTaskButton(source: .init(tab: tab, documentID: tab.documentID), draft: draft, exchanges: conversation.exchanges)
            if conversation.isAnswering {
                // Send and Stop are the round button, as in the agent panel.
                ArchIconButton(symbol: "stop.fill", label: localized("Stop Answering"), size: .small, isRound: true, action: conversation.cancel)
            } else {
                ArchIconButton(symbol: "arrow.up", label: localized("Ask"), size: .small, isRound: true, action: send)
                    .disabled(question.isEmpty)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
    }

    private var question: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send() {
        guard !question.isEmpty else { return }
        assistant.askInReader(question, about: tab)
        draft = ""
    }
}

/// The centered secondary text that fills the page reader when it has no page to read.
private struct PageReaderPlaceholder: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The page and surface that offered Continue. A delayed button action keeps this reviewed identity.
struct AgentHandoffSource {
    let tabID: UUID
    let documentID: UUID
    let url: URL?
    let questionID: UUID?

    @MainActor init(tab: Tab, documentID: UUID, questionID: UUID? = nil) {
        self.tabID = tab.id
        self.documentID = documentID
        self.url = tab.url
        self.questionID = questionID
    }
}

/// Continue as Agent Task beside Ask in the page reader and the question popover (docs/agents.md, In the browser ▸ Starting a session), while a Claude Code or Codex model can run a session: the composer with the question and the selected tab, whose page the question is about.
struct ContinueAsAgentTaskButton: View {
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let source: AgentHandoffSource
    let draft: String
    let exchanges: [PageConversation.Exchange]
    var selection: AISelection? = nil

    var body: some View {
        if windowModel.canStartAgentTask {
            SidebarIconButton(symbol: "arrowshape.turn.up.right", label: localized("Continue as Agent Task")) {
                let excerpt = Self.excerpt(tabID: source.tabID, documentID: source.documentID, url: source.url, exchange: exchanges.last, selection: selection)
                windowModel.continueAsAgentTask(Self.task(draft: draft, exchanges: exchanges), from: source, excerpt: excerpt)
            }
        }
    }

    /// The question typed in the field, or else the last question the user asked. A summary, which Arch asks for, shows a title of its own and gives no question, and neither the selected text nor a reply joins the task, which carries only the user's words.
    static func task(draft: String, exchanges: [PageConversation.Exchange]) -> String {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed.isEmpty else { return typed }
        return exchanges.last { $0.title == $0.prompt }?.prompt ?? ""
    }

    /// Only the visible selection and a completed answer from this page are offered to the composer.
    static func excerpt(tabID: UUID, documentID: UUID, url: URL?, exchange: PageConversation.Exchange?, selection: AISelection?) -> AgentReaderExcerpt? {
        guard let url else { return nil }
        let selected = selection ?? (exchange?.selectionDocumentID == documentID ? exchange?.selection : nil)
        let reply: String?
        if let exchange, exchange.replyDocumentID == documentID, exchange.replySourceURL == url, case .finished(.completed) = exchange.state {
            reply = exchange.reply
        } else {
            reply = nil
        }
        return AgentReaderExcerpt(tabID: tabID, documentID: documentID, url: url, selection: selected?.pageURL == url ? selected?.text : nil, reply: reply)
    }
}

// The command palette floats over a window. Its mode edits the current tab's address or opens a new tab.
// It lists a Web Store install for recognized extension text, Arch's internal pages whose address or name the text begins, Ask Agent for two or more words, sessions to show, matching plugin commands, Ask About This Page when its name matches, and Move Tab to Space for each space whose row's title the text begins.
// On a Web Store page it lists Install Extension from This Page. It also finds open tabs, those whose address or title the text begins above the primary row, and history pages.
// Text starting with a site-search keyword and a space searches that site.
// A `>` that starts the text enters command mode, which lists only commands, each with its source: Arch's captures and developer tools toggle, the open developer tools' own commands, and the plugins' commands.
import Agent
import AI
import AppKit
import ARCHEngine
import Controls
import Extensions
import History
import Plugins
import SwiftUI

/// The command palette: the text field and the rows that match it, in `mode`.
struct CommandPaletteView: View {
    /// The settings of the session's AI service, observed so that the rows follow them.
    @ObservedObject private var aiSettings: AISettingsStore
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    /// Observed for the selected tab's state, which this view reads through the window model.
    @EnvironmentObject private var selectedTabChanges: SelectedTabRelay
    let mode: CommandPaletteMode
    /// Set for the copy the window builds once at launch so the first palette the user opens is cheap to build. The copy stays hidden and takes no focus.
    var isWarmUp: Bool
    /// Set while the palette closes, before the window removes it.
    var isLeaving: Bool
    /// Where the palette starts its arrival and ends its departure, relative to its resting position.
    var arrivalOffset: CGSize
    /// Runs inside the arrival animation so the window can move other views with the palette.
    var onArrival: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text = ""
    @FocusState private var isFocused: Bool
    /// Set as the palette appears to animate its arrival as a state change.
    @State private var hasArrived = false
    /// The pages from the window's Persona's history for `text`, which `loadHistorySuggestions()` reads as the text or the Persona changes. The palette redraws for many other changes, such as a loading page's title, and none of them queries the history store again.
    @State private var historySuggestions: [HistoryEntry] = []
    /// The row that Up and Down selected. Its identity selects a matching row on redraw. Nil, or a row that has left the list, selects the first row; typing selects it again.
    @State private var selectedRow: PaletteItem?
    @State private var argumentCommand: Attributed<PluginCommand>?
    @State private var resultsHeight: CGFloat?
    /// The commands of the selected tab's open developer tools that the text after `>` matched, with the tab they belong to and the text they answer.
    @State private var devToolsCommands: DevToolsCommandList?
    /// Set once a `>` starts the text, which the field then drops and the leading symbol shows instead. The palette lists only commands, and nothing of the text goes to the page, the address bar, or a search, until Delete on empty text, or a command's argument, ends it.
    @State private var isCommandMode = false

    init(session: BrowserSession, mode: CommandPaletteMode, isWarmUp: Bool = false, isLeaving: Bool = false, arrivalOffset: CGSize = CGSize(width: 0, height: 16),
         onArrival: @escaping () -> Void = {}) {
        _aiSettings = ObservedObject(wrappedValue: session.ai.settings)
        _session = ObservedObject(wrappedValue: session)
        self.mode = mode
        self.isWarmUp = isWarmUp
        self.isLeaving = isLeaving
        self.arrivalOffset = arrivalOffset
        self.onArrival = onArrival
    }

    /// Matching commands of the enabled plugins of the window's Persona.
    private var pluginCommands: [Attributed<PluginCommand>] {
        if argumentCommand != nil { return [] }
        return Array(windowModel.plugins.contributions.paletteCommands(matching: text).prefix(5))
    }

    /// The space a tab row names, when the tab is in another space of the window's Persona than the window's current one.
    private func otherSpaceName(of tab: Tab) -> String? {
        guard !windowModel.isPrivate, let id = tab.spaceID, id != windowModel.currentSpaceID else { return nil }
        return session.spaces.first { $0.id == id }?.name
    }

    /// Pages that share a title and site, such as the steps of a sign-in flow, appear once. The site is the one the row shows, so a page with `www.` and one without it count as one. Typing more or switching the Persona cancels the read, and the result of a cancelled read is dropped, so the list always belongs to the latest text and Persona. A palette that closes keeps its rows while it leaves.
    private func loadHistorySuggestions() async {
        guard !windowModel.isPrivate else { historySuggestions = []; return }
        guard windowModel.commandPaletteMode != nil else { return }
        let entries = await session.history.suggestions(for: text, limit: 15, in: windowModel.personaID)
        guard !Task.isCancelled else { return }
        var seen = Set<String>()
        historySuggestions = Array(entries.filter { seen.insert("\($0.title)\u{1F}\(AddressPillView.siteName(of: $0.url))").inserted }.prefix(5))
    }

    private var actionLabel: String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return mode == .newTab ? localized("Open a new tab") : localized("Enter an address or search") }
        if let page = InternalPage(address: trimmed) { return localized("Open \(page.address)") }
        // The session reads the untrimmed text the same way, so a keyword and a space are enough, and searches the web for a keyword whose template makes no web address.
        if let search = session.siteSearch.match(text), search.shortcut.resultsURL(for: search.query) != nil {
            return search.query.isEmpty ? localized("Search \(search.shortcut.name)") : localized("Search \(search.shortcut.name) for \u{201C}\(search.query)\u{201D}")
        }
        // The site as the address pill names it, an extension's page by the extension's name in the window's Persona, so the current address that ⌘L starts with reads as the pill does.
        if let url = BrowserSession.url(forInput: trimmed) { return localized("Go to \(extensionName(ofPageAt: url) ?? AddressPillView.siteName(of: url))") }
        return localized("Search for \u{201C}\(trimmed)\u{201D}")
    }

    /// The primary row's symbol while another row has the selection, so that the Return symbol marks only the row Return runs: the address pill's symbol for an internal page or an address, else the search's.
    private var actionSymbol: String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let page = InternalPage(address: trimmed) { return AddressPillView.symbol(for: nil, internalPage: page) }
        if let search = session.siteSearch.match(text), search.shortcut.resultsURL(for: search.query) != nil { return "magnifyingglass" }
        if let url = BrowserSession.url(forInput: trimmed) { return AddressPillView.symbol(for: url, internalPage: nil, isExtensionPage: extensionName(ofPageAt: url) != nil) }
        return "magnifyingglass"
    }

    /// The name of the web extension in the window's Persona whose page is at `url`, which the primary row names as the address pill does (`AddressPillView.extensionName(ofPageAt:in:session:)`).
    private func extensionName(ofPageAt url: URL) -> String? {
        session.extensionName(ofPageAt: url, in: windowModel.personaID)
    }

    /// Ask About This Page appears once the typed words begin its name, while the selected tab's page can be asked about.
    private var offersAskAboutPage: Bool {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return !words.isEmpty && ("ask about this page".hasPrefix(words) || localized("Ask About This Page").lowercased().hasPrefix(words)) && windowModel.canAskAboutPage
    }

    /// Move Tab to Space for the selected tab, one row per space that takes it, while the typed words begin the row's title (`BrowserSession.spaceMoveCommands(matching:forTab:)`). A small window's tab moves with its window's Persona menu instead.
    private var spaceMoveCommands: [SpaceMoveCommand] {
        guard !windowModel.isPrivate, argumentCommand == nil, windowModel.kind == .main, let tab = windowModel.selectedTab else { return [] }
        return Array(session.spaceMoveCommands(matching: text, forTab: tab).prefix(5))
    }

    private var siteRuleCommands: [SiteRuleCommand] {
        guard !windowModel.isPrivate, argumentCommand == nil, !windowModel.isSelectedPageCovered, let tab = windowModel.selectedTab else { return [] }
        return session.siteRuleCommands(matching: text, forTab: tab)
    }

    /// The Web Store rows for the text and the selected tab's page, which the preview panel does not cover, while the app shell can start a store install.
    private var webStoreRows: PaletteWebStoreRows {
        guard !windowModel.isPrivate, session.installFromWebStore != nil else { return PaletteWebStoreRows() }
        return PaletteWebStoreRows(text: text, pageURL: windowModel.isSelectedPageCovered ? nil : windowModel.selectedTab?.url)
    }

    /// Closes the palette and opens the store sheet in Settings ▸ Extensions for the extension, in the selected tab's Persona and space for its page, else in the window's.
    private func installFromWebStore(_ id: String, fromPage: Bool) {
        windowModel.dismissCommandPalette()
        if fromPage, let tab = windowModel.selectedTab {
            let space = BrowserWindowModel.sheetSpace(ofTabIn: tab.spaceID, personaID: tab.personaID, spaces: session.spaces, currentSpace: windowModel.currentSpace)
            session.installFromWebStore?(tab.personaID, space?.id, id)
        } else {
            session.installFromWebStore?(windowModel.personaID, windowModel.currentSpace.id, id)
        }
    }

    private var askAgentOffer: AskAgentOffer? {
        windowModel.askAgentOffer(for: text)
    }

    /// The live agent sessions whose titles contain the text, ignoring case, to show in the panel.
    private var matchingAgentSessions: [AgentSession] {
        let query = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty, let agents = session.agents else { return [] }
        // A private window lists its own private session's sessions, and another window none of them.
        return Array(agents.sessions.filter { !$0.hasEnded && $0.privateSessionID == windowModel.privateSessionID && $0.title.lowercased().contains(query) }.prefix(5))
    }

    /// The palette's distance from the window's top.
    static let top: CGFloat = 120
    /// The height of the search field.
    static let fieldHeight: CGFloat = 62
    /// The space between the search field and the results panel.
    static let surfaceSpacing: CGFloat = 12
    /// The search field is a rounded rectangle, not a capsule.
    static let fieldRadius: CGFloat = 18

    /// The text in command mode, which filters Arch's, the open developer tools', and the plugins' commands and goes nowhere else. Nil outside command mode, where the text acts as it always did.
    private var commandQuery: String? {
        guard argumentCommand == nil, isCommandMode else { return nil }
        return text
    }

    /// A `>` that starts the text, typed or pasted, becomes command mode and leaves the field. The caret keeps its place in the text that remains, and text an input method is composing is left until it commits.
    private func absorbCommandPrefix(in value: String) {
        guard !isCommandMode, !isWarmUp, argumentCommand == nil, value.hasPrefix(">") else { text = value; return }
        let editor: NSTextView? = isFocused ? (NSApp.keyWindow?.firstResponder as? NSTextView) : nil
        guard editor?.hasMarkedText() != true else { text = value; return }
        let caret = editor?.selectedRange()
        // One commit: the body never sees the raw prefix. The row reset is explicit because the text may stay empty and so fire no change.
        isCommandMode = true
        selectedRow = nil
        text = String(value.dropFirst())
        guard let editor, let caret else { return }
        DispatchQueue.main.async {
            let length = (editor.string as NSString).length
            let location = min(max(caret.location - 1, 0), length)
            editor.setSelectedRange(NSRange(location: location, length: min(caret.length, length - location)))
        }
    }

    /// Delete in an empty field returns to the ordinary input; the text stays empty.
    private func leaveCommandMode() {
        isCommandMode = false
        selectedRow = nil
        devToolsCommands = nil
        windowModel.endDevToolsCommandSearch()
    }

    /// Words of `text` as the palette matches commands: lowercase, split at whitespace.
    private static func commandWords(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Arch's own commands that act on the selected tab and are available now, whose names or keywords the command text begins word by word. Blank text lists them all.
    private var archCommandRows: [PaletteItem] {
        let query = Self.commandWords(text)
        let currentCommands = isDevToolsCommandListCurrent ? devToolsCommands?.commands : nil
        return ArchCommand.allCases.filter { command in
            guard command.isAvailable(in: windowModel) else { return false }
            if let id = command.devToolsActionID, currentCommands?.contains(where: { $0.actionID == id }) == true { return true }
            let words = command.searchWords(isShowingDeveloperTools: windowModel.isShowingDeveloperTools).flatMap(Self.commandWords)
            return query.allSatisfy { part in words.contains { $0.hasPrefix(part) } }
        }.map(PaletteItem.archCommand)
    }

    /// The plugins' commands for the command text, or all of them while it is blank, for the window's Persona. Which of them can run is the plugins' own decision when one runs.
    private var commandModePluginRows: [PaletteItem] {
        let index = windowModel.plugins.contributions
        let matches = Self.commandWords(text).isEmpty ? index.allCommands : index.paletteCommands(matching: text)
        return matches.prefix(8).map(PaletteItem.command)
    }

    /// The tools' capture actions that Arch's own capture commands stand for, so the palette lists each capture once.
    private static let archCaptureActionIDs: Set<String> = Set(ArchCommand.allCases.compactMap(\.devToolsActionID))

    /// What one read of the tools' commands is for: the text after `>` and the tab whose tools answer, so that a read for another tab or text is cancelled.
    private struct DevToolsCommandRead: Equatable {
        var tabID: Tab.ID
        var query: String
    }

    private var devToolsCommandRead: DevToolsCommandRead? {
        guard let query = commandQuery, let tabID = windowModel.devToolsCommandTab?.id else { return nil }
        return DevToolsCommandRead(tabID: tabID, query: query)
    }

    /// The tools' commands to list, from the tab whose tools they are while that tab is still the window's selected one.
    private var devToolsCommandRows: [PaletteItem] {
        guard commandQuery != nil, let list = devToolsCommands, list.tabID == windowModel.devToolsCommandTab?.id else { return [] }
        return list.commands.filter { !Self.archCaptureActionIDs.contains($0.actionID) }.prefix(8).map { PaletteItem.devToolsCommand(list.tabID, $0) }
    }

    /// Whether the list answers the text and the tab as they are now. A row of an older answer shows while the next one is on its way, but Return waits for the answer to what it sees.
    private var isDevToolsCommandListCurrent: Bool {
        guard let read = devToolsCommandRead, let list = devToolsCommands else { return false }
        return list.tabID == read.tabID && list.query == read.query
    }

    /// Reads the commands for the text after `>`. Typing more or changing the tab cancels the read, and the result of a cancelled read is dropped. Tools that do not answer leave the list empty, and the text stays a command query that the next edit reads again.
    private func loadDevToolsCommands() async {
        guard let read = devToolsCommandRead else { devToolsCommands = nil; return }
        let found = await windowModel.devToolsCommands(matching: read.query.trimmingCharacters(in: .whitespaces), limit: 8 + Self.archCaptureActionIDs.count)
        guard !Task.isCancelled else { return }
        guard let found, found.tabID == read.tabID else { devToolsCommands = nil; return }
        devToolsCommands = DevToolsCommandList(tabID: found.tabID, query: read.query, commands: found.commands)
    }

    /// The results appear once there is something to act on, as in Spotlight. Command mode shows them once some command matches, with blank text too.
    private var showsResults: Bool {
        guard argumentCommand == nil else { return false }
        if commandQuery != nil { return !rows.isEmpty }
        return !text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// What the palette lists and its keys act on. Command mode never offers the row that loads or searches the text, so with no matching command the list is empty.
    private var items: [PaletteItem] {
        commandQuery != nil || showsResults ? rows : [.primary]
    }

    /// The results panel's rows in the order it lists them, the order Up and Down move through.
    private var rows: [PaletteItem] {
        if commandQuery != nil { return archCommandRows + devToolsCommandRows + commandModePluginRows }
        let storeRows = webStoreRows
        let tabs = windowModel.paletteTabs(matching: text)
        // An open tab whose address or title the text begins comes first, so Return switches to it instead of opening its page again.
        var items: [PaletteItem] = tabs.leading.map(PaletteItem.tab) + [.primary]
        if let id = storeRows.typedExtension { items.append(.typedStore(id)) }
        items += InternalPage.suggestions(for: text).map(PaletteItem.internalPage)
        items += tabs.others.map(PaletteItem.tab)
        if let offer = askAgentOffer { items.append(.askAgent(offer)) }
        items += matchingAgentSessions.map(PaletteItem.agentSession)
        items += pluginCommands.map(PaletteItem.command)
        if offersAskAboutPage { items.append(.askAboutPage) }
        items += spaceMoveCommands.map(PaletteItem.moveTab)
        items += siteRuleCommands.map(PaletteItem.siteRule)
        if let id = storeRows.pageExtension { items.append(.pageStore(id)) }
        items += historySuggestions.map(PaletteItem.history)
        return items
    }

    private func selectedIndex(in items: [PaletteItem]) -> Int {
        selectedRow.flatMap { selected in items.firstIndex { $0.id == selected.id } } ?? 0
    }

    /// Up and Down stop at the first and the last row.
    private func moveSelection(by step: Int, in items: [PaletteItem]) {
        guard !items.isEmpty else { return }
        selectedRow = items[max(0, min(selectedIndex(in: items) + step, items.count - 1))]
    }

    /// Return runs the selected row while the results show, and otherwise acts on the text as before.
    private func submit(in items: [PaletteItem], bypassSiteRules: Bool = false) {
        if let argumentCommand {
            windowModel.dismissCommandPalette()
            windowModel.runPluginCommand(argumentCommand.ref, source: .palette, argument: text)
            return
        }
        // Command mode's text is for commands alone: without a command to run, Return does nothing, rather than load or search the text.
        if commandQuery != nil {
            guard !items.isEmpty else { return }
            return perform(items[selectedIndex(in: items)])
        }
        guard showsResults else { return windowModel.submitCommandPalette(text, bypassSiteRules: bypassSiteRules) }
        // Keep the reviewed document when Return runs a highlighted Ask Agent row after a redraw.
        if case .askAgent(let offer) = selectedRow, offer.task == text.trimmingCharacters(in: .whitespacesAndNewlines) {
            perform(.askAgent(offer))
            return
        }
        perform(items[selectedIndex(in: items)], bypassSiteRules: bypassSiteRules)
    }

    /// Runs a row, on a click or on Return while it is selected.
    private func perform(_ row: PaletteItem, bypassSiteRules: Bool = false) {
        switch row {
        case .primary:
            windowModel.submitCommandPalette(text, bypassSiteRules: bypassSiteRules)
        case .typedStore(let id):
            installFromWebStore(id, fromPage: false)
        case .internalPage(let page):
            windowModel.submitCommandPalette(page.address, bypassSiteRules: bypassSiteRules)
        case .askAgent(let offer):
            windowModel.dismissCommandPalette()
            windowModel.askAgent(offer)
        case .agentSession(let agentSession):
            windowModel.dismissCommandPalette()
            windowModel.showAgentSession(agentSession.id)
        case .command(let command):
            if command.item.takesArgument {
                // The argument is plain text, whatever it starts with.
                isCommandMode = false
                argumentCommand = command
                text = ""
                selectedRow = nil
                return
            }
            windowModel.dismissCommandPalette()
            windowModel.runPluginCommand(command.ref, source: .palette)
        case .askAboutPage:
            windowModel.dismissCommandPalette()
            windowModel.askAboutPage()
        case .moveTab(let command):
            // The window shows the tab's new space with the tab selected, as the menus' moves do.
            windowModel.dismissCommandPalette()
            if let tab = windowModel.selectedTab { session.moveTab(tab.id, toSpace: command.space.id, windowsFollow: false, activating: windowModel) }
        case .siteRule(let command):
            guard !windowModel.isPrivate, windowModel.selectedTab?.isPrivate != true else { return }
            let url = windowModel.selectedTab?.url
            windowModel.dismissCommandPalette()
            if let url { session.setSiteRuleFromMenu(for: url, destination: command.space) }
        case .pageStore(let id):
            installFromWebStore(id, fromPage: true)
        case .tab(.tab(let tab)):
            windowModel.selectTab(tab.id)
            windowModel.dismissCommandPalette()
        case .tab(.favorite(let favorite)):
            // As a click on its Pinned Tab in the sidebar: the favorite's tab opens if needed and the window selects it.
            windowModel.openFavorite(favorite)
            windowModel.dismissCommandPalette()
        case .archCommand(let command):
            // Availability is read again here, so a row that the selected tab's state has left behind does nothing.
            guard command.isAvailable(in: windowModel) else { return }
            // Dismissing disposes the hidden staged tools, so devtools must run first to promote them; captures run after dismissal.
            if command == .toggleDeveloperTools {
                command.run(in: windowModel)
                windowModel.dismissCommandPalette()
            } else {
                windowModel.dismissCommandPalette()
                command.run(in: windowModel)
            }
        case .devToolsCommand(let tabID, let command):
            guard isDevToolsCommandListCurrent else { return }
            windowModel.runDevToolsCommand(command, inTab: tabID)
        case .history(let entry):
            // An internal page's visit opens the page of this copy of the app, wherever the visit's file was.
            windowModel.submitCommandPalette(InternalPage(url: entry.url)?.address ?? entry.url.absoluteString, bypassSiteRules: bypassSiteRules)
        }
    }

    @ViewBuilder private func rowView(for row: PaletteItem, isSelected: Bool) -> some View {
        switch row {
        case .primary:
            // An internal page's symbol takes the page's color, as the address pill shows it; the Return symbol of the selected row keeps the rows' own.
            PaletteRow(symbol: isSelected ? "arrow.turn.down.left" : actionSymbol,
                       symbolStyle: isSelected ? nil : AddressPillView.symbolStyle(internalPage: InternalPage(address: text.trimmingCharacters(in: .whitespaces)), isPrivate: windowModel.isPrivate, fallback: .secondary),
                       title: actionLabel, subtitle: windowModel.siteRuleHint(for: text), isPrimary: true, isSelected: isSelected)
        case .typedStore:
            PaletteRow(symbol: "puzzlepiece.extension", title: PaletteWebStoreRows.typedTitle, isSelected: isSelected)
        case .internalPage(let page):
            // The page's name with its symbol in its own color, and its address where a history page shows its site.
            PaletteRow(symbol: page.symbol, symbolStyle: AddressPillView.symbolStyle(internalPage: page, isPrivate: windowModel.isPrivate, fallback: .secondary),
                       title: page.title, detail: page.address, isSelected: isSelected)
        case .askAgent(let offer):
            PaletteRow(symbol: "sparkles", title: offer.title, subtitle: offer.sharingDetail, isSelected: isSelected)
        case .agentSession(let agentSession):
            PaletteRow(symbol: "text.bubble", title: agentSession.title, detail: session.agents?.place(of: agentSession), isSelected: isSelected)
        case .command(let command):
            PaletteRow(symbol: command.item.symbol ?? "puzzlepiece.extension", title: command.item.title, badge: isCommandMode ? localized("Plugin") : nil, detail: command.pluginName, isSelected: isSelected)
        case .archCommand(let command):
            PaletteRow(symbol: command.symbol, title: command.title(isShowingDeveloperTools: windowModel.isShowingDeveloperTools), badge: localized("Arch"), isSelected: isSelected)
        case .askAboutPage:
            PaletteRow(symbol: "sparkles", title: localized("Ask About This Page\u{2026}"), isSelected: isSelected)
        case .moveTab(let command):
            PaletteRow(symbol: command.space.symbol, title: command.title, isSelected: isSelected)
        case .siteRule(let command):
            PaletteRow(symbol: command.space.symbol, title: command.title,
                       subtitle: windowModel.selectedTab?.url.flatMap { session.quickRuleNote(for: $0) }, isSelected: isSelected)
        case .pageStore:
            PaletteRow(symbol: "puzzlepiece.extension", title: PaletteWebStoreRows.pageTitle, isSelected: isSelected)
        case .tab(.tab(let tab)):
            PaletteTabRow(tab: tab, spaceName: otherSpaceName(of: tab), isSelected: isSelected)
        case .tab(.favorite(let favorite)):
            if let tab = session.favoriteTabs[favorite.id] {
                PaletteTabRow(tab: tab, isSelected: isSelected)
            } else {
                // A Pinned Tab not open yet draws as an open tab's row, with its saved title and site icon.
                PaletteRow(symbol: "globe", icon: session.siteIcons.icon(for: favorite.url, in: windowModel.personaID),
                           title: favorite.title.isEmpty ? favorite.url.absoluteString : favorite.title,
                           detail: localized("Switch to Tab"), isSelected: isSelected)
            }
        case .devToolsCommand(_, let command):
            PaletteRow(symbol: "chevron.left.forwardslash.chevron.right", title: command.title, badge: localized("Developer Tools"), detail: command.section, isSelected: isSelected)
        case .history(let entry):
            if let page = InternalPage(url: entry.url) {
                // An internal page's visit reads as the page: its name, its symbol, and its address, never its file.
                PaletteRow(symbol: page.symbol, symbolStyle: AddressPillView.symbolStyle(internalPage: page, isPrivate: windowModel.isPrivate, fallback: .secondary),
                           title: page.title, detail: page.address, isSelected: isSelected)
            } else {
                // The site follows the title in the rows' trailing column, as a command's plugin does.
                PaletteRow(symbol: "clock", icon: session.siteIcons.icon(for: entry.url, in: windowModel.personaID),
                           title: entry.title.isEmpty ? entry.url.absoluteString : entry.title,
                           detail: entry.title.isEmpty ? nil : AddressPillView.siteName(of: entry.url), isSelected: isSelected)
            }
        }
    }

    private func results(_ items: [PaletteItem], availableHeight: CGFloat) -> some View {
        let selected = selectedIndex(in: items)
        let selectedID = items[selected].id
        let maximumHeight = max(80, min(420, availableHeight))
        let panel = RoundedRectangle(cornerRadius: PaletteRowHighlight.panelRadius, style: .continuous)
        return ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, row in
                        rowView(for: row, isSelected: index == selected)
                            .paletteAction { perform(row) }
                            .accessibilityAddTraits(index == selected ? .isSelected : [])
                            .padding(.top, index == 0 ? PaletteRowHighlight.panelInset : 0)
                            .padding(.bottom, index == items.count - 1 ? PaletteRowHighlight.panelInset : 0)
                            .id(row.id)
                    }
                }
                .padding(.horizontal, PaletteRowHighlight.panelInset)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resultsHeight = $0 }
            }
            .contentMargins(.vertical, PaletteRowHighlight.panelRadius, for: .scrollIndicators)
            .frame(height: min(resultsHeight ?? maximumHeight, maximumHeight))
            .animation(isCommandMode && !reduceMotion ? .easeOut(duration: 0.2) : nil, value: resultsHeight)
            .onChange(of: selectedID) { _, id in reader.scrollTo(id) }
            .onChange(of: resultsHeight) { reader.scrollTo(selectedID) }
            .onChange(of: text) { if let first = items.first { reader.scrollTo(first.id, anchor: .top) } }
            .clipShape(panel)
            .modifier(PaletteSurface(shape: panel))
        }
    }

    var body: some View {
        let items = self.items
        GeometryReader { geometry in
            VStack(spacing: Self.surfaceSpacing) {
                // The symbol's column and the text start line up with the rows' below.
                HStack(spacing: 14) {
                    ZStack {
                        Image(systemName: mode == .newTab ? "plus" : "magnifyingglass")
                            .scaleEffect(isCommandMode && !reduceMotion ? 0.64 : 1)
                            .blur(radius: isCommandMode && !reduceMotion ? 3.5 : 0)
                            .opacity(isCommandMode ? 0 : 1)

                        Image(systemName: "chevron.right")
                            .offset(x: isCommandMode || reduceMotion ? 0 : -14)
                            .blur(radius: isCommandMode || reduceMotion ? 0 : 3)
                            .opacity(isCommandMode ? 1 : 0)
                    }
                    .animation(
                        reduceMotion
                            ? .easeInOut(duration: 0.15)
                            : .timingCurve(0.4, 0, 0.2, 1, duration: 0.26),
                        value: isCommandMode
                    )
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                    if let argumentCommand {
                        Text(argumentCommand.item.title)
                            .font(.system(size: 13, weight: .medium))
                            .padding(6)
                            .archBox(cornerRadius: ArchButtonSize.small.cornerRadius)
                    }
                    TextField(argumentCommand != nil ? localized("Command argument") : isCommandMode ? localized("Arch Commands") : mode == .newTab ? localized("Search or enter address for a new tab") : localized("Search or enter address"), text: Binding(get: { text }, set: { absorbCommandPrefix(in: $0) }))
                        .textFieldStyle(.plain)
                        .font(.system(size: 22))
                        .focused($isFocused)
                        .onSubmit { submit(in: items) }
                        .onExitCommand { windowModel.dismissCommandPalette() }
                }
                .padding(.horizontal, 22)
                .frame(height: Self.fieldHeight)
                .modifier(PaletteSurface(shape: RoundedRectangle(cornerRadius: Self.fieldRadius, style: .continuous)))
                .background(PaletteArrowKeys(isActive: isFocused && showsResults && !isLeaving && !isWarmUp, move: { moveSelection(by: $0, in: items) }, optionReturn: { submit(in: items, bypassSiteRules: true) },
                                              isBackspaceActive: isFocused && isCommandMode && text.isEmpty && !isLeaving && !isWarmUp, backspace: leaveCommandMode))
                ZStack(alignment: .top) {
                    if showsResults {
                        results(items, availableHeight: geometry.size.height - Self.top - Self.fieldHeight - Self.surfaceSpacing - 24)
                            .id(isCommandMode)
                            .transition(reduceMotion ? .opacity : .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: 6)),
                                removal: .opacity.combined(with: .offset(y: -6))))
                    }
                }
                .animation(.easeOut(duration: reduceMotion ? 0.15 : 0.2), value: isCommandMode)
            }
            // A window narrower than the palette, such as a small window, keeps the page margin on both sides of it.
            .frame(maxWidth: 600)
            .modifier(CommandPaletteAppearance(offset: arrivalOffset, isHidden: !hasArrived || isLeaving))
            .allowsHitTesting(!isLeaving)
            .padding(.top, Self.top)
            .padding(.horizontal, BrowserWindowView.pageMargin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            guard !isWarmUp else { return }
            if mode == .editCurrent { text = windowModel.internalPage?.address ?? windowModel.selectedTab?.url?.absoluteString ?? "" }
            // The arrival animation waits until the hidden first frame is on screen, so a slow first build cannot use up the animation time.
            DispatchQueue.main.async {
                withAnimation(.paletteIn(from: windowModel.commandPaletteOrigin)) {
                    hasArrived = true
                    onArrival()
                }
            }
            DispatchQueue.main.async { isFocused = true }
        }
        // At once, unlike the history read, so Return right after typing runs the first row for the new text.
        .onChange(of: text) {
            selectedRow = nil
        }
        .onChange(of: windowModel.devToolsCommandTab?.id) { devToolsCommands = nil }
        // Switching between two empty spaces leaves the palette open. The history, the selected row, and a command that waits for its argument belong to the Persona the window left.
        .onChange(of: windowModel.personaID) {
            guard windowModel.commandPaletteMode != nil else { return }
            historySuggestions = []
            selectedRow = nil
            if argumentCommand != nil {
                argumentCommand = nil
                text = ""
            }
        }
        .task(id: [windowModel.personaID.uuidString, text]) { await loadHistorySuggestions() }
        .task(id: devToolsCommandRead) { await loadDevToolsCommands() }
    }
}

/// The developer tools' commands that one text after `>` matched, for the tab whose tools listed them.
private struct DevToolsCommandList {
    var tabID: Tab.ID
    var query: String
    var commands: [EngineDevToolsCommand]
}

/// One row of the palette's results panel.
@MainActor private enum PaletteItem {
    /// Acts on the text as typed: an address, a site search, or a web search.
    case primary
    case typedStore(String)
    /// An internal page whose address or name the text begins (`InternalPage.suggestions(for:)`).
    case internalPage(InternalPage)
    case askAgent(AskAgentOffer)
    case agentSession(AgentSession)
    case command(Attributed<PluginCommand>)
    case askAboutPage
    case moveTab(SpaceMoveCommand)
    case siteRule(SiteRuleCommand)
    case pageStore(String)
    case tab(PaletteTabMatch)
    case history(HistoryEntry)
    /// A command of the developer tools of the tab with that identifier.
    case devToolsCommand(Tab.ID, EngineDevToolsCommand)
    /// One of Arch's own commands on the selected tab, listed in command mode.
    case archCommand(ArchCommand)

    /// Unique among the rows: each kind of row shows once at most, except commands, space moves, tabs, and history pages, which each have their own identity.
    var id: AnyHashable {
        switch self {
        case .primary: return "primary"
        case .typedStore: return "typedStore"
        case .internalPage(let page): return "internalPage-" + page.address
        case .askAgent: return "askAgent"
        case .agentSession(let session): return "agent-" + session.id.uuidString
        case .command(let command): return command.ref
        case .askAboutPage: return "askAboutPage"
        case .moveTab(let command): return "moveTab-" + command.space.id.uuidString
        case .siteRule(let command): return "siteRule-" + command.space.id.uuidString
        case .pageStore: return "pageStore"
        case .tab(let match): return match.id
        case .history(let entry): return entry.id
        case .devToolsCommand(let tabID, let command): return "devToolsCommand-\(tabID)-\(command.id)"
        case .archCommand(let command): return "archCommand-" + command.rawValue
        }
    }
}

/// Arch's own commands that command mode lists, each as the menu item of the same name runs it on the selected tab and under the same condition (`BrowserWindowModel.canCapture`, `canShowDeveloperTools`).
private enum ArchCommand: String, CaseIterable {
    case captureViewport, captureFullPage, captureRegion, toggleDeveloperTools

    var symbol: String {
        switch self {
        case .captureViewport: return "camera.viewfinder"
        case .captureFullPage: return "doc.viewfinder"
        case .captureRegion: return "rectangle.dashed"
        case .toggleDeveloperTools: return "chevron.left.forwardslash.chevron.right"
        }
    }

    /// Named as the View and Developer menus name them.
    @MainActor func title(isShowingDeveloperTools: Bool) -> String {
        switch self {
        case .captureViewport: return localized("Capture Viewport")
        case .captureFullPage: return localized("Capture Full Page")
        case .captureRegion: return localized("Capture Region\u{2026}")
        case .toggleDeveloperTools: return isShowingDeveloperTools ? localized("Hide Developer Tools") : localized("Show Developer Tools")
        }
    }

    /// The words the command text begins: the name in English and in the app's language, and the words people search by, in both languages.
    @MainActor func searchWords(isShowingDeveloperTools: Bool) -> [String] {
        let words: [String]
        switch self {
        case .captureViewport: words = ["Capture Viewport", "screenshot", "visible", "캡처", "스크린샷", "보이는 영역"]
        case .captureFullPage: words = ["Capture Full Page", "screenshot", "scroll", "size", "캡처", "스크린샷", "전체 페이지"]
        case .captureRegion: words = ["Capture Region", "screenshot", "area", "crop", "캡처", "스크린샷", "영역 캡처"]
        case .toggleDeveloperTools: words = ["Show Hide Developer Tools", "devtools", "inspector", "inspect", "console", "개발자 도구 보기 가리기"]
        }
        return words + [title(isShowingDeveloperTools: isShowingDeveloperTools)]
    }

    /// The tools' action that does the same capture, which the palette lists only as this command.
    var devToolsActionID: String? {
        switch self {
        case .captureViewport: return "emulation.capture-screenshot"
        case .captureFullPage: return "emulation.capture-full-height-screenshot"
        case .captureRegion: return "elements.capture-area-screenshot"
        case .toggleDeveloperTools: return nil
        }
    }

    /// The menu items' own conditions: a page selected that no preview covers, and an engine that offers developer tools.
    @MainActor func isAvailable(in window: BrowserWindowModel) -> Bool {
        switch self {
        case .captureViewport, .captureFullPage, .captureRegion: return window.canCapture
        case .toggleDeveloperTools: return window.canShowDeveloperTools
        }
    }

    @MainActor func run(in window: BrowserWindowModel) {
        switch self {
        case .captureViewport: window.captureViewport()
        case .captureFullPage: window.captureFullPage()
        case .captureRegion: window.beginRegionCapture()
        case .toggleDeveloperTools: window.toggleDeveloperTools()
        }
    }
}

/// A tab the palette offers to switch to: a space's tab, or a favorite of the sidebar's top grid, open or not.
enum PaletteTabMatch: Identifiable {
    case tab(Tab)
    /// Choosing it does what a click on its tile does: the favorite's tab opens if needed and the window selects it.
    case favorite(Favorite)

    /// The tab's ID, or the favorite's.
    var id: UUID {
        switch self {
        case .tab(let tab): return tab.id
        case .favorite(let favorite): return favorite.id
        }
    }
}

/// The open tabs and favorites the palette offers to switch to for its text (`BrowserWindowModel.paletteTabs(matching:)`).
struct PaletteTabMatches {
    /// Tabs and favorites whose address, without its scheme and `www.`, or title the text begins, most recently selected first. They come before the primary row, so the first of them has the highlight and Return selects it.
    var leading: [PaletteTabMatch] = []
    /// Other tabs and favorites whose title or address contains the text, right after the primary row and its Web Store row.
    var others: [PaletteTabMatch] = []
}

extension BrowserWindowModel {
    /// The listed tabs of the window's Persona, in every space, and its favorites in the sidebar's top grid, open or not, or the tabs of its private session, that the palette's text matches, five at most; never the selected tab. A favorite's open tab shows once, as its favorite. A small window shows only its own tab, so its palette offers none. While the text is the selected tab's own address, as ⌘L starts, nothing leads, so Return loads that address again in the tab.
    func paletteTabs(matching text: String) -> PaletteTabMatches {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let query = trimmed.lowercased()
        guard !query.isEmpty, kind == .main else { return PaletteTabMatches() }
        var candidates: [(match: PaletteTabMatch, titles: [String], urls: [URL], lastActivatedAt: Date)] = []
        if isPrivate {
            candidates = privateTabs.map { (.tab($0), [$0.shownTitle], $0.url.map { [$0] } ?? [], $0.lastActivatedAt) }
        } else {
            let favoriteTabIDs = Set(session.favoriteTabs.values.map(\.id))
            for tab in session.tabs where !tab.isPrivate && tab.isListedInSidebar && tab.personaID == personaID && !favoriteTabIDs.contains(tab.id) {
                candidates.append((.tab(tab), [tab.shownTitle], tab.url.map { [$0] } ?? [], tab.lastActivatedAt))
            }
            // A favorite matches by its saved title and address, and by its open tab's, whose page may have moved on.
            for favorite in session.favorites where favorite.resolvedPersonaID == personaID {
                let tab = session.favoriteTabs[favorite.id]
                candidates.append((.favorite(favorite), [favorite.title] + (tab.map { [$0.shownTitle] } ?? []),
                                   [favorite.url] + (tab?.url.map { [$0] } ?? []), tab?.lastActivatedAt ?? .distantPast))
            }
        }
        let mayLead = trimmed != selectedTab?.url?.absoluteString && (internalPage == nil || InternalPage(address: trimmed) != internalPage)
        var matches = PaletteTabMatches()
        var leadingDates: [UUID: Date] = [:]
        for candidate in candidates {
            if case .favorite(let favorite) = candidate.match, let tab = session.favoriteTabs[favorite.id], tab.id == selectedTabID { continue }
            if case .tab(let tab) = candidate.match, tab.id == selectedTabID { continue }
            let titles = candidate.titles.map { $0.lowercased() }
            if mayLead, titles.contains(where: { $0.hasPrefix(query) }) || candidate.urls.contains(where: { Self.textBegins(tabTitle: "", url: $0, query: query) }) {
                matches.leading.append(candidate.match)
                leadingDates[candidate.match.id] = candidate.lastActivatedAt
            } else if titles.contains(where: { $0.contains(query) }) || candidate.urls.contains(where: { $0.absoluteString.lowercased().contains(query) }) {
                matches.others.append(candidate.match)
            }
        }
        matches.leading = Array(matches.leading.sorted { leadingDates[$0.id] ?? .distantPast > leadingDates[$1.id] ?? .distantPast }.prefix(5))
        matches.others = Array(matches.others.prefix(5 - matches.leading.count))
        return matches
    }

    /// Whether the lowercased text begins the lowercased title, or the address once both drop their `http` or `https` scheme and `www.`, so `git`, `github.com/a`, and `https://www.github.com` begin `https://github.com/a`.
    static func textBegins(tabTitle: String, url: URL?, query: String) -> Bool {
        if tabTitle.hasPrefix(query) { return true }
        let typed = bareAddress(query)
        guard !typed.isEmpty, let url else { return false }
        return bareAddress(url.absoluteString.lowercased()).hasPrefix(typed)
    }

    private static func bareAddress(_ address: String) -> Substring {
        var address = Substring(address)
        for scheme in ["https://", "http://"] where address.hasPrefix(scheme) { address = address.dropFirst(scheme.count) }
        if address.hasPrefix("www.") { address = address.dropFirst(4) }
        return address
    }
}

/// Moves the palette's selection with Up and Down while its field has the keyboard focus and no input method is composing text in it. The monitor sees the keys before the field's editor, which would move the caret to the text's start or end; other keys, and arrows with a modifier, go on to the field.
private struct PaletteArrowKeys: NSViewRepresentable {
    let isActive: Bool
    let move: (Int) -> Void
    let optionReturn: () -> Void
    /// Whether Delete in an empty field runs `backspace` instead of reaching the field.
    var isBackspaceActive = false
    var backspace: () -> Void = {}

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.isActive = isActive
        view.move = move
        view.optionReturn = optionReturn
        view.isBackspaceActive = isBackspaceActive
        view.backspace = backspace
    }

    /// Lies behind the field and takes no clicks.
    final class MonitorView: NSView {
        var isActive = false
        var move: ((Int) -> Void)?
        var optionReturn: (() -> Void)?
        var isBackspaceActive = false
        var backspace: (() -> Void)?
        private var monitor: Any?

        // A window that closes releases its views without moving them out of it first.
        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if self.isActive, event.window === self.window,
                   event.modifierFlags.intersection([.command, .shift, .option, .control]) == [.option],
                   [36, 76].contains(event.keyCode),
                   (self.window?.firstResponder as? NSTextView)?.hasMarkedText() != true {
                    self.optionReturn?()
                    return nil
                }
                // Delete with nothing left to delete, and no composition under way, leaves command mode.
                if self.isBackspaceActive, event.window === self.window, event.keyCode == 51,
                   event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
                   let editor = self.window?.firstResponder as? NSTextView, editor.string.isEmpty, !editor.hasMarkedText() {
                    self.backspace?()
                    return nil
                }
                guard let step = self.step(for: event) else { return event }
                self.move?(step)
                return nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func step(for event: NSEvent) -> Int? {
            guard isActive, let window, event.window === window,
                  event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
                  (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return nil }
            switch event.keyCode {
            case 125: return 1
            case 126: return -1
            default: return nil
            }
        }
    }
}

/// The palette's Web Store rows (`docs/web-store.md`, Entry points), each with the identifier of the extension it installs, which name no Persona.
struct PaletteWebStoreRows: Equatable {
    /// With an ellipsis, as both rows open the store sheet and its review before anything installs.
    static var pageTitle: String { localized("Install Extension from This Page\u{2026}") }
    static var typedTitle: String { localized("Install from the Web Store\u{2026}") }
    /// Install Extension from This Page: the extension of the store page that the selected tab shows, once the typed words begin the row's name or the text names that extension, as the page's address does, which the palette starts with when it edits the current address.
    var pageExtension: String?
    /// Install from the Web Store, below the primary row: another extension that the text names, as a store page's address or a bare identifier.
    var typedExtension: String?

    init() {
        self.pageExtension = nil
        self.typedExtension = nil
    }

    /// The rows for the typed text and the address of the selected tab's page, nil while no tab shows a page.
    init(text: String, pageURL: URL?) {
        let typed = WebStore.extensionID(from: text)
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let page = pageURL.flatMap(WebStore.extensionID(in:)), typed == page || (!words.isEmpty && (Self.pageTitle.lowercased().hasPrefix(words) || "install extension from this page".hasPrefix(words))) {
            pageExtension = page
        }
        typedExtension = typed == pageExtension ? nil : typed
    }
}

/// The task, destination and visible document reviewed in the palette.
@MainActor struct AskAgentOffer {
    let task: String
    private let personaID: UUID
    private let spaceID: UUID
    private let tabID: UUID?
    private let documentID: UUID?
    private let url: URL?
    private let sharedTitle: String?

    init?(text: String, canRunSession: Bool, context: @autoclosure () -> AgentComposerContext) {
        let task = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canRunSession, task.split(whereSeparator: \.isWhitespace).count >= 2 else { return nil }
        self.task = task
        let context = context()
        personaID = context.personaID
        spaceID = context.spaceID
        tabID = context.tab?.id
        documentID = context.tab?.documentID
        url = context.tab?.url
        sharedTitle = context.attachableTab?.title
    }

    var title: String { localized("Ask Agent: \u{201C}\(task)\u{201D}") }
    var sharingDetail: String { sharedTitle.map { localized("Shares \($0)") } ?? localized("No page shared") }

    func matches(_ context: AgentComposerContext) -> Bool {
        context.personaID == personaID && context.spaceID == spaceID && context.tab?.id == tabID &&
            context.tab?.documentID == documentID && context.tab?.url == url &&
            (context.attachableTab != nil) == (sharedTitle != nil)
    }
}

/// The command palette over a window of either kind, with the dimming behind it that a click dismisses. Each opening gets a fresh palette, which arrives with its origin's motion; closing fades out the palette and the dimming, then removes both.
struct CommandPaletteLayer: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    /// The frame of the address pill that a palette opened from the pill comes out of.
    let addressPillFrame: CGRect?
    /// The window's width, which with the pill's frame sets the line that such a palette travels along.
    let windowWidth: CGFloat
    /// How far the address pill has moved toward the palette.
    @Binding var addressPillPull: CGSize
    /// The displayed palette mode. It stays set while the palette closes because removal transitions do not run in this window.
    @State private var shownPaletteMode: CommandPaletteMode?
    @State private var isPaletteLeaving = false
    /// Set after the hidden warm-up palette is drawn.
    @State private var isPaletteWarm = false
    /// The palette's entry motion, fixed when it opens.
    @State private var paletteMotion = PaletteMotion()

    /// A window without an address pill leaves out the pill's frame and pull and the width that places the palette relative to the pill.
    init(session: BrowserSession, addressPillFrame: CGRect? = nil, windowWidth: CGFloat = 0, addressPillPull: Binding<CGSize> = .constant(.zero)) {
        self.session = session
        self.addressPillFrame = addressPillFrame
        self.windowWidth = windowWidth
        _addressPillPull = addressPillPull
    }

    var body: some View {
        ZStack {
            if shownPaletteMode != nil {
                ArchColor.scrim(isPaletteLeaving ? 0 : 0.15)
                    .onTapGesture { windowModel.dismissCommandPalette() }
                    .transition(.opacity)
            }
            // Drawing a hidden palette once as the window opens builds the text field, material, and fonts before the first visible palette opens. Otherwise, that palette would appear only after its arrival animation ends.
            if !isPaletteWarm {
                CommandPaletteView(session: session, mode: .newTab, isWarmUp: true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { isPaletteWarm = true } }
            }
            if let mode = shownPaletteMode {
                // Each opening gets a fresh view, with reset text and a focused field, even if the previous palette is still leaving.
                CommandPaletteView(session: session, mode: mode, isLeaving: isPaletteLeaving, arrivalOffset: paletteMotion.arrival,
                                   onArrival: { addressPillPull = paletteMotion.pull })
                    .id(windowModel.commandPaletteGeneration)
            }
        }
        .onAppear { shownPaletteMode = windowModel.commandPaletteMode }
        .onChange(of: windowModel.commandPaletteMode) { _, mode in
            guard mode == nil else {
                isPaletteLeaving = false
                // Open Location asks for the pill, which a hidden sidebar or a small window does not show; the palette then opens as other shortcuts open it.
                let origin = windowModel.commandPaletteOrigin == .addressPill && addressPillFrame == nil ? .keyboard : windowModel.commandPaletteOrigin
                paletteMotion = PaletteMotion(origin: origin, pill: addressPillFrame, windowWidth: windowWidth)
                if paletteMotion.pull == .zero { withAnimation(.paletteIn(from: .addressPill)) { addressPillPull = .zero } }
                return withAnimation(.paletteIn(from: origin)) { shownPaletteMode = mode }
            }
            withAnimation(.paletteOut) { isPaletteLeaving = true }
            // The pill returns as the palette leaves.
            withAnimation(.paletteIn(from: .addressPill)) { addressPillPull = .zero }
            let generation = windowModel.commandPaletteGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + Animation.paletteOutDuration) {
                // A palette reopened during this delay has a new generation and stays until it finishes closing.
                guard windowModel.commandPaletteGeneration == generation else { return }
                shownPaletteMode = nil
                isPaletteLeaving = false
            }
        }
    }
}

/// Uses the system's glass on macOS 26 and later; earlier versions use the system material with a shadow. The glass is a separate layer behind the content, outside any glass container: glass applied to the content draws its text vibrant, as gray as the placeholder, and a container draws its glass over the content.
struct PaletteSurface<S: Shape>: ViewModifier {
    let shape: S

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.background(Color.clear.glassEffect(.regular, in: shape))
        } else {
            content
                .background(.regularMaterial, in: shape)
                .shadow(color: ArchColor.shadow(0.2), radius: 20, y: 6)
        }
    }
}

/// The palette enters from `offset` with a blur and exits the same way. A shortcut raises it a little from below; a sidebar control brings it from the sidebar's side; the address pill sends it out along the line from the pill.
struct CommandPaletteAppearance: ViewModifier {
    let offset: CGSize
    let isHidden: Bool

    /// The sidebar sits on the leading side.
    static func offset(from origin: CommandPaletteOrigin) -> CGSize {
        origin == .keyboard ? CGSize(width: 0, height: 16) : CGSize(width: -32, height: 0)
    }

    func body(content: Content) -> some View {
        content
            .offset(isHidden ? offset : .zero)
            .blur(radius: isHidden ? 10 : 0)
            .opacity(isHidden ? 0 : 1)
    }
}

/// The palette's entry motion: where it starts and how far the address pill moves toward it.
struct PaletteMotion {
    var arrival = CommandPaletteAppearance.offset(from: .keyboard)
    var pull = CGSize.zero
    /// How far the palette travels into place from the pill, and the pill toward it.
    static let distance: CGFloat = 40

    init() {}

    /// From the address pill, the palette moves along the line from the pill's center to the search field's center. The pill moves the same distance in the same direction as it fades out.
    init(origin: CommandPaletteOrigin, pill: CGRect?, windowWidth: CGFloat) {
        guard origin == .addressPill, let pill, windowWidth > 0 else {
            arrival = CommandPaletteAppearance.offset(from: origin)
            return
        }
        let dx = windowWidth / 2 - pill.midX
        let dy = CommandPaletteView.top + CommandPaletteView.fieldHeight / 2 - pill.midY
        let length = max((dx * dx + dy * dy).squareRoot(), 1)
        let (ux, uy) = (dx / length, dy / length)
        arrival = CGSize(width: -ux * Self.distance, height: -uy * Self.distance)
        pull = CGSize(width: ux * Self.distance, height: uy * Self.distance)
    }
}

extension Animation {
    /// Something that appears arrives fast and slows to a stop. A shortcut opens the palette twice as fast as a sidebar control.
    static func paletteIn(from origin: CommandPaletteOrigin) -> Animation {
        .timingCurve(0.16, 1, 0.3, 1, duration: origin == .keyboard ? 0.16 : 0.32)
    }
    /// Something that leaves starts slowly and speeds away.
    static let paletteOut = Animation.timingCurve(0.7, 0, 0.84, 0, duration: paletteOutDuration)
    static let paletteOutDuration = 0.2
}

/// One row of the command palette: a symbol, a title, an optional second line, and dim trailing text.
struct PaletteRow: View {
    let symbol: String
    /// The symbol's style in place of the rows' secondary color, such as an internal page's own color.
    var symbolStyle: AnyShapeStyle?
    /// A site's icon, drawn as a tab row draws one, in place of `symbol`.
    var icon: NSImage?
    let title: String
    /// A second line when the action needs a sharing disclosure.
    var subtitle: String?
    /// What adds the command, in a resting chip before the title: Arch, the developer tools, or a plugin. Other rows have none, and their titles start where they did.
    var badge: String?
    /// Dim text at the trailing end, such as the plugin that adds a command or a history page's site. It keeps its width, so a long title truncates first.
    var detail: String?
    /// The first row, which acts on the text as typed, has a heavier title.
    var isPrimary = false
    var isSelected = false

    private var titleText: some View {
        Text(title)
            .font(.system(size: 15, weight: isPrimary ? .medium : .regular))
            .truncationMode(title.contains("://") ? .middle : .tail)
    }

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let icon {
                    // Square, as every other list draws a site's icon, and centered in the rows' symbol column.
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .frame(width: 18, height: 18)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(symbolStyle ?? AnyShapeStyle(.secondary))
                }
            }
            .frame(width: 20)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                if let badge {
                    HStack(spacing: 8) {
                        Text(badge)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .frame(height: 20)
                            .archChip()
                            .fixedSize()
                        titleText
                    }
                } else {
                    titleText
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if let detail {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .contentShape(Rectangle())
        .modifier(PaletteRowHighlight(isSelected: isSelected))
    }
}

/// A command palette row for an open tab: its icon, its title, and Switch to Tab, which names the tab's space when it is not the window's current one.
struct PaletteTabRow: View {
    @ObservedObject var tab: Tab
    var spaceName: String?
    var isSelected = false

    var body: some View {
        HStack(spacing: 14) {
            // Square, as every other list draws a tab's icon, and centered in the rows' symbol column.
            TabIconView(tab: tab, symbolSize: 15)
                .frame(width: 18, height: 18)
                .frame(width: 20)
            Text(tab.shownTitle)
                .font(.system(size: 15))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Text(spaceName.map { localized("Switch to Tab in \($0)") } ?? localized("Switch to Tab"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .contentShape(Rectangle())
        .modifier(PaletteRowHighlight(isSelected: isSelected))
    }
}

extension View {
    /// Runs `action` on a click and on the accessibility press, which a tap gesture alone does not answer.
    func paletteAction(_ action: @escaping () -> Void) -> some View {
        onTapGesture(perform: action)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

/// Highlights a row under the pointer. The selected row, which Return runs and Up and Down move, the first row until then, keeps an accent highlight. The highlight's corners follow the results panel's corners, offset inward by the panel's inset.
struct PaletteRowHighlight: ViewModifier {
    static let panelRadius: CGFloat = 26
    static let panelInset: CGFloat = 8

    var isSelected = false
    @State private var isHovering = false
    @Environment(\.archControlColors) private var controlColors
    @Environment(\.colorScheme) private var colorScheme

    // The keyboard's row keeps the accent, since the palette's surface is a material the row selection fill would vanish on; the pointer's row takes the shared row hover fill.
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: Self.panelRadius - Self.panelInset, style: .continuous)
                .fill(isSelected ? ArchColor.keyboardRowFill(isHovering: isHovering) : isHovering ? controlColors.rowHoverFill(in: colorScheme) : .clear))
            .onHover { isHovering = $0 }
    }
}

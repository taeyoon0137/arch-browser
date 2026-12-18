// The agent panel replaces the page reader in a main or small window's trailing column, at the width the user drags its leading edge to (docs/agents.md, The agent panel).
// It shows a new-task composer, one session's conversation, or an outside client's steps and pending cards.
// The bottom bar's agents menu lists active sessions and outside clients and offers Stop All Agents. A space symbol gets a dot while its session waits for the user.
// `Agent` owns the views. This file supplies the reader's reply rendering and the window's link and tab actions.
import Agent
import AI
import Controls
import SwiftUI

/// What the agent panel shows.
public enum AgentPanelContent: Equatable {
    case composer(AgentComposerContext)
    case session(UUID)
    /// An outside client's panel, by its grant's ID.
    case client(UUID)
}

/// The window's trailing agent panel column: a client's panel, the composer, or a session.
struct AgentPanelColumn: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    // The panel's buttons are Arch's shared controls, which take a private window's palette from the window (`SpaceThemeModifier`).
    @ViewBuilder var body: some View {
        if case .client(let ownerID) = windowModel.agentPanel, let agents = session.agents {
            AgentPanel(model: agents.panel, ownerID: ownerID, close: windowModel.hideAgentPanel, handedPage: handedPage,
                       tabIcon: { [session] id in session.allTabs.first { $0.id == id }.map { AnyView(TabIconView(tab: $0)) } })
                .modifier(TrailingColumnWidth())
                .background(PageFrameShape().fill(AgentPanelColumn.fill(in: colorScheme)))
                .overlay(PageFrameShape().strokeBorder(ArchColor.frameEdge).allowsHitTesting(false))
                .modifier(DisplacedDim())
                // While its page is expanded, the panel recedes and dims with the page area, as under Peek.
                .modifier(PeekRecede(isCovered: windowModel.isAgentPageExpanded))
                .padding(EdgeInsets(top: BrowserWindowView.pageMargin, leading: 0, bottom: BrowserWindowView.pageMargin, trailing: BrowserWindowView.pageMargin))
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
        } else if let content = windowModel.agentPanel, let agents = session.agents {
            AgentPanelFrame(agents: agents, permissions: session.sitePermissions, content: content, actions: actions, keepTabs: windowModel.panelKeepTabsAction)
                .environment(\.agentFieldFocusRequest, windowModel.agentFieldFocusRequests)
                .background(AgentPanelFocusAnchor(windowModel: windowModel))
                .modifier(TrailingColumnWidth())
                .modifier(DisplacedDim())
                .modifier(PeekRecede(isCovered: windowModel.isAgentPageExpanded))
                // The page's own margin separates it from the panel.
                .padding(EdgeInsets(top: BrowserWindowView.pageMargin, leading: 0, bottom: BrowserWindowView.pageMargin, trailing: BrowserWindowView.pageMargin))
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
        }
    }

    /// A translucent shade over the window's own background, slightly darker than it, in place of an opaque fill.
    static func fill(in scheme: ColorScheme) -> Color { ArchColor.shade(in: scheme) }

    private var actions: AgentPanelActions {
        AgentPanelActions(formatReply: PageReply.text,
                          openLink: { [windowModel] url in
                              guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
                              windowModel.openReplyLink(url, in: windowModel.personaID)
                          },
                          showTab: { [windowModel] id in windowModel.showAgentTab(id) },
                          openAISettings: { [session] in session.pageAssistant.showAISettings?() },
                          signIn: { [session] provider in session.signInToAgentTool?(provider) },
                          openModelSettings: session.showAgentModelSettings,
                          showReadTab: { [windowModel] id in windowModel.showReadTab(id) },
                          newTask: { [windowModel] in windowModel.showAgentComposer() },
                          toggleConversations: { [windowModel] in
                              withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { windowModel.showsAgentConversations.toggle() }
                          }, currentTabID: { [windowModel] in windowModel.selectedTabID },
                          tabIcon: { [session] id in session.allTabs.first { $0.id == id }.map { AnyView(TabIconView(tab: $0)) } },
                          handedPage: handedPage)
    }

    /// `hand_to_user`'s page while this window's agent panel holds the tab, for the conversation or client panel whose card hands it over.
    private var handedPage: (UUID) -> AnyView? {
        { [windowModel, session] id in
            guard windowModel.agentPanelTabID == id, let tab = session.tabs.first(where: { $0.id == id }) else { return nil }
            return AnyView(AgentPanelPage(tab: tab, session: session))
        }
    }
}

/// `hand_to_user`'s page inside its hand-off card in the agent panel, as an output block: the live page while the panel shows it, at the panel's page zoom (`AgentPanelMetrics.handedPageZoom`), where it takes clicks, keys, and its own scrolling, the block's only scroller, as in a pane; or the placeholder with Bring Back once an explicit selection took it elsewhere (window rule 2). The card's note, Cancel, and Done stay below it. Expand Page moves the page out of the block from the first frame: the card stands in the block's place at its size, with Expand Page on its corner, and grows over the page area at the site's zoom with Peek's interaction (`AgentPageExpansionOverlay`), while the block holds its place in the placeholder fill with a notice, dimmed with the panel; the card's return runs this backward.
private struct AgentPanelPage: View {
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.spaceTheme) private var theme
    @ObservedObject var tab: Tab
    let session: BrowserSession
    /// The block's frame in the window's content view, from its top leading corner, where the expanded page grows from.
    @State private var frameInWindow: CGRect = .zero
    /// Whether Expand Page waits for the block's look.
    @State private var isCapturing = false

    private var isExpanded: Bool { windowModel.agentPageExpansion?.tabID == tab.id }

    var body: some View {
        Group {
            if windowModel.showsInAgentPanel(tab), !isExpanded {
                WebContentsHostView(contentView: tab.webContents.view, cornerRadius: AgentOutputBlock.cornerRadius,
                                    hidesPageFromAccessibility: session.prompts.current(for: tab.id) != nil)
                    .accessibilityLabel(tab.shownTitle)
                    // Back from the expanded card, the block's look covers it as the landing card showed it, or without one the page's last look, filling the block's width from its top, and gives way to the page at once once the page has taken the panel's zoom behind it, as the still it is.
                    .overlay {
                        if let image = windowModel.agentPageBlockImage ?? windowModel.agentPageReturnImage {
                            Color.clear
                                .overlay(alignment: .top) {
                                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: AgentOutputBlock.cornerRadius, style: .continuous))
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                                .transition(.identity)
                        }
                    }
                    // The tab's own cards, such as a passkey or sign-in step, show over the page in the block as over a pane, at the block's width; the block is the only place that shows the page (window rule 1).
                    .overlay {
                        PanePromptLayer(prompts: session.prompts, promptID: tab.id, pageView: tab.webContents.view, isOnScreen: true, isFocusedPane: true,
                                        isCovered: false, cornerRadius: AgentOutputBlock.cornerRadius, leadingClearance: 0, selectPane: {})
                    }
                    .overlay(alignment: .topTrailing) {
                        ArchPageCornerButton(symbol: "arrow.up.left.and.arrow.down.right", label: localized("Expand Page"), action: expand)
                            .padding(ArchPageCornerButton.inset)
                    }
            } else if windowModel.showsInAgentPanel(tab) {
                // The expanded card shows the page (window rule 1). Until the card stands over the block, the block shows its look; then, under the card from its first frame, it holds its place empty, with a notice.
                if windowModel.isAgentPageCardPlaced {
                    inUseView
                } else {
                    blockLook
                }
            } else if windowModel.agentPanelTabID == tab.id {
                ShownElsewhereView(tab: tab, inAgentPanel: true)
            } else {
                // The page has left the panel, as for a small window, and the block holds its place empty as it goes (window rule 1).
                placeholderFill
                    .accessibilityHidden(true)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frameInWindow = $0 }
    }

    /// The block's place while the expanded card shows its page: the placeholder fill that a moved element leaves (`ArchColor.placeholderFill`), with the notice that the page is in use in this window.
    private var inUseView: some View {
        placeholderFill
            .overlay {
                Text(localized("In use in this window"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(12)
            }
            .allowsHitTesting(false)
    }

    /// The block's place while its page is elsewhere: the placeholder fill that a moved element leaves (`ArchColor.placeholderFill`).
    private var placeholderFill: some View {
        RoundedRectangle(cornerRadius: AgentOutputBlock.cornerRadius, style: .continuous)
            .fill(ArchColor.placeholderFill(in: colorScheme, isPrivate: theme.isPrivate))
            .allowsHitTesting(false)
    }

    /// The block's look, filling the block's width from its top, or its place empty without one.
    private var blockLook: some View {
        placeholderFill
            .overlay(alignment: .top) {
                if let image = windowModel.agentPageBlockImage {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: AgentOutputBlock.cornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }

    /// Takes the block's look from the window's own pixels while the page still shows there at the panel's zoom, then expands the page from the block's frame with it, which covers the card's first frames (`BrowserWindowModel.agentPageBlockImage`). The window's pixels leave the page as it is, where the engine's capture would redraw it without the panel's zoom for a moment; without it (`WindowSnapshot` answers within 0.3 seconds) the engine's capture stands in, and without either the card has no look.
    private func expand() {
        guard !isCapturing else { return }
        isCapturing = true
        let expand = { (image: NSImage?) in
            isCapturing = false
            windowModel.expandAgentPage(tab, from: windowFrame, blockImage: image)
        }
        WindowSnapshot.capture(tab.webContents.view) { image in
            DispatchQueue.main.async {
                if let image { return expand(image) }
                // Without the window's pixels, the engine's capture of the page at the panel's zoom stands in, so the card still leaves the block with a look.
                tab.webContents.captureViewport { look in
                    if Thread.isMainThread { expand(look) } else { DispatchQueue.main.async { expand(look) } }
                }
            }
        }
    }

    /// The block's frame in the window's coordinates, from its bottom left corner, or nil while it has none.
    private var windowFrame: CGRect? {
        guard let window = windowModel.nsWindow, let content = window.contentView, !frameInWindow.isEmpty else { return nil }
        let local = content.isFlipped ? frameInWindow
            : CGRect(x: frameInWindow.minX, y: content.bounds.height - frameInWindow.maxY, width: frameInWindow.width, height: frameInWindow.height)
        return content.convert(local, to: nil)
    }
}

/// The agent panel's frame around the composer or a session's conversation: its title row with New Agent Task and Close, and the content below.
private struct AgentPanelFrame: View {
    @ObservedObject var agents: AgentService
    @ObservedObject var permissions: SitePermissionStore
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let content: AgentPanelContent
    let actions: AgentPanelActions
    let keepTabs: (() -> Void)?
    @State private var swipeReveal: CGFloat?
    @Namespace private var accessNamespace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // The sidebar of earlier conversations slides in from the leading edge and pushes the panel's content aside, which keeps its width.
        GeometryReader { proxy in
            let sidebarWidth = min(AgentPanelFrame.sidebarWidth, proxy.size.width * 0.8)
            let travel = sidebarWidth + 1
            let reveal = swipeReveal ?? (windowModel.showsAgentConversations ? travel : 0)
            HStack(spacing: 0) {
                AgentConversationSidebar(agents: agents, personaID: windowModel.personaID, currentID: currentSessionID)
                    .frame(width: sidebarWidth)
                    .opacity(reveal / travel)
                    .allowsHitTesting(reveal > 0)
                    .accessibilityHidden(reveal == 0)
                Divider().opacity(reveal / travel)
                VStack(spacing: 0) {
                    // A session's panel draws the one title bar itself, with the session's title, New Agent Task, and Close.
                    if let id = currentSessionID, agents.session(withID: id) != nil {
                        EmptyView()
                    } else {
                        titleBar
                    }
                    contentView
                }
                .frame(width: proxy.size.width)
            }
            .offset(x: reveal - travel)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .clipped()
            .background(SpaceSwipeView(prefersInnerScrolling: true,
                                       canBegin: { windowModel.showsAgentConversations ? $0 < 0 : $0 > 0 },
                                       onChange: { distance in
                                           swipeReveal = min(travel, max(0, (windowModel.showsAgentConversations ? travel : 0) + distance))
                                       },
                                       onEnd: { distance, velocity in
                                           let projected = (windowModel.showsAgentConversations ? travel : 0) + distance + velocity * 0.15
                                           withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                                               windowModel.showsAgentConversations = projected > travel / 2
                                               swipeReveal = nil
                                           }
                                       }))
        }
        .background(PageFrameShape().fill(AgentPanelColumn.fill(in: colorScheme)))
        .overlay(PageFrameShape().strokeBorder(ArchColor.frameEdge).allowsHitTesting(false))
        .onChange(of: windowModel.showsAgentConversations) { swipeReveal = nil }
    }

    /// The sidebar's width, which a narrow panel narrows to four fifths of its own.
    static let sidebarWidth: CGFloat = 260

    /// The session the panel shows, which the sidebar marks.
    private var currentSessionID: UUID? {
        if case .session(let id) = content { return id }
        return nil
    }

    /// The title bar, on the same measures as a session's: the sidebar of earlier conversations, the headline title, then Close.
    private var titleBar: some View {
        HStack(spacing: 12) {
            if let toggle = actions.toggleConversations {
                ArchIconButton(symbol: "sidebar.left", label: localized("Show Earlier Tasks"), action: toggle)
            }
            Text(isComposer ? localized("New Agent Task") : localized("Agent"))
                .font(AgentPanelTitleBar.titleFont)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            ArchIconButton(symbol: "xmark", label: localized("Close Agent Panel"), action: windowModel.hideAgentPanel)
        }
        .padding(.leading, AgentPanelTitleBar.leading)
        .padding(.trailing, AgentPanelTitleBar.trailing)
        .frame(height: AgentPanelTitleBar.height)
    }

    private var isComposer: Bool {
        if case .composer = content { return true }
        return false
    }

    @ViewBuilder private var contentView: some View {
            switch content {
            case .composer(let context):
                let note = permissions.agentPermissionNote(for: context.personaID, agentOnlyPersonaID: windowModel.session.agentOnlyPersonaID)
                AgentComposer(service: agents, context: context, actions: actions, permissionNote: note, accessNamespace: accessNamespace) {
                    windowModel.agentTaskDidStart($0.id, from: context)
                }
                // A new context, as from New Agent Task with another tab selected, starts a new draft.
                .id(context.id)
            case .client:
                // The column shows an outside client's panel on its own.
                EmptyView()
            case .session(let id):
                if let session = agents.session(withID: id) {
                    AgentSessionPanel(service: agents, session: session, actions: actions, keepTabs: keepTabs, accessNamespace: accessNamespace, close: windowModel.hideAgentPanel)
                        .id(id)
                } else {
                    Text("This session was deleted.", bundle: .module)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
    }
}

/// A connected program's current access and its panel. Disconnect keeps its grant and cancels its work. The sidebar's list scrolls the rows and gives them its inset.
struct ConnectedAgentRows: View {
    @ObservedObject var agents: AgentService

    var body: some View {
        let connected = agents.connectedClients
        if !connected.isEmpty {
            VStack(spacing: 2) {
                ForEach(connected) { ConnectedAgentRow(agents: agents, grant: $0) }
            }
        }
    }
}

/// Drawn as a plugin's sidebar row, with the access and "Persona / Space" on a second line.
private struct ConnectedAgentRow: View {
    let agents: AgentService
    let grant: AgentGrant
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @State private var isHovering = false

    var body: some View {
        let name = grant.client.displayName
        let access = "\(grant.level.localizedTitle) \u{00B7} \(agents.place(of: grant))"
        HStack(spacing: 8) {
            Button { windowModel.showClientPanel(grant.id) } label: {
                HStack(spacing: 8) {
                    Image(systemName: agents.pluginGrants.contains(where: { $0.id == grant.id }) ? "puzzlepiece.extension" : "terminal")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).font(.system(size: 14)).lineLimit(1).truncationMode(.tail)
                        Text(access).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.archPlain)
            .help("\(name)\n\(access)")
            .accessibilityLabel(localized("Show \(name)"))
            .accessibilityValue(access)
            TabRowButton(symbol: "xmark", label: localized("Disconnect \(name)"), help: localized("Disconnect \(name)")) { agents.stopClient(grant.id) }
        }
        // A two-line row's measures; its Disconnect button sits beside the row's own button, so the row draws its fill itself.
        .padding(.leading, ArchRowSize.twoLine.leadingPadding)
        .padding(.trailing, ArchRowSize.twoLine.trailingPadding)
        .frame(height: ArchRowSize.twoLine.height)
        .archRowFill(isHovering: isHovering)
        .onHover { isHovering = $0 }
    }
}

/// A dot on the bottom bar's symbol of a space other than the window's own while a session of that space waits for the user. It follows the symbol's scale.
struct AgentWaitingDot: ViewModifier {
    let agents: AgentService?
    let spaceID: UUID
    let isCurrent: Bool
    let scale: CGFloat

    /// Only `agents` chooses the branch, which stays the same for the app's life, so switching spaces keeps the symbol's identity and its size and color animate.
    @ViewBuilder func body(content: Content) -> some View {
        if let agents {
            content.modifier(Mark(agents: agents, spaceID: spaceID, isCurrent: isCurrent, scale: scale))
        } else {
            content
        }
    }

    /// Draws `AgentWaitingDot`'s dot while a session of the space waits for the user.
    private struct Mark: ViewModifier {
        @ObservedObject var agents: AgentService
        let spaceID: UUID
        let isCurrent: Bool
        let scale: CGFloat

        func body(content: Content) -> some View {
            let isWaiting = !isCurrent && agents.spacesWaitingForUser.contains(spaceID)
            content
                .overlay {
                    if isWaiting {
                        Circle()
                            .fill(ArchColor.attention)
                            .frame(width: 5, height: 5)
                            // Beside the symbol's top trailing corner; scaling after the offset shrinks the distance with the symbol.
                            .offset(x: 6, y: -6)
                            .scaleEffect(scale)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityValue(isWaiting ? localized("An agent is waiting") : "")
        }
    }
}

/// An empty view behind the agent panel that gives the window model the panel's frame, by which Command-F pressed twice tells whether the keyboard is in the panel (`BrowserWindowModel.isAgentPanelFocused`).
private struct AgentPanelFocusAnchor: NSViewRepresentable {
    let windowModel: BrowserWindowModel

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        windowModel.agentPanelAnchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        windowModel.agentPanelAnchor = view
    }
}

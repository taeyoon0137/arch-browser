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

    // The panel's buttons are Arch's shared controls, which take a private window's palette from the window (`SpaceThemeModifier`).
    @ViewBuilder var body: some View {
        if case .client(let ownerID) = windowModel.agentPanel, let agents = session.agents {
            AgentPanel(model: agents.panel, ownerID: ownerID, close: windowModel.hideAgentPanel, handedPage: handedPage,
                       tabIcon: { [session] id in session.allTabs.first { $0.id == id }.map { AnyView(TabIconView(tab: $0)) } })
                .modifier(TrailingColumnWidth())
                .background(PageFrameShape().fill(AgentPanelColumn.fill))
                .overlay(PageFrameShape().strokeBorder(Color.primary.opacity(0.08)).allowsHitTesting(false))
                .padding(EdgeInsets(top: BrowserWindowView.pageMargin, leading: 0, bottom: BrowserWindowView.pageMargin, trailing: BrowserWindowView.pageMargin))
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
        } else if let content = windowModel.agentPanel, let agents = session.agents {
            AgentPanelFrame(agents: agents, permissions: session.sitePermissions, content: content, actions: actions, keepTabs: windowModel.panelKeepTabsAction)
                .modifier(TrailingColumnWidth())
                // The page's own margin separates it from the panel.
                .padding(EdgeInsets(top: BrowserWindowView.pageMargin, leading: 0, bottom: BrowserWindowView.pageMargin, trailing: BrowserWindowView.pageMargin))
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
        }
    }

    /// A translucent shade over the window's own background, slightly darker than it, in place of an opaque fill.
    static let fill = Color.black.opacity(0.08)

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

/// `hand_to_user`'s page inside its hand-off card in the agent panel, as an output block: the live page while the panel shows it, where it takes clicks, keys, and its own scrolling as in a pane, or the placeholder with Bring Back once an explicit selection took it elsewhere (window rule 2). The card's note, Cancel, and Done stay below it. Open in Small Window moves the tab into a small window of its own, which grows from the block, and the step goes on there as with the Small Window host.
private struct AgentPanelPage: View {
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var tab: Tab
    let session: BrowserSession
    /// The block's frame in the window's content view, from its top leading corner, where the small window starts to grow.
    @State private var frameInWindow: CGRect = .zero
    /// The page's last look, taken as Open in Small Window starts, which stands in for the page once it leaves the block, while the block fades away and the small window grows.
    @State private var departingImage: NSImage?
    @State private var isMoving = false

    var body: some View {
        Group {
            if windowModel.showsInAgentPanel(tab) {
                WebContentsHostView(contentView: tab.webContents.view, cornerRadius: AgentOutputBlock.cornerRadius)
                    .accessibilityLabel(tab.shownTitle)
                    .overlay { departingImageView }
                    .overlay(alignment: .topTrailing) {
                        ArchPageCornerButton(symbol: "arrow.up.left.and.arrow.down.right", label: localized("Open in Small Window"), action: moveToSmallWindow)
                            .padding(ArchPageCornerButton.inset)
                    }
            } else if windowModel.agentPanelTabID == tab.id {
                ShownElsewhereView(tab: tab, inAgentPanel: true)
            } else {
                // The page has left the panel, as for a small window, and the block fades away with its last look in its place (window rule 1).
                departingImageView
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frameInWindow = $0 }
    }

    /// The page's last look, filling the block from its top as the placeholder's image does, or nothing before one is taken.
    @ViewBuilder private var departingImageView: some View {
        if let departingImage {
            Color.clear
                .overlay(alignment: .top) {
                    Image(nsImage: departingImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
                .clipShape(RoundedRectangle(cornerRadius: AgentOutputBlock.cornerRadius, style: .continuous))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
            Color.clear.allowsHitTesting(false)
        }
    }

    /// Takes the page's last look, shows it over the page, then lets the page leave the conversation and shows it in a small window that grows from the block's frame on the screen with that look over its page, or, with Reduce Motion, appears without growing. A capture that does not arrive within a short time does not hold the move back, and a page the panel no longer shows by then stays where it is.
    private func moveToSmallWindow() {
        guard !isMoving else { return }
        isMoving = true
        var hasMoved = false
        let move = { (image: NSImage?) in
            guard !hasMoved else { return }
            hasMoved = true
            // A selection elsewhere while the capture was on its way took the page: the panel keeps its placeholder, and no small window takes the page back from there.
            guard windowModel.showsInAgentPanel(tab) else { isMoving = false; return }
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { departingImage = image }
            // The image draws over the page before the page leaves the block.
            DispatchQueue.main.async {
                let source = reduceMotion ? nil : screenFrame
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.25)) {
                    if session.moveAgentPanelTabToSmallWindow(tab, from: windowModel, growingFrom: source, snapshot: image) == nil {
                        departingImage = nil
                        isMoving = false
                    }
                }
            }
        }
        tab.webContents.captureViewport { move($0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { move(nil) }
    }

    /// The block's frame in screen coordinates, or nil while it has none.
    private var screenFrame: CGRect? {
        guard let window = windowModel.nsWindow, let content = window.contentView, !frameInWindow.isEmpty else { return nil }
        let local = content.isFlipped ? frameInWindow
            : CGRect(x: frameInWindow.minX, y: content.bounds.height - frameInWindow.maxY, width: frameInWindow.width, height: frameInWindow.height)
        return window.convertToScreen(content.convert(local, to: nil))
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
        .background(PageFrameShape().fill(AgentPanelColumn.fill))
        .overlay(PageFrameShape().strokeBorder(Color.primary.opacity(0.08)).allowsHitTesting(false))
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
            .buttonStyle(.plain)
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

/// The bottom bar's agents indicator, while a session's turn runs or an outside client is connected.
struct AgentsIndicator: View {
    @ObservedObject var session: BrowserSession

    var body: some View {
        if let agents = session.agents {
            AgentsIndicatorMenu(agents: agents)
        }
    }
}

/// The bottom bar's agents menu, which marks when an agent waits for the user.
private struct AgentsIndicatorMenu: View {
    @ObservedObject var agents: AgentService
    /// The cards that wait, which a client's row names, since a composer or a session in the column does not give way to a client's panel.
    @ObservedObject var approvals: AgentApprovals
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(agents: AgentService) {
        self.agents = agents
        approvals = agents.approvals
    }

    var body: some View {
        if agents.isAnyAgentActing {
            Menu {
                // A private window's sessions show only in that window, and a Persona's only in the Personas' windows.
                ForEach(agents.sessions.filter { $0.isTurnRunning && $0.privateSessionID == windowModel.privateSessionID }) { session in
                    let title = "\(session.title) \u{2014} \(agents.place(of: session))"
                    Button(session.state == .waitingForUser ? localized("\(title) \u{2014} Waiting for You") : title) {
                        windowModel.showAgentSession(session.id)
                    }
                }
                ForEach(agents.connectedClients) { grant in
                    let waits = approvals.pending.contains { $0.ownerID == grant.id }
                    Button(waits ? localized("\(grant.client.displayName) \u{2014} Waiting for You") : grant.client.displayName) { windowModel.showClientPanel(grant.id) }
                }
                Divider()
                Button(localized("Stop All Agents"), action: agents.stopAllAgents)
            } label: {
                ArchMenuIcon(symbol: "sparkles", size: .small)
                    .symbolEffect(.pulse, isActive: !reduceMotion)
            }
            // A small icon menu, as a Space's options.
            .archMenu(size: .small)
            .help(approvals.pending.isEmpty ? localized("Agents are working") : localized("An agent is waiting for you"))
            .accessibilityLabel(localized("Agents"))
        }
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
                            .fill(Color.accentColor)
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

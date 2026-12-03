// The agent panel replaces the page reader in a main or small window's trailing column, at the reader's width (docs/agents.md, The agent panel).
// It shows a new-task composer, one session's conversation, or an outside client's steps and pending cards.
// The bottom bar's agents menu lists active sessions and outside clients and offers Stop All Agents. A space symbol gets a dot while its session waits for the user.
// `Agent` owns the views. This file supplies the reader's reply rendering and the window's link and tab actions.
import Agent
import AI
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
    @Environment(\.spaceTheme) private var theme

    var body: some View {
        panel
            // The panel's small buttons take the sidebar's highlight under the pointer.
            .environment(\.agentButtonHoverFill, SidebarFill.buttonHover.color(in: colorScheme, isPrivate: theme.isPrivate))
    }

    @ViewBuilder private var panel: some View {
        if case .client(let ownerID) = windowModel.agentPanel, let agents = session.agents {
            AgentPanel(model: agents.panel, ownerID: ownerID, close: windowModel.hideAgentPanel)
                .frame(width: PageReaderColumn.width)
                .background(PageFrameShape().fill(AgentPanelColumn.fill))
                .overlay(PageFrameShape().strokeBorder(Color.primary.opacity(0.08)).allowsHitTesting(false))
                .padding(EdgeInsets(top: BrowserWindowView.pageMargin, leading: 0, bottom: BrowserWindowView.pageMargin, trailing: BrowserWindowView.pageMargin))
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
        } else if let content = windowModel.agentPanel, let agents = session.agents {
            AgentPanelFrame(agents: agents, permissions: session.sitePermissions, content: content, actions: actions, keepTabs: windowModel.panelKeepTabsAction)
                .frame(width: PageReaderColumn.width)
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
                          }, currentTabID: { [windowModel] in windowModel.selectedTabID })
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
                Button(action: toggle) { Image(systemName: "sidebar.left").padding(6).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .modifier(AgentButtonHover())
                    .padding(-6)
                    .help(localized("Show Earlier Tasks"))
                    .accessibilityLabel(localized("Show Earlier Tasks"))
            }
            Text(isComposer ? localized("New Agent Task") : localized("Agent"))
                .font(.headline)
            Spacer(minLength: 4)
            Button(action: windowModel.hideAgentPanel) { Image(systemName: "xmark").padding(6).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .modifier(AgentButtonHover())
                .padding(-6)
                .help(localized("Close Agent Panel"))
                .accessibilityLabel(localized("Close Agent Panel"))
        }
        .font(.body)
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 48)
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
    @Environment(\.colorScheme) private var colorScheme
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
            Button { agents.stopClient(grant.id) } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.borderless)
            .help(localized("Disconnect \(name)"))
            .accessibilityLabel(localized("Disconnect \(name)"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 10)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(isHovering ? SidebarFill.hover.color(in: colorScheme) : .clear))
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
                Image(systemName: "sparkles")
                    .font(.system(size: 11))
                    .symbolEffect(.pulse, isActive: !reduceMotion)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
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

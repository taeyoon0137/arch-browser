// Shared controls, metrics, and plain-language status words for the in-app agent panel (docs/agent-panel-design.md).
import AgentControl
import SwiftUI

extension EnvironmentValues {
    /// The fill behind a small borderless panel button under the pointer. The browser gives its sidebar's, so the panel's buttons answer the pointer as the sidebar's do; with no host it stays clear.
    @Entry public var agentButtonHoverFill: Color = .clear
}

/// A small borderless symbol button or menu in the panel: a soft rounded highlight behind it while the pointer is over it, in `agentButtonHoverFill`. It draws behind the button's own frame, so the layout does not change.
public struct AgentButtonHover: ViewModifier {
    @Environment(\.agentButtonHoverFill) private var fill
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false
    /// A text menu's label is as wide as its words, so its highlight takes the label's width, slop included, at the same 22-point height.
    private let fitsLabel: Bool

    public init() { fitsLabel = false }

    init(fitsLabel: Bool) { self.fitsLabel = fitsLabel }

    public func body(content: Content) -> some View {
        content
            // The highlight is the sidebar menu button's 26-by-22 shape, centered on the symbol; the button's own hit area stays as it was.
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isHovering && isEnabled ? fill : .clear).frame(width: fitsLabel ? nil : 26, height: 22))
            .onHover { isHovering = $0 }
            // A menu takes the pointer while it tracks, so the exit is never reported; clearing on close keeps the highlight from staying behind.
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in isHovering = false }
    }
}

/// The panel's sizes, as docs/agent-panel-design.md names them.
enum AgentPanelMetrics {
    /// The column's horizontal content inset.
    static let inset: CGFloat = 14
    static let titleSize: CGFloat = 13
    static let bodySize: CGFloat = 13
    static let supportingSize: CGFloat = 12
    static let detailSize: CGFloat = 11
    /// The inset inside a section box, and its corner radius.
    static let boxPadding: CGFloat = 10
    static let boxRadius: CGFloat = 12
    /// The user's message bubble: its inner padding, and the leading room that sets it apart from the agent's replies.
    static let bubblePadding = EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
    static let bubbleLeadingRoom: CGFloat = 36
    /// The tallest a card's page capture is drawn, so its answer buttons stay in view.
    static let captureMaxHeight: CGFloat = 160
    /// The longest side of the capture's larger view.
    static let largeCaptureMaxSide: CGFloat = 640
    /// The share of the panel's height that waiting cards may take; the transcript keeps the rest.
    static let pendingShare: CGFloat = 0.6
    static let pendingMinHeight: CGFloat = 180
}

/// The fills the panel uses, by role.
enum AgentPanelFill {
    /// The user's own messages and the attachment chip.
    static let user = Color.primary.opacity(0.07)
    /// Exact text the user reviews before a decision.
    static let exactText = Color.primary.opacity(0.06)
    /// Cards and boxes: the same translucent system fill as the field and the transcript's cards.
    static let box = Color(nsColor: .quaternarySystemFill)
}

extension AgentResultStatus {
    /// The step's mark: secondary for a step that went through, orange otherwise.
    var symbol: String {
        switch self {
        case .ok: return "checkmark.circle"
        case .denied: return "hand.raised"
        case .refused: return "nosign"
        case .timeout, .approvalPending: return "clock"
        case .stale, .error: return "exclamationmark.triangle"
        }
    }

    var tint: Color { self == .ok ? .secondary : .orange }
}

/// Offers its content at most `maxHeight` and takes only the height the content uses. `frame(maxHeight:)` would instead grow to the offered height, so a short card would push the transcript away.
struct AgentHeightCap: Layout {
    var maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        return content.sizeThatFits(ProposedViewSize(width: proposal.width, height: min(proposal.height ?? maxHeight, maxHeight)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Shows a session title and status beside an optional action.
struct AgentStateHeader<Action: View>: View {
    let title: String
    let status: String
    @ViewBuilder let action: Action

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: AgentPanelMetrics.titleSize, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                    .help(title)
                Spacer()
                action
            }
            Text(status).font(.system(size: AgentPanelMetrics.detailSize)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, AgentPanelMetrics.inset)
        .padding(.vertical, 8)
    }
}

/// Places panel content in a rounded section with consistent padding.
struct AgentSectionBox<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(AgentPanelMetrics.boxPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: AgentPanelMetrics.boxRadius, style: .continuous).fill(AgentPanelFill.box))
    }
}

/// A detail label and its content on one line, inside a section box, which gives the inset.
struct AgentDetailRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).foregroundStyle(.secondary)
            content
            Spacer(minLength: 0)
        }
        .font(.system(size: AgentPanelMetrics.supportingSize))
    }
}

/// Shows a compact button for a primary session action.
struct AgentPrimaryAction: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action).controlSize(.small)
    }
}

/// A state that lasts, such as the user's control of a session or its end, as one line above the transcript with the action that leaves it.
struct AgentStatusStrip: View {
    let symbol: String
    let text: String
    var actionTitle: String?
    var action: (() -> Void)?
    /// The action's help tag, such as its shortcut; the title when nil.
    var actionHelp: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let actionTitle, let action {
                AgentPrimaryAction(title: actionTitle, action: action)
                    .help(actionHelp ?? actionTitle)
            }
        }
        .font(.system(size: AgentPanelMetrics.supportingSize))
        .padding(.horizontal, AgentPanelMetrics.inset)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AgentPanelFill.user)
        .accessibilityElement(children: .combine)
    }
}

/// A step as one quiet line, shared by a session's transcript and an outside client's panel: its mark, the host's sentence, which the user can select, what went wrong in plain words, a warning when the page speaks to AI agents, Show Tab when it acted in a tab, and Show Result when the step kept its result's text.
struct AgentStepLine: View {
    let sentence: String
    let status: AgentResultStatus
    var addressesAgents = false
    var resultText: String?
    let showTab: (() -> Void)?
    @State private var showsResult = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: status.symbol)
                    .foregroundStyle(status.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(sentence)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if addressesAgents {
                        Text("This page contains text addressed to AI agents.", bundle: .module).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 0)
                if resultText != nil {
                    Button(showsResult ? localized("Hide Result") : localized("Show Result")) { showsResult.toggle() }
                        .buttonStyle(.link)
                        .help(localized("Show what this step returned"))
                }
                if let showTab {
                    Button(localized("Show Tab"), action: showTab)
                        .buttonStyle(.link)
                        .help(localized("Show the tab this step used"))
                }
            }
            if showsResult, let resultText {
                AgentStepResultText(text: resultText).padding(.leading, 18)
            }
        }
        .font(.system(size: AgentPanelMetrics.detailSize))
        .agentCopyMenu(sentence)
    }
}

/// Copies text to the general pasteboard.
enum AgentPasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

extension View {
    /// Copy in the view's context menu, for the text a row shows.
    func agentCopyMenu(_ text: String) -> some View {
        contextMenu {
            Button(localized("Copy")) { AgentPasteboard.copy(text) }
        }
    }
}

/// A step's result text as the step kept it, selectable, in a box that scrolls once it grows tall, with Copy Result.
struct AgentStepResultText: View {
    let text: String
    var maxHeight: CGFloat = 220
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AgentHeightCap(maxHeight: maxHeight) {
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
            }
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(AgentPanelFill.exactText))
            Button(copied ? localized("Copied") : localized("Copy Result")) {
                AgentPasteboard.copy(text)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            }
            .buttonStyle(.link)
            .font(.system(size: AgentPanelMetrics.detailSize))
        }
    }

    private var content: some View {
        Text(verbatim: text)
            .font(.system(size: AgentPanelMetrics.detailSize).monospaced())
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
    }
}

/// A context menu over a run of step lines: Copy Steps copies their sentences, and Show Result lists the steps that kept their result's text, which opens in a popover with Copy Result.
struct AgentStepsMenu: ViewModifier {
    let steps: [AgentStep]
    @State private var shown: Shown?

    struct Shown: Identifiable {
        let id: Int
        let step: AgentStep
    }

    func body(content: Content) -> some View {
        let results = Array(steps.enumerated()).filter { $0.element.resultText != nil }
        content
            .contextMenu {
                if !steps.isEmpty {
                    Button(localized("Copy Steps")) { AgentPasteboard.copy(steps.map(\.sentence).joined(separator: "\n")) }
                }
                if !results.isEmpty {
                    Menu(localized("Show Result")) {
                        ForEach(results, id: \.offset) { pair in
                            Button(pair.element.sentence) { shown = Shown(id: pair.offset, step: pair.element) }
                        }
                    }
                }
            }
            .popover(item: $shown) { shown in
                VStack(alignment: .leading, spacing: 8) {
                    Text(shown.step.sentence)
                        .font(.headline)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    AgentStepResultText(text: shown.step.resultText ?? "", maxHeight: 360)
                }
                .padding(12)
                .frame(width: 420, alignment: .leading)
            }
    }
}

/// Attach: an open panel for files and folders, several at once, whose paths join the draft as dropped files do.
struct AgentAttachButton: View {
    @Binding var draft: String
    var isEnabled = true

    var body: some View {
        Button(action: choose) {
            Image(systemName: "paperclip")
                .font(.callout)
                .padding(10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(AgentButtonHover())
        .padding(-10) // Expand the button's hit bounds without changing its original layout size.
        .foregroundStyle(.secondary)
        .disabled(!isEnabled)
        .help(localized("Attach Files or Folders"))
        .accessibilityLabel(localized("Attach Files or Folders"))
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = localized("Attach")
        let draft = $draft
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            draft.wrappedValue = AgentDropText.draft(draft.wrappedValue, appending: panel.urls.map { .file($0) })
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            panel.begin(completionHandler: done)
        }
    }
}

/// Hides details in a disclosure group whose title is secondary; the content keeps its own styles, so controls in it do not read as disabled.
struct AgentTechnicalDetails<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        DisclosureGroup {
            content
        } label: {
            Text(title)
                .font(.system(size: AgentPanelMetrics.detailSize))
                .foregroundStyle(.secondary)
        }
    }
}

/// Send or Stop as a filled circle in the accent color, gray while it has nothing to do.
struct AgentRoundButton: View {
    let symbol: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(isEnabled ? Color.accentColor : Color(nsColor: .tertiaryLabelColor)))
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-4)
        .disabled(!isEnabled)
    }
}

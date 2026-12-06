// Shared controls, metrics, and plain-language status words for the in-app agent panel (docs/agent-panel-design.md).
import AgentControl
import Controls
import SwiftUI

/// The agent panel's title row, shared by the new-task screen (`AgentPanelColumn`) and a session's header, so both rows are the same: 48 points high with toolbar icon buttons (`ArchButtonSize.regular`).
public enum AgentPanelTitleBar {
    public static let height: CGFloat = 48
    public static let leading: CGFloat = 16
    public static let trailing: CGFloat = 14
    /// The title's weight and font, which its rename field takes too, so the title does not change when editing starts.
    public static let titleWeight: Font.Weight = .semibold
    public static let titleFont: Font = .system(size: 13, weight: titleWeight)
}

/// How a waiting card comes and goes in a session's conversation and an outside client's panel: it rises a little as it fades in and sinks as it fades out, without a scale, since a card can hold a live page whose engine sizes it from its scaled frame. Reduce Motion only fades.
enum AgentCardMotion {
    static func transition(_ reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 12)), removal: .opacity.combined(with: .offset(y: 8)))
    }
}

/// The panel's sizes, as docs/agent-panel-design.md names them.
public enum AgentPanelMetrics {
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
    /// The share a hand-off card that shows its page may take, in the conversation and in an outside client's panel.
    static let handedPageCardShare: CGFloat = 0.75
    /// The height of the page `hand_to_user` hands to the user in the conversation, a site that scrolls in its own frame, and the least it shrinks to in a short transcript.
    static let handedPageHeight: CGFloat = 400
    static let handedPageMinHeight: CGFloat = 220
    /// The page zoom of the page `hand_to_user` hands to the user while the panel shows it, the same for every page and site; the expanded page shows at the site's own zoom (`EngineWebContents.placementZoom`). At the default column width the page's block is about 292 by 400 points, which at 100% gives pages a viewport narrower than a phone's. At 0.67 the viewport is about 436 CSS pixels wide: the sign-in forms of large sites fit whole, and 16-pixel body text draws at about 10.7 points. At 0.6 that text is about 9.6 points; at 0.75 and 0.8 the forms are cut off at the block's bottom.
    public static let handedPageZoom: Double = 0.67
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
            .archBox(cornerRadius: AgentPanelMetrics.boxRadius)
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
        Button(title, action: action).buttonStyle(.arch(.secondary, size: .small))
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
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme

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
        .background(colors.bubbleFill(in: colorScheme))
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
                        .buttonStyle(.arch(.link, size: .small))
                        .help(localized("Show what this step returned"))
                }
                if let showTab {
                    Button(localized("Show Tab"), action: showTab)
                        .buttonStyle(.arch(.link, size: .small))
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
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AgentHeightCap(maxHeight: maxHeight) {
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
            }
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(colors.quoteFill(in: colorScheme)))
            Button(copied ? localized("Copied") : localized("Copy Result")) {
                AgentPasteboard.copy(text)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            }
            .buttonStyle(.arch(.link, size: .small))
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
        // A small icon button, as a tab row's buttons are.
        ArchIconButton(symbol: "paperclip", label: localized("Attach Files or Folders"), size: .small, action: choose)
            .disabled(!isEnabled)
            // The button's frame reaches past its symbol, so the symbol lines up with the message box's text above it.
            .padding(.leading, -4)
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

/// Send or Stop: Arch's small round button, a filled circle in the accent color, gray while it has nothing to do.
struct AgentRoundButton: View {
    let symbol: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.arch(.round, size: .small))
            .disabled(!isEnabled)
    }
}

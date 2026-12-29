// Shared controls, metrics, and plain-language status words for the in-app agent panel (docs/agent-panel-design.md).
import AgentControl
import Controls
import SwiftUI

/// The agent panel's title row, shared by the new-task screen (`AgentPanelColumn`) and a session's header, so both rows are the same: 48 points high with toolbar icon buttons (`ArchButtonSize.regular`).
public enum AgentPanelTitleBar {
    public static let height: CGFloat = 48
    /// The insets put the sidebar symbol's and Close's marks the same distance from the panel's edges: Close's mark is narrower in its button, so its side takes less.
    public static let leading: CGFloat = 16
    public static let trailing: CGFloat = 13
    /// The title's weight and font, which its rename field takes too, so the title does not change when editing starts.
    public static let titleWeight: Font.Weight = .semibold
    public static let titleFont: Font = .system(size: 13, weight: titleWeight)
}

/// How a waiting card comes and goes in a session's conversation and an outside client's panel: it rises a little as it fades in, and what stands above covers it from the top as it fades out, without a scale, since a card can hold a live page whose engine sizes it from its scaled frame. Reduce Motion only fades.
enum AgentCardMotion {
    /// `isUnderBox` says that queued messages stand above the card and move over its place in the same motion. Their lower edge then uncovers the card. Whatever stands above always covers it as it goes, so the two never show through each other.
    static func transition(_ reduceMotion: Bool, isUnderBox: Bool = false) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: isUnderBox ? covering : .opacity.combined(with: .offset(y: 12)), removal: covering)
    }

    /// The box above uncovers a card as it comes and covers it as it goes.
    static let covering = AnyTransition.modifier(active: AgentCoveredCard(covered: 1), identity: AgentCoveredCard(covered: 0)).combined(with: .opacity)
}

/// Hides a card from its top, by the share of its height that the box above it has moved over.
private struct AgentCoveredCard: ViewModifier {
    let covered: CGFloat

    func body(content: Content) -> some View { content.clipShape(Uncovered(covered: covered)) }

    private struct Uncovered: Shape {
        var covered: CGFloat
        var animatableData: CGFloat {
            get { covered }
            set { covered = newValue }
        }

        func path(in rect: CGRect) -> Path {
            Path(CGRect(x: rect.minX, y: rect.minY + covered * rect.height, width: rect.width, height: max(0, (1 - covered) * rect.height)))
        }
    }
}

/// How a row joins a running turn, as a thought, a step such as running a command, a note or a reply arrives: it fades in as it rises 6 points over 0.2 seconds. A row the transcript keeps, as an answered question or a reply, takes its height as well (`unfolding`). With Reduce Motion it only fades. Rows that a session opens with, and text that streams into a row, do not animate.
enum AgentItemMotion {
    static func insertion(_ reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .opacity)
    }

    /// The row takes its height as it fades in, so that what stands under it moves down with it. The room a question leaves in the message box grows in the same motion, and the transcript above moves one way only.
    @MainActor static func unfolding(_ reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .modifier(active: AgentFoldRow(isShown: false), identity: AgentFoldRow(isShown: true)).combined(with: .opacity), removal: .opacity)
    }

    static func animation(_ reduceMotion: Bool) -> Animation {
        .easeOut(duration: reduceMotion ? 0.15 : 0.2)
    }
}

/// The panel's sizes, as docs/agent-panel-design.md names them.
public enum AgentPanelMetrics {
    /// The column's horizontal inset for text that stands on the panel itself, as the conversation. It is the box inset and a box's own 12 points, so text in and out of the boxes shares its edges.
    static let inset: CGFloat = 20
    /// The smaller inset of the filled boxes at the panel's end, the message box and the card above it, and the gap between them.
    static let boxInset: CGFloat = 8
    static let titleSize: CGFloat = 13
    static let bodySize: CGFloat = 13
    static let supportingSize: CGFloat = 12
    static let detailSize: CGFloat = 11
    /// The inset inside a section box, and its corner radius.
    static let boxPadding: CGFloat = 10
    static let boxRadius: CGFloat = 12
    /// The leading room that sets the user's message bubble apart from the agent's replies.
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

    var tint: Color { self == .ok ? ArchColor.secondaryLabel : ArchColor.warning }

    /// How the step ended, in a word or two, which an open step line and the activity log show.
    package var word: String {
        switch self {
        case .ok: return localized("Done")
        case .denied: return localized("You declined")
        case .refused: return localized("Refused")
        case .stale: return localized("The page changed")
        case .timeout: return localized("Timed out")
        case .approvalPending: return localized("Waiting for your decision")
        case .error: return localized("Failed")
        }
    }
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

/// A small copy button. After a click its symbol is a check mark for a moment, in the same room, so nothing beside it moves.
struct AgentCopyButton: View {
    let label: String
    let copy: () -> Void
    @State private var copied = false

    var body: some View {
        Button {
            copy()
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.arch(.icon(), size: .small))
        .help(label)
        .accessibilityLabel(copied ? localized("Copied") : label)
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
        .background(ArchColor.stripFill)
        .accessibilityElement(children: .combine)
    }
}

/// The session's watches that keep checking tabs, above the transcript in the status strip's fill: each names its tab and what it waits for, with Stop, and Stop All once there are several. Many watches scroll within the strip.
struct AgentWatchStrip: View {
    let watches: [AgentWatchRow]
    let stop: (String) -> Void
    let stopAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if watches.count > 1 {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(localized("Watches (\(watches.count))"))
                        .font(.system(size: AgentPanelMetrics.detailSize, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button(localized("Stop All"), action: stopAll).buttonStyle(.arch(.secondary, size: .small))
                }
            }
            AgentHeightCap(maxHeight: 132) {
                ViewThatFits(in: .vertical) {
                    rows
                    ScrollView { rows }
                }
            }
        }
        .font(.system(size: AgentPanelMetrics.supportingSize))
        .padding(.horizontal, AgentPanelMetrics.inset)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ArchColor.stripFill)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(watches) { watch in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "eye")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(watch.tabName)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(watch.condition)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    Button(localized("Stop")) { stop(watch.id) }
                        .buttonStyle(.arch(.secondary, size: .small))
                        .help(localized("Stop watching \(watch.tabName)"))
                        .accessibilityLabel(localized("Stop watching \(watch.tabName)"))
                }
            }
        }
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
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(ArchColor.resultFill))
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

/// Attach: an open panel for files and folders, several at once, which join the draft's attachments as dropped files do.
struct AgentAttachButton: View {
    @Binding var attachments: [AgentAttachment]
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
        let attachments = $attachments
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            attachments.wrappedValue = AgentAttachment.adding(panel.urls, to: attachments.wrappedValue)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            panel.begin(completionHandler: done)
        }
    }
}

/// The chevron of a line that opens, the same on a stage's name and on a transcript line: it points right when folded and down when open.
struct AgentDisclosureChevron: View {
    let isOpen: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            .accessibilityHidden(true)
    }
}

/// A transcript line that opens in place to show more, shared by thinking and step lines in running and finished turns. The whole line is one button with the stage's chevron and its 0.18 s motion; a line with nothing more to show stays plain, with no chevron. Accessories, such as Show Tab, sit beside the button, and the details open under it.
/// The label holds only SwiftUI text and symbols, and the button names itself: an AppKit-backed view, such as selectable text, inside a button's label made an assistive app's reading of it recurse without end (crash reports of 1 December). Selectable text belongs in the details.
struct AgentDisclosureLine<Label: View, Accessories: View, Details: View>: View {
    /// What the line says, which names the button for assistive apps.
    let title: String
    let canOpen: Bool
    @ViewBuilder let label: Label
    @ViewBuilder let accessories: Accessories
    @ViewBuilder let details: Details
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if canOpen {
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) { isOpen.toggle() }
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            label
                            AgentDisclosureChevron(isOpen: isOpen)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.archPlain)
                    .accessibilityLabel(Text(verbatim: title))
                    .accessibilityValue(Text(isOpen ? localized("Expanded") : localized("Collapsed")))
                } else {
                    label
                    Spacer(minLength: 0)
                }
                accessories
            }
            if canOpen, isOpen {
                details.transition(.opacity)
            }
        }
    }
}

/// What the agent thought, as one quiet line, "Thinking" with its first line, that opens to the whole text, which the user can select. A provider that reports thinking without its text gets a plain line that says so.
struct AgentThinkingLine: View {
    let text: String
    /// Whether the thinking may still be arriving: the transcript's newest item while the turn runs. Until it ends, a line with no text yet says only Thinking, not that the provider shared none.
    var isOngoing = false

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = trimmed.prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        let note = trimmed.isEmpty && !isOngoing ? localized("The provider did not share its thinking") : preview
        AgentDisclosureLine(title: note.isEmpty ? localized("Thinking") : localized("Thinking") + ", " + note, canOpen: !trimmed.isEmpty) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "brain")
                    .frame(width: 16)
                    .accessibilityHidden(true)
                if trimmed.isEmpty {
                    // The note that the provider shared none is one sentence with Thinking, so a long one wraps under Thinking rather than in a column of its own.
                    (Text(localized("Thinking")) + Text(verbatim: note.isEmpty ? "" : " \u{00B7} " + note).foregroundStyle(.tertiary))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(localized("Thinking"))
                        .layoutPriority(1)
                    // A first line of thinking stays on one line, since the line opens to all of it.
                    Text(verbatim: "\u{00B7} " + note)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .foregroundStyle(.secondary)
            // The line takes the row's width before the space after it does.
            .layoutPriority(1)
        } accessories: {
            EmptyView()
        } details: {
            Text(verbatim: trimmed)
                .font(.system(size: AgentPanelMetrics.detailSize))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 24)
        }
        .agentCopyMenu(trimmed.isEmpty ? localized("Thinking") : trimmed)
    }
}

/// What an open step line shows under its sentence: the tool it called, the tab it named, how it ended, and the result's text Arch kept for display.
struct AgentStepDetails: View {
    let step: AgentStep

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 2) {
                row(localized("Tool"), step.tool)
                if let handle = step.tabHandle { row(localized("Tab"), handle) }
                row(localized("Status"), step.status.word)
            }
            .font(.system(size: AgentPanelMetrics.detailSize))
            if let text = step.resultText {
                AgentStepResultText(text: text)
            }
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(verbatim: name).foregroundStyle(.tertiary)
            Text(verbatim: value)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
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

/// A count the window raises to put the keyboard in the agent panel's field again, as Command-F pressed twice does while the panel is open but not focused: the task field of a new task, or the message field of a session that has not ended.
public struct AgentFieldFocusRequestKey: EnvironmentKey {
    public static let defaultValue = 0
}

extension EnvironmentValues {
    public var agentFieldFocusRequest: Int {
        get { self[AgentFieldFocusRequestKey.self] }
        set { self[AgentFieldFocusRequestKey.self] = newValue }
    }
}

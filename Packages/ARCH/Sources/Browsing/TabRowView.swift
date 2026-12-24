// A sidebar tab row holds its icon, inline name field, hover buttons, badges, shortcut numbers while Command is held, and the new-tab row.
// Hover actions close, unload or delete a pinned tab, or return a pinned tab to its saved page. The inline field renames a tab or folder. An eye marks a tab an agent session watches.
import Agent
import AI
import AppKit
import ARCHPrivateAPI
import Controls
import SwiftUI

/// The buttons a tab's row shows under the pointer, in order.
enum TabRowHoverButton: Hashable {
    case goBackToSavedPage, close, unload, delete

    /// A tab off its saved site first gets a back button (bookmark rule 3). A regular tab then gets its close button. A pinned tab gets one button in the same place: an unload button while it has its page (bookmark rule 4), and a delete button once it has none, so deleting it takes a second click after the unload.
    static func buttons(isPinned: Bool, isLoaded: Bool, isOffSavedSite: Bool) -> [TabRowHoverButton] {
        var buttons: [TabRowHoverButton] = isOffSavedSite ? [.goBackToSavedPage] : []
        if !isPinned {
            buttons.append(.close)
        } else {
            buttons.append(isLoaded ? .unload : .delete)
        }
        return buttons
    }
}

/// One tab's row in a space's list in the sidebar; `SpaceTabsView` places it.
struct TabRowView: View {
    /// Observed, not only used by the actions: the split view fill, the shortcut number, and the folder items come from the session's lists, which the window model does not republish.
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @ObservedObject var tab: Tab
    @Environment(\.sidebarShortcutNumbers) private var shortcutNumbers
    @ObservedObject private var privateAPIFlags = PrivateAPIFlags.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.archControlColors) private var controlColors
    @Environment(\.spaceTheme) private var theme
    @Environment(\.isDraggingTab) private var isDraggingTab
    @State private var isHovering = false
    @State private var audioButtonFrame = CGRect.zero
    @State private var watchButtonFrame = CGRect.zero
    /// Mirrors the tab's muting for the accessibility action's name; only the user's mute or unmute changes it, so the row and its menu are not redrawn as the page's sound comes and goes.
    @State private var isAudioMuted = false

    private var isSelected: Bool { tab.id == windowModel.selectedTabID }
    /// The internal page the tab shows, such as `flags://` or `whats-new://`, whose name and symbol its row shows, selected or not, as the address pill and the window's title do, instead of its file.
    private var internalPage: InternalPage? { InternalPage(url: tab.url) }
    /// The row's title: the internal page's name, or the tab's title (`Tab.shownTitle`).
    private var rowTitle: String { internalPage?.tabTitle ?? tab.shownTitle }
    /// The row truncates long titles, so the tooltip has the whole title and the address: an internal page's own address, never its file.
    private var rowHelp: String { ([rowTitle] + [internalPage?.address ?? tab.url?.absoluteString].compactMap { $0 }).joined(separator: "\n") }
    /// A tab without its page, as one restored from the last session or unloaded since (bookmark rules 4 and 5), gets it again only when a window shows it, and its icon and title are dimmed until then, so the sidebar shows which tabs have pages.
    /// A tab that another window shows, as after it took this window's selected tab (open decision 5), looks like any other tab, and a click takes the page back here.
    private var isDimmed: Bool { !tab.isLoaded && !isSelected }
    /// Rows ignore the pointer while a tab is dragged over them.
    private var showsHover: Bool { isHovering && !isDraggingTab }

    private var fill: Color {
        if isSelected { return controlColors.rowSelectedFill(in: colorScheme) }
        // The other panes of the split view on screen show a lighter selection. The dark selection is faint, so half of it would read as hover; there it sits halfway between hover and selected.
        if windowModel.isInSplitViewOnScreen(tab) { return controlColors.rowSelectedFill(in: colorScheme).opacity(colorScheme == .dark ? 0.7 : 0.5) }
        return showsHover ? controlColors.rowHoverFill(in: colorScheme) : .clear
    }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let page = internalPage {
                    // The symbol the address pill gives the page, at the size and weight of the globe for a page without an icon.
                    Image(systemName: page.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AddressPillView.symbolStyle(internalPage: page, isPrivate: windowModel.isPrivate, fallback: .secondary))
                        .accessibilityHidden(true)
                } else {
                    TabIconView(tab: tab)
                }
            }
            .frame(width: 18, height: 18)
            .opacity(isDimmed ? SidebarDimming.unopened : 1)
            .help(rowHelp)
            TabAudioButton(tab: tab, audio: tab.audio)
            if windowModel.renamingTabID == tab.id {
                SidebarNameField(placeholder: localized("Tab Name"), name: tab.shownTitle,
                                 onRename: { windowModel.renameTab(tab.id, to: $0) }, onEnd: { windowModel.endRenaming(tab.id) })
            } else {
                Text(rowTitle)
                    .font(.system(size: 14))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .opacity(isDimmed ? SidebarDimming.unopened : 1)
                    .help(rowHelp)
            }
            // The tab waits for the user's answer to a prompt, shown or not. It follows the title, so the close button's slot does not move it.
            TabPromptIndicator(prompts: session.prompts, tabID: tab.id)
            // An agent session watches the tab; the eye follows the title, as the prompt mark does, and opens the session's panel, whose watch strip lists the watch.
            if let agents = session.agents {
                TabWatchIndicator(agents: agents, tabID: tab.id, frame: $watchButtonFrame) { windowModel.showAgentSession($0) }
            }
            Spacer(minLength: 0)
            // Show the close button under the pointer, after a back button while a pinned tab is off its saved site (bookmark rule 3). A pinned tab's row shows an unload button in its place while it has its page (bookmark rule 4), and a delete button once it has none, which ⌘Z undoes (`TabRowHoverButton`). The symbol changes in place without a fade. Otherwise, holding Command shows the row's ⌘-number shortcut in its place, and an unread tab shows a dot there.
            if showsHover {
                HStack(spacing: 2) {
                    // Without it Arch closes an agent's tab once nobody uses it.
                    if tab.agentOwnerID != nil { KeepButton(help: localized("Keep Tab")) { keepTab() } }
                    ForEach(TabRowHoverButton.buttons(isPinned: tab.isPinned, isLoaded: tab.isLoaded, isOffSavedSite: tab.isOffSavedSite && tab.savedPage != nil), id: \.self) { button in
                        switch button {
                        case .goBackToSavedPage:
                            TabRowButton(symbol: "arrow.uturn.backward", label: localized("Go Back to Saved Page"),
                                         help: localized("Go Back to \(tab.savedPage?.url.absoluteString ?? "")")) { session.goBackToSavedPage(tab) }
                        case .close:
                            TabRowButton(symbol: "xmark", label: localized("Close Tab"), help: localized("Close Tab")) { session.requestCloseTab(tab) }
                        case .unload:
                            TabRowButton(symbol: "minus", label: localized("Unload Tab"), help: localized("Unload Tab")) { session.requestCloseTab(tab) }
                        case .delete:
                            TabRowButton(symbol: "xmark", label: localized("Delete Tab"), help: localized("Delete Tab")) { session.requestDeleteTab(tab) }
                        }
                    }
                    // The unload button turns into the delete button at once, while the row's dimming animates.
                    .transition(.identity)
                }
            } else if let number = shortcutNumbers[tab.id] {
                TabShortcutBadge(number: number)
                    .transition(.modifier(active: BlurFade(isHidden: true), identity: BlurFade(isHidden: false)))
            } else {
                if !isSelected, tab.agentOwnerID != nil, let agents = session.agents {
                    AgentTabClosingTime(closings: agents.tabClosings, tab: tab)
                }
                if tab.isUnread { TabUnreadDot() }
            }
        }
        .animation(.easeOut(duration: 0.2), value: isDimmed)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 36)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fill)
                // Keep the outer shadow on the backing alone, so the notes do not cast shadows.
                .archShadow(ArchShadow.selectedRow.shown(isSelected && colorScheme == .light))
                // While the tab plays sound, notes rise from behind the icon, kept inside the row: on every row, a Favorite Tab's or another, selected or not, and on either engine. Measured bars belong to the Pinned Tabs' tiles alone (`FavoriteTileView`).
                .overlay {
                    // The icon's center: the row's 10-point leading padding and half the 18-point icon.
                    TabPlaybackNotes(tab: tab, iconCenterX: 19, cornerRadius: 12)
                }
        }
        .overlay {
            if let acting = session.agents?.acting {
                AgentActingGlow(acting: acting, tabID: tab.id, cornerRadius: 12)
            }
        }
        .contentShape(Rectangle())
        // The row's tooltip sits behind its content and on the icon and title, so the eye and the buttons keep their own tooltips.
        .background { Color.clear.help(rowHelp) }
        .onTapGesture(coordinateSpace: .named(BrowserWindowView.coordinateSpace)) { location in
            if !audioButtonFrame.contains(location) && !watchButtonFrame.contains(location) { windowModel.selectTab(tab.id) }
        }
        // The first click selects the tab at once; the second starts renaming it.
        .simultaneousGesture(SpatialTapGesture(count: 2, coordinateSpace: .named(BrowserWindowView.coordinateSpace)).onEnded { value in
            if !audioButtonFrame.contains(value.location) && !watchButtonFrame.contains(value.location) { windowModel.renamingTabID = tab.id }
        })
        .onPreferenceChange(TabAudioButtonFramesKey.self) { audioButtonFrame = $0[tab.id] ?? .zero }
        .onHover { isHovering = $0 }
        .onReceive(tab.audio.$isMuted.removeDuplicates()) { isAudioMuted = $0 }
        .contextMenu { menuItems }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        // A tap gesture alone does not answer the accessibility press, so VoiceOver could not select the tab.
        .accessibilityAction { windowModel.selectTab(tab.id) }
        .accessibilityActions {
            if tab.canSetAudioMuted {
                Button(isAudioMuted ? localized("Unmute Tab") : localized("Mute Tab")) {
                    if tab.canSetAudioMuted { tab.setAudioMuted(!tab.isAudioMuted) }
                }
            }
        }
    }

    private func keepTab() {
        withAnimation(.easeInOut(duration: 0.15)) { session.keepTab(tab) }
    }

    /// The tab's menu.
    @ViewBuilder private var menuItems: some View {
        if tab.agentOwnerID != nil {
            Button(localized("Keep Tab"), action: keepTab)
            Divider()
        }
        Button(localized("Rename Tab")) {
            windowModel.selectTab(tab.id)
            windowModel.renamingTabID = tab.id
        }
        if !tab.isPrivate {
            Button(tab.isPinned ? localized("Remove from Favorite Tabs") : localized("Add to Favorite Tabs")) { session.togglePinned(tab) }
            Button(localized("Add to Pinned Tabs")) { session.addFavorite(tab) }.disabled(!session.canAddFavorite(tab))
            Button(localized("Open in Split View")) { windowModel.openInSplitView(tab) }.disabled(!windowModel.canOpenInSplitView(tab))
        }
        Divider()
        // A pinned tab's saved page (bookmark rules 2 and 3). Go Back shows only while the tab is off it.
        if tab.isPinned {
            if session.isOffSavedPage(tab) {
                Button(localized("Go Back to Saved Page")) { session.goBackToSavedPage(tab) }
            }
            Button(localized("Use Current Page as Saved Page")) { session.useCurrentPageAsSavedPage(tab) }.disabled(!session.canUseCurrentPageAsSavedPage(tab))
            Button(localized("Edit Saved Address\u{2026}")) { windowModel.promptToEditSavedAddress(of: tab) }
        }
        SidebarAgentMenuItem(windowModel: windowModel, tab: tab)
        Button(localized("Copy Address")) { tab.url.map(Tab.copyToPasteboard) }.disabled(tab.url == nil)
        Button(localized("Duplicate")) { withAnimation(.easeInOut(duration: 0.15)) { windowModel.duplicate(tab) } }
        Button(localized("Picture in Picture")) { windowModel.togglePictureInPicture(tab) }
            .disabled(!windowModel.canTogglePictureInPicture(tab))
        Divider()
        if !tab.isPrivate {
            TabFolderItems(session: session, windowModel: windowModel, tab: tab)
            SiteRuleMenu(session: session, tab: tab)
            Divider()
        }
        // Closing a pinned tab unloads it; Delete Tab takes it out of the sidebar into the closed list (bookmark rule 4).
        Button(localized("Close Tab")) { session.requestCloseTab(tab) }
        if tab.isPinned {
            Button(localized("Delete Tab")) { session.requestDeleteTab(tab) }
        }
        PluginMenuSections(plugins: session.plugins(in: tab.personaID), location: .tabContextMenu) { windowModel.runPluginCommand($0, onTab: tab) }
    }
}

/// A tab or favorite’s menu follows the reviewed page and changes in Settings while the sidebar stays mounted.
struct SidebarAgentMenuItem: View {
    let windowModel: BrowserWindowModel
    @ObservedObject var tab: Tab
    /// The settings of the window's session's AI service.
    @ObservedObject var settings: AISettingsStore

    init(windowModel: BrowserWindowModel, tab: Tab) {
        self.windowModel = windowModel
        _tab = ObservedObject(wrappedValue: tab)
        _settings = ObservedObject(wrappedValue: windowModel.session.ai.settings)
    }

    var body: some View {
        if let context = windowModel.sidebarAgentDraft(for: tab, settings: settings) {
            Button(localized("Ask Agent About This Tab…")) { windowModel.askAgentAboutSidebarTab(tab, reviewed: context, settings: settings) }
        }
    }
}

/// A tab row's Add to New Folder, which makes the folder where the tab is, Move to Folder, listing the pinned list's folders before the open list's, Move Out of Folder, which moves the tab up one level, and Move to Space (`MoveToSpaceMenu`). The menu asks the folder tree as it builds, and gets the window model as a value rather than from the environment.
private struct TabFolderItems: View {
    @ObservedObject var session: BrowserSession
    let windowModel: BrowserWindowModel
    let tab: Tab

    var body: some View {
        let tree = session.folderTree
        Button(localized("Add to New Folder")) { withAnimation(.easeInOut(duration: 0.15)) { windowModel.addToNewFolder(tab) } }
            .disabled(!tree.canAddFolder(inside: tab.folderID))
        MoveToFolderMenu(lists: [tree.moveTargets(forTab: tab, pinned: true), tree.moveTargets(forTab: tab, pinned: false)]) { folderID in
            withAnimation(.easeInOut(duration: 0.15)) { session.moveTab(tab.id, toFolder: folderID) }
        }
        if tab.folderID != nil {
            Button(localized("Move Out of Folder")) { withAnimation(.easeInOut(duration: 0.15)) { session.moveOutOfFolder(tab) } }
        }
        // This window shows the tab's new space with the tab selected, as for the menu bar's and the palette's moves; every other window keeps its space, and one that selected the tab selects another unless the tab comes to its space.
        if let spaceID = tab.spaceID {
            MoveToSpaceMenu(sections: session.spaceMoveSections(forTab: tab), currentSpaceID: spaceID) { target in
                withAnimation(.easeInOut(duration: 0.15)) { session.moveTab(tab.id, toSpace: target, windowsFollow: false, activating: windowModel) }
            } moveToNewSpace: { personaID in
                withAnimation(.easeInOut(duration: 0.15)) { session.moveTabToNewSpace(tab.id, in: personaID, activating: windowModel) }
            }
        }
    }
}

/// Edits a tab's or folder's name in place. Return or leaving the field passes the name to `onRename`, which decides what an empty name means, and Escape cancels. An unedited name changes nothing.
struct SidebarNameField: View {
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let placeholder: String
    /// The current name, which the field starts with.
    let name: String
    let onRename: (String) -> Void
    /// Ends editing without a new name.
    let onEnd: () -> Void
    @State private var draftName = ""
    /// `name` when the field opened. A tab's page can change its title meanwhile.
    @State private var initialName = ""
    /// Set once the field has passed on its name or was cancelled. Return ends renaming, which takes the focus away and then removes the field, and neither passes the name again.
    @State private var isFinished = false
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(placeholder, text: $draftName)
            .focused($isFocused)
            // Arch's field, reaching past the name so the name stays where the row showed it.
            .archField(.row, isFocused: isFocused, isInline: true)
            .onSubmit(commit)
            .onExitCommand {
                isFinished = true
                onEnd()
            }
            .onChange(of: isFocused) { _, focused in
                if !focused { commit() }
            }
            // Selecting another tab or space leaves the field focused, so the name is saved here.
            .onChange(of: windowModel.selectedTabID) { commit() }
            .onAppear {
                initialName = name
                draftName = initialName
                DispatchQueue.main.async { isFocused = true }
            }
            // Hiding the sidebar or opening the library removes the field without moving focus.
            .onDisappear(perform: commit)
    }

    /// Keeps the typed name even when renaming has moved on to another tab or folder.
    private func commit() {
        guard !isFinished else { return }
        isFinished = true
        if draftName == initialName { return onEnd() }
        onRename(draftName)
    }
}

/// The number of a tab's ⌘-number shortcut, shown in the close button's place.
struct TabShortcutBadge: View {
    let number: Int
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.archControlColors) private var controlColors

    var body: some View {
        Text("\(number)")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 16, height: 16)
            .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(controlColors.fieldFill(in: colorScheme)))
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }
}

/// The watched tab's eye: one session's watch or several, named in the tooltip with what each waits for. A click shows the first session's panel, whose watch strip lists its watches. Its measured hit area, like the audio control's, does not select the tab.
struct TabWatchIndicator: View {
    @ObservedObject var agents: AgentService
    let tabID: UUID
    @Binding var frame: CGRect
    let showSession: (UUID) -> Void

    var body: some View {
        let marks = agents.watchMarks(onTab: tabID)
        if let first = marks.first {
            let help = marks.map { localized("\(Self.title(of: $0)) watches: \($0.condition)") }.joined(separator: "\n")
            Button { showSession(first.sessionID) } label: {
                Image(systemName: "eye")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ArchPlainButtonStyle(.control))
            .help(help)
            .accessibilityLabel(localized("Watched by an agent"))
            .accessibilityHint(help)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BrowserWindowView.coordinateSpace)) } action: { frame = $0 }
            .onDisappear { frame = .zero }
        }
    }

    private static func title(of mark: AgentTabWatchMark) -> String {
        mark.sessionTitle.isEmpty ? localized("Agent") : mark.sessionTitle
    }
}

/// The audio control's measured hit area also excludes tab selection and dragging.
struct TabAudioButtonFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// A passive speaker in the lifted row, matching its audio control.
struct TabAudioBadge: View {
    var isMuted = false

    var body: some View {
        Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }
}

/// A dot in the close button's place on a tab that a page opened and the user has not selected yet.
struct TabUnreadDot: View {
    var body: some View {
        Circle()
            .fill(ArchColor.attention)
            .frame(width: 6, height: 6)
            .frame(width: 22, height: 22)
            .accessibilityLabel(localized("Unread"))
    }
}

/// Keeps an agent's tab, or all of its folder's, as the user's own: the first of a row's hover buttons.
struct KeepButton: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(localized("Keep"), action: action)
            .buttonStyle(.arch(.quiet, size: .small))
            .help(help)
            .accessibilityLabel(help)
    }
}

/// When Arch closes an agent's tab that nobody uses, in the close button's place.
private struct AgentTabClosingTime: View {
    @ObservedObject var closings: AgentTabClosings
    @ObservedObject var tab: Tab

    var body: some View {
        if tab.hasNoTimeLimit {
            label(localized("No limit"), help: localized("Stays open until you close it"))
        } else if let minutes = closings.minutes[tab.id] {
            label(localized("\(minutes) min left"), help: localized("Closes in \(minutes) min unless it is used"))
        }
    }

    private func label(_ text: String, help: String) -> some View {
        Text(text)
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize()
            // Ends where the close button's symbol does.
            .padding(.trailing, 5)
            .help(help)
            .accessibilityLabel(help)
    }
}

/// Fades and blurs a view in and out.
struct BlurFade: ViewModifier {
    let isHidden: Bool

    func body(content: Content) -> some View {
        content
            .blur(radius: isHidden ? 4 : 0)
            .opacity(isHidden ? 0 : 1)
    }
}

/// Tracks whether Command alone is held while the app is active. Shortcut numbers appear after a brief hold, so quick ⌘-shortcuts do not flash them, and disappear on release. Once a key or a click uses the held Command, as ⌘L or a ⌘-click does, the numbers stay hidden until Command is released; ⌘1 to ⌘9 keep shown numbers, which are there for them.
public final class CommandKeyState: ObservableObject {
    public static let shared = CommandKeyState()
    @Published private(set) var showsShortcuts = false
    @Published private(set) var isCommandDown = false
    private var pendingShow: DispatchWorkItem?
    /// A key or a click used Command since it went down.
    private var isUsed = false

    private init() {
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.update(event.modifierFlags)
            return event
        }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            self?.commandMayBeUsed(by: event)
            return event
        }
        // The app receives no key events while inactive, so it cannot detect a release in another app.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.update([])
        }
        // Monitors receive no modifier changes while a menu tracks. Read the keys again when it closes.
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            self?.update(NSEvent.modifierFlags)
        }
    }

    /// Runs just before a release of Command resets the windows' shortcut numbering, so that a ⌘-number press the app holds for a second press (`installDoublePressShortcuts`) still goes by the numbers it was pressed under.
    public var willReleaseCommand: (() -> Void)?

    func update(_ flags: NSEvent.ModifierFlags) {
        let isDown = flags.contains(.command)
        if isCommandDown, !isDown { willReleaseCommand?() }
        if isCommandDown != isDown { isCommandDown = isDown }
        if !flags.contains(.command) { isUsed = false }
        // Releasing Shift after ⇧⌘T leaves Command alone, but it was used.
        setDown(Self.isCommandAlone(flags) && !isUsed)
    }

    private func commandMayBeUsed(by event: NSEvent) {
        guard event.modifierFlags.contains(.command) else { return }
        if showsShortcuts, event.type == .keyDown, let key = event.charactersIgnoringModifiers, "123456789".contains(key), key.count == 1 { return }
        noteCommandUse()
    }

    /// Hides the numbers until Command is released. The app shell calls it for a ⌘-shortcut that its own monitor takes before this one may see it, such as Undo Close's ⌘Z.
    public func noteCommandUse() {
        isUsed = true
        setDown(false)
    }

    /// Opening a folder by number shows its next choices even before the usual hold delay.
    func showFolderShortcuts() {
        guard Self.isCommandAlone(NSEvent.modifierFlags) else { return }
        isUsed = false
        pendingShow?.cancel()
        pendingShow = nil
        withAnimation(.easeOut(duration: 0.18)) { showsShortcuts = true }
    }

    /// Caps Lock and the like do not count.
    private static func isCommandAlone(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .shift, .option, .control, .function]) == .command
    }

    private func setDown(_ isDown: Bool) {
        pendingShow?.cancel()
        pendingShow = nil
        guard isDown else {
            if showsShortcuts { withAnimation(.easeOut(duration: 0.12)) { showsShortcuts = false } }
            return
        }
        let show = DispatchWorkItem { [weak self] in
            guard Self.isCommandAlone(NSEvent.modifierFlags) else { return }
            withAnimation(.easeOut(duration: 0.18)) { self?.showsShortcuts = true }
        }
        pendingShow = show
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: show)
    }
}

/// The row's speaker, which observes only the tab's sound (`TabAudio`): it shows while the page plays sound and for a moment after, or while the tab is muted, and a click mutes or unmutes the tab. Its measured frame keeps the row's clicks from selecting the tab.
private struct TabAudioButton: View {
    let tab: Tab
    @ObservedObject var audio: TabAudio

    var body: some View {
        if audio.showsSound {
            TabRowButton(symbol: audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                         label: audio.isMuted ? localized("Unmute Tab") : localized("Mute Tab"),
                         help: audio.isMuted ? localized("Unmute Tab") : localized("Mute Tab")) {
                tab.setAudioMuted(!audio.isMuted)
            }
            .disabled(!tab.canSetAudioMuted)
            .background(GeometryReader { proxy in
                Color.clear.preference(key: TabAudioButtonFramesKey.self,
                                       value: [tab.id: proxy.frame(in: .named(BrowserWindowView.coordinateSpace))])
            })
        }
    }
}

/// A button at the end of a tab or folder row, such as Close Tab or the way back to a pinned tab's saved page: Arch's small icon button (`ArchIconButton`), the same as a Space's options button and the agent panel's row buttons.
struct TabRowButton: View {
    let symbol: String
    let label: String
    let help: String
    let action: () -> Void

    var body: some View {
        ArchIconButton(symbol: symbol, label: label, help: help, size: .small, action: action)
    }
}

/// A tab's icon: a spinner while it loads, its page's icon, or a globe without one.
struct TabIconView: View {
    @ObservedObject var tab: Tab
    /// The globe's size for a page without an icon, as large as the symbols in the rows around it.
    var symbolSize: CGFloat = 13

    var body: some View {
        if tab.isLoading {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.7)
        } else if let favicon = tab.favicon {
            Image(nsImage: favicon)
                .resizable()
                .interpolation(.high)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .accessibilityHidden(true)
        } else {
            Image(systemName: "globe")
                .font(.system(size: symbolSize, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}

/// The New Tab row in a space's list in the sidebar, which runs `action`; `SpaceTabsView` has it open the command palette.
struct NewTabButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text("New Tab", bundle: .module)
                    .font(.system(size: 14))
                Spacer(minLength: 0)
            }
        }
        // The sidebar's tool row: secondary text on the row's fills.
        .buttonStyle(.archRow(isSecondary: true))
    }
}

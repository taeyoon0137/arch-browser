// Settings ▸ Keyboard Shortcuts: a search field with a filter for changed commands, the global shortcut, and every menu bar command, plugin commands among them, each with a button that records a new shortcut and one that restores the default.
import AppKit
import Browsing
import Controls
import SwiftUI

/// Clicking a shortcut records the next key pressed with its modifiers: Escape cancels and Delete removes the shortcut. A shortcut that another command uses, recorded or restored as a default, moves only after the user confirms.
struct ShortcutsSection: View {
    @ObservedObject private var shortcuts = ShortcutSettings.shared
    @State private var recording: ShortcutCommand?
    /// The modifiers held while recording, shown in place of the shortcut.
    @State private var heldModifiers: NSEvent.ModifierFlags = []
    @State private var recordingWindow: NSWindow?
    @State private var keyMonitor: Any?
    @State private var conflict: Conflict?
    /// Text that narrows the list to commands whose title or menu contains it.
    @State private var query = ""
    /// Whether the list shows only commands whose shortcut the user changed.
    @State private var showsChangedOnly = false

    var body: some View {
        SettingsPage(title: localized("Keyboard Shortcuts")) {
            SettingsGroup(localized("Find a Command"), footer: localized("Click a shortcut, then press new keys. Press Delete to remove it or Escape to cancel.")) {
                TextField(localized("Search Commands"), text: $query, prompt: Text("Search commands", bundle: .module))
                    .settingsAnchor("shortcuts.search")
                Picker(localized("Show"), selection: $showsChangedOnly) {
                    Text(localized("All Commands")).tag(false)
                    Text(localized("Changed Commands")).tag(true)
                }
                .settingsAnchor("shortcuts.show")
            }
            // A failed global shortcut stays in view whatever the search shows.
            if shows(ShortcutSettings.globalCommand) || shortcuts.globalShortcutError != nil {
                SettingsGroup(localized("From Any App")) {
                    row(ShortcutSettings.globalCommand, subtitle: localized("Brings Arch forward from any app and opens the new tab palette."))
                        .settingsAnchor("shortcuts.global")
                    if let error = shortcuts.globalShortcutError {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(ArchColor.error)
                    }
                }
            }
            ForEach(menuGroups) { group in
                SettingsGroup(group.title) {
                    ForEach(group.commands) { command in
                        row(command).settingsAnchor("shortcuts.command.\(command.id)")
                    }
                }
            }
        }
        .onDisappear(perform: stopRecording)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            if let window = recordingWindow, notification.object as? NSWindow === window { stopRecording() }
        }
        .windowCard(item: $conflict, card: { conflict in
            .confirm(title: localized("\(conflict.shortcut.displayName) Is Already Used by \(conflict.owner.title)."),
                     message: localized("Replacing it leaves \(conflict.owner.title) without a shortcut."), action: localized("Replace"), symbol: "keyboard")
        }) { conflict, answer in
            guard answer?.isAction == true else { return }
            shortcuts.setShortcut(nil, for: conflict.owner)
            shortcuts.setShortcut(conflict.shortcut, for: conflict.command)
        }
    }

    /// Whether the command passes the search and the Show filter.
    private func shows(_ command: ShortcutCommand) -> Bool {
        matches(command) && (!showsChangedOnly || shortcuts.isChanged(command))
    }

    /// Whether the search text, if any, is in the command's title or its menu's.
    private func matches(_ command: ShortcutCommand) -> Bool {
        let text = query.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || command.title.localizedCaseInsensitiveContains(text) || command.menu.localizedCaseInsensitiveContains(text)
    }

    /// A command whose shortcut another command has says so below its title, as a subtitle does.
    private func row(_ command: ShortcutCommand, subtitle: String? = nil) -> some View {
        LabeledContent {
            HStack(spacing: 4) {
                if shortcuts.isChanged(command) {
                    Button {
                        if let owner = shortcuts.resetShortcut(for: command), let shortcut = command.defaultShortcut {
                            conflict = Conflict(command: command, shortcut: shortcut, owner: owner)
                        }
                    } label: {
                        Label(localized("Restore Default"), systemImage: "arrow.uturn.backward")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.arch(.icon(), size: .small))
                    .help(localized("Restore Default"))
                    .accessibilityLabel(localized("Restore Default Shortcut for \(command.title)"))
                }
                Button { startRecording(command) } label: {
                    Text(label(for: command))
                        .frame(minWidth: 84)
                }
                .accessibilityLabel(localized("Shortcut for \(command.title)"))
                .accessibilityValue(label(for: command))
            }
        } label: {
            Text(command.title)
            if let subtitle { Text(subtitle) }
            if let owner = command.shortcutOwner, let shortcut = shortcuts.preferredShortcut(for: command) {
                Text("\(shortcut.displayName) is used by \(owner).", bundle: .module)
            }
        }
    }

    private func label(for command: ShortcutCommand) -> String {
        if recording?.id == command.id {
            return heldModifiers.isEmpty ? localized("Type Shortcut") : KeyShortcut.symbols(for: heldModifiers)
        }
        return shortcuts.shortcut(for: command)?.displayName ?? localized("None")
    }

    /// The menu commands that pass the search and the filter, under their top-level menus in menu bar order, with the application menu's group last.
    private var menuGroups: [MenuGroup] {
        var groups: [MenuGroup] = []
        for command in shortcuts.commands where shows(command) {
            if groups.last?.title == command.menu {
                groups[groups.count - 1].commands.append(command)
            } else {
                groups.append(MenuGroup(title: command.menu, commands: [command]))
            }
        }
        // The menu bar starts with the application menu.
        if let appMenu = shortcuts.commands.first?.menu, let index = groups.firstIndex(where: { $0.title == appMenu }) {
            groups.append(groups.remove(at: index))
        }
        return groups
    }

    // MARK: Recording

    /// Clicking the shortcut being recorded cancels it. The monitor runs before menus see the key, so a shortcut in use is recorded rather than run.
    private func startRecording(_ command: ShortcutCommand) {
        guard recording?.id != command.id else { return stopRecording() }
        recording = command
        heldModifiers = []
        shortcuts.isRecording = true
        guard keyMonitor == nil else { return }
        recordingWindow = NSApp.keyWindow
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            guard event.window === recordingWindow else { return event }
            if event.type == .flagsChanged {
                heldModifiers = event.modifierFlags.intersection(KeyShortcut.modifierMask)
                return event
            }
            record(event)
            return nil
        }
    }

    private func record(_ event: NSEvent) {
        guard let command = recording else { return stopRecording() }
        let modifiers = event.modifierFlags.intersection(KeyShortcut.modifierMask)
        // Escape, then Delete and Forward Delete.
        if modifiers.isEmpty, event.keyCode == 53 { return stopRecording() }
        if modifiers.isEmpty, event.keyCode == 51 || event.keyCode == 117 {
            stopRecording()
            return shortcuts.setShortcut(nil, for: command)
        }
        guard let shortcut = KeyShortcut(event: event), command.accepts(shortcut) else { return NSSound.beep() }
        stopRecording()
        if let owner = shortcuts.command(using: shortcut, except: command) {
            conflict = Conflict(command: command, shortcut: shortcut, owner: owner)
        } else {
            shortcuts.setShortcut(shortcut, for: command)
        }
    }

    private func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        recording = nil
        recordingWindow = nil
        shortcuts.isRecording = false
    }
}

/// The commands of one menu, a group of the shortcuts list.
private struct MenuGroup: Identifiable {
    let title: String
    var commands: [ShortcutCommand]
    var id: String { title }
}

/// A recorded shortcut that `owner` already uses, waiting for the user to confirm the move.
private struct Conflict {
    let command: ShortcutCommand
    let shortcut: KeyShortcut
    let owner: ShortcutCommand
}

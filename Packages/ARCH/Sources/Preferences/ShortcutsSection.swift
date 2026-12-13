// Settings ▸ Shortcuts: a search field, the global shortcut, and every menu bar command, plugin commands among them, each with a button that records a new shortcut and one that restores the default.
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

    var body: some View {
        Form {
            Section {
                TextField(localized("Search"), text: $query, prompt: Text("Search commands", bundle: .module))
            } header: {
                SettingsIntro(symbol: "keyboard", title: localized("Shortcuts"), message: localized("Change the keys for any command."))
            } footer: {
                formFootnote(localized("Click a shortcut, then press new keys, or Delete to remove it."))
            }
            // A failed global shortcut stays in view whatever the search shows.
            if matches(ShortcutSettings.globalCommand) || shortcuts.globalShortcutError != nil {
                Section {
                    row(ShortcutSettings.globalCommand, subtitle: localized("Brings Arch forward from any app and opens the new tab palette."))
                    if let error = shortcuts.globalShortcutError {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
            }
            ForEach(menuGroups) { group in
                Section(group.title) {
                    ForEach(group.commands) { row($0) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: sectionWidth, height: 520)
        .onDisappear(perform: stopRecording)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            if let window = recordingWindow, notification.object as? NSWindow === window { stopRecording() }
        }
        .windowCard(item: $conflict, card: { conflict in
            .confirm(title: localized("\(conflict.shortcut.displayName) is already used by \(conflict.owner.title)."),
                     message: localized("Replacing it leaves \(conflict.owner.title) without a shortcut."), action: localized("Replace"), symbol: "keyboard")
        }) { conflict, answer in
            guard answer?.isAction == true else { return }
            shortcuts.setShortcut(nil, for: conflict.owner)
            shortcuts.setShortcut(conflict.shortcut, for: conflict.command)
        }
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
                }
                Button { startRecording(command) } label: {
                    Text(label(for: command))
                        .frame(minWidth: 84)
                }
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

    /// The menu commands that match the search, under their top-level menus, in menu bar order.
    private var menuGroups: [MenuGroup] {
        var groups: [MenuGroup] = []
        for command in shortcuts.commands where matches(command) {
            if groups.last?.title == command.menu {
                groups[groups.count - 1].commands.append(command)
            } else {
                groups.append(MenuGroup(title: command.menu, commands: [command]))
            }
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

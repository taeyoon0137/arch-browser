// The search entries of Settings ▸ Keyboard Shortcuts (`SettingsIndex`), in the page's row order, with every menu command by its title and menu.
import Foundation

extension SettingsIndex {
    static var shortcuts: [SettingsSearchItem] {
        let page = localized("Keyboard Shortcuts")
        let find = [page, localized("Find a Command")]
        let fixed = [
            SettingsSearchItem(id: "shortcuts.search", title: localized("Search Commands"), path: find, section: .shortcuts,
                               keywords: ["Shortcuts", "keyboard", "keys", "단축키", "키보드"],
                               detail: localized("Click a shortcut, then press new keys. Press Delete to remove it or Escape to cancel.")),
            SettingsSearchItem(id: "shortcuts.show", title: localized("Show"), path: find, section: .shortcuts,
                               keywords: ["All Commands", "Changed Commands", "changed", "변경된 명령"]),
            SettingsSearchItem(id: "shortcuts.global", title: localized("New Tab from Any App"), path: [page, localized("From Any App")], section: .shortcuts,
                               keywords: ["global shortcut", "Option-Space", "hot key", "전역 단축키"],
                               detail: localized("Brings Arch forward from any app and opens the new tab palette.")),
        ]
        let commands = itemsReadOnMain {
            ShortcutSettings.shared.commands.map { command in
                SettingsSearchItem(id: "shortcuts.command.\(command.id)", title: command.title, path: [page, command.menu], section: .shortcuts,
                                   keywords: [command.menu, "Restore Default"])
            }
        }
        return fixed + commands
    }
}

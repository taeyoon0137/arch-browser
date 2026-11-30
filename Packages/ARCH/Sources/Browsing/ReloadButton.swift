import AppKit
import ARCHEngine
import SwiftUI

/// The Reload button of the sidebar and the small window. A click reloads; a secondary click or an Option-click offers Reload, Hard Reload, which loads every resource from the network for this load, and Empty Cache and Hard Reload, which first empties the HTTP cache of the page's profile for every site.
struct ReloadButton: View {
    let windowModel: BrowserWindowModel
    var shortcut: String?

    var body: some View {
        SidebarIconButton(symbol: "arrow.clockwise", label: localized("Reload"), shortcut: shortcut) {
            if NSEvent.modifierFlags.contains(.option) { showMenu() } else { windowModel.reload() }
        }
        .contextMenu {
            ForEach(Self.choices, id: \.title) { choice in
                Button(choice.title) { windowModel.reload(choice.mode) }
            }
        }
    }

    private static var choices: [(title: String, mode: BrowserWindowModel.ReloadMode)] {
        [(localized("Reload"), .normal), (localized("Hard Reload"), .ignoringCache), (localized("Empty Cache and Hard Reload"), .emptyingCache)]
    }

    /// Shows the choices at the pointer, as the secondary click does.
    private func showMenu() {
        guard let event = NSApp.currentEvent, let view = event.window?.contentView else { return windowModel.reload() }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for choice in Self.choices {
            let mode = choice.mode
            menu.addItem(EngineActionMenuItem(choice.title) { [weak windowModel] in windowModel?.reload(mode) })
        }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }
}

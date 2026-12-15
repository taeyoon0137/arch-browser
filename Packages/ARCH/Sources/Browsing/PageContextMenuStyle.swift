// The look of the page context menu on both engines: WebKit's own menu shows an SF Symbol beside almost every item and none beside a few, so the menus that `PageContextMenuSections` shows give each item the symbol WebKit gives it, or one of the same kind for the app's own items.
import AppKit
import ARCHEngine

/// Identifiers of the items the tab adds to a page context menu itself, so that the style and tests can find them on both engines.
enum PageContextMenuItem {
    static let openLink = NSUserInterfaceItemIdentifier("Arch.contextMenu.openLink")
    static let openLinkInNewTab = NSUserInterfaceItemIdentifier("Arch.contextMenu.openLinkInNewTab")
    static let openInPeek = NSUserInterfaceItemIdentifier("Arch.contextMenu.openInPeek")
    static let downloadLinkedFile = NSUserInterfaceItemIdentifier("Arch.contextMenu.downloadLinkedFile")
    static let copyLink = NSUserInterfaceItemIdentifier("Arch.contextMenu.copyLink")
    static let openImageInNewTab = NSUserInterfaceItemIdentifier("Arch.contextMenu.openImageInNewTab")
    static let downloadImage = NSUserInterfaceItemIdentifier("Arch.contextMenu.downloadImage")
    static let copyImageAddress = NSUserInterfaceItemIdentifier("Arch.contextMenu.copyImageAddress")
    static let copyMediaAddress = NSUserInterfaceItemIdentifier("Arch.contextMenu.copyMediaAddress")
    static let openMediaInNewTab = NSUserInterfaceItemIdentifier("Arch.contextMenu.openMediaInNewTab")
    static let downloadMedia = NSUserInterfaceItemIdentifier("Arch.contextMenu.downloadMedia")
    static let searchWeb = NSUserInterfaceItemIdentifier("Arch.contextMenu.searchWeb")
    static let askAboutSelection = NSUserInterfaceItemIdentifier("Arch.contextMenu.askAboutSelection")
    static let copyLinkWithHighlight = NSUserInterfaceItemIdentifier("Arch.contextMenu.copyLinkWithHighlight")
    static let back = NSUserInterfaceItemIdentifier("Arch.contextMenu.back")
    static let forward = NSUserInterfaceItemIdentifier("Arch.contextMenu.forward")
    static let reload = NSUserInterfaceItemIdentifier("Arch.contextMenu.reload")
}

enum PageContextMenuStyle {
    /// The symbol of each item by its identifier. The names are those WebKit's own menu showed on macOS 27.2 for the same items. The app's own items take the symbol of the WebKit item whose place they take: Open … in New Tab takes Open … in New Window's; Open in Peek, Copy Image Address, and Ask About Selection have no WebKit counterpart and take symbols of the same kind. Items WebKit shows without a symbol get none: spelling suggestions, No Guesses Found, Copy Subject, Copy Link with Highlight, and Transformations.
    static let symbolNames: [NSUserInterfaceItemIdentifier: String] = [
        EngineContextMenuItem.ignoreSpelling: "checkmark.circle",
        EngineContextMenuItem.learnSpelling: "text.book.closed",
        EngineContextMenuItem.cut: "scissors",
        EngineContextMenuItem.copy: "document.on.document",
        EngineContextMenuItem.paste: "document.on.clipboard",
        // WebKit's menu has no Select All; the symbol is the one AppKit itself gives an item with the standard `selectAll:` action.
        EngineContextMenuItem.selectAll: "character.textbox",
        EngineContextMenuItem.copyImage: "document.on.document",
        EngineContextMenuItem.lookUp: "character.book.closed",
        EngineContextMenuItem.translate: "translate",
        EngineContextMenuItem.spellingAndGrammar: "textformat.characters.dottedunderline",
        EngineContextMenuItem.substitutions: "arrow.trianglehead.2.clockwise",
        EngineContextMenuItem.speech: "text.bubble",
        EngineContextMenuItem.share: "square.and.arrow.up",
        PageContextMenuItem.openLink: "safari",
        PageContextMenuItem.openLinkInNewTab: "interface.window.badge.plus",
        PageContextMenuItem.openInPeek: "eye",
        PageContextMenuItem.downloadLinkedFile: "square.and.arrow.down",
        PageContextMenuItem.copyLink: "document.on.document",
        PageContextMenuItem.openImageInNewTab: "interface.window.badge.plus",
        PageContextMenuItem.downloadImage: "square.and.arrow.down",
        PageContextMenuItem.copyImageAddress: "link",
        PageContextMenuItem.copyMediaAddress: "document.on.document",
        PageContextMenuItem.openMediaInNewTab: "interface.window.badge.plus",
        PageContextMenuItem.downloadMedia: "square.and.arrow.down",
        PageContextMenuItem.searchWeb: "magnifyingglass",
        PageContextMenuItem.askAboutSelection: "sparkles",
        PageContextMenuItem.back: "chevron.backward",
        PageContextMenuItem.forward: "chevron.forward",
        PageContextMenuItem.reload: "arrow.clockwise",
    ]

    /// The symbols of Speech's items, which WebKit shows: they carry AppKit's standard actions, not identifiers.
    static let speechSymbolNames: [Selector: String] = [
        #selector(NSTextView.startSpeaking(_:)): "play",
        #selector(NSTextView.stopSpeaking(_:)): "stop",
    ]

    static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    /// Sets `item`'s image, leaving its visibility to AppKit (`preferredImageVisibility` stays automatic), as WebKit leaves it for every item of its menu; from macOS 27, AppKit decides whether menus show their images, so both engines' menus show them or not alike. AppKit gives an item with a standard action its own image, as Make Upper Case's, which reading the image returns; an item WebKit shows without an image loses it.
    static func setImage(_ image: NSImage?, of item: NSMenuItem) {
        guard image != nil || item.image != nil else { return }
        item.image = image
    }

    /// Gives every item of `menu` with a known identifier its symbol, and the items WebKit shows without one none; items without an identifier, such as a plugin's, and the media items, which `PageContextMenuSections` gives symbols by their state, keep theirs.
    static func applySymbols(to menu: NSMenu) {
        for item in menu.items {
            if let identifier = item.identifier, let name = symbolNames[identifier] {
                setImage(symbol(name), of: item)
            } else if [EngineContextMenuItem.noSpellingSuggestions, EngineContextMenuItem.spellingSuggestion, EngineContextMenuItem.copySubject, EngineContextMenuItem.copyTextInImage,
                        EngineContextMenuItem.transformations, PageContextMenuItem.copyLinkWithHighlight].contains(item.identifier) {
                setImage(nil, of: item)
            }
            // WebKit shows no images in its text submenus but Speech's.
            if let submenu = item.submenu, [EngineContextMenuItem.spellingAndGrammar, EngineContextMenuItem.substitutions, EngineContextMenuItem.transformations,
                                            EngineContextMenuItem.speech].contains(item.identifier) {
                for entry in submenu.items where !entry.isSeparatorItem {
                    setImage(entry.action.flatMap { speechSymbolNames[$0] }.flatMap(symbol), of: entry)
                }
                alignTitles(in: submenu)
            }
        }
        alignTitles(in: menu)
    }

    /// Gives each item without an image a transparent one as large as the menu's largest symbol, when other items of the menu show symbols, so that every title starts where the others do: AppKit draws the title of an item without an image in the image column. A menu without symbols, as the Spelling and Grammar submenu, keeps its titles where they are.
    static func alignTitles(in menu: NSMenu) {
        let items = menu.items.filter { !$0.isSeparatorItem }
        let sizes = items.compactMap { item in item.image.flatMap { $0 is Placeholder ? nil : $0.size } }
        guard let width = sizes.map(\.width).max(), let height = sizes.map(\.height).max() else { return }
        let size = NSSize(width: width, height: height)
        for item in items where item.image == nil || (item.image is Placeholder && item.image?.size != size) {
            item.image = Placeholder(size: size)
        }
    }

    /// The transparent image that keeps a title in line with the titles beside symbols; it draws nothing.
    final class Placeholder: NSImage {
        override init(size: NSSize) {
            super.init(size: size)
        }

        required init(coder: NSCoder) {
            super.init(coder: coder)
        }

        required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) {
            super.init(pasteboardPropertyList: propertyList, ofType: type)
        }
    }
}

// The sections of a page context menu that hold the items an engine hands its UI delegate, in the order of WebKit's own menu, so that every menu built from them, the tab's and the preview panel's, places them alike on both engines.
import AppKit
import ARCHEngine

/// The items an engine hands for a page context menu (`EngineContextMenuItem`), taken out of the menu and sorted into the sections of WebKit's own menu. A delegate puts its own sections between them and shows them all with `show(_:in:)`. The engine's own items take the app's titles, and macOS's text items keep theirs.
struct PageContextMenuSections {
    /// Up to five spelling suggestions, or No Guesses Found, which is off.
    let suggestions: [NSMenuItem]
    /// Ignore Spelling and Learn Spelling.
    let spelling: [NSMenuItem]
    /// Copy Image, which the engine runs itself and the tab places in the image's section.
    let copyImage: NSMenuItem?
    /// Copy Subject, which the engine turns on once VisionKit finds the image's subject, after Copy Image as in WebKit's menu.
    let copySubject: NSMenuItem?
    /// Copy Text in Image, which the engine shows once VisionKit finds text in the image, after Copy Subject.
    let copyTextInImage: NSMenuItem?
    /// Look Up “…” and Translate “…”.
    let lookUp: [NSMenuItem]
    /// Cut, Copy, Paste, and Select All in a field, or Copy for a selection outside one.
    let editing: [NSMenuItem]
    /// A field's Spelling and Grammar, Substitutions, Transformations, and Speech submenus.
    let fieldSubmenus: [NSMenuItem]
    /// Share….
    let share: [NSMenuItem]
    /// Speech outside a field, in a section of its own after Share…, as WebKit places it; in a field it is among `fieldSubmenus`.
    let speech: [NSMenuItem]
    /// Actions aimed at the media element under this click.
    let media: [NSMenuItem]

    /// Takes the handed items out of `menu`, which the delegate fills again, and stops it from enabling items itself, so each item keeps its state.
    init(takingItemsOf menu: NSMenu, for element: EngineContextMenuElement) {
        let handed = menu.items
        menu.removeAllItems()
        menu.autoenablesItems = false
        func item(_ identifier: NSUserInterfaceItemIdentifier) -> NSMenuItem? {
            handed.first { $0.identifier == identifier }
        }
        func titled(_ identifier: NSUserInterfaceItemIdentifier, _ title: String) -> NSMenuItem? {
            let found = item(identifier)
            found?.title = title
            return found
        }
        // WebKit's titles and symbols, which change with the media's state where WebKit's do.
        func media(_ action: EngineContextMenuMediaAction, _ title: String, _ symbol: String) -> NSMenuItem? {
            let found = titled(action.identifier, title)
            found?.image = PageContextMenuStyle.symbol(symbol)
            return found
        }
        if let context = element.media {
            self.media = [media(.playPause, context.isPaused ? localized("Play") : localized("Pause"), context.isPaused ? "play.fill" : "pause.fill"),
                          media(.mute, localized("Mute"), "speaker.slash"),
                          media(.controls, context.showsControls ? localized("Hide Controls") : localized("Show Controls"), context.showsControls ? "eye.slash" : "eye"),
                          media(.loop, localized("Loop"), "arrow.2.squarepath"),
                          media(.fullscreen, localized("Enter Full Screen"), "arrow.up.backward.and.arrow.down.forward"),
                          media(.pictureInPicture, context.isInPictureInPicture ? localized("Exit Picture in Picture") : localized("Enter Picture in Picture"),
                                context.isInPictureInPicture ? "pip.exit" : "pip.enter")].compactMap { $0 }
        } else { self.media = [] }
        let guesses = handed.filter { $0.identifier == EngineContextMenuItem.spellingSuggestion }
        if !guesses.isEmpty {
            suggestions = Array(guesses.prefix(5))
        } else if let noGuesses = titled(EngineContextMenuItem.noSpellingSuggestions, localized("No Guesses Found")) {
            noGuesses.isEnabled = false
            suggestions = [noGuesses]
        } else {
            suggestions = []
        }
        copyImage = element.imageURL == nil ? nil : titled(EngineContextMenuItem.copyImage, localized("Copy Image"))
        copySubject = element.imageURL == nil ? nil : titled(EngineContextMenuItem.copySubject, localized("Copy Subject"))
        copyTextInImage = element.imageURL == nil ? nil : titled(EngineContextMenuItem.copyTextInImage, localized("Copy Text in Image"))
        spelling = [titled(EngineContextMenuItem.ignoreSpelling, localized("Ignore Spelling")), titled(EngineContextMenuItem.learnSpelling, localized("Learn Spelling"))].compactMap { $0 }
        lookUp = [item(EngineContextMenuItem.lookUp), item(EngineContextMenuItem.translate)].compactMap { $0 }
        if element.isEditable {
            editing = [titled(EngineContextMenuItem.cut, localized("Cut")), titled(EngineContextMenuItem.copy, localized("Copy")), titled(EngineContextMenuItem.paste, localized("Paste")),
                       titled(EngineContextMenuItem.selectAll, localized("Select All"))].compactMap { $0 }
        } else if element.linkURL == nil, element.imageURL == nil, element.mediaURL == nil, element.media == nil, let copy = titled(EngineContextMenuItem.copy, localized("Copy")) {
            // WebKit offers Copy outside fields only when the click is not on a link, image, or media, so Chromium follows it.
            editing = [copy]
        } else {
            editing = []
        }
        // WebKit puts Speech among a field's submenus, and in a section of its own after Share… outside a field.
        let submenus = [EngineContextMenuItem.spellingAndGrammar, EngineContextMenuItem.substitutions, EngineContextMenuItem.transformations]
            + (element.isEditable ? [EngineContextMenuItem.speech] : [])
        fieldSubmenus = submenus.compactMap(item)
        share = [item(EngineContextMenuItem.share)].compactMap { $0 }
        speech = element.isEditable ? [] : [item(EngineContextMenuItem.speech)].compactMap { $0 }
    }

    /// Adds the sections that have items to `menu`, separated by single lines, and gives the items WebKit's symbols (`PageContextMenuStyle`).
    static func show(_ sections: [[NSMenuItem]], in menu: NSMenu) {
        for (index, section) in sections.filter({ !$0.isEmpty }).enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            section.forEach(menu.addItem)
        }
        PageContextMenuStyle.applySymbols(to: menu)
    }
}

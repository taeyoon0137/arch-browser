// Settings ▸ Search: the search engine for text that is not an address, then the keyword shortcuts that search a site from the command palette. A sheet adds, edits, and removes each shortcut.
import Browsing
import Controls
import SwiftUI

/// The search engine, and, with a session, its shortcuts by name, site, and keyword in the store's order.
struct SearchPage: View {
    /// The session's shortcuts, or nil without a session.
    let store: SiteSearchStore?
    @AppStorage(SearchEngine.defaultsKey) private var searchEngine = SearchEngine.google

    var body: some View {
        SettingsPage(title: localized("Search")) {
            SettingsGroup(localized("Default Search")) {
                Picker(selection: $searchEngine) {
                    ForEach(SearchEngine.allCases, id: \.self) { engine in
                        Text(engine.title)
                    }
                } label: {
                    Text(localized("Search Engine"))
                    Text(localized("Used when text in the command palette is not an address."))
                }
                .settingsAnchor("search.engine")
            }
            if let store {
                SiteSearchSection(store: store)
            }
        }
    }
}

/// The shortcuts' group: what they do, one row per shortcut with Edit…, then Add Shortcut… and an example.
struct SiteSearchSection: View {
    @ObservedObject var store: SiteSearchStore
    /// The shortcut the sheet edits: one from the list, or a new one the list does not have yet.
    @State private var editing: SiteSearchShortcut?

    var body: some View {
        SettingsGroup(localized("Site Search Shortcuts"), footer: localized("For example, type \u{201C}w moon\u{201D} to use a shortcut whose keyword is \u{201C}w\u{201D}.")) {
            Text(localized("Type a keyword and a space in the command palette to search a site."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .settingsAnchor("search.siteSearch")
            ForEach(store.shortcuts) { shortcut in
                LabeledContent {
                    HStack(spacing: 12) {
                        Text(shortcut.keyword)
                            .font(.body.monospaced())
                        Button(localized("Edit\u{2026}")) { editing = shortcut }
                            .accessibilityLabel(localized("Edit \(shortcut.name)"))
                    }
                } label: {
                    Text(shortcut.name)
                    Text(Self.site(of: shortcut.template))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .settingsAnchor("search.shortcut.\(shortcut.id)")
            }
            if store.shortcuts.isEmpty {
                Text(localized("No Site Search Shortcuts"))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(localized("Add Shortcut\u{2026}")) { editing = SiteSearchShortcut(keyword: "", name: "", template: "") }
            }
            .settingsAnchor("search.addShortcut")
        }
        .sheet(item: $editing) { shortcut in
            SiteSearchEditor(store: store, shortcut: shortcut, isNew: !store.shortcuts.contains { $0.id == shortcut.id })
        }
    }

    /// The site a shortcut searches, as its host without www., or the address as typed when it has no host.
    static func site(of template: String) -> String {
        guard let host = URL(string: template.replacingOccurrences(of: "%s", with: "q"))?.host(), !host.isEmpty else { return template }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// Edits one shortcut. Saving needs a name, a one-word keyword that no other shortcut uses, and a search URL with `%s` where the search text goes.
private struct SiteSearchEditor: View {
    @ObservedObject private var store: SiteSearchStore
    @Environment(\.dismiss) private var dismiss
    @State private var shortcut: SiteSearchShortcut
    /// Kept from when the sheet opened, so its buttons stay the same while it closes after Add.
    @State private var isNew: Bool
    /// Why the last Add, Save, or Remove Shortcut could not write the shortcuts, over the buttons.
    @State private var failure: String?

    init(store: SiteSearchStore, shortcut: SiteSearchShortcut, isNew: Bool) {
        _store = ObservedObject(wrappedValue: store)
        _shortcut = State(initialValue: shortcut)
        _isNew = State(initialValue: isNew)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(isNew ? localized("Add Site Search Shortcut") : localized("Edit Site Search Shortcut"))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField(localized("Name"), text: $shortcut.name, prompt: Text("Example", bundle: .module))
                    VStack(alignment: .leading, spacing: 4) {
                        TextField(localized("Keyword"), text: $shortcut.keyword, prompt: Text(verbatim: "ex"))
                        if store.isKeywordInUse(shortcut.keyword, except: shortcut.id) {
                            Text("Another shortcut uses this keyword.", bundle: .module).font(.callout).foregroundStyle(ArchColor.error)
                        }
                    }
                    // Verbatim text keeps `%s` from being read as a format specifier.
                    TextField(localized("Search URL"), text: $shortcut.template, prompt: Text(verbatim: "https://example.com/search?q=%s"))
                } footer: {
                    // The footnote's text is verbatim, so `%s` stays as typed.
                    formFootnote(localized("Write \("%s") where the search words go."))
                }
            }
            .settingsForm()
            if let failure {
                ErrorText(failure)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
            }
            HStack {
                if !isNew {
                    Button(localized("Remove Shortcut"), role: .destructive) {
                        store.remove(shortcut)
                        finish()
                    }
                    .buttonStyle(.arch(.destructive))
                }
                Spacer()
                Button(localized("Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? localized("Add") : localized("Save")) {
                    store.save(shortcut)
                    finish()
                }
                .buttonStyle(.arch(.prominent))
                .keyboardShortcut(.defaultAction)
                .disabled(!store.canSave(shortcut))
            }
            .settingsSheetButtons()
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 640)
        .frame(minHeight: 280)
    }

    /// Closes the sheet once the shortcuts are written; after a failed write it stays open and says why.
    private func finish() {
        failure = store.writeError?.localizedDescription
        if failure == nil { dismiss() }
    }
}

// The app-wide site rules table of Settings ▸ Tabs & Appearance ▸ Where Sites Open, its editor, and the site controls shared by the sidebar and menu bar.
import AppKit
import Controls
import SwiftUI

/// The rules of Settings ▸ Tabs & Appearance ▸ Where Sites Open, app-wide, in their saved order: a table of each rule's site, the Space it opens in, and its window, with Add Rule…, Edit Rule…, and Remove Rule. The detail screen gives the title and the sentence above it.
public struct SiteRulesSection: View {
    @ObservedObject private var session: BrowserSession
    @ObservedObject private var store: SiteRuleStore
    @State private var selectedID: UUID?
    @State private var editing: SiteRule?
    @State private var removalFailed = false
    /// Wrap each rule's site cell and the row of Add Rule…, Edit Rule…, and Remove Rule, as Settings marks them for its search.
    private let decorate: (SiteRule, AnyView) -> AnyView
    private let decorateActions: (AnyView) -> AnyView

    public init(session: BrowserSession, site decorate: @escaping (SiteRule, AnyView) -> AnyView = { $1 }, actions decorateActions: @escaping (AnyView) -> AnyView = { $0 }) {
        self.session = session
        store = session.siteRules
        self.decorate = decorate
        self.decorateActions = decorateActions
    }

    public var body: some View {
        Section {
            if store.rules.isEmpty {
                Text("No Site Rules", bundle: .module).foregroundStyle(.secondary)
            } else {
                Table(store.rules, selection: $selectedID) {
                    TableColumn(localized("Site")) { rule in
                        decorate(rule, AnyView(Text(rule.displayedSite).lineLimit(1).help(rule.displayedSite)))
                    }
                    TableColumn(localized("Opens In")) { rule in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.siteRuleDestination(rule).map(session.siteRulePlace) ?? localized("Waiting for Destination"))
                                .lineLimit(1)
                            if !session.spaces.contains(where: { $0.id == rule.spaceID }), session.siteRuleDestination(rule) != nil {
                                Text("Space Deleted", bundle: .module).font(.caption).foregroundStyle(.secondary)
                                Button(localized("Choose Space…")) { editing = rule }.buttonStyle(.arch(.link, size: .small))
                            }
                        }
                    }
                    TableColumn(localized("Window")) { rule in
                        Text(rule.window == .space ? localized("In Its Space") : localized("In a New Window"))
                    }
                }
                // Tall enough for every rule, so the page's scroller is the only one.
                .frame(height: CGFloat(store.rules.count) * 44 + 32)
            }
            decorateActions(AnyView(HStack(spacing: 8) {
                Button(localized("Add Rule…")) {
                    guard let space = session.siteRuleDestinations.first else { return }
                    editing = SiteRule(host: "", spaceID: space.id, personaID: space.resolvedPersonaID)
                }
                .disabled(session.siteRuleDestinations.isEmpty)
                Button(localized("Edit Rule…")) { editing = selectedRule }.disabled(selectedRule == nil)
                Button(localized("Remove Rule")) {
                    if let selectedID { removalFailed = !store.remove(id: selectedID) }
                    if !removalFailed { selectedID = nil }
                }.disabled(selectedRule == nil)
                Spacer()
            }
            .disabled(store.isReadOnly)))
            if removalFailed { Text("Couldn’t Remove Site Rule", bundle: .module).font(.callout).foregroundStyle(ArchColor.error) }
        } footer: {
            // The store also refuses changes when its file is unreadable, not only when a newer version wrote it.
            if store.isReadOnly {
                Text("These site rules can’t be edited by this copy of Arch.", bundle: .module)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheet(item: $editing) { rule in SiteRuleEditor(session: session, rule: rule) }
    }

    private var selectedRule: SiteRule? { store.rules.first { $0.id == selectedID } }
}

private struct SiteRuleEditor: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject private var store: SiteRuleStore
    @Environment(\.dismiss) private var dismiss
    @State private var id: UUID
    @State private var site: String
    @State private var destinationID: UUID
    @State private var window: SiteRule.Window
    @State private var error: String?

    init(session: BrowserSession, rule: SiteRule) {
        self.session = session
        store = session.siteRules
        _id = State(initialValue: rule.id)
        _site = State(initialValue: rule.host.isEmpty ? "" : rule.displayedSite)
        _destinationID = State(initialValue: rule.spaceID)
        _window = State(initialValue: rule.window)
    }

    private var parsed: SiteRuleSite? { try? SiteRuleSite(parsing: site) }
    private var destination: Space? { session.siteRuleDestinations.first { $0.id == destinationID } }
    private var duplicate: SiteRule? {
        guard let parsed else { return nil }
        return store.rules.first { $0.id != id && $0.host == parsed.host && $0.pathPrefix == parsed.pathPrefix }
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(store.rules.contains { $0.id == id } ? localized("Edit Site Rule") : localized("Add Site Rule"))
                .font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .top], 20)
            Form {
                TextField(localized("Site"), text: $site, prompt: Text(verbatim: "example.com/work"))
                if parsed == nil, !site.isEmpty {
                    Text("Enter a host and optional path, without a username or password.", bundle: .module)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Text("Add *. to include subdomains.", bundle: .module)
                    .font(.callout).foregroundStyle(.secondary)
                if let duplicate {
                    Text("A rule already uses this site and path.", bundle: .module).font(.callout).foregroundStyle(.secondary)
                    Button(localized("Edit Existing Rule…")) { id = duplicate.id }
                }
                Picker(localized("Opens In"), selection: $destinationID) {
                    if destination == nil { Text("Choose Space…", bundle: .module).tag(destinationID) }
                    ForEach(session.siteRuleDestinations) { space in Text(session.siteRulePlace(space)).tag(space.id) }
                }
                Picker(localized("Window"), selection: $window) {
                    Text("In Its Space", bundle: .module).tag(SiteRule.Window.space)
                    Text("In a New Window", bundle: .module).tag(SiteRule.Window.newWindow)
                }
                if let error { Text(error).foregroundStyle(ArchColor.error).font(.callout).textSelection(.enabled) }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button(localized("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(localized("Save"), action: save).keyboardShortcut(.defaultAction)
                    .disabled(parsed == nil || destination == nil || duplicate != nil || store.isReadOnly)
            }.padding(20)
        }.frame(width: 640).frame(minHeight: 280)
    }

    private func save() {
        guard let parsed, let destination else { return }
        do {
            try store.save(SiteRule(id: id, host: parsed.host, includesSubdomains: parsed.includesSubdomains, pathPrefix: parsed.pathPrefix,
                                   spaceID: destination.id, personaID: destination.resolvedPersonaID, window: window))
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

extension BrowserSession {
    func siteRulePlace(_ space: Space) -> String {
        displayedPlace(ofPersona: space.resolvedPersonaID, space: space) ?? space.name
    }

    /// How every control for Always Open names a destination, for a tab in `spaceID`: In This Space for the tab's own space, otherwise In and its place. The choice without a rule is Not Set.
    func siteRuleChoiceTitle(_ space: Space, from spaceID: UUID?) -> String {
        space.id == spaceID ? localized("In This Space") : localized("In \(siteRulePlace(space))")
    }

    /// All controls use the same Persona grouping and exclude the Agents Persona.
    var siteRuleSections: [SpaceMoveSection] {
        let destinations = Set(siteRuleDestinations.map(\.id))
        return spaceMoveSections { _ in nil }.compactMap { section in
            let spaces = section.spaces.filter { destinations.contains($0.id) }
            guard !spaces.isEmpty else { return nil }
            return SpaceMoveSection(personaID: section.personaID, title: section.title, spaces: spaces, refusal: nil)
        }
    }

    /// Quick controls edit the host rule. A more specific path can keep its destination, and removing one match can reveal another. `noneTitle` names the menu's choice without a rule, which the note on removing a match names. Both notes are short, so that the menus they sit in stay narrow; Settings ▸ Tabs & Appearance ▸ Where Sites Open edits the rules.
    func quickRuleNote(for url: URL, removing: Bool = false, noneTitle: String = localized("Not Set")) -> String? {
        guard let matching = siteRule(for: url) else { return nil }
        let site = matching.displayedSite
        if removing {
            guard let remaining = SiteRuleSet.match(url: url, rules: siteRules.rules.filter { $0.id != matching.id }) else { return nil }
            let remainingSite = remaining.displayedSite
            return localized("\(noneTitle) removes \(site); \(remainingSite) still applies.")
        }
        guard let host = url.host, let current = try? SiteRuleSite(host: host, pathPrefix: ""),
              matching.host == current.host, !matching.pathPrefix.isEmpty else { return nil }
        return localized("This page follows \(site).")
    }

    func setSiteRuleFromMenu(for url: URL, destination: Space?) {
        do { try setSiteRule(for: url, destination: destination) }
        catch {
            guard let window = activeWindow?.nsWindow else { return }
            WindowCards.show(.notice(title: localized("Couldn’t Save Site Rule"), message: error.localizedDescription), on: window) { _ in }
        }
    }
}

struct SiteRuleMenu: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var tab: Tab
    @ObservedObject private var store: SiteRuleStore

    init(session: BrowserSession, tab: Tab) {
        self.session = session
        self.tab = tab
        store = session.siteRules
    }

    var body: some View {
        if !tab.isPrivate, let url = tab.url, (try? SiteRuleSite(parsing: url.absoluteString)) != nil {
            Menu(localized("Always Open This Site In")) {
                let selected = session.siteRule(for: url).flatMap(session.siteRuleDestination)?.id
                Toggle(localized("Not Set"), isOn: Binding(get: { selected == nil }, set: { _ in session.setSiteRuleFromMenu(for: url, destination: nil) }))
                if let note = session.quickRuleNote(for: url, removing: true) { Button(note) {}.disabled(true) }
                if let note = session.quickRuleNote(for: url) { Button(note) {}.disabled(true) }
                // Each choice names its Persona / Space, as the site settings popover's row does, so the Personas' groups need no titles.
                ForEach(session.siteRuleSections) { section in
                    Divider()
                    ForEach(section.spaces) { space in
                        Toggle(session.siteRuleChoiceTitle(space, from: tab.spaceID), isOn: Binding(get: { selected == space.id }, set: { _ in session.setSiteRuleFromMenu(for: url, destination: space) }))
                    }
                }
            }.disabled(store.isReadOnly)
        }
    }
}

/// The site settings popover's Always Open in This Space row, which says where the site always opens: Not Set without a rule, In This Space for the tab's own space, or In \<Persona> / \<Space> for another. Its menu offers the same choices, with the notes on path rules right after Not Set, as the tab menu has them. Under it, a Move This Tab row moves the tab to the destination where it can go. The note that a move to another Persona loads the page signed out is the row's tooltip.
struct SiteRulePopoverRow: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var tab: Tab
    @ObservedObject private var store: SiteRuleStore
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let close: () -> Void

    init(session: BrowserSession, tab: Tab, close: @escaping () -> Void) {
        self.session = session
        self.tab = tab
        self.close = close
        store = session.siteRules
    }

    /// How the row and its menu name a destination, as the tab menus do.
    private func opens(in space: Space) -> String {
        session.siteRuleChoiceTitle(space, from: tab.spaceID)
    }

    var body: some View {
        if !tab.isPrivate, let url = tab.url, (try? SiteRuleSite(parsing: url.absoluteString)) != nil {
            let destination = session.siteRule(for: url).flatMap(session.siteRuleDestination)
            let signsOut = destination?.resolvedPersonaID != nil && destination?.resolvedPersonaID != tab.personaID
            let notSet = localized("Not Set")
            SiteSettingsMenuRow(symbol: "arrow.up.forward.app", title: localized("Always Open in This Space"), value: destination.map(opens(in:)) ?? notSet, isOn: destination != nil,
                                help: signsOut ? localized("Moving this tab to another Persona loads the page signed out.") : localized("Where this site\u{2019}s links open from now on.")) {
                Group {
                    Toggle(notSet, isOn: Binding(get: { destination == nil }, set: { _ in session.setSiteRuleFromMenu(for: url, destination: nil) }))
                    ForEach([session.quickRuleNote(for: url, removing: true, noneTitle: notSet), session.quickRuleNote(for: url)].compactMap { $0 }, id: \.self) { note in
                        Button(note) {}.disabled(true)
                    }
                    Divider()
                    ForEach(session.siteRuleDestinations) { space in
                        Toggle(opens(in: space), isOn: Binding(get: { destination?.id == space.id }, set: { _ in session.setSiteRuleFromMenu(for: url, destination: space) }))
                    }
                }
                .disabled(store.isReadOnly)
            }
            if let destination, session.canCarryTab(tab.id, toSpace: destination.id) {
                SiteSettingsActionRow(symbol: "arrow.right", title: localized("Move This Tab"), action: {
                    close()
                    session.moveTab(tab.id, toSpace: destination.id, windowsFollow: false, activating: windowModel)
                })
            }
        }
    }
}

/// The Tab menu uses the Browsing catalog, just like the tab row’s submenu.
@MainActor public final class SiteRulesMenu: NSMenu, NSMenuDelegate {
    private weak var session: BrowserSession?
    private struct Choice { let url: URL; let space: Space? }

    public init(session: BrowserSession) {
        self.session = session
        super.init(title: localized("Always Open This Site In"))
        autoenablesItems = false
        delegate = self
    }

    required init(coder: NSCoder) { super.init(coder: coder) }

    public func menuWillOpen(_ menu: NSMenu) {
        removeAllItems()
        guard let session, let tab = session.lastMainWindow?.selectedTab, let url = tab.url,
              (try? SiteRuleSite(parsing: url.absoluteString)) != nil else {
            addItem(withTitle: localized("No Site to Set"), action: nil, keyEquivalent: "").isEnabled = false
            return
        }
        let selected = session.siteRule(for: url).flatMap(session.siteRuleDestination)?.id
        addChoice(title: localized("Not Set"), url: url, space: nil, selected: selected, enabled: !session.siteRules.isReadOnly)
        for note in [session.quickRuleNote(for: url, removing: true), session.quickRuleNote(for: url)].compactMap({ $0 }) {
            addItem(withTitle: note, action: nil, keyEquivalent: "").isEnabled = false
        }
        for section in session.siteRuleSections {
            addItem(.separator())
            // Each choice names its Persona / Space, as the site settings popover's row does, so the Personas' groups need no titles.
            for space in section.spaces {
                addChoice(title: session.siteRuleChoiceTitle(space, from: tab.spaceID), url: url, space: space, selected: selected, enabled: !session.siteRules.isReadOnly)
            }
        }
    }

    private func addChoice(title: String, url: URL, space: Space?, selected: UUID?, enabled: Bool) {
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = Choice(url: url, space: space)
        item.state = space?.id == selected ? .on : .off
        item.isEnabled = enabled
        addItem(item)
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? Choice else { return }
        session?.setSiteRuleFromMenu(for: choice.url, destination: choice.space)
    }
}

struct SiteRuleCommand: Identifiable {
    let space: Space
    let title: String
    var id: UUID { space.id }
}

extension BrowserSession {
    func siteRuleCommands(matching text: String, forTab tab: Tab) -> [SiteRuleCommand] {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !tab.isPrivate, !words.isEmpty, !siteRules.isReadOnly, let url = tab.url,
              (try? SiteRuleSite(parsing: url.absoluteString)) != nil else { return [] }
        return siteRuleDestinations.compactMap { space in
            let place = siteRulePlace(space)
            let title = localized("Always Open This Site In \(place)")
            guard title.lowercased().hasPrefix(words) || "always open this site in \(place.lowercased())".hasPrefix(words) else { return nil }
            return SiteRuleCommand(space: space, title: title)
        }
    }
}

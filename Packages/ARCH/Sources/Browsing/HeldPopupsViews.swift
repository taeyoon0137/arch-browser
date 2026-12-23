// The notice over a pane whose tab holds windows its page opened without the user's click or key (`HeldPopups`): a bar that slides down from the page frame's top edge, then rests as a small handle, with Open, Always Allow, and a close that discards. It never takes the keys or the window from the page.
import Controls
import SwiftUI

/// The held pop-ups' notice, which hangs from the page frame's top center as the Google account tab does (`PageHangingLayer`): it slides down out of the top edge when the first window is held, grows into the bar for a few seconds and while the pointer is over it, rests as the handle between, and slides back up once nothing is held or while a prompt card or the tab-in-use banner is over the pane. One held window shows its opener's site with Open; several show their count with a menu that opens any one, Open All, and Discard All. Always Allow saves Allow for the site where the tab's Persona keeps answers. With Reduce Motion it changes without growing or sliding.
struct HeldPopupsLayer: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var tab: Tab
    @ObservedObject private var model: HeldPopups
    /// Whether something over the pane's top hides the notice: a prompt card, or the tab-in-use banner.
    let isSuppressed: Bool
    /// The room the notice leaves at each side of the pane for a split view pane's close control or the agents indicator, or 0.
    let sideClearance: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.spaceTheme) private var theme
    /// The bar's width: its content's.
    @State private var contentWidth: CGFloat = 0

    /// The handle's measures, as the Google account tab's.
    static let handleWidth = GoogleAccountTabLayer.handleWidth
    static let handleHeight = GoogleAccountTabLayer.handleHeight
    /// The room around the handle that also takes the pointer and clicks.
    static let handleReach = GoogleAccountTabLayer.handleReach

    init(session: BrowserSession, tab: Tab, isSuppressed: Bool, sideClearance: CGFloat) {
        self.session = session
        self.tab = tab
        model = tab.heldPopups
        self.isSuppressed = isSuppressed
        self.sideClearance = sideClearance
    }

    var body: some View {
        PageHangingLayer { size in
            let room = size.width - 2 * (sideClearance + 8)
            if !model.entries.isEmpty, !isSuppressed, room >= Self.handleWidth + 40 {
                surface(maxWidth: room)
                    // In from the page frame's top edge, which clips it, and back out the same way.
                    .transition(.move(edge: .top))
            }
        }
        .animation(PromptMotion.arrival(reduceMotion: reduceMotion), value: model.entries.isEmpty)
        .animation(PromptMotion.arrival(reduceMotion: reduceMotion), value: isSuppressed)
        .animation(reduceMotion ? nil : PromptMotion.arrival(reduceMotion: false), value: model.isExpanded)
    }

    /// One surface inside the page, just under its top edge: the handle's dash, which widens and grows down into the bar. The bar's content is drawn at its place inside the surface and grows with it, as the Google account tab's does.
    private func surface(maxWidth: CGFloat) -> some View {
        let isGrown = model.isExpanded
        let width = isGrown ? max(contentWidth, Self.handleWidth) : Self.handleWidth
        let height = isGrown ? PageBar.height : Self.handleHeight
        let mark = PageBar.mark(on: theme)
        let content = HeldPopupsBarContent(session: session, tab: tab, model: model, maxWidth: maxWidth)
            .foregroundStyle(mark.color)
        return content
            .frame(width: max(contentWidth, Self.handleWidth), height: PageBar.height)
            .scaleEffect(isGrown ? 1 : handleScale, anchor: .top)
            .opacity(isGrown ? 1 : 0)
            .allowsHitTesting(isGrown)
            .accessibilityHidden(while: !isGrown)
            .pageBarSurface(width: width, height: height, cornerRadius: isGrown ? PageBar.cornerRadius : height / 2, alignment: .top, isDash: !isGrown)
            .padding(.top, PageHangingLayer<EmptyView>.edgeOverlap + PageBar.topInset)
            // The dash grows the bar on a click too, so it is reachable without hovering.
            .overlay {
                if !isGrown {
                    Button(action: model.pointerDidEnter) { Color.clear.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(HeldPopupsText.title(count: model.entries.count, site: openerSite))
                }
            }
            .padding(isGrown ? EdgeInsets() : Self.handleReach)
            .background(ArrowCursorArea())
            .contentShape(Rectangle())
            // The content's width, read from a copy that is never drawn, which the bar grows to.
            .background {
                content.hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
            }
            .onHover { inside in
                if inside { model.pointerDidEnter() } else { model.pointerDidExit() }
            }
    }

    /// How small the content is drawn while the surface is the handle: the scale at which the full bar fits inside the dash.
    private var handleScale: CGFloat {
        guard contentWidth > 0 else { return 0 }
        return min(Self.handleWidth / contentWidth, Self.handleHeight / PageBar.height)
    }

    private var openerSite: String? { HeldPopupsText.site(of: tab.committedURL ?? tab.url) }
}

/// The bar's row: the pop-up symbol, what is held, and the actions.
private struct HeldPopupsBarContent: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var tab: Tab
    @ObservedObject var model: HeldPopups
    let maxWidth: CGFloat

    var body: some View {
        let count = model.entries.count
        let title = HeldPopupsText.title(count: count, site: HeldPopupsText.site(of: tab.committedURL ?? tab.url))
        HStack(spacing: 6) {
            Image(systemName: "macwindow.on.rectangle")
                .font(.system(size: 13, weight: .medium))
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: max(80, maxWidth - 260), alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .help(count == 1 ? HeldPopupsText.address(of: model.entries[0]) : title)
            if count == 1, let entry = model.entries.first {
                Button(localized("Open")) { tab.openHeldPopup(entry.id) }
                    .buttonStyle(.arch(.quiet, size: .small))
                    .help(localized("Open the pop-up"))
            } else {
                Menu {
                    ForEach(model.entries) { entry in
                        Button(HeldPopupsText.name(of: entry, among: model.entries)) { tab.openHeldPopup(entry.id) }
                    }
                    Divider()
                    Button(localized("Open All")) { tab.openHeldPopups() }
                    Button(localized("Discard All")) { model.discardAll() }
                } label: {
                    // In the bar's text color, as Always Allow beside it, rather than the menu's quieter one, which reads as disabled here.
                    ArchMenuLabel(localized("Open"))
                        .foregroundStyle(.primary)
                }
                .archMenu(size: .small)
                .accessibilityLabel(localized("Open a Pop-up"))
            }
            if session.popupAnswerOrigin(of: tab) != nil {
                Button(localized("Always Allow")) { session.alwaysAllowPopups(of: tab) }
                    .buttonStyle(.arch(.quiet, size: .small))
                    .help(localized("Allow pop-ups on this site and open the held ones"))
            }
            ArchIconButton(symbol: "xmark", label: count == 1 ? localized("Discard Pop-up") : localized("Discard All Pop-ups"), size: .small) {
                model.discardAll()
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: PageBar.height)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// What the notice says of held windows.
enum HeldPopupsText {
    /// "Pop-up held from example.com", or "3 pop-ups held".
    static func title(count: Int, site: String?) -> String {
        if count > 1 { return localized("\(count) pop-ups held") }
        return site.map { localized("Pop-up held from \($0)") } ?? localized("Pop-up held")
    }

    /// The opener's site as the notice names it: its host without a leading `www.`.
    static func site(of url: URL?) -> String? {
        guard let host = url?.host, !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// A held window in the menu: its page's title, or its address.
    static func name(of entry: HeldPopups.Entry) -> String {
        let title = entry.page.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? address(of: entry) : title
    }

    /// A held window's name among `entries`: with its address after it where another held window has the same name, so the two can be told apart.
    static func name(of entry: HeldPopups.Entry, among entries: [HeldPopups.Entry]) -> String {
        let name = name(of: entry)
        let address = address(of: entry)
        guard name != address, entries.contains(where: { $0.id != entry.id && self.name(of: $0) == name }) else { return name }
        return "\(name) \u{2014} \(address)"
    }

    /// The address a held window shows or is about to load.
    static func address(of entry: HeldPopups.Entry) -> String {
        guard let url = entry.address, url.absoluteString != "about:blank" else { return localized("Blank Window") }
        return url.absoluteString
    }
}

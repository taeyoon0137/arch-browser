import Controls
import SwiftUI

/// Settings ▸ Tabs & Appearance ▸ Opening Links' Peek switch, using Browsing's string catalog: links from pinned and favorite tabs to another site open in Peek.
public struct AutomaticPeekToggle: View {
    @AppStorage(PeekPolicy.automaticPeekKey) private var automaticPeek = PeekPolicy.automaticPeekByDefault

    public init() {}

    public var body: some View {
        Toggle(isOn: $automaticPeek) {
            Text(localized("Preview Links from Pinned and Favorite Tabs"))
            Text(localized("Links to another site open in Peek, a temporary page preview."))
        }
    }
}

/// The rows inside Settings ▸ Tabs & Appearance ▸ Sites That Open in a Regular Window, using Browsing's string catalog: each site whose links from other apps always open in a regular window, with Remove, then a field and Add. The list stays editable while the small-window switch is off.
public struct RegularWindowSitesEditor: View {
    @State private var sites = RegularWindowSites()
    @State private var site = ""
    /// Wraps each site's row, as Settings marks it for its search.
    private let decorate: (String, AnyView) -> AnyView

    public init(row decorate: @escaping (String, AnyView) -> AnyView = { $1 }) {
        self.decorate = decorate
    }

    /// The number of saved sites, which the disclosure's label shows.
    public static var count: Int { RegularWindowSites().hosts.count }

    public var body: some View {
        Group {
            ForEach(sites.hosts, id: \.self) { host in
                decorate(host, AnyView(HStack {
                    Text(verbatim: host)
                    Spacer()
                    Button {
                        sites.remove(host)
                        sites.save()
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.arch(.icon(), size: .small))
                    .help(String(format: localized("Remove %@"), host))
                    .accessibilityLabel(String(format: localized("Remove %@"), host))
                }))
            }
            HStack {
                TextField(localized("Site or URL"), text: $site)
                    .onSubmit(addSite)
                Button(localized("Add"), action: addSite)
                    .disabled(!canAdd)
            }
            Text(localized("Links from other apps to these sites open in a regular window. A site matches itself with or without www.; add *. to include subdomains."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            sites = RegularWindowSites()
        }
    }

    private var canAdd: Bool {
        guard let host = RegularWindowSites.host(parsing: site) else { return false }
        return !sites.hosts.contains(host)
    }

    private func addSite() {
        guard sites.add(site) else { return }
        sites.save()
        site = ""
    }
}

import Controls
import SwiftUI

/// Link-opening rows shared with Settings ▸ General's Links group, using Browsing's string catalog: Peek for links from pinned tabs, and the sites whose links from other apps always open in a regular window, folded under Exceptions.
public struct LinkOpeningSettings: View {
    @AppStorage(PeekPolicy.automaticPeekKey) private var automaticPeek = PeekPolicy.automaticPeekByDefault
    @State private var sites = RegularWindowSites()
    @State private var site = ""

    public init() {}

    public var body: some View {
        Toggle(localized("Open links from pinned and favorite tabs in Peek"), isOn: $automaticPeek)
        DisclosureGroup {
            ForEach(sites.hosts, id: \.self) { host in
                HStack {
                    Text(verbatim: host)
                    Spacer()
                    Button {
                        sites.remove(host)
                        sites.save()
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.arch(.icon(), size: .small))
                    .help(localized("Remove"))
                    .accessibilityLabel(String(format: localized("Remove %@"), host))
                }
            }
            HStack {
                TextField(localized("Site or URL"), text: $site)
                    .onSubmit(addSite)
                Button(localized("Add"), action: addSite)
                    .disabled(!canAdd)
            }
            Text(localized("Links from other apps to these sites open in a regular window. Add *. to include subdomains."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(localized("Sites That Open in a Regular Window"))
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

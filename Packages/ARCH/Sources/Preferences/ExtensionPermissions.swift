// What a package asks for, in plain words, for the install and update review and an extension's detail screen in Settings ▸ Extensions (`docs/plan.md`, Settings window).
// A web extension's lines come from its `manifest.json` as written, since the normalized `PluginManifest` leaves out optional declarations, object-form arguments, and the website patterns Arch's site controls cannot hold. Every declaration gets a line; one this build cannot describe says so by its identifier. Nothing here grants, revokes, or changes access.
import AI
import Controls
import Foundation
import Plugins
import SwiftUI

/// One thing a package asks for or holds, as a row says it.
struct PermissionLine: Identifiable, Hashable {
    /// Unique among a presentation's lines.
    let id: String
    let symbol: String
    let text: String
    /// Secondary lines under the text, such as the pattern a site sentence stands for.
    var details: [String] = []
    /// Whether the previous version's manifest did not ask for it.
    var isNew = false
    /// A declaration this build cannot describe, which shows a warning symbol.
    var isUnknown = false
}

/// A web extension's `manifest.json` as written: each permission with its arguments, the website patterns, the content scripts' matches and filters, and the optional declarations. Nil for a package whose manifest does not read.
struct DeclaredExtensionManifest: Equatable {
    struct Permission: Equatable {
        let name: String
        /// The arguments of an object-form entry, as JSON text.
        var arguments: String?
    }

    struct ContentScript: Equatable {
        var matches: [String] = []
        var excludeMatches: [String] = []
        var includeGlobs: [String] = []
        var excludeGlobs: [String] = []
    }

    var permissions: [Permission] = []
    var hostPermissions: [String] = []
    var contentScripts: [ContentScript] = []
    var optionalPermissions: [Permission] = []
    var optionalHostPermissions: [String] = []

    init?(packageAt root: URL?) {
        guard let root, let data = try? Data(contentsOf: root.appendingPathComponent("manifest.json")),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        self.init(fields: fields)
    }

    init(fields: [String: Any]) {
        permissions = Self.permissions(fields["permissions"])
        optionalPermissions = Self.permissions(fields["optional_permissions"])
        hostPermissions = fields["host_permissions"] as? [String] ?? []
        optionalHostPermissions = fields["optional_host_permissions"] as? [String] ?? []
        contentScripts = (fields["content_scripts"] as? [[String: Any]] ?? []).map { script in
            ContentScript(matches: script["matches"] as? [String] ?? [], excludeMatches: script["exclude_matches"] as? [String] ?? [],
                          includeGlobs: script["include_globs"] as? [String] ?? [], excludeGlobs: script["exclude_globs"] as? [String] ?? [])
        }
    }

    /// Each entry of a permission list: a name, or an object whose keys name permissions and whose values are their arguments, in order, each name once.
    private static func permissions(_ value: Any?) -> [Permission] {
        var seen: Set<String> = []
        var list: [Permission] = []
        for item in value as? [Any] ?? [] {
            if let name = item as? String {
                if seen.insert(name).inserted { list.append(Permission(name: name)) }
            } else if let object = item as? [String: Any] {
                for name in object.keys.sorted() where seen.insert(name).inserted {
                    let arguments = object[name].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed, .sortedKeys]) }.flatMap { String(data: $0, encoding: .utf8) }
                    list.append(Permission(name: name, arguments: arguments))
                }
            }
        }
        return list
    }

    /// Whether a permission entry names websites rather than an API, as an older manifest's `permissions` may.
    static func isHostPattern(_ name: String) -> Bool {
        name == "<all_urls>" || name.contains("://")
    }

    /// The website patterns the manifest asks for at install, in order, each once: `host_permissions`, host entries of `permissions`, then the content scripts' matches.
    var requiredPatterns: [String] {
        unique(hostPermissions + permissions.map(\.name).filter(Self.isHostPattern) + contentScripts.flatMap(\.matches))
    }

    /// The website patterns the manifest names for later requests.
    var optionalPatterns: [String] {
        unique(optionalHostPermissions + optionalPermissions.map(\.name).filter(Self.isHostPattern))
    }

    private func unique(_ list: [String]) -> [String] {
        var seen: Set<String> = []
        return list.filter { seen.insert($0).inserted }
    }

    /// The declarations as written, one line each, for Permission Identifiers and Package Files.
    var identifierLines: [String] {
        let entry = { (key: String, permission: Permission) in permission.arguments.map { "\(key): \(permission.name) \($0)" } ?? "\(key): \(permission.name)" }
        var lines = permissions.map { entry("permissions", $0) } + hostPermissions.map { "host_permissions: \($0)" }
        for (index, script) in contentScripts.enumerated() {
            lines += script.matches.map { "content_scripts[\(index)].matches: \($0)" } + script.excludeMatches.map { "content_scripts[\(index)].exclude_matches: \($0)" }
                + script.includeGlobs.map { "content_scripts[\(index)].include_globs: \($0)" } + script.excludeGlobs.map { "content_scripts[\(index)].exclude_globs: \($0)" }
        }
        return lines + optionalPermissions.map { entry("optional_permissions", $0) } + optionalHostPermissions.map { "optional_host_permissions: \($0)" }
    }
}

/// The plain sentence for each permission a package can ask for.
enum PermissionCatalog {
    /// The web extension permission that each Arch permission stands for, as `WebExtensionManifest` maps them.
    static let extensionNames: [PluginPermission: String] = [.tabs: "tabs", .clipboard: "clipboardWrite", .nativeMessaging: "nativeMessaging"]

    /// An Arch plugin's permission; `network` lists every host.
    static func archText(_ permission: PluginPermission, network: [PluginNetworkHost]) -> String {
        switch permission {
        case .tabs: localized("Read the titles and addresses of your tabs.")
        case .renameTabs: localized("Suggest names for your tabs.")
        case .manageTabs: localized("Open websites signed in as you; close, select, move, favorite, and rename tabs in this Persona.")
        case .clipboard: localized("Write text to the clipboard.")
        case .nativeMessaging: localized("Exchange messages with apps on this Mac.")
        case .ai: localized("Send text to the AI models you connected.")
        case .downloads: localized("Read download names, states, and sizes.")
        case .renameDownloads: localized("Rename completed downloads in this Persona.")
        case .notifications: localized("Show notifications under this plugin\u{2019}s name.")
        case .network: localized("Send requests to \(AppLocale.list(network.map(\.description))).")
        case .history: localized("Search browsing history in this Persona.")
        case .agentBrowse: localized("Use browser agent tools with the access you choose in Settings.")
        }
    }

    /// What the AI requests of a plugin with `ai` carry beyond text.
    static func aiDataText(_ kind: AIDataKind) -> String {
        switch kind {
        case .page: localized("Send page content to the AI models you connected.")
        case .selection: localized("Send selected text to the AI models you connected.")
        case .file: localized("Send files to the AI models you connected.")
        case .download: localized("Send download details to the AI models you connected.")
        }
    }

    /// A web extension permission by its manifest name, or nil for one this build cannot describe. They describe what the extension requests, not what every engine implements.
    static func extensionText(_ name: String) -> String? {
        switch name {
        case "tabs": localized("Read tab titles and addresses.")
        case "activeTab": localized("Access the current page temporarily when you use the extension.")
        case "clipboardRead": localized("Read the clipboard.")
        case "clipboardWrite": localized("Write to the clipboard.")
        case "nativeMessaging": localized("Exchange messages with apps on this Mac.")
        case "history": localized("Read, add, and delete browsing history.")
        case "downloads": localized("Start, inspect, manage, and delete downloads.")
        case "downloads.open": localized("Open downloaded files.")
        case "downloads.ui": localized("Control the download interface.")
        case "storage": localized("Save and read the extension\u{2019}s data.")
        case "unlimitedStorage": localized("Store extension data without the usual quota.")
        case "cookies": localized("Read and change cookies on allowed websites.")
        case "scripting": localized("Run code and change styles on allowed pages.")
        case "contextMenus", "menus": localized("Add commands to context menus.")
        case "notifications": localized("Show notifications.")
        case "alarms": localized("Schedule the extension to run later.")
        case "bookmarks": localized("Read and change bookmarks.")
        case "browsingData": localized("Clear browsing data.")
        case "webNavigation": localized("Observe page navigation.")
        case "webRequest": localized("Observe website network requests.")
        case "webRequestBlocking": localized("Block or change website network requests.")
        case "declarativeNetRequest": localized("Apply rules to block, redirect, upgrade, or change website requests, where its access allows.")
        case "declarativeNetRequestWithHostAccess": localized("Apply rules to block, redirect, upgrade, or change requests on allowed websites.")
        case "declarativeNetRequestFeedback": localized("Read information about which request rules matched.")
        case "accessibilityFeatures.read": localized("Read accessibility settings.")
        case "accessibilityFeatures.modify": localized("Change accessibility settings.")
        case "audio": localized("Control audio devices.")
        case "background": localized("Request startup and background operation.")
        case "certificateProvider": localized("Provide certificates for secure connections.")
        case "contentSettings": localized("Change website content and permission settings.")
        case "dns": localized("Resolve domain names.")
        case "desktopCapture": localized("Request screen, window, or tab capture.")
        case "documentScan": localized("Scan documents.")
        case "enterprise.deviceAttributes": localized("Read managed-device identifiers.")
        case "enterprise.hardwarePlatform": localized("Read hardware-platform information.")
        case "enterprise.networkingAttributes": localized("Read managed-network information.")
        case "enterprise.platformKeys": localized("Manage organization-provided certificates and keys.")
        case "favicon": localized("Read website icons.")
        case "fileBrowserHandler": localized("Handle files selected in a file manager.")
        case "fileSystemProvider": localized("Provide virtual file systems.")
        case "fontSettings": localized("Read and change website fonts.")
        case "gcm": localized("Send and receive cloud messages.")
        case "geolocation": localized("Access your location.")
        case "loginState": localized("Read sign-in state.")
        case "platformKeys": localized("Use device certificates and keys.")
        case "power": localized("Prevent sleep.")
        case "printerProvider": localized("Provide printing services.")
        case "printing": localized("Submit and manage print jobs.")
        case "printingMetrics": localized("Read printing activity.")
        case "privacy": localized("Change privacy settings.")
        case "processes": localized("Inspect and manage browser processes.")
        case "proxy": localized("Change proxy settings.")
        case "readingList": localized("Read and change reading-list entries.")
        case "search": localized("Search using the configured search service.")
        case "sidePanel": localized("Display extension content in a side panel.")
        case "system.cpu": localized("Read processor information.")
        case "system.display": localized("Read display information.")
        case "system.memory": localized("Read memory information.")
        case "tabCapture": localized("Capture audio and video from a tab.")
        case "tabGroups": localized("Read and manage tab groups.")
        case "topSites": localized("Read frequently visited websites.")
        case "ttsEngine": localized("Receive text to synthesize speech.")
        case "vpnProvider": localized("Provide a VPN connection.")
        case "debugger": localized("Inspect network activity and read or change pages through debugging tools.")
        case "identity": localized("Request sign-in tokens for online services.")
        case "identity.email": localized("Read the signed-in account\u{2019}s email address.")
        case "management": localized("Inspect, enable, disable, and remove installed extensions and apps.")
        case "sessions": localized("Read and restore tabs and windows from browsing sessions.")
        case "idle": localized("Detect whether the computer is active, idle, or locked.")
        case "offscreen": localized("Run extension work in hidden documents.")
        case "pageCapture": localized("Save a tab\u{2019}s page and resources as an archive.")
        case "declarativeContent": localized("Change the extension\u{2019}s action when page conditions match.")
        case "system.storage": localized("Read storage-device information and eject removable devices.")
        case "tts": localized("Read text aloud.")
        case "userScripts": localized("Run user-provided scripts on allowed websites when enabled.")
        case "publicSuffix": localized("Look up public domain suffixes.")
        case "webAuthenticationProxy": localized("Handle website authentication requests through a remote-desktop connection.")
        // In the project's installation fixtures.
        case "usb": localized("Access USB devices.")
        case "fileSystem": localized("Read and write files you choose.")
        default: nil
        }
    }

    /// The line for a declaration this build cannot describe, such as `runtime`, which is no native-app access: that comes with `nativeMessaging`.
    static func unknownText(_ name: String) -> String {
        localized("Requests an additional permission that this version of Arch cannot describe: \(name).")
    }

    static func symbol(ofExtensionPermission name: String) -> String {
        switch name {
        case "tabs", "activeTab", "tabGroups", "sessions", "tabCapture", "pageCapture": "square.on.square"
        case "clipboardRead", "clipboardWrite": "doc.on.clipboard"
        case "nativeMessaging": "app.connected.to.app.below.fill"
        case "history", "topSites", "readingList", "bookmarks": "clock"
        case "downloads", "downloads.open", "downloads.ui": "arrow.down.circle"
        case "storage", "unlimitedStorage", "browsingData": "internaldrive"
        case "notifications": "bell"
        case "webRequest", "webRequestBlocking", "webNavigation", "declarativeNetRequest", "declarativeNetRequestWithHostAccess", "declarativeNetRequestFeedback", "proxy", "dns", "cookies": "network"
        default: "puzzlepiece.extension"
        }
    }

    static func symbol(of permission: PluginPermission) -> String {
        switch permission {
        case .tabs, .renameTabs, .manageTabs: "square.on.square"
        case .clipboard: "doc.on.clipboard"
        case .nativeMessaging: "app.connected.to.app.below.fill"
        case .ai: "sparkles"
        case .downloads, .renameDownloads: "arrow.down.circle"
        case .notifications: "bell"
        case .network: "network"
        case .history: "clock"
        case .agentBrowse: "cursorarrow.rays"
        }
    }

    /// A web extension permission's line, with the warning for one this build cannot describe.
    static func extensionLine(_ permission: DeclaredExtensionManifest.Permission, prefix: String, isNew: Bool = false) -> PermissionLine {
        guard let text = extensionText(permission.name) else {
            return PermissionLine(id: "\(prefix):\(permission.name)", symbol: "exclamationmark.triangle", text: unknownText(permission.name), isNew: isNew, isUnknown: true)
        }
        return PermissionLine(id: "\(prefix):\(permission.name)", symbol: symbol(ofExtensionPermission: permission.name), text: text, isNew: isNew)
    }

    // MARK: Websites

    /// A site that a script or built-in plugin's grant holds, or that its review offers.
    static func scriptSiteText(_ site: MatchPattern) -> String {
        localized("Read and change matching pages on \(site.siteName).")
    }

    static func scriptSitePattern(_ site: MatchPattern) -> String {
        localized("Addresses matching \(site.description)")
    }

    /// How a script plugin's pattern matches, under its sites.
    static var scriptPatternRule: String {
        localized("This rule includes the address path and query, ignores the fragment, and includes every port. An asterisk matches any sequence of characters.")
    }

    /// A web extension's website pattern, which promises no path limit: an engine's host permissions can ignore paths.
    static func extensionSiteText(_ pattern: String) -> String {
        localized("Requested website pattern: \(pattern)")
    }

    /// The site's sentence for a plugin of `kind`, with its secondary lines.
    static func siteLine(_ site: MatchPattern, kind: PluginKind, isNew: Bool = false) -> PermissionLine {
        kind == .webExtension
            ? PermissionLine(id: "site:\(site.description)", symbol: "globe", text: extensionSiteText(site.description), isNew: isNew)
            : PermissionLine(id: "site:\(site.description)", symbol: "globe", text: scriptSiteText(site), details: [scriptSitePattern(site)], isNew: isNew)
    }

    /// A pattern that no individual Arch site control holds, such as a file page or one with a port: what it asks for, without claiming it is not granted, since a broader grant can cover it.
    static func unrepresentedLine(_ pattern: String, prefix: String) -> PermissionLine {
        let scheme = pattern.lowercased()
        if scheme.hasPrefix("file:") {
            return PermissionLine(id: "\(prefix):\(pattern)", symbol: "doc", text: localized("Requests access to local files. Arch does not grant extension access to file pages."), details: [pattern])
        }
        if scheme.hasPrefix("ftp:") {
            return PermissionLine(id: "\(prefix):\(pattern)", symbol: "globe", text: localized("Requests access to FTP pages. Chromium does not load FTP pages."), details: [pattern])
        }
        return PermissionLine(id: "\(prefix):\(pattern)", symbol: "globe", text: localized("Requested website pattern not represented by an individual Arch site control: \(pattern)."),
                              details: [localized("The engine determines whether another granted pattern covers this request.")])
    }

    /// The pages a content script runs on by itself, with its filters.
    static func scriptMatchLines(_ scripts: [DeclaredExtensionManifest.ContentScript]) -> [PermissionLine] {
        var lines: [PermissionLine] = []
        for (index, script) in scripts.enumerated() {
            var details: [String] = []
            if !script.excludeMatches.isEmpty { details.append(localized("Except addresses matching \(AppLocale.list(script.excludeMatches)).")) }
            if !script.includeGlobs.isEmpty { details.append(localized("Only where the address also fits \(AppLocale.list(script.includeGlobs)).")) }
            if !script.excludeGlobs.isEmpty { details.append(localized("Not where the address fits \(AppLocale.list(script.excludeGlobs)).")) }
            for match in script.matches {
                lines.append(PermissionLine(id: "script:\(index):\(match)", symbol: "chevron.left.forwardslash.chevron.right",
                                            text: localized("Runs its page scripts automatically on addresses matching \(match)."), details: details))
            }
        }
        return lines
    }
}

/// What a package asks for, as the review states it: It Can, the website patterns that need words of their own, the content scripts' automatic matches, May Request Later, and the declarations as written.
struct PermissionPresentation {
    /// Every distinct required permission other than websites, in plain words.
    var canDo: [PermissionLine] = []
    /// Required website patterns that the review's site switches cannot hold.
    var unrepresentedSites: [PermissionLine] = []
    /// A web extension's content scripts and the pages they run on by themselves.
    var automaticScripts: [PermissionLine] = []
    /// Optional declarations, which the install does not grant.
    var mayRequestLater: [PermissionLine] = []
    /// The declarations as written, for the technical fold.
    var identifiers: [String] = []

    /// `previous` is the installed version's manifest and declarations, whose requests the New badges compare with.
    init(kind: PluginKind, manifest: PluginManifest, declared: DeclaredExtensionManifest?, previous: (manifest: PluginManifest, declared: DeclaredExtensionManifest?)? = nil) {
        if kind == .webExtension, let declared {
            let before = previous.map { Set(($0.declared?.permissions.map(\.name) ?? []) + $0.manifest.extensionPermissions) }
            canDo = declared.permissions.filter { !DeclaredExtensionManifest.isHostPattern($0.name) }.map { permission in
                PermissionCatalog.extensionLine(permission, prefix: "permission", isNew: before.map { !$0.contains(permission.name) } ?? false)
            }
            unrepresentedSites = declared.requiredPatterns.filter { (try? MatchPattern($0)) == nil }.map { PermissionCatalog.unrepresentedLine($0, prefix: "unrepresented") }
            automaticScripts = PermissionCatalog.scriptMatchLines(declared.contentScripts)
            mayRequestLater = declared.optionalPermissions.filter { !DeclaredExtensionManifest.isHostPattern($0.name) }.map { PermissionCatalog.extensionLine($0, prefix: "optional") }
                + declared.optionalPatterns.map { pattern in
                    (try? MatchPattern(pattern)).map { PermissionLine(id: "optional-site:\(pattern)", symbol: "globe", text: PermissionCatalog.extensionSiteText($0.description)) }
                        ?? PermissionCatalog.unrepresentedLine(pattern, prefix: "optional-site")
                }
            identifiers = declared.identifierLines
            return
        }
        // A script or built-in plugin's manifest, or a web extension whose manifest.json does not read: what Arch read of it.
        let old = previous?.manifest
        for permission in PluginPermission.allCases where manifest.permissions.contains(permission) {
            let isNew = old.map { !$0.permissions.contains(permission) || (permission == .network && Set($0.network) != Set(manifest.network)) } ?? false
            if kind == .webExtension, let name = PermissionCatalog.extensionNames[permission] {
                canDo.append(PermissionCatalog.extensionLine(.init(name: name), prefix: "permission", isNew: isNew))
                continue
            }
            canDo.append(PermissionLine(id: "permission:\(permission.rawValue)", symbol: PermissionCatalog.symbol(of: permission), text: PermissionCatalog.archText(permission, network: manifest.network),
                                        details: permission == .network ? [localized("These requests do not include this Persona\u{2019}s website cookies.")] : [], isNew: isNew))
            if permission == .ai {
                for data in AIDataKind.allCases where manifest.aiDataKinds.contains(data) {
                    canDo.append(PermissionLine(id: "ai-data:\(data.rawValue)", symbol: "sparkles", text: PermissionCatalog.aiDataText(data), isNew: old.map { !$0.aiDataKinds.contains(data) } ?? false))
                }
            }
        }
        canDo += manifest.extensionPermissions.map { name in PermissionCatalog.extensionLine(.init(name: name), prefix: "permission", isNew: old.map { !$0.extensionPermissions.contains(name) } ?? false) }
        identifiers = PluginPermission.allCases.filter(manifest.permissions.contains).map { "permissions: \($0.rawValue)" }
            + manifest.network.map { "network: \($0.description)" } + AIDataKind.allCases.filter(manifest.aiDataKinds.contains).map { "ai: \($0.rawValue)" }
            + manifest.extensionPermissions.map { "permissions: \($0)" } + manifest.sites.map { "sites: \($0.description)" }
            + (manifest.siteAccess == .whenInvoked ? ["siteAccess: whenInvoked"] : [])
    }
}

/// Reads a package's `manifest.json` once per file version, since a view's body asks for it on every update.
@MainActor
enum DeclaredManifests {
    private static var cache: [URL: (date: Date?, manifest: DeclaredExtensionManifest?)] = [:]

    static func of(packageAt root: URL?, kind: PluginKind) -> DeclaredExtensionManifest? {
        guard kind == .webExtension, let root else { return nil }
        let file = root.appendingPathComponent("manifest.json")
        let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let cached = cache[root], cached.date == date { return cached.manifest }
        let manifest = DeclaredExtensionManifest(packageAt: root)
        cache[root] = (date, manifest)
        return manifest
    }
}

// MARK: Views

/// A line with its symbol, secondary lines, and the New badge; a declaration this build cannot describe has an orange warning symbol.
struct PermissionLineRow: View {
    let line: PermissionLine

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(line.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if line.isNew { NewBadge() }
                }
                ForEach(line.details, id: \.self) { detail in
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        } icon: {
            Image(systemName: line.symbol)
                .foregroundStyle(line.isUnknown ? AnyShapeStyle(ArchColor.warning) : AnyShapeStyle(.secondary))
                .accessibilityLabel(line.isUnknown ? localized("Warning") : "")
                .accessibilityHidden(while: !line.isUnknown)
        }
    }
}

/// "New", beside what an update asks for that the installed version did not.
struct NewBadge: View {
    var body: some View {
        Text("New", bundle: .module)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(ArchColor.newBadgeFill))
    }
}

/// It Can, always open: the sentence that says what the lines are, then one line per required permission, or that there are none beyond the websites.
struct ItCanSection: View {
    let lines: [PermissionLine]

    var body: some View {
        Section {
            Text("These are the permissions requested by this package. Availability depends on the engine.", bundle: .module)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if lines.isEmpty {
                Text("No additional permissions are requested.", bundle: .module)
            }
            ForEach(lines) { PermissionLineRow(line: $0) }
        } header: {
            Text("It Can", bundle: .module)
        }
    }
}

/// May Request Later, open, for an extension's optional declarations, which the install does not grant.
struct MayRequestLaterSection: View {
    let lines: [PermissionLine]

    var body: some View {
        if !lines.isEmpty {
            Section {
                Text("These permissions are not granted by this installation.", bundle: .module)
                    .foregroundStyle(.secondary)
                ForEach(lines) { PermissionLineRow(line: $0) }
            } header: {
                Text("May Request Later", bundle: .module)
            }
        }
    }
}

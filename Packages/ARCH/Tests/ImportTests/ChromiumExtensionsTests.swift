// The extensions of a synthetic Chromium-format profile: which entries of `extensions.settings` count as the user's, which came from the Web Store, names from `_locales`, the part a profile with only other extensions keeps, and which extensions an import installs, each reviewed once for the Personas it goes to. The identifiers and names are made up.
import Foundation
import Testing
@testable import Browsing
@testable import Extensions
@testable import Import

@Suite struct ChromiumExtensionsTests {
    private let storeUpdate = WebStore.updateEndpoint.absoluteString

    /// A made-up identifier of 32 letters from `a` to `p`, one for each letter.
    private func id(_ letter: Character) -> String { String(repeating: letter, count: 32) }

    private func entry(location: Int = 1, name: String, updateURL: String? = nil, fromWebStore: Bool = true, extra: [String: Any] = [:], manifest: [String: Any] = [:]) -> [String: Any] {
        var manifest = manifest.merging(["name": name, "version": "1.0", "manifest_version": 3]) { $1 }
        if let updateURL { manifest["update_url"] = updateURL }
        return ["location": location, "from_webstore": fromWebStore, "was_installed_by_default": false, "was_installed_by_oem": false, "manifest": manifest]
            .merging(extra) { $1 }
    }

    @Test func listsTheUsersExtensionsByNameAndTellsWhichCameFromTheWebStore() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let secure: [String: Any] = [
            id("a"): entry(name: "Zebra Notes", updateURL: storeUpdate),
            id("b"): entry(name: "alpha tabs", updateURL: storeUpdate + "/", extra: ["disable_reasons": [1]]),
            // Another store's update address, a folder load, and a store install placed by another app.
            id("c"): entry(name: "Other Store Tool", updateURL: "https://addons.example/crx", fromWebStore: false),
            id("d"): entry(location: 4, name: "Local Build", fromWebStore: false, extra: ["path": "/Users/sample/build"]),
            id("e"): entry(location: 6, name: "Placed Helper", updateURL: storeUpdate, extra: ["disable_reasons": []]),
            // Left out: a component, an external component installed by default, a policy install, a command-line load, a default install, a manufacturer's, an app, a theme, one another app placed that the user never turned on (as a list and as an older mask), and an entry without a manifest.
            id("f"): entry(location: 5, name: "Built In", fromWebStore: false),
            id("g"): entry(location: 10, name: "Built In Too", updateURL: storeUpdate, extra: ["was_installed_by_default": true]),
            id("h"): entry(location: 7, name: "Policy", updateURL: storeUpdate),
            id("i"): entry(location: 8, name: "Command Line", fromWebStore: false),
            id("j"): entry(name: "Default", updateURL: storeUpdate, extra: ["was_installed_by_default": true]),
            id("k"): entry(name: "Manufacturer", updateURL: storeUpdate, extra: ["was_installed_by_oem": true]),
            id("l"): entry(name: "An App", updateURL: storeUpdate, manifest: ["app": ["launch": ["web_url": "https://example.org"]]]),
            id("m"): entry(name: "A Theme", updateURL: storeUpdate, manifest: ["theme": [:]]),
            id("n"): entry(location: 6, name: "Unaccepted", updateURL: storeUpdate, extra: ["disable_reasons": [8192]]),
            id("o"): entry(location: 6, name: "Unaccepted Mask", updateURL: storeUpdate, extra: ["disable_reasons": 8192 | 1]),
            id("p"): ["state": 0, "disable_reasons": 8192],
        ]
        try folder.writeJSON(["extensions": ["settings": secure]], to: "Default/Secure Preferences")
        try folder.writeJSON(["extensions": ["pinned_extensions": []]], to: "Default/Preferences")

        let found = try #require(try ChromiumExtension.extensions(inProfile: folder.url.appendingPathComponent("Default"), languages: ["en"]))
        #expect(found == [
            ChromiumExtension(id: id("b"), name: "alpha tabs", isFromWebStore: true),
            ChromiumExtension(id: id("d"), name: "Local Build", isFromWebStore: false),
            ChromiumExtension(id: id("c"), name: "Other Store Tool", isFromWebStore: false),
            ChromiumExtension(id: id("e"), name: "Placed Helper", isFromWebStore: true),
            ChromiumExtension(id: id("a"), name: "Zebra Notes", isFromWebStore: true),
        ])
    }

    @Test func fallsBackToFromWebStoreWithoutAnUpdateAddressAndPrefersSecurePreferences() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try folder.writeJSON(["extensions": ["settings": [
            id("a"): entry(name: "Older Copy", fromWebStore: false),
            id("b"): entry(name: "Only Here", fromWebStore: true),
        ]]], to: "Preferences")
        try folder.writeJSON(["extensions": ["settings": [id("a"): entry(name: "Newer Copy", fromWebStore: false)]]], to: "Secure Preferences")

        #expect(try ChromiumExtension.extensions(inProfile: folder.url, languages: []) == [
            ChromiumExtension(id: id("a"), name: "Newer Copy", isFromWebStore: false),
            ChromiumExtension(id: id("b"), name: "Only Here", isFromWebStore: true),
        ])
    }

    @Test func readsLocalizedNamesFromTheExtensionFolder() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let messages = { (text: String) in ["appName": ["message": text, "description": "The name."]] }
        // A relative path below `Extensions`, with the user's language, its base language, and the default locale.
        try folder.writeJSON(messages("Notizen"), to: "Extensions/\(id("a"))/1.0_0/_locales/de/messages.json")
        try folder.writeJSON(messages("Notes"), to: "Extensions/\(id("a"))/1.0_0/_locales/en/messages.json")
        try folder.writeJSON(messages("Notas"), to: "Extensions/\(id("b"))/2.1_0/_locales/pt_BR/messages.json")
        // The key in another case, a file with a byte order mark, and an absolute path.
        try folder.write(Data([0xEF, 0xBB, 0xBF]) + JSONSerialization.data(withJSONObject: ["APPNAME": ["message": "Marked"]]), to: "Extensions/\(id("c"))/3_0/_locales/en/messages.json")
        let absolute = try folder.writeJSON(messages("Elsewhere"), to: "Unpacked/_locales/fr/messages.json").deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        try folder.writeJSON(["extensions": ["settings": [
            id("a"): entry(name: "__MSG_appName__", updateURL: storeUpdate, extra: ["path": "\(id("a"))/1.0_0"], manifest: ["default_locale": "en"]),
            id("b"): entry(name: "__MSG_appName__", updateURL: storeUpdate, extra: ["path": "\(id("b"))/2.1_0"], manifest: ["default_locale": "en"]),
            id("c"): entry(name: "__MSG_appName__", updateURL: storeUpdate, extra: ["path": "\(id("c"))/3_0"], manifest: ["default_locale": "en"]),
            id("d"): entry(location: 4, name: "__MSG_appName__", fromWebStore: false, extra: ["path": absolute.path], manifest: ["default_locale": "fr"]),
            // No locale file has the key: the identifier stands in.
            id("e"): entry(name: "__MSG_missing__", updateURL: storeUpdate, extra: ["path": "\(id("a"))/1.0_0"], manifest: ["default_locale": "en"]),
        ]]], to: "Secure Preferences")

        let german = try #require(try ChromiumExtension.extensions(inProfile: folder.url, languages: ["de-DE", "pt-BR"]))
        #expect(german.map(\.name) == [id("e"), "Elsewhere", "Marked", "Notas", "Notizen"])
        let english = try #require(try ChromiumExtension.extensions(inProfile: folder.url, languages: ["en-US"]))
        #expect(english.first { $0.id == id("a") }?.name == "Notes")
        #expect(english.first { $0.id == id("b") }?.name == id("b"))
    }

    @Test func returnsNilForAProfileWithoutUserExtensionsAndThrowsForADamagedFile() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        #expect(try ChromiumExtension.extensions(inProfile: folder.url) == nil)
        try folder.writeJSON(["extensions": ["settings": [id("a"): entry(location: 5, name: "Built In", fromWebStore: false)]]], to: "Secure Preferences")
        try folder.writeJSON(["browser": [:]], to: "Preferences")
        #expect(try ChromiumExtension.extensions(inProfile: folder.url) == nil)
        try folder.write(Data("{".utf8), to: "Preferences")
        #expect(throws: ImportError.unreadableFile(folder.url.appendingPathComponent("Preferences"))) {
            try ChromiumExtension.extensions(inProfile: folder.url)
        }
    }

    @Test func aProfileWithOnlyOtherExtensionsKeepsAnEmptyPart() {
        let profile = ImportedProfile(id: SidebarImport.Profile(source: "example", folder: "Default"), name: "Default",
                                      extensions: .success([ChromiumExtension(id: id("a"), name: "Folder Extension", isFromWebStore: false)]))
        // The sheet lists the part with no extensions to check, so its note can say one is left out.
        #expect(profile.otherExtensionCount == 1)
        #expect((try? profile.count(of: .extensions)?.get()) == 0)
        #expect(profile.hasItems)
        let none = ImportedProfile(id: SidebarImport.Profile(source: "example", folder: "Default"), name: "Default", extensions: .success([]))
        #expect(none.count(of: .extensions) == nil)
    }

    @MainActor @Test func installsSkipInstalledExtensionsAndReviewEachOnceForEveryPersona() {
        let first = UUID(), second = UUID()
        let installs = ImportController.extensionInstalls([(first, [id("a"), id("b")]), (second, [id("a"), id("b")]), (first, [id("a"), id("c")])]) { id, persona in
            id == self.id("b") && persona == first
        }
        // One review per extension, in the Persona that first names it, with the others checked under Also Install In.
        #expect(installs.map(\.storeID) == [id("a"), id("b"), id("c")])
        #expect(installs.map(\.personas) == [[first, second], [second], [first]])
        #expect(ImportController.extensionInstalls([(first, [id("b")])]) { _, _ in true }.isEmpty)
    }

    /// An import leaves out the extensions of a row that goes to the Agents Persona, and the summary says so; with none for it, it leaves nothing out.
    @MainActor @Test func extensionsForTheAgentsPersonaAreLeftOut() {
        let work = UUID(), agents = UUID()
        let (rows, leftOut) = ImportController.leavingOutAgentsPersona([(work, [id("a")]), (agents, [id("a"), id("b")])]) { $0 == agents }
        #expect(rows.map(\.persona) == [work] && rows.map(\.ids) == [[id("a")]] && leftOut)
        let (all, none) = ImportController.leavingOutAgentsPersona([(work, [id("a")])]) { $0 == agents }
        #expect(all.map(\.persona) == [work] && !none)
    }
}

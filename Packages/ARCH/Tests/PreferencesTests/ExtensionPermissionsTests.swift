// The It Can contract (`ExtensionPermissions.swift`): every declaration of a web extension's manifest gets a line in plain words, one this build cannot describe says so by its identifier, optional declarations stay apart, and website patterns no site control holds are still stated.
import Foundation
import Plugins
@testable import Preferences
import Testing

@Suite struct ExtensionPermissionsTests {
    private let manifest = PluginManifest(id: PluginID(rawValue: "extension.abcdefghijklmnopabcdefghijklmnop")!, name: "Sample", version: "1.0", summary: "", contributions: PluginContributions())

    private func declared(_ json: String) throws -> DeclaredExtensionManifest {
        DeclaredExtensionManifest(fields: try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]))
    }

    @Test func everyRequiredPermissionHasALineAndAnUnknownOneNamesItself() throws {
        let declared = try declared(#"{"permissions": ["storage", "tabs", "cookies", "nativeMessaging", {"fileSystem": ["write"]}, "usb", "runtime"]}"#)
        let presentation = PermissionPresentation(kind: .webExtension, manifest: manifest, declared: declared)
        #expect(presentation.canDo.count == 7)
        #expect(presentation.canDo.filter(\.isUnknown).map(\.text) == ["Requests an additional permission that this version of Arch cannot describe: runtime."])
        #expect(presentation.canDo.first?.text == "Save and read the extension\u{2019}s data.")
        #expect(presentation.identifiers.contains("permissions: fileSystem [\"write\"]"))
    }

    @Test func optionalDeclarationsAndUnrepresentedPatternsAreStated() throws {
        let declared = try declared(#"{"host_permissions": ["https://example.org/*", "file:///*", "https://example.org:8080/*"], "optional_permissions": ["cookies"], "optional_host_permissions": ["https://*.example.com/*"], "content_scripts": [{"matches": ["https://example.org/*"], "exclude_matches": ["https://example.org/private/*"]}]}"#)
        let presentation = PermissionPresentation(kind: .webExtension, manifest: manifest, declared: declared)
        #expect(presentation.canDo.isEmpty)
        #expect(presentation.unrepresentedSites.map(\.text) == ["Requests access to local files. Arch does not grant extension access to file pages.",
                                                              "Requested website pattern not represented by an individual Arch site control: https://example.org:8080/*."])
        #expect(presentation.mayRequestLater.map(\.text) == ["Read and change cookies on allowed websites.", "Requested website pattern: https://*.example.com/*"])
        #expect(presentation.automaticScripts.count == 1)
        #expect(presentation.automaticScripts.first?.details.count == 1)
    }

    @Test func newMeansAbsentFromThePreviousRequest() throws {
        let old = try declared(#"{"permissions": ["storage"]}"#)
        let new = try declared(#"{"permissions": ["storage", "history"]}"#)
        let presentation = PermissionPresentation(kind: .webExtension, manifest: manifest, declared: new, previous: (manifest, old))
        #expect(presentation.canDo.map(\.isNew) == [false, true])
    }

    @Test func anArchPluginStatesEveryHostItSendsRequestsTo() throws {
        let plugin = PluginManifest(id: PluginID(rawValue: "com.example.sample")!, name: "Sample", version: "1.0", summary: "", permissions: [.network, .tabs],
                                    network: [try #require(PluginNetworkHost("api.example.com"))], contributions: PluginContributions())
        let presentation = PermissionPresentation(kind: .script, manifest: plugin, declared: nil)
        #expect(presentation.canDo.map(\.text) == ["Read the titles and addresses of your tabs.", "Send requests to api.example.com."])
    }
}

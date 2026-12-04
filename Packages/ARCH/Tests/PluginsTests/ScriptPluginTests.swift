// Tests reading and staging script plugin packages from folders, archives, and files AI writes.
// Names have no spaces at either end. An empty name uses the identifier.
// Tests cover packages Arch refuses, page scripts' style files, sidebar items that show a panel, and the scheme handler.
// The sample plugin in `Fixtures/Sample` installs and runs in its sandboxed web view.
// It stops when idle or hung. Tests update and remove it. It appears in the list again at launch.
// A panel's page has its own `arch`. The panel keeps the instance running while it shows.
// The panel stays on its page. It ends with its instance.
// An install or update rolls back if `plugins.json` cannot record it. Installs this build cannot read stay intact.
// Nothing installs after the manager closes. A plugin that AI wrote installs with its origin.
import ARCHEngine
import Foundation
import Testing
import WebKit
@testable import Plugins

/// The sample script plugin's package folder.
private let sampleFolder = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/Sample", isDirectory: true).absoluteURL
private let sampleID = PluginID(rawValue: "org.example.sample")!
/// The files of a plugin as the composer writes them, with one command.
private let writtenFiles = [
    "plugin.json": #"{"id": "xyz.taeyoon.arch.generated.test", "name": "Copier", "version": "1.0", "apiVersion": 1, "summary": "Copies.", "background": "background.js", "contributes": {"commands": [{"id": "copy", "title": "Copy It"}]}}"#,
    "background.js": #"arch.commands.onRun("copy", () => arch.ui.copy("text"));"#,
]
private let composition = PluginComposition(requests: ["Copy some text"], model: "Provider \u{2014} model")

@MainActor
@Suite struct ScriptPluginPackageTests {
    private let folder = TemporaryFolder()

    private func manager() -> PluginManager {
        PluginManager(persona: UUID(), directory: folder.url, builtIns: [PageAddressPlugin.self], secretStore: MemorySecretStore())
    }

    @Test func readsTheManifestOfAFolder() async throws {
        let package = try await manager().stage(sampleFolder)
        let manifest = package.manifest
        #expect(manifest.id == sampleID && manifest.name == "Sample" && manifest.version == "1.0")
        #expect(manifest.permissions == [.clipboard] && manifest.sites.map(\.description) == ["https://example.org/*"])
        #expect(package.background == "background.js" && package.origin == .file(sampleFolder))
        #expect(package.files == ["background.js", "plugin.json", "scripts/page.js"])
        let contributions = manifest.contributions
        #expect(contributions.commands.map(\.id) == ["remember", "probe", "wait"])
        #expect(contributions.commands[0].shortcut?.description == "ctrl+opt+r" && contributions.commands[0].keywords == ["save"])
        #expect(contributions.menuItems.map(\.location) == [.pageContextMenu([.page, .link]), .tabContextMenu])
        #expect(contributions.sidebarItems.map(\.action) == [.command("remember")])
        #expect(contributions.settings.map(\.kind) == [.text(default: "Remembered"), .number(default: 5, range: 1...10)])
        let script = try #require(contributions.pageScripts.first)
        #expect(script.excludes.map(\.description) == ["https://example.org/private/*"] && script.runAt == .documentEnd && !script.allFrames)
        #expect(script.source.contains("arch.send"))
    }

    @Test func stagesArchivesWithAndWithoutTheirTopFolder() async throws {
        for keepsFolder in [true, false] {
            let archive = folder.url.appendingPathComponent("Sample-\(keepsFolder).zip")
            try runDitto(["-c", "-k"] + (keepsFolder ? ["--keepParent"] : []) + [sampleFolder.path, archive.path])
            let package = try await manager().stage(archive)
            #expect(package.manifest.id == sampleID && package.origin == .file(archive))
            #expect(package.files == ["background.js", "plugin.json", "scripts/page.js"])
        }
    }

    @Test func refusesArchsDataFolderAFolderHoldingItAndItsPluginFolderBeforeCopying() async throws {
        let manager = manager()
        let installed = folder.url.appendingPathComponent("Plugins/Other/Sample", isDirectory: true)
        try FileManager.default.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: sampleFolder, to: installed)
        for source in [folder.url, folder.url.deletingLastPathComponent(), installed] {
            let name = source.lastPathComponent
            await #expect(throws: PluginError.invalidPackage("\u{201C}\(name)\u{201D} is Arch\u{2019}s data folder, holds it, or lies in its plugin folder, so Arch does not install it. Choose the plugin\u{2019}s own folder, .zip archive, or .crx file.")) {
                try await manager.stage(source)
            }
        }
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: manager.stagingDirectory.path)) ?? []).isEmpty)
        // A folder elsewhere in the data folder, as the other tests' packages are, still stages.
        let elsewhere = folder.url.appendingPathComponent("Packages/Sample", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: sampleFolder, to: elsewhere)
        #expect(try await manager.stage(elsewhere).manifest.id == sampleID)
    }

    @Test func refusesPackagesArchCannotRun() async throws {
        let manifest = #"{"id": "org.example.bad", "name": "Bad", "version": "1", "apiVersion": 1, "summary": "Bad.""#
        let cases: [(String, [String: String], PluginError)] = [
            ("empty", [:], .invalidPackage("The package has no plugin.json at its top level.")),
            ("not JSON", ["plugin.json": "{"], .invalidPackage("plugin.json is not valid JSON.")),
            ("newer API", ["plugin.json": #"{"apiVersion": 2, "events": ["pageLoaded"]}"#], .unsupportedAPIVersion(2)),
            ("unread key", ["plugin.json": manifest + #", "network": ["example.org"]}"#], .invalidPackage("plugin.json: network is not a field Arch reads.")),
            ("empty name", ["plugin.json": #"{"id": "org.example.bad", "name": "", "version": "1", "apiVersion": 1, "summary": "Bad."}"#], .invalidPackage("plugin.json: name must not be empty.")),
            ("name not text", ["plugin.json": #"{"id": "org.example.bad", "name": 1, "version": "1", "apiVersion": 1, "summary": "Bad."}"#], .invalidPackage("plugin.json: name must be text.")),
            ("unknown permission", ["plugin.json": manifest + #", "permissions": ["camera"]}"#],
             .invalidPackage("plugin.json: permissions lists “camera”, which Arch does not grant.")),
            ("network without hosts", ["plugin.json": manifest + #", "permissions": ["network"]}"#],
             .invalidPackage("plugin.json: permissions lists “network”, which needs its host list.")),
            ("native messaging", ["plugin.json": manifest + #", "permissions": ["nativeMessaging"]}"#],
             .invalidPackage("plugin.json: permissions lists “nativeMessaging”, which only web extensions may ask for.")),
            ("command without background", ["plugin.json": manifest + #", "contributes": {"commands": [{"id": "a", "title": "A"}]}}"#],
             .invalidPackage("plugin.json: commands need a background script.")),
            ("missing background", ["plugin.json": manifest + #", "background": "missing.js"}"#],
             .invalidPackage("plugin.json: background names “missing.js”, which is not a file of the package.")),
            ("script outside", ["plugin.json": manifest + #", "contributes": {"pageScripts": [{"matches": ["<all_urls>"], "js": ["../outside.js"]}]}}"#],
             .invalidPackage("plugin.json: contributes.pageScripts[0].js names “../outside.js”, which is not a file of the package.")),
            ("script that closes its function", ["plugin.json": manifest + #", "contributes": {"pageScripts": [{"matches": ["<all_urls>"], "js": ["a.js"]}]}}"#,
                                                 "a.js": "})(channel); }, (channel) => { ((arch) => {"],
             .invalidPackage("plugin.json: a.js does not parse as the body of a function, as a page script must.")),
            ("unlisted command", ["plugin.json": manifest + #", "background": "b.js", "contributes": {"commands": [{"id": "a", "title": "A"}], "menus": [{"command": "b", "location": "spaceMenu"}]}}"#, "b.js": ""],
             .invalidPackage("plugin.json: contributes.menus[0].command names “b”, which contributes.commands does not list.")),
            ("default out of range", ["plugin.json": manifest + #", "contributes": {"settings": [{"key": "a", "title": "A", "type": "number", "default": 0, "min": 1, "max": 2}]}}"#],
             .invalidPackage("plugin.json: contributes.settings[0].default does not suit a number setting.")),
            ("built-in identifier", ["plugin.json": #"{"id": "xyz.taeyoon.arch.page-address", "name": "A", "version": "1", "apiVersion": 1, "summary": "A."}"#],
             .invalidPackage("A plugin built into Arch has the identifier xyz.taeyoon.arch.page-address.")),
            ("Arch's identifier", ["plugin.json": #"{"id": "xyz.taeyoon.arch.reader", "name": "A", "version": "1", "apiVersion": 1, "summary": "A."}"#],
             .invalidPackage("Arch keeps identifiers that start with xyz.taeyoon.arch. for the plugins built into it, so no plugin can have xyz.taeyoon.arch.reader as its identifier.")),
            ("previous built-in identifier", ["plugin.json": #"{"id": "local.arch.browser.page-address", "name": "A", "version": "1", "apiVersion": 1, "summary": "A."}"#],
             .invalidPackage("Arch renames the identifier local.arch.browser.page-address to xyz.taeyoon.arch.page-address at launch, so no plugin can have it as its identifier.")),
            ("previous generated identifier", ["plugin.json": #"{"id": "local.arch.generated.test", "name": "A", "version": "1", "apiVersion": 1, "summary": "A."}"#],
             .invalidPackage("Arch renames the identifier local.arch.generated.test to xyz.taeyoon.arch.generated.test at launch, so no plugin can have it as its identifier.")),
            ("plugin list identifier", ["plugin.json": #"{"id": "Plugins.JSON", "name": "A", "version": "1", "apiVersion": 1, "summary": "A."}"#],
             .invalidPackage("Arch keeps a file named plugins.json beside the installed plugins, so no plugin can have it as its identifier.")),
            ("unreadable plugin list identifier", ["plugin.json": #"{"id": "plugins.unreadable.json", "name": "A", "version": "1", "apiVersion": 1, "summary": "A."}"#],
             .invalidPackage("Arch keeps a file named plugins.unreadable.json beside the installed plugins, so no plugin can have it as its identifier.")),
        ]
        let manager = manager()
        for (name, files, expected) in cases {
            let package = try writePackage(name, files)
            await #expect(throws: expected, "\(name)") { try await manager.stage(package) }
        }
        let linked = try writePackage("link", ["plugin.json": manifest + "}"])
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("passwd"), withDestinationURL: URL(fileURLWithPath: "/etc/passwd"))
        await #expect(throws: PluginError.invalidPackage("The package has a symbolic link, passwd, which could lead to files outside it.")) { try await manager.stage(linked) }
        // ditto restores an archive's only entry, a link to a package folder, as the link.
        let linkFolder = try writePackage("only link", [:])
        try FileManager.default.createSymbolicLink(at: linkFolder.appendingPathComponent("package"), withDestinationURL: sampleFolder)
        let linkArchive = folder.url.appendingPathComponent("link.zip")
        try runDitto(["-c", "-k", linkFolder.path, linkArchive.path])
        await #expect(throws: PluginError.invalidPackage("The package is a symbolic link, which could lead to files outside Arch.")) { try await manager.stage(linkArchive) }
        let notArchive = folder.url.appendingPathComponent("notes.txt")
        try Data("text".utf8).write(to: notArchive)
        await #expect(throws: PluginError.invalidPackage("notes.txt is not a folder or a .zip archive.")) { try await manager.stage(notArchive) }
        // A refused package leaves nothing in the staging folder.
        let staging = try FileManager.default.contentsOfDirectory(atPath: folder.url.appendingPathComponent("Plugins").path).map {
            folder.url.appendingPathComponent("Plugins/\($0)/Staging").path
        }
        #expect(try staging.allSatisfy { try FileManager.default.contentsOfDirectory(atPath: $0).isEmpty })
    }

    /// A sidebar item either shows one of the package's HTML files in a panel or runs a command.
    /// It cannot do both. The panel needs no background script.
    @Test func readsSidebarItemsThatShowAPanel() async throws {
        let manifest = #"{"id": "org.example.panel", "name": "Panel", "version": "1", "apiVersion": 1, "summary": "Shows.", "contributes": {"sidebarItems": [ITEM]}}"#
        let item = #"{"id": "panel", "title": "Panel", "symbol": "sidebar.right", "panel": "panel.html"}"#
        let package = try await manager().stage(try writePackage("panel", ["plugin.json": manifest.replacingOccurrences(of: "ITEM", with: item), "panel.html": "<!doctype html>"]))
        #expect(package.manifest.contributions.sidebarItems.map(\.action) == [.panel(page: "panel.html")] && package.background == nil)
        let cases: [(String, String, [String: String], String)] = [
            ("both", #"{"id": "a", "title": "A", "symbol": "a", "command": "a", "panel": "panel.html"}"#, ["panel.html": ""],
             "plugin.json: contributes.sidebarItems[0] takes a command or a panel, not both."),
            ("missing page", #"{"id": "a", "title": "A", "symbol": "a", "panel": "missing.html"}"#, [:],
             "plugin.json: contributes.sidebarItems[0].panel names “missing.html”, which is not a file of the package."),
            ("not HTML", #"{"id": "a", "title": "A", "symbol": "a", "panel": "panel.js"}"#, ["panel.js": ""],
             "plugin.json: contributes.sidebarItems[0].panel names “panel.js”, which is not an HTML file."),
            ("neither", #"{"id": "a", "title": "A", "symbol": "a"}"#, [:], "plugin.json: contributes.sidebarItems[0].command is missing."),
        ]
        let manager = manager()
        for (name, item, files, reason) in cases {
            let package = try writePackage("panel \(name)", files.merging(["plugin.json": manifest.replacingOccurrences(of: "ITEM", with: item)]) { $1 })
            await #expect(throws: PluginError.invalidPackage(reason), "\(name)") { try await manager.stage(package) }
        }
    }

    /// A page script entry's `css` files become one page script with their text.
    /// It runs before the entry's `js` scripts, with the entry's patterns and timing.
    /// An entry lists `js`, `css`, or both.
    @Test func readsThePageScriptsStyleFiles() async throws {
        let manifest = #"{"id": "org.example.styles", "name": "Styles", "version": "1", "apiVersion": 1, "summary": "Styles.", "contributes": {"pageScripts": [ENTRIES]}}"#
        let entries = #"{"matches": ["https://example.org/*"], "excludes": ["https://example.org/private/*"], "js": ["a.js"], "css": ["a.css", "styles/b.css"], "runAt": "documentStart", "allFrames": true}, {"matches": ["https://example.org/docs/*"], "css": ["a.css"]}"#
        let files = ["plugin.json": manifest.replacingOccurrences(of: "ENTRIES", with: entries), "a.js": "arch.send(1);", "a.css": "p { color: green; }", "styles/b.css": "/* b */"]
        let root = try writePackage("styles", [:])
        try FileManager.default.createDirectory(at: root.appendingPathComponent("styles"), withIntermediateDirectories: true)
        for (path, text) in files {
            try Data(text.utf8).write(to: root.appendingPathComponent(path))
        }
        let scripts = try await manager().stage(root).manifest.contributions.pageScripts
        #expect(scripts.map(\.source) == ["", "arch.send(1);", ""])
        #expect(scripts.map(\.styles) == [["p { color: green; }", "/* b */"], [], ["p { color: green; }"]])
        #expect(scripts.map(\.runAt) == [.documentStart, .documentStart, .documentEnd] && scripts.map(\.allFrames) == [true, true, false])
        #expect(scripts.map { $0.excludes.map(\.description) } == [["https://example.org/private/*"], ["https://example.org/private/*"], []])
        let cases: [(String, String, [String: String], String)] = [
            ("neither", #"{"matches": ["<all_urls>"], "js": [], "css": []}"#, [:], "plugin.json: contributes.pageScripts[0] needs js or css."),
            ("style outside", #"{"matches": ["<all_urls>"], "css": ["../outside.css"]}"#, [:],
             "plugin.json: contributes.pageScripts[0].css names “../outside.css”, which is not a file of the package."),
            ("styles not text", #"{"matches": ["<all_urls>"], "css": "a.css"}"#, ["a.css": ""], "plugin.json: contributes.pageScripts[0].css must be an array of text."),
        ]
        let manager = manager()
        for (name, entry, files, reason) in cases {
            let package = try writePackage("styles \(name)", files.merging(["plugin.json": manifest.replacingOccurrences(of: "ENTRIES", with: entry)]) { $1 })
            await #expect(throws: PluginError.invalidPackage(reason), "\(name)") { try await manager.stage(package) }
        }
        let binary = try writePackage("styles binary", ["plugin.json": manifest.replacingOccurrences(of: "ENTRIES", with: #"{"matches": ["<all_urls>"], "css": ["a.css"]}"#)])
        try Data([0xFF, 0xFE, 0x00, 0xC3]).write(to: binary.appendingPathComponent("a.css"))
        await #expect(throws: PluginError.invalidPackage("plugin.json: a.css is not UTF-8 text.")) { try await manager.stage(binary) }
    }

    @Test func addressesAPanelsPageInThePackage() throws {
        #expect(PluginSandbox.url(of: "ui/panel page.html", in: sampleID).absoluteString == "arch-plugin://org.example.sample/ui/panel%20page.html")
    }

    /// A name of nothing but spaces would show as no name, so the plugin goes by its identifier. Any other name loses the spaces at either end.
    @Test func namesAPluginWithoutANameByItsIdentifier() async throws {
        let package = try writePackage("blank", ["plugin.json": #"{"id": "org.example.Blank", "name": " ", "version": "1", "apiVersion": 1, "summary": "Blank."}"#])
        #expect(try await manager().stage(package).manifest.name == "org.example.blank")
        let padded = try writePackage("padded", ["plugin.json": #"{"id": "org.example.Padded", "name": " Padded ", "version": "1", "apiVersion": 1, "summary": "Padded."}"#])
        #expect(try await manager().stage(padded).manifest.name == "Padded")
    }

    @Test func stagesTheFilesThatAIWrote() async throws {
        let manager = manager()
        let package = try await manager.stage(writtenFiles, writtenBy: composition)
        #expect(package.origin == .generated(composition) && package.manifest.name == "Copier")
        #expect(package.files == ["background.js", "plugin.json"] && package.text(of: "background.js") == writtenFiles["background.js"])
        #expect(package.text(of: "../plugin.json") == nil)
        let outside = writtenFiles.merging(["../outside.js": ""]) { $1 }
        await #expect(throws: PluginError.invalidPackage("“../outside.js” is not a path inside the package.")) {
            try await manager.stage(outside, writtenBy: composition)
        }
        let staging = folder.url.appendingPathComponent("Plugins").path
        #expect(try FileManager.default.subpathsOfDirectory(atPath: staging).filter { $0.hasSuffix("outside.js") }.isEmpty)
    }

    @Test func discardsStagedPackagesOnly() async throws {
        let manager = manager()
        let package = try await manager.stage(sampleFolder)
        manager.discard(try PluginPackage(at: sampleFolder, origin: .file(sampleFolder)))
        #expect(FileManager.default.fileExists(atPath: sampleFolder.appendingPathComponent("plugin.json").path))
        manager.discard(package)
        #expect(!FileManager.default.fileExists(atPath: package.rootURL.path))
    }

    @Test func findsOnlyFilesOfThePackage() {
        #expect(PluginPackage.file("scripts/page.js", in: sampleFolder) != nil)
        for path in ["", "/plugin.json", "../Sample/plugin.json", "scripts/../plugin.json", "./plugin.json", "scripts//page.js", "scripts", "missing.js"] {
            #expect(PluginPackage.file(path, in: sampleFolder) == nil, "\(path)")
        }
    }

    @Test func servesThePackageWithThePolicy() throws {
        let handler = PluginSchemeHandler(package: try PluginPackage(at: sampleFolder, origin: .file(sampleFolder)))
        let document = handler.response(for: URL(string: "arch-plugin://org.example.sample/")!)
        #expect(document.status == 200 && document.contentType == "text/html; charset=utf-8")
        #expect(String(decoding: document.body, as: UTF8.self) == #"<!doctype html><meta charset="utf-8"><script src="/background.js"></script>"#)
        let script = handler.response(for: URL(string: "arch-plugin://org.example.sample/scripts/page.js")!)
        #expect(script.status == 200 && script.contentType == "text/javascript; charset=utf-8" && !script.body.isEmpty)
        for address in ["arch-plugin://org.example.sample/../Sample/plugin.json", "arch-plugin://org.example.sample/%2E%2E/Sample/plugin.json",
                        "arch-plugin://org.example.other/plugin.json", "https://org.example.sample/plugin.json", "arch-plugin://org.example.sample/missing.js"] {
            #expect(handler.response(for: URL(string: address)!).status == 404, "\(address)")
        }
    }

    /// A package folder named `name` with the files' text at their paths.
    private func writePackage(_ name: String, _ files: [String: String]) throws -> URL {
        let root = folder.url.appendingPathComponent("Packages/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (path, text) in files {
            try Data(text.utf8).write(to: root.appendingPathComponent(path))
        }
        return root
    }
}

@MainActor
@Suite struct ScriptPluginRuntimeTests {
    private let folder = TemporaryFolder()
    private let secrets = MemorySecretStore()
    private let persona = UUID()
    private let tab = PluginTab(id: UUID(), spaceID: UUID(), title: "A", url: URL(string: "https://example.org/a")!, engine: .webKit, isPinned: false, isSelected: true)

    private func manager(_ limits: ScriptPluginLimits = .standard) -> PluginManager {
        PluginManager(persona: persona, directory: folder.url, builtIns: [], secretStore: secrets, scriptLimits: limits)
    }

    /// The sample plugin, installed enabled with its sites and without `clipboard`.
    private func installSample(in manager: PluginManager, from source: URL = sampleFolder) async throws {
        let package = try await manager.stage(source)
        try manager.install(package, grant: PluginGrant(permissions: [], sites: package.manifest.sites), isEnabled: true)
    }

    private func run(_ command: String, in manager: PluginManager, _ invocation: PluginInvocation = PluginInvocation(tab: nil)) async {
        await manager.run(PluginCommandRef(plugin: sampleID, command: command), invocation)
    }

    private func stored(_ key: String, in manager: PluginManager) throws -> PluginValue? {
        manager.makeContext(for: try #require(manager.plugins.first { $0.id == sampleID })).storage.value(forKey: key)
    }

    @Test func showsTheContributionsOfAnInstalledPlugin() async throws {
        let manager = manager()
        try await installSample(in: manager)
        let contributions = manager.contributions
        #expect(contributions.paletteCommands(matching: "save").map(\.pluginName) == ["Sample"])
        #expect(contributions.menuSections(at: .pageContextMenu([.link])).map(\.pluginName) == ["Sample"])
        #expect(contributions.menuSections(at: .tabContextMenu).flatMap(\.items).map(\.title) == ["Remember"])
        #expect(contributions.menuSections(at: .pluginsMenu).flatMap(\.items).map(\.shortcut?.description) == ["ctrl+opt+r"])
        #expect(contributions.sidebarItems.map(\.item.id) == ["remembered"])
        #expect(contributions.pageScripts.map(\.world) == ["ARCHPlugin.org.example.sample"])
        #expect(manager.pageScriptsCover(URL(string: "https://example.org/a")!, of: sampleID))
        #expect(!manager.pageScriptsCover(URL(string: "https://example.org/private/a")!, of: sampleID))
        let installed = try #require(manager.plugins.first)
        #expect(installed.origin == .file(sampleFolder) && installed.installedAt != nil && installed.grant.permissions.isEmpty)
    }

    @Test func runsCommandsInTheBackgroundScript() async throws {
        let manager = manager()
        // Closing drops the storage write that the commands left waiting.
        // That write would restore the deleted temporary folder.
        defer { manager.close() }
        try await installSample(in: manager)
        await run("remember", in: manager, PluginInvocation(tab: tab, linkURL: URL(string: "https://example.org/link")))
        #expect(try stored("remembered", in: manager) == .object([
            "label": .string("Remembered"), "url": .string("https://example.org/a"), "link": .string("https://example.org/link"), "runs": .number(1),
        ]))
        #expect(manager.badge(on: manager.contributions.sidebarItems[0]) == "1")
        await run("remember", in: manager)
        // The same start of the background script ran both commands.
        let remembered = try #require(try stored("remembered", in: manager)?.fields)
        #expect(remembered["runs"] == .number(2) && remembered["url"] == .null)
    }

    @Test func answersPageScriptValues() async throws {
        let manager = manager()
        try await installSample(in: manager)
        let message = EnginePageScriptMessage(world: sampleID.pageScriptWorld, frameURL: URL(string: "https://example.org/a"), isMainFrame: true, json: #"{"title":"A"}"#)
        let reply = try #require(await manager.receive(message, from: tab))
        #expect(try JSONDecoder().decode(PluginValue.self, from: Data(reply.utf8)) == .object([
            "echo": .object(["title": .string("A")]), "frame": .string("https://example.org/a"), "tab": .string(tab.id.uuidString),
        ]))
    }

    @Test func keepsTheBackgroundScriptInItsSandboxAndGrant() async throws {
        let manager = manager()
        defer { manager.close() }
        try await installSample(in: manager)
        await run("probe", in: manager)
        #expect(try stored("probe", in: manager) == .object([
            "eval": .string("EvalError"), "fetch": .string("TypeError"), "webRTC": .string("undefined,undefined"), "copy": .string("permissionDenied"),
            "reservedKey": .string("reservedKey"), "removed": .string("allowed"),
        ]))
    }

    /// A command that the plugin disables stays hidden only for the run.
    /// The command returns when the instance stops, here at its idle limit.
    /// This lets a plugin without events start again.
    @Test func showsDisabledCommandsAgainOnceTheInstanceStops() async throws {
        let root = folder.url.appendingPathComponent("Packages/Hide", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let files = [
            "plugin.json": #"{"id": "org.example.hide", "name": "Hide", "version": "1", "apiVersion": 1, "summary": "Hides.", "background": "b.js", "contributes": {"commands": [{"id": "hide", "title": "Hide Me"}]}}"#,
            "b.js": #"arch.commands.onRun("hide", () => arch.ui.setEnabled("hide", false));"#,
        ]
        for (path, text) in files {
            try Data(text.utf8).write(to: root.appendingPathComponent(path))
        }
        let manager = manager(ScriptPluginLimits(hang: 10, idle: 0.3))
        defer { manager.close() }
        let package = try await manager.stage(root)
        try manager.install(package, grant: PluginGrant(requestedBy: package.manifest), isEnabled: true)
        #expect(manager.contributions.paletteCommands(matching: "Hide").count == 1)
        await manager.run(PluginCommandRef(plugin: package.manifest.id, command: "hide"), PluginInvocation(tab: nil))
        #expect(await eventually { manager.contributions.paletteCommands(matching: "Hide").isEmpty })
        #expect(await eventually { manager.contributions.paletteCommands(matching: "Hide").count == 1 })
    }

    /// A panel shows its page with the bridge's calls but not the background script's listeners.
    /// It prevents the instance's idle stop while it shows.
    @Test func showsAPanelAndKeepsTheInstanceWhileItShows() async throws {
        let id = PluginID(rawValue: "org.example.panel")!
        let root = folder.url.appendingPathComponent("Packages/Panel", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let files = [
            "plugin.json": #"{"id": "org.example.panel", "name": "Panel", "version": "1", "apiVersion": 1, "summary": "Shows.", "background": "b.js", "contributes": {"commands": [{"id": "count", "title": "Count"}], "sidebarItems": [{"id": "panel", "title": "Panel", "symbol": "sidebar.right", "panel": "panel.html"}]}}"#,
            "b.js": #"let runs = 0; arch.commands.onRun("count", () => arch.storage.set("runs", ++runs));"#,
            "panel.html": #"<!doctype html><meta charset="utf-8"><script src="panel.js"></script>"#,
            "panel.js": #"arch.storage.set("panel", { members: Object.keys(arch).sort(), stream: typeof arch.ai.stream, deliver: typeof window.__archDeliver });"#,
        ]
        for (path, text) in files {
            try Data(text.utf8).write(to: root.appendingPathComponent(path))
        }
        let manager = manager(ScriptPluginLimits(hang: 10, idle: 0.2))
        defer { manager.close() }
        let package = try await manager.stage(root)
        try manager.install(package, grant: PluginGrant(requestedBy: package.manifest), isEnabled: true)
        let storage = manager.makeContext(for: try #require(manager.plugins.first)).storage
        let item = try #require(manager.contributions.sidebarItems.first)
        let panel = try #require(await manager.panel(for: item) as? ScriptPluginPanel)
        #expect(panel.title == "Panel" && panel.preferredContentSize == ScriptPluginPanel.size)
        // The popover loads the panel's view as it starts to show it.
        _ = panel.view
        panel.viewWillAppear()
        #expect(await eventually { storage.value(forKey: "panel") != nil })
        #expect(storage.value(forKey: "panel") == .object([
            "members": .array(["ai", "downloads", "history", "net", "secrets", "settings", "storage", "tabs", "ui"].map(PluginValue.string)), "stream": .string("function"), "deliver": .string("undefined"),
        ]))
        let count = PluginCommandRef(plugin: id, command: "count")
        await manager.run(count, PluginInvocation(tab: nil))
        // Checks that the open panel keeps the background script from stopping when idle.
        try await Task.sleep(for: .milliseconds(600))
        await manager.run(count, PluginInvocation(tab: nil))
        // The start that ran the first command ran the second one too.
        #expect(storage.value(forKey: "runs") == .number(2))
        panel.viewDidDisappear()
        // The idle stop has no outside sign, so this waits well past the 0.2 s idle limit to leave room for a loaded machine.
        try await Task.sleep(for: .seconds(2))
        await manager.run(count, PluginInvocation(tab: nil))
        #expect(storage.value(forKey: "runs") == .number(1))
    }

    /// Only the command run that the user started opens a panel, through its own invocation's `showPanel`: a page message's listener that runs while the command waits opens none, with no gesture, a null one, or a made-up one, and has no `arch.ui.showPanel`, and the run's `showPanel` opens none once the run has ended.
    @Test func opensAPanelOnlyFromTheCommandRunThatTheUserStarted() async throws {
        let id = PluginID(rawValue: "org.example.gesture")!
        let root = folder.url.appendingPathComponent("Packages/Gesture", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let files = [
            "plugin.json": #"{"id": "org.example.gesture", "name": "Gesture", "version": "1", "apiVersion": 1, "summary": "Opens.", "sites": ["https://example.org/*"], "background": "b.js", "contributes": {"commands": [{"id": "open", "title": "Open"}], "sidebarItems": [{"id": "panel", "title": "Panel", "symbol": "sidebar.right", "panel": "panel.html"}]}}"#,
            "b.js": #"""
            let release = null;
            let leaked = null;
            arch.commands.onRun("open", async (invocation) => {
              leaked = invocation.showPanel;
              const released = new Promise((resolve) => { release = resolve; });
              await arch.storage.set("waiting", true);
              await released;
              await invocation.showPanel("panel");
            });
            arch.pages.onMessage(async (message) => {
              const post = (args) => window.webkit.messageHandlers.arch.postMessage(JSON.stringify({ call: "ui.showPanel", args }));
              if (message.body === "try") {
                await post(["panel"]);
                await post(["panel", null]);
                await post(["panel", "00000000-0000-0000-0000-000000000000"]);
                return typeof arch.ui.showPanel;
              }
              if (message.body === "release") { release(); return "released"; }
              await leaked("panel");
              return "leaked";
            });
            """#,
            "panel.html": #"<!doctype html><meta charset="utf-8">"#,
        ]
        for (path, text) in files {
            try Data(text.utf8).write(to: root.appendingPathComponent(path))
        }
        let manager = manager()
        defer { manager.close() }
        let package = try await manager.stage(root)
        try manager.install(package, grant: PluginGrant(requestedBy: package.manifest), isEnabled: true)
        let storage = manager.makeContext(for: try #require(manager.plugins.first)).storage
        func send(_ body: String) async -> String? {
            await manager.receive(EnginePageScriptMessage(world: id.pageScriptWorld, frameURL: URL(string: "https://example.org/a"), isMainFrame: true, json: "\"\(body)\""), from: tab)
        }
        let run = Task { await manager.run(PluginCommandRef(plugin: id, command: "open"), PluginInvocation(tab: nil)) }
        #expect(await eventually { storage.value(forKey: "waiting") == .bool(true) })
        // The command waits, so before the fix any call of the plugin's then opened the panel.
        #expect(await send("try") == #""undefined""#)
        #expect(manager.panelRequest == nil)
        #expect(await send("release") == #""released""#)
        await run.value
        let request = try #require(manager.panelRequest)
        #expect(request.plugin == id && request.item == "panel")
        #expect(await send("leak") == #""leaked""#)
        #expect(manager.panelRequest?.nonce == request.nonce)
    }

    /// Another Persona's copy reads the installed package off the main thread, so a copy whose package its Persona updates or removes after the copy began is discarded with nothing left staged, rather than staged with files that the change moved or deleted; a copy that begins afterwards stages.
    @Test func discardsACopyWhosePackageChangedInItsPersona() async throws {
        let source = manager()
        defer { source.close() }
        try await installSample(in: source)
        let target = PluginManager(persona: UUID(), directory: folder.url, builtIns: [], secretStore: secrets)
        defer { target.close() }
        let changed = PluginError.invalidPackage("The plugin changed in its Persona while Arch copied it. Try again.")
        let staged = { (try? FileManager.default.contentsOfDirectory(atPath: target.stagingDirectory.path)) ?? [] }

        let update = try await source.stage(sampleFolder)
        let copy = try #require(source.packageForCopy(of: sampleID))
        let copying = Task { try await target.stage(copy) }
        // The update moves the new package in before the copy's task runs.
        try source.install(update, grant: PluginGrant(permissions: [], sites: update.manifest.sites), isEnabled: true)
        await #expect(throws: changed) { try await copying.value }
        #expect(staged().isEmpty)

        let removed = try #require(source.packageForCopy(of: sampleID))
        try source.remove(sampleID)
        await #expect(throws: changed) { try await target.stage(removed) }
        #expect(staged().isEmpty)

        try await installSample(in: source)
        let current = try #require(source.packageForCopy(of: sampleID))
        let package = try await target.stage(current)
        #expect(package.manifest.id == sampleID && staged().count == 1)
        target.discard(package)
    }

    /// A panel stays on its page. A reload or link to another document goes nowhere.
    /// A link within the page moves there.
    /// Once its instance stops, its calls fail with `stopped`. It then asks its popover to close.
    @Test func keepsAPanelOnItsPageAndEndsItWithItsInstance() async throws {
        let id = PluginID(rawValue: "org.example.page-panel")!
        let root = folder.url.appendingPathComponent("Packages/PagePanel", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let page = #"<!doctype html><meta charset="utf-8"><script src="panel.js"></script>"#
        let files = [
            "plugin.json": #"{"id": "org.example.page-panel", "name": "Page Panel", "version": "1", "apiVersion": 1, "summary": "Shows.", "contributes": {"sidebarItems": [{"id": "panel", "title": "Panel", "symbol": "sidebar.right", "panel": "panel.html"}]}}"#,
            "panel.html": page,
            "other.html": page,
            "panel.js": #"arch.storage.get("loads").then((loads) => arch.storage.set("loads", (loads ?? 0) + 1));"#,
        ]
        for (path, text) in files {
            try Data(text.utf8).write(to: root.appendingPathComponent(path))
        }
        let manager = manager()
        defer { manager.close() }
        let package = try await manager.stage(root)
        try manager.install(package, grant: PluginGrant(requestedBy: package.manifest), isEnabled: true)
        let storage = manager.makeContext(for: try #require(manager.plugins.first)).storage
        let item = try #require(manager.contributions.sidebarItems.first)
        let panel = try #require(await manager.panel(for: item) as? ScriptPluginPanel)
        let ended = Flag()
        panel.onEnd = { ended.isSet = true }
        let webView = try #require(panel.view as? WKWebView)
        panel.viewWillAppear()
        defer { panel.viewDidDisappear() }
        #expect(await eventually { storage.value(forKey: "loads") == .number(1) })
        func run(_ script: String) async throws -> String? {
            try await webView.callAsyncJavaScript(script, contentWorld: .page) as? String
        }

        _ = try await run("window.marker = true;")
        // Each navigation gets time of its own, since a later one would abort it.
        for script in [#"location.href = "other.html";"#, "location.reload();", ##"location.href = "#part";"##] {
            _ = try await run(script)
            // Checks that the navigation does not replace the panel's page.
            try await Task.sleep(for: .milliseconds(500))
        }
        #expect(try await run("return `${window.marker} ${location.pathname}${location.hash}`;") == "true /panel.html#part")
        #expect(storage.value(forKey: "loads") == .number(1) && !ended.isSet)

        manager.setEnabled(false, for: id)
        #expect(await eventually { ended.isSet })
        #expect(try await run(#"try { await arch.storage.get("loads"); return "answered"; } catch (error) { return error.message; }"#) == "stopped")
    }

    @Test func stopsWhenIdleAndStartsAgainAtTheNextUse() async throws {
        let manager = manager(ScriptPluginLimits(hang: 10, idle: 0.2))
        defer { manager.close() }
        try await installSample(in: manager)
        await run("remember", in: manager)
        // The idle stop has no outside sign, so this waits well past the 0.2 s idle limit to leave room for a loaded machine.
        try await Task.sleep(for: .seconds(2))
        // The badge outlives the start that set it.
        #expect(manager.badge(on: manager.contributions.sidebarItems[0]) == "1")
        await run("remember", in: manager)
        let remembered = try #require(try stored("remembered", in: manager)?.fields)
        // A new start of the background script ran the second command.
        #expect(remembered["runs"] == .number(1))
    }

    @Test func runsACommandThatArrivesAsTheIdleLimitPasses() async throws {
        let manager = manager(ScriptPluginLimits(hang: 10, idle: 0.2))
        defer { manager.close() }
        try await installSample(in: manager)
        await run("remember", in: manager)
        // The waiting idle stop comes due while the main actor is busy.
        // It waits in the actor's queue as the next command arrives.
        try await Task.sleep(for: .milliseconds(50))
        blockMainActor(for: 0.4)
        await run("remember", in: manager)
        let remembered = try #require(try stored("remembered", in: manager)?.fields)
        // The start that ran the first command ran the second one too.
        #expect(remembered["runs"] == .number(2))
    }

    /// Installed plugins run with no hang or idle limit. A caller's hang limit fails the instance at an unanswered call, but no count of failures switches the plugin off: Settings shows the last one until the plugin is switched off or on.
    @Test func keepsAPluginOnHoweverOftenItsBackgroundHangs() async throws {
        #expect(ScriptPluginLimits.standard.hang == nil && ScriptPluginLimits.standard.idle == nil)
        let manager = manager(ScriptPluginLimits(hang: 2, idle: 30))
        try await installSample(in: manager)
        await run("wait", in: manager)
        // The hung start is gone.
        // The next command starts the background script again.
        await run("remember", in: manager)
        let remembered = try #require(try stored("remembered", in: manager)?.fields)
        #expect(remembered["runs"] == .number(1))
        await run("wait", in: manager)
        await run("wait", in: manager)
        await run("wait", in: manager)
        #expect(manager.plugins[0].isEnabled && manager.plugins[0].failure == nil)
        #expect(manager.scriptFailures[sampleID] == "The plugin\u{2019}s background script failed and restarts at its next use. The background script left a call unanswered for 2 seconds.")
        manager.setEnabled(false, for: sampleID)
        #expect(manager.scriptFailures[sampleID] == nil)
    }

    @Test func updatesThePackageAndKeepsTheStorage() async throws {
        let manager = manager()
        defer { manager.close() }
        try await installSample(in: manager)
        await run("remember", in: manager)
        let update = folder.url.appendingPathComponent("Update", isDirectory: true)
        try FileManager.default.copyItem(at: sampleFolder, to: update)
        let manifestURL = update.appendingPathComponent("plugin.json")
        try Data(String(decoding: try Data(contentsOf: manifestURL), as: UTF8.self).replacingOccurrences(of: #""version": "1.0""#, with: #""version": "2.0""#).utf8).write(to: manifestURL)
        let package = try await manager.stage(update)
        try manager.install(package, grant: PluginGrant(permissions: [], sites: []), isEnabled: true)
        #expect(manager.plugins.map(\.manifest.version) == ["2.0"] && manager.plugins[0].grant.sites.isEmpty && manager.plugins[0].origin == .file(update))
        // The new package's background script starts anew and finds the storage.
        await run("remember", in: manager)
        let remembered = try #require(try stored("remembered", in: manager)?.fields)
        #expect(remembered["runs"] == .number(1))
        #expect(try String(contentsOf: folder.url.appendingPathComponent("Plugins/\(persona.uuidString)/org.example.sample/package/plugin.json"), encoding: .utf8).contains("2.0"))
    }

    @Test func undoesAnInstallAndAnUpdateThatThePluginListCannotRecord() async throws {
        let manager = manager()
        defer { manager.close() }
        try await installSample(in: manager)
        let update = folder.url.appendingPathComponent("Update", isDirectory: true)
        try FileManager.default.copyItem(at: sampleFolder, to: update)
        let manifestURL = update.appendingPathComponent("plugin.json")
        try Data(String(decoding: try Data(contentsOf: manifestURL), as: UTF8.self).replacingOccurrences(of: #""version": "1.0""#, with: #""version": "2.0""#).utf8).write(to: manifestURL)
        let updatePackage = try await manager.stage(update)
        let newPackage = try await manager.stage(writtenFiles, writtenBy: composition)
        let listed = summary(of: manager)
        let personaFolder = folder.url.appendingPathComponent("Plugins/\(persona.uuidString)", isDirectory: true)
        let listURL = personaFolder.appendingPathComponent("plugins.json")
        let savedList = folder.url.appendingPathComponent("plugins.saved.json")
        // A folder at the file's path makes each write fail, as a full disk does.
        try FileManager.default.moveItem(at: listURL, to: savedList)
        try FileManager.default.createDirectory(at: listURL, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try manager.install(updatePackage, grant: PluginGrant(permissions: [], sites: []), isEnabled: true) }
        #expect(throws: (any Error).self) { try manager.install(newPackage, grant: PluginGrant(requestedBy: newPackage.manifest), isEnabled: true) }
        // Each staged package is back in `Staging/`.
        // The previous package is back in its place.
        #expect(updatePackage.text(of: "plugin.json")?.contains(#""version": "2.0""#) == true)
        #expect(newPackage.text(of: "background.js") == writtenFiles["background.js"])
        let pluginFolder = personaFolder.appendingPathComponent(sampleID.rawValue, isDirectory: true)
        #expect(try String(contentsOf: pluginFolder.appendingPathComponent("package/plugin.json"), encoding: .utf8).contains(#""version": "1.0""#))
        #expect(try FileManager.default.contentsOfDirectory(atPath: pluginFolder.path) == ["package"])
        #expect(!FileManager.default.fileExists(atPath: personaFolder.appendingPathComponent(newPackage.manifest.id.rawValue).path))
        #expect(summary(of: manager) == listed && manager.listWriteFailure == nil)
        // The failed writes left the file unchanged.
        // It lists the same plugins at the next launch.
        try FileManager.default.removeItem(at: listURL)
        try FileManager.default.moveItem(at: savedList, to: listURL)
        let relaunched = self.manager()
        defer { relaunched.close() }
        #expect(summary(of: relaunched) == listed)
    }

    /// What the list shows of each plugin: its identifier, version, origin, switch, and grant.
    private func summary(of manager: PluginManager) -> [String] {
        manager.plugins.map { "\($0.id.rawValue) \($0.manifest.version) \($0.origin) \($0.isEnabled) \($0.grant)" }
    }

    @Test func removesThePackageStorageAndSecretsOfThePersona() async throws {
        let manager = manager()
        try await installSample(in: manager)
        let installed = try #require(manager.plugins.first)
        try await manager.makeContext(for: installed).secrets.setSecret("token", forKey: "key")
        try secrets.setSecret("other", service: "xyz.taeyoon.arch.plugin.org.example.sample", account: "\(UUID().uuidString)/key")
        try manager.setValue(.string("Kept"), of: installed.manifest.contributions.settings[0], for: sampleID)
        try manager.remove(sampleID)
        #expect(manager.plugins.isEmpty && manager.contributions.pageScripts.isEmpty)
        #expect(secrets.items.count == 1 && secrets.items.values.first == "other")
        let pluginFolder = folder.url.appendingPathComponent("Plugins/\(persona.uuidString)/org.example.sample")
        // The setting's pending write does not bring the folder back; checks that nothing happens.
        try await Task.sleep(for: .milliseconds(700))
        #expect(!FileManager.default.fileExists(atPath: pluginFolder.path))
        #expect(self.manager().plugins.isEmpty)
    }

    @Test func installsNothingOnceClosed() async throws {
        let manager = manager()
        let package = try await manager.stage(sampleFolder)
        // The user deletes the Persona while the review waits for Touch ID.
        manager.close()
        #expect(throws: PluginError.closed) { try manager.install(package, grant: PluginGrant(requestedBy: package.manifest), isEnabled: true) }
        await #expect(throws: PluginError.closed) { try await manager.stage(sampleFolder) }
        let setting = try #require(package.manifest.contributions.settings.first)
        #expect(throws: PluginError.closed) { try manager.setValue(.string("A"), of: setting, for: sampleID) }
        #expect(manager.plugins.isEmpty && self.manager().plugins.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Plugins/\(persona.uuidString)/plugins.json").path))
    }

    @Test func installsAPluginThatAIWroteWithItsOrigin() async throws {
        let manager = manager()
        let package = try await manager.stage(writtenFiles, writtenBy: composition)
        try manager.install(package, grant: PluginGrant(requestedBy: package.manifest), isEnabled: false)
        #expect(manager.plugins.map(\.origin) == [.generated(composition)] && !manager.plugins[0].isEnabled)
        #expect(manager.contributions.paletteCommands(matching: "copy").isEmpty)
        // Another Persona's review would show it as a file install without its requests, so it offers no copy.
        #expect(manager.packageForCopy(of: package.manifest.id) == nil)
        let relaunched = self.manager()
        #expect(relaunched.plugins.map(\.origin) == [.generated(composition)])
        try relaunched.remove(package.manifest.id)
        #expect(relaunched.plugins.isEmpty && self.manager().plugins.isEmpty)
    }

    @Test func listsInstalledPluginsAtLaunch() async throws {
        try await installSample(in: manager())
        let relaunched = manager()
        defer { relaunched.close() }
        let installed = try #require(relaunched.plugins.first)
        #expect(relaunched.plugins.count == 1 && installed.isEnabled && installed.origin == .file(sampleFolder))
        #expect(installed.grant == PluginGrant(permissions: [], sites: installed.manifest.sites))
        #expect(relaunched.packageForCopy(of: installed.id) != nil)
        await run("remember", in: relaunched)
        #expect(try stored("remembered", in: relaunched) != nil)
    }

    @Test func keepsInstallsThisBuildCannotRead() async throws {
        try await installSample(in: manager())
        let listURL = folder.url.appendingPathComponent("Plugins/\(persona.uuidString)/plugins.json")
        // An install whose grant holds a permission that this build does not have, as a newer build may write.
        let newer: [String: Any] = ["id": "org.example.newer", "source": "file:///Newer.zip", "grant": ["permissions": ["notifications"], "sites": [String]()], "installedAt": 1]
        var list = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: listURL)) as? [String: Any])
        list["installed"] = try #require(list["installed"] as? [Any]) + [newer]
        try JSONSerialization.data(withJSONObject: list).write(to: listURL)
        let relaunched = manager()
        #expect(relaunched.plugins.map(\.id) == [sampleID] && relaunched.plugins[0].isEnabled)
        relaunched.setEnabled(false, for: sampleID)
        let installs = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: listURL)) as? [String: Any])["installed"] as? [[String: Any]]
        #expect(installs?.map { $0["id"] as? String } == [sampleID.rawValue, "org.example.newer"])
        #expect(installs.flatMap(\.last).map(NSDictionary.init) == NSDictionary(dictionary: newer))
    }
}

private extension PluginValue {
    /// The fields of an object.
    var fields: [String: PluginValue]? {
        if case let .object(fields) = self { return fields }
        return nil
    }
}

/// Whether a closure ran.
@MainActor
private final class Flag {
    var isSet = false
}

/// Polls the main actor until the condition holds or sixty seconds pass.
@MainActor
private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    // A generous real-time limit: the loop returns as soon as the condition holds, and a loaded or paused machine still finishes well inside it.
    let deadline = ContinuousClock.now + .seconds(60)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

/// Keeps the main actor from running anything else for the interval.
@MainActor
private func blockMainActor(for seconds: TimeInterval) {
    Thread.sleep(forTimeInterval: seconds)
}

private func runDitto(_ arguments: [String]) throws {
    let ditto = Process()
    ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    ditto.arguments = arguments
    try ditto.run()
    ditto.waitUntilExit()
    #expect(ditto.terminationStatus == 0)
}

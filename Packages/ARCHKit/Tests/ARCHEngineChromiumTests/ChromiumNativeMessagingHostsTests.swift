// Chromium's `NativeMessagingHosts` in its user data directory links to the app's folder of host manifests, so that extensions on Chromium reach the same native apps as on WebKit; a folder or a link elsewhere at that path once hid every host ("Specified native messaging host not found.").
import Foundation
import Testing
@testable import ARCHEngineChromium

@Suite struct ChromiumNativeMessagingHostsTests {
    private let root: URL
    private let link: URL
    private let folder: URL
    private let manager = FileManager.default

    init() throws {
        root = manager.temporaryDirectory.appendingPathComponent("ChromiumNativeMessagingHostsTests-\(UUID().uuidString)", isDirectory: true)
        link = root.appendingPathComponent("Cache/Chromium/NativeMessagingHosts")
        folder = root.appendingPathComponent("Arch/NativeMessagingHosts", isDirectory: true)
        try manager.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func linkTarget() -> String? {
        try? manager.destinationOfSymbolicLink(atPath: link.path)
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) -> String? {
        (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func aMissingLinkIsMade() {
        defer { try? manager.removeItem(at: root) }
        ChromiumEngine.linkNativeMessagingHosts(at: link, to: folder)
        #expect(linkTarget() == folder.path)
    }

    @Test func anEmptyFolderBecomesTheLink() throws {
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: link, withIntermediateDirectories: false)
        ChromiumEngine.linkNativeMessagingHosts(at: link, to: folder)
        #expect(linkTarget() == folder.path)
    }

    @Test func aFoldersManifestsMoveToTheAppsFolder() throws {
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: link, withIntermediateDirectories: false)
        try write("user host", to: link.appendingPathComponent("com.example.user.json"))
        ChromiumEngine.linkNativeMessagingHosts(at: link, to: folder)
        #expect(linkTarget() == folder.path)
        #expect(read(folder.appendingPathComponent("com.example.user.json")) == "user host")
        // Chromium reads the moved manifest through the link.
        #expect(read(link.appendingPathComponent("com.example.user.json")) == "user host")
    }

    @Test func theAppsOwnManifestStaysAndTheOtherIsSetAside() throws {
        defer { try? manager.removeItem(at: root) }
        try write("app's host", to: folder.appendingPathComponent("com.example.same.json"))
        try manager.createDirectory(at: link, withIntermediateDirectories: false)
        try write("chromium's host", to: link.appendingPathComponent("com.example.same.json"))
        ChromiumEngine.linkNativeMessagingHosts(at: link, to: folder)
        #expect(linkTarget() == folder.path)
        #expect(read(folder.appendingPathComponent("com.example.same.json")) == "app's host")
        let asides = try manager.contentsOfDirectory(atPath: link.deletingLastPathComponent().path).filter { $0.hasSuffix(".moved") }
        #expect(asides.count == 1)
        let aside = link.deletingLastPathComponent().appendingPathComponent(asides.first ?? "")
        #expect(read(aside.appendingPathComponent("com.example.same.json")) == "chromium's host")
    }

    @Test func aLinkElsewhereIsReplaced() throws {
        defer { try? manager.removeItem(at: root) }
        let elsewhere = root.appendingPathComponent("Old/NativeMessagingHosts", isDirectory: true)
        try manager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try write("old", to: elsewhere.appendingPathComponent("com.example.old.json"))
        try manager.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        ChromiumEngine.linkNativeMessagingHosts(at: link, to: folder)
        #expect(linkTarget() == folder.path)
        // The place the old link named keeps its files.
        #expect(read(elsewhere.appendingPathComponent("com.example.old.json")) == "old")
    }

    @Test func theRightLinkStays() throws {
        defer { try? manager.removeItem(at: root) }
        try manager.createSymbolicLink(at: link, withDestinationURL: folder)
        let before = try manager.attributesOfItem(atPath: link.path)[.systemFileNumber] as? Int
        ChromiumEngine.linkNativeMessagingHosts(at: link, to: folder)
        #expect(linkTarget() == folder.path)
        #expect(try manager.attributesOfItem(atPath: link.path)[.systemFileNumber] as? Int == before)
    }

    @Test func aFileAtThePathStays() throws {
        defer { try? manager.removeItem(at: root) }
        try write("not a folder", to: link)
        ChromiumEngine.linkNativeMessagingHosts(at: link, to: folder)
        #expect(linkTarget() == nil)
        #expect(read(link) == "not a folder")
    }
}

// Package proof (`docs/web-store.md`, Package proof): a `.crx` file that `CRXFile` signs is refused, as Chromium refuses it, when its archive changed after signing or when a second proof does not hold though the developer's does. A test key stands in for the Web Store's publisher key.
import Foundation
@testable import Plugins
import Testing

@Suite struct CRXProofTests {
    private let archive = Data("the archive after the header".utf8)

    private func read(_ data: Data, publisherKeyDigest: Data = CRXArchive.webStorePublisherKeyDigest) throws -> CRXArchive {
        try CRXArchive(data, name: "Packed.crx", publisherKeyDigest: publisherKeyDigest)
    }

    @Test func refusesFilesWhoseProofsDoNotHold() throws {
        // The archive changed after signing. Each file reads before its change, so the change is what refuses it.
        var parts = CRXFile.parts(archive: archive)
        _ = try read(parts.data)
        parts.archive[parts.archive.startIndex] ^= 1
        #expect(throws: PluginError.self) { try read(parts.data) }
        // A second proof that does not hold refuses the file, as in Chromium, though the developer's holds.
        parts = CRXFile.parts(archive: archive, signedBy: [CRXFile.developer, CRXFile.publisher])
        _ = try read(parts.data, publisherKeyDigest: CRXFile.publisher.digest)
        parts.proofs[1].signature = CRXFile.publisher.signature(of: Data("something else".utf8))
        #expect(throws: PluginError.self) { try read(parts.data, publisherKeyDigest: CRXFile.publisher.digest) }
    }
}

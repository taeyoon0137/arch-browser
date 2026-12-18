// `CRXFile`, which writes the signed `.crx` files that the package proof tests read, independently of `CRXArchive`.
import CryptoKit
import Foundation
import Security

/// Writes `.crx` files of format version 3, as Chromium packs extensions, signed by the keys a test chooses, and the parts of such a file, which a test may change after signing.
enum CRXFile {
    /// A key that signs `.crx` files: RSA, as Chromium's packer makes, or P-256, as the Web Store's publisher key is. Security and CryptoKit keys are safe to share across threads.
    struct Key: @unchecked Sendable {
        /// DER `SubjectPublicKeyInfo`.
        let publicKey: Data
        /// Whether the proof goes into the header's RSA proofs (field 2) rather than its ECDSA proofs (field 3).
        let isRSA: Bool
        private let sign: (Data) -> Data

        /// The SHA-256 digest of the public key, as the verifier takes a publisher key.
        var digest: Data { Data(SHA256.hash(data: publicKey)) }

        /// The PKCS #1 v1.5 or DER ECDSA signature of `message` over its SHA-256 digest.
        func signature(of message: Data) -> Data { sign(message) }

        /// A new 1024-bit RSA key, which stays out of the Keychain. The verifier reads RSA keys of any size, and a smaller key takes less time to make.
        static func rsa() -> Key {
            let attributes = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 1024] as CFDictionary
            let privateKey = SecKeyCreateRandomKey(attributes, nil)!
            let pkcs1 = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(privateKey)!, nil)! as Data
            // SubjectPublicKeyInfo: the algorithm rsaEncryption with no parameters, then the PKCS #1 key as a bit string without unused bits.
            let algorithm = der(0x30, der(0x06, Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01])) + der(0x05, Data()))
            return Key(publicKey: der(0x30, algorithm + der(0x03, Data([0]) + pkcs1)), isRSA: true) { message in
                SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, nil)! as Data
            }
        }

        /// A new P-256 key.
        static func p256() -> Key {
            let privateKey = P256.Signing.PrivateKey()
            return Key(publicKey: privateKey.publicKey.derRepresentation, isRSA: false) { message in
                try! privateKey.signature(for: message).derRepresentation
            }
        }

        /// A DER element with a length of one, two, or three bytes, enough for these keys.
        private static func der(_ tag: UInt8, _ contents: Data) -> Data {
            let count = contents.count
            let length: [UInt8] = count < 0x80 ? [UInt8(count)] : count < 0x100 ? [0x81, UInt8(count)] : [0x82, UInt8(count >> 8), UInt8(count & 0xFF)]
            return Data([tag] + length) + contents
        }
    }

    /// The developer's key of the tests' files, made once for the run.
    static let developer = Key.rsa()
    /// A publisher key that tests pass as the Web Store's.
    static let publisher = Key.p256()

    /// A file's header and archive, with the signatures made when the parts were.
    struct Parts {
        var proofs: [(key: Key, signature: Data)]
        /// The `SignedData` message, with the identifier.
        var signedHeader: Data
        var archive: Data
        /// Header fields that no proof signs and Arch does not read, such as `verified_contents` (4), between the proofs and the signed header.
        var unsignedFields = Data()

        /// What each proof signs: the context, the signed header's length as a 32-bit little-endian number, the signed header, and the archive.
        var message: Data { Data("CRX3 SignedData\0".utf8) + littleEndian(UInt32(signedHeader.count)) + signedHeader + archive }

        /// The file: `Cr24`, the version, and the header's length, then the header and the archive.
        var data: Data {
            let proofFields = proofs.map { field($0.key.isRSA ? 2 : 3, field(1, $0.key.publicKey) + field(2, $0.signature)) }
            let header = proofFields.reduce(Data(), +) + unsignedFields + field(10000, signedHeader)
            return Data("Cr24".utf8) + littleEndian(3) + littleEndian(UInt32(header.count)) + header + archive
        }
    }

    /// The parts of a file whose identifier is that of the first key's, or `crxID`, signed by each key.
    static func parts(archive: Data, signedBy keys: [Key] = [developer], crxID: Data? = nil) -> Parts {
        let identifier = crxID ?? Data(SHA256.hash(data: keys[0].publicKey).prefix(16))
        var parts = Parts(proofs: [], signedHeader: field(1, identifier), archive: archive)
        parts.proofs = keys.map { ($0, $0.signature(of: parts.message)) }
        return parts
    }

    fileprivate static func littleEndian(_ value: UInt32) -> Data {
        Data((0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) })
    }

    /// A length-delimited protocol buffer field.
    static func field(_ number: Int, _ value: Data) -> Data {
        varint(UInt64(number << 3 | 2)) + varint(UInt64(value.count)) + value
    }

    private static func varint(_ value: UInt64) -> Data {
        var value = value
        var bytes: [UInt8] = []
        repeat {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            bytes.append(byte)
        } while value != 0
        return Data(bytes)
    }
}

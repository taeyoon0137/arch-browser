// A step of a page's passkey request (Web Authentication) that the user acts on, which the Chromium adapter reports to the UI delegate (`webContents(_:showPasskeyStep:answer:)`) in place of Chromium's own dialog, and the user's answer to it. The WebKit adapter reports each request as one `unavailable` step, since WebKit makes passkey requests for any website only in an app with Apple's browser passkey entitlement.
import Foundation

/// One step of a page's passkey request: what to show and what the user may answer.
public struct EnginePasskeyStep: Equatable, Sendable {
    /// What the step asks of the user.
    public enum Kind: Equatable, Sendable {
        /// Choose one of `choices`, the accounts whose passkeys an authenticator holds for the site.
        case selectAccount
        /// Choose one of `choices`: a passkey, a security key, a phone or tablet, or another way.
        case selectMechanism
        /// Insert a security key and touch it.
        case securityKey
        /// Touch the security key again, as after its PIN, or try its fingerprint check again.
        case touchAgain
        /// Scan `qrCode` with a phone or tablet.
        case qrCode
        /// A phone or tablet is connecting.
        case deviceConnecting
        /// A phone or tablet is connected, and the user goes on there.
        case deviceConnected
        /// Enter the security key's PIN.
        case pinEntry
        /// Choose a new PIN for the security key, of at least `minimumPINLength` characters.
        case pinSetup
        /// The request failed.
        case error(Failure)
        /// The request waits for an authenticator to answer the step before, or for a system permission; the user may only cancel.
        case waiting
        /// The engine cannot make the request, which the app may hand to another engine; the only answer is `cancel`, which the page receives as an error. Only the WebKit engine shows it.
        case unavailable
    }

    /// Why a request failed.
    public enum Failure: Equatable, Sendable {
        case noPasskeys, noTransports, timedOut, keyNotRegistered, keyAlreadyRegistered, missingCapability, storageFull
        case pinSoftBlocked, pinHardBlocked, keyRemoved, deviceFailed, unrecognized
    }

    /// Why the PIN the user entered last was refused.
    public enum PINError: Equatable, Sendable {
        /// The key's own user verification is locked, so it asks for its PIN instead.
        case internalVerificationLocked
        case wrongPIN, tooShort, invalidCharacters, sameAsCurrent
    }

    /// One choice of `selectAccount` or `selectMechanism`.
    public struct Choice: Equatable, Sendable {
        /// What the choice is, which picks its symbol and its words; for a passkey's `store`, where it is kept.
        public enum Kind: Equatable, Sendable {
            /// A passkey for one account.
            case passkey
            /// A security key, by USB, NFC, or Bluetooth.
            case securityKey
            /// A phone or tablet, reached through a QR code.
            case device
            /// The engine's own passkey store for the browser profile, on this Mac.
            case browserProfile
            /// iCloud Keychain, the system's passkey store.
            case iCloudKeychain
            /// A passkey service of an account that the engine signs in to.
            case cloudService
            /// A saved password, which some requests offer beside passkeys.
            case password
            /// Another way, which only the engine names.
            case other
        }

        /// The user name of a passkey's or a saved password's account, or the engine's name for another way.
        public var name: String
        /// The account's display name for a passkey; empty otherwise.
        public var detail: String
        public var kind: Kind
        /// Where a passkey is kept, when the engine knows: `device`, `browserProfile`, `iCloudKeychain`, or `cloudService`.
        public var store: Kind?

        public init(name: String, detail: String = "", kind: Kind, store: Kind? = nil) {
            self.name = name
            self.detail = detail
            self.kind = kind
            self.store = store
        }
    }

    public var kind: Kind
    /// True when the page creates a passkey, false when it signs in with one.
    public var isRegistration: Bool
    /// The site the passkey is for, as the page names it.
    public var relyingPartyID: String
    public var choices: [Choice]
    /// The text the QR code of `qrCode` encodes.
    public var qrCode: String?
    /// Whether a security key also answers `qrCode`.
    public var acceptsSecurityKey: Bool
    /// The PIN or fingerprint attempts the key has left, when known.
    public var attemptsLeft: Int?
    public var minimumPINLength: Int
    public var pinError: PINError?
    /// Whether `startOver` offers another way: after an error that can be tried again, or where other ways remain.
    public var canStartOver: Bool

    public init(kind: Kind, isRegistration: Bool = false, relyingPartyID: String, choices: [Choice] = [], qrCode: String? = nil, acceptsSecurityKey: Bool = false,
                attemptsLeft: Int? = nil, minimumPINLength: Int = 4, pinError: PINError? = nil, canStartOver: Bool = false) {
        self.kind = kind
        self.isRegistration = isRegistration
        self.relyingPartyID = relyingPartyID
        self.choices = choices
        self.qrCode = qrCode
        self.acceptsSecurityKey = acceptsSecurityKey
        self.attemptsLeft = attemptsLeft
        self.minimumPINLength = minimumPINLength
        self.pinError = pinError
        self.canStartOver = canStartOver
    }
}

/// The user's answer to a passkey step.
public enum EnginePasskeyAnswer: Equatable, Sendable {
    /// Picks the choice at this index.
    case select(Int)
    /// Gives the PIN, or the new PIN for `pinSetup`.
    case pin(String)
    /// Starts the request over at its choice of way, or tries again after an error.
    case startOver
    /// Cancels the request; the page receives an error.
    case cancel
}

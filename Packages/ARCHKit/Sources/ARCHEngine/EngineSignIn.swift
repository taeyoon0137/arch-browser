// A step of a page's federated sign-in request (FedCM), in which a site asks the user to sign in with an account of an identity provider, which the Chromium adapter reports to the UI delegate (`webContents(_:showSignInStep:answer:)`), and the user's answer to it. WebKit reports none.
import AppKit

/// One step of a page's federated sign-in request: what to show and what the user may answer.
public struct EngineSignInStep: Equatable, @unchecked Sendable {
    /// What the step shows.
    public enum Kind: Equatable, Sendable {
        /// Choose one of `accounts`, or sign in to one of `providers` that `canSignIn`.
        case accounts
        /// The request, started from the page's button, waits for the identity provider.
        case loading
        /// The request signs in with `accounts[0]` by itself, as for an account that signed in to the site before; the step only says so.
        case verifying
        /// The identity provider has no account signed in, though it said it had; the user may sign in to `providers[0]`.
        case signedOut
        /// The request failed, with the identity provider's `errorCode`.
        case error
    }

    /// What the site asks the user to do with the account.
    public enum Context: Equatable, Sendable {
        case signIn, signUp, use, `continue`
    }

    public struct Account: Equatable, @unchecked Sendable {
        /// Such as the user's full name.
        public var name: String
        /// What identifies the account to the user, such as an email address.
        public var identifier: String
        public var picture: NSImage?
        /// Whether the account signed in to the site before; otherwise it would sign up.
        public var isReturning: Bool
        /// The index of the account's identity provider in `providers`.
        public var provider: Int

        public init(name: String, identifier: String, picture: NSImage? = nil, isReturning: Bool = false, provider: Int = 0) {
            self.name = name
            self.identifier = identifier
            self.picture = picture
            self.isReturning = isReturning
            self.provider = provider
        }
    }

    public struct Provider: Equatable, @unchecked Sendable {
        public var name: String
        public var icon: NSImage?
        /// Whether `signIn(provider:)` offers to sign in to it.
        public var canSignIn: Bool

        public init(name: String, icon: NSImage? = nil, canSignIn: Bool = false) {
            self.name = name
            self.icon = icon
            self.canSignIn = canSignIn
        }
    }

    public var kind: Kind
    /// Whether the user's click on the page's button started the request; otherwise the page started it by itself.
    public var isActiveMode: Bool
    /// The site that asks, as the engine shows it.
    public var relyingParty: String
    public var context: Context
    public var accounts: [Account]
    public var providers: [Provider]
    /// The identity provider's error code for `error`, or empty.
    public var errorCode: String
    /// Whether `showErrorDetails` opens the identity provider's page about the error.
    public var hasErrorDetails: Bool

    public init(kind: Kind, isActiveMode: Bool = true, relyingParty: String, context: Context = .signIn, accounts: [Account] = [], providers: [Provider] = [],
                errorCode: String = "", hasErrorDetails: Bool = false) {
        self.kind = kind
        self.isActiveMode = isActiveMode
        self.relyingParty = relyingParty
        self.context = context
        self.accounts = accounts
        self.providers = providers
        self.errorCode = errorCode
        self.hasErrorDetails = hasErrorDetails
    }
}

/// The user's answer to a federated sign-in step.
public enum EngineSignInAnswer: Equatable, Sendable {
    /// Signs in with the account at this index.
    case selectAccount(Int)
    /// Opens the sign-in page of the identity provider at this index in a popup; the step stays.
    case signIn(provider: Int)
    /// Opens the identity provider's page about the error in a popup and ends the request.
    case showErrorDetails
    /// The user closed the step: the request ends and the page receives an error, and a request that the page started by itself holds the site back from asking again for a while, except after `error`, which closes as acknowledged. Closing `verifying` only hides it, and the request goes on.
    case cancel
    /// The step went away without the user, as when its tab closed: the request ends and the page receives an error, without holding the site back.
    case dismiss
}

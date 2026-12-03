// The password managers that onboarding's password step offers, and its Install in Every Persona choice (`docs/onboarding.md`, Passwords).
import Foundation

/// A password manager's official extension, which installs from the Web Store as a plugin (`docs/password-managers.md`).
public struct OnboardingPasswordManager: Identifiable, Hashable, Sendable {
    /// The product's name, which is not translated.
    public let name: String
    /// The extension's Web Store identifier.
    public let storeID: String
    /// Whether macOS starts the manager's helper for Arch only once a macOS update lists Arch (`docs/password-managers.md`, decision 7).
    let waitsForMacOSList: Bool

    public var id: String { storeID }

    /// iCloud Passwords, then 1Password. The Web Store's update service answered both identifiers with a package on 2026-12-03; the iCloud Passwords one is the first that Apple's host manifest allows.
    public static let all = [
        OnboardingPasswordManager(name: "iCloud Passwords", storeID: "pejdijmoenmkgeppbflobdenhhabjlaj", waitsForMacOSList: true),
        OnboardingPasswordManager(name: "1Password", storeID: "aeblfdkhhhdcdjpifhhbdiojplfjncoa", waitsForMacOSList: false),
    ]
}

/// The installs that also go to every other Persona once they land in the Persona they started in. Install opens the Web Store sheet with its review for one Persona; with Install in Every Persona on, the extension is then copied to the others as Merge Persona Into… copies plugins, with the grant the user reviewed.
struct OnboardingPendingCopies: Equatable {
    /// The Persona each extension started installing in, by Web Store identifier.
    private(set) var sources: [String: UUID] = [:]

    /// Notes an install of `storeID` started in `persona`, to copy once it lands when `inEveryPersona` is on, and forgets an earlier one otherwise.
    mutating func request(_ storeID: String, in persona: UUID, inEveryPersona: Bool) {
        sources[storeID] = inEveryPersona ? persona : nil
    }

    /// Forgets the request for `storeID` in `persona`, whose store sheet closed without installing it.
    mutating func drop(_ storeID: String, in persona: UUID) {
        if sources[storeID] == persona { sources[storeID] = nil }
    }

    /// The installs that landed, as `isInstalled` reports for an extension and the Persona it started in, in Web Store identifier order. Each is returned once.
    mutating func due(isInstalled: (String, UUID) -> Bool) -> [(storeID: String, persona: UUID)] {
        let landed = sources.filter { isInstalled($0.key, $0.value) }.sorted { $0.key < $1.key }
        for (storeID, _) in landed { sources[storeID] = nil }
        return landed.map { ($0.key, $0.value) }
    }
}

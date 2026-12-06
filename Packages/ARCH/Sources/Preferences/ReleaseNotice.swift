// The rules of the release notice that wakes Arch to check for an update (`docs/updates.md`, Release notice). The app shell's `AppUpdatePush` applies them with CloudKit, so this module does not depend on it.
import Foundation

/// The record that the release workflow saves in the public database of Arch's CloudKit container when it publishes a release, and the subscription that turns its saves into silent pushes.
public enum ReleaseNotice {
    public static let containerIdentifier = "iCloud.xyz.taeyoon.arch"
    public static let recordType = "ArchRelease"
    public static let recordName = "latest"
    public static let subscriptionID = "arch-release"

    /// Whether a push came from the release notice's subscription. Sync's pushes name other subscriptions, and its engine handles them itself.
    public static func isNotice(subscriptionID: String?) -> Bool {
        subscriptionID == Self.subscriptionID
    }

    /// Whether the app's entitlements let it subscribe: the iCloud services name CloudKit, the containers include Arch's, and a push environment is set. A bundle signed without a provisioning profile, such as a local build, has none of them.
    public static func isEntitled(services: [String]?, containers: [String]?, pushEnvironment: String?) -> Bool {
        services?.contains("CloudKit") == true && containers?.contains(containerIdentifier) == true && pushEnvironment?.isEmpty == false
    }

    /// What a release notice does, with the reason when it starts no check. The app logs it under the category Updates.
    public enum Decision: Equatable, Sendable {
        case check
        case skipAutomaticChecksOff
        case skipSessionInProgress

        /// The log's wording.
        public var summary: String {
            switch self {
            case .check: "started a background check"
            case .skipAutomaticChecksOff: "skipped the check: automatic checks are off"
            case .skipSessionInProgress: "skipped the check: a check or a prepared update holds the updater"
            }
        }
    }

    /// Whether a release notice starts a check now: only while automatic checks are on and no check or prepared update holds the updater. It skips `UpdateCheckThrottle`, since the notice means a new release exists.
    public static func decision(automaticallyChecks: Bool, sessionInProgress: Bool) -> Decision {
        guard automaticallyChecks else { return .skipAutomaticChecksOff }
        return sessionInProgress ? .skipSessionInProgress : .check
    }

    /// Whether `decision` starts a check.
    public static func allowsCheck(automaticallyChecks: Bool, sessionInProgress: Bool) -> Bool {
        decision(automaticallyChecks: automaticallyChecks, sessionInProgress: sessionInProgress) == .check
    }
}

/// Keeps the app registered for remote notifications while sync or the release notice needs them, so that one turning off does not unregister the other.
@MainActor public final class RemoteNotificationRegistration {
    public enum Client: Hashable, Sendable {
        case sync
        case releaseNotice
    }

    private let register: () -> Void
    private let unregister: () -> Void
    private var clients: Set<Client> = []

    public init(register: @escaping () -> Void, unregister: @escaping () -> Void) {
        self.register = register
        self.unregister = unregister
    }

    /// Records whether a client needs remote notifications, and registers when the first client needs them and unregisters when the last one stops.
    public func set(_ client: Client, needs: Bool) {
        let wasNeeded = !clients.isEmpty
        if needs { clients.insert(client) } else { clients.remove(client) }
        let isNeeded = !clients.isEmpty
        if isNeeded, !wasNeeded {
            register()
        } else if !isNeeded, wasNeeded {
            unregister()
        }
    }
}

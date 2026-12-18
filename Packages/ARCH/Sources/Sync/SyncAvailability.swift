// Whether this Mac can sync (`docs/sync.md`, Requirements, Accounts and removed data, and User interface; sync decisions 6 and 13): first the app's own iCloud entitlements, then the account status of the container they name. `CKContainer` raises an exception for a container the app is not entitled to, so without the entitlements, as in an ad hoc signed build or the test runner, the check creates no CloudKit object.
import CloudKit
import Foundation
import Security

/// Checks whether sync can run on this Mac. The controller checks before it creates the sync engine, again when the app becomes active and when the container reports an account change, and Settings ▸ Sync shows the reason while sync cannot run.
public struct SyncAvailability: Sendable {
    /// What a check found.
    public enum Status: Hashable, Sendable {
        /// Sync can run with this database: the first container that the app's entitlement lists, in the environment its entitlement names.
        case available(SyncDatabase)
        case unavailable(Reason)
    }

    /// Why sync cannot run.
    public enum Reason: Hashable, Sendable {
        /// The app's entitlements lack the CloudKit service or a container, or CloudKit refused the container as one the app is not entitled to.
        case notSignedForICloud
        case noAccount
        case restricted
        /// The account is temporarily unavailable, its status is unknown or one this build does not know, or the check failed.
        case temporarilyUnavailable

        /// The sentence Settings ▸ Sync shows below the disabled toggle (`docs/sync.md`, User interface).
        public var message: String {
            switch self {
            case .notSignedForICloud: localized("This copy of Arch isn\u{2019}t signed for iCloud, so it can\u{2019}t sync.")
            case .noAccount: localized("Sign in to iCloud in System Settings to sync.")
            case .restricted: localized("iCloud is restricted on this Mac.")
            case .temporarilyUnavailable: localized("iCloud isn\u{2019}t available right now. Arch checks again when it becomes active.")
            }
        }
    }

    static let servicesKey = "com.apple.developer.icloud-services"
    static let containersKey = "com.apple.developer.icloud-container-identifiers"
    static let environmentKey = "com.apple.developer.icloud-container-environment"

    /// Reads this process's entitlements and asks CloudKit for the account status.
    public init() {}

    /// Whether sync can run now. It asks for the account status only when the entitlements name a container.
    public func check() async -> Status {
        guard let database = entitledDatabase() else { return .unavailable(.notSignedForICloud) }
        do {
            return Self.status(of: try await Self.containerAccountStatus(database.containerIdentifier), database: database)
        } catch {
            return .unavailable(Self.reason(for: error))
        }
    }

    /// The database sync opens: the first entry of the container identifiers entitlement, when the iCloud services entitlement lists CloudKit (sync decision 13), with the container environment entitlement's value, nil when it is missing or not a string (sync decision 6). Nil without a container, including for an empty first entry.
    func entitledDatabase() -> SyncDatabase? {
        guard (Self.ownEntitlement(Self.servicesKey) as? [String])?.contains("CloudKit") == true,
              let first = (Self.ownEntitlement(Self.containersKey) as? [String])?.first, !first.isEmpty else { return nil }
        return SyncDatabase(containerIdentifier: first, environment: Self.ownEntitlement(Self.environmentKey) as? String)
    }

    /// The status for an account status that CloudKit reported for the database's container.
    static func status(of accountStatus: CKAccountStatus, database: SyncDatabase) -> Status {
        switch accountStatus {
        case .available: .available(database)
        case .noAccount: .unavailable(.noAccount)
        case .restricted: .unavailable(.restricted)
        case .temporarilyUnavailable, .couldNotDetermine: .unavailable(.temporarilyUnavailable)
        @unknown default: .unavailable(.temporarilyUnavailable)
        }
    }

    /// The reason for a failed account check. CloudKit's refusal of the container itself needs another build, so it counts as not signed for iCloud; any other failure may pass, so the next check tries again.
    static func reason(for error: Error) -> Reason {
        switch (error as? CKError)?.code {
        case .missingEntitlement?, .badContainer?: .notSignedForICloud
        default: .temporarilyUnavailable
        }
    }

    /// Reads an entitlement of the app's own process from its code signature: a list of strings or a string. Nil when the app lacks it or its value is neither.
    static func ownEntitlement(_ key: String) -> (any Sendable)? {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        let value = SecTaskCopyValueForEntitlement(task, key as CFString, nil)
        if let list = value as? [String] { return list }
        return value as? String
    }

    /// Asks the container with this identifier for the status of the Mac's iCloud account.
    private static func containerAccountStatus(_ containerIdentifier: String) async throws -> CKAccountStatus {
        try await CKContainer(identifier: containerIdentifier).accountStatus()
    }
}

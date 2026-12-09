// A website's notification that an engine is about to post through UserNotifications, which the app may present with the site as its sender. Only Arch's engine on Chromium posts websites' notifications; WebKit has no public notification API.
import Foundation
import UserNotifications

/// A website's notification right before the engine adds it to the app's notification center.
public struct EngineWebNotification {
    /// The profile whose page showed the notification.
    public enum Profile: Equatable {
        /// The engine's default storage, the default Persona's.
        case defaultStorage
        /// The storage that `EngineApplication.createBrowserContext(storageIdentifier:completion:)` named with this identifier.
        case storage(UUID)
        /// Storage the app did not name, such as a private window's parent profile.
        case other
    }

    /// The content the engine posts unless the app gives it another. Its `userInfo` carries the engine's own keys, which a replacement must keep.
    public let content: UNMutableNotificationContent
    /// The site's origin, or nil for an opaque one.
    public let origin: URL?
    public let profile: Profile
    /// Whether the page is in an off-the-record profile, as a private window's are.
    public let isOffTheRecord: Bool
    /// The icon the page gave the notification, as PNG data.
    public let iconData: Data?

    public init(content: UNMutableNotificationContent, origin: URL?, profile: Profile, isOffTheRecord: Bool, iconData: Data?) {
        self.content = content
        self.origin = origin
        self.profile = profile
        self.isOffTheRecord = isOffTheRecord
        self.iconData = iconData
    }
}

@MainActor
public enum EngineWebNotifications {
    /// Called on the main thread right before an engine posts a website's notification; returns the content to post instead, or nil to post it as it is. The engine waits for it, so it must return at once.
    public static var willPost: ((EngineWebNotification) -> UNNotificationContent?)?
}

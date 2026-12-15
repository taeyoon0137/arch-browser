// Presents a website's notification as a message from the site, as Messages presents one from a person: the site's picture is the notification's large icon and Arch's icon its badge (`SenderNotification`). The picture is the icon a page of the site showed in the Persona (`SiteIconStore`), the one the sidebar shows, on a white circle; the icon the page gave the notification stays its attachment. Without a stored icon the page's icon is the picture instead; without either, or without the communication notifications entitlement, the notification shows with Arch's icon as before.
import Agent
import AppKit
import ARCHEngine
import Controls
import UserNotifications

@MainActor
enum WebNotificationSenders {
    /// The picture a notification's sender shows.
    struct Picture {
        var image: NSImage
        /// Whether the image is the page's own icon for the notification rather than the site's icon.
        var isPageIcon: Bool
    }

    /// Gives the engines' websites' notifications their senders from `session`'s site icons.
    static func install(for session: BrowserSession) {
        EngineWebNotifications.willPost = { [weak session] notification in
            guard let session else { return nil }
            return content(for: notification) { url, persona in session.siteIcons.icon(for: url, in: persona) }
        }
    }

    /// `notification`'s content from the site, or nil to post it as it is. `storedIcon` looks up the icon a page of a site showed in a Persona.
    static func content(for notification: EngineWebNotification, storedIcon: (URL, UUID) -> NSImage?) -> UNNotificationContent? {
        guard let origin = notification.origin, let site = AgentSite.of(origin), let picture = picture(for: notification, storedIcon: storedIcon),
              let content = notification.content.mutableCopy() as? UNMutableNotificationContent else { return nil }
        // The page's icon as the sender's picture does not show again as the notification's attachment; beside the site's icon it stays.
        if picture.isPageIcon { content.attachments = [] }
        let sender = SenderNotification.Sender(id: origin.absoluteString, name: site, picture: picture.image)
        let updated = SenderNotification.content(content, from: sender, conversation: origin.absoluteString)
        // Where the app may not send messages' notifications, the engine posts its own content, attachment and all.
        return updated === content ? nil : updated
    }

    /// The sender's picture: the site's stored icon on a white circle, or else the page's icon, or nil for a page without a web origin or without either icon.
    static func picture(for notification: EngineWebNotification, storedIcon: (URL, UUID) -> NSImage?) -> Picture? {
        guard let origin = notification.origin, AgentSite.of(origin) != nil else { return nil }
        // A private window's pages leave no record, so their notifications use no stored icon.
        let persona: UUID? = switch notification.profile {
        case .defaultStorage: Persona.defaultID
        case let .storage(identifier): identifier
        case .other: nil
        }
        if !notification.isOffTheRecord, let persona, let icon = storedIcon(origin, persona) {
            return Picture(image: SenderNotification.picture(ofArtwork: icon), isPageIcon: false)
        }
        guard let pageIcon = notification.iconData.flatMap(NSImage.init(data:)), pageIcon.isValid else { return nil }
        return Picture(image: pageIcon, isPageIcon: true)
    }
}

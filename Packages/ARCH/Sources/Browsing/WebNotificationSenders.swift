// Presents a website's notification as a message from the site, as Messages presents one from a person: the site's picture is the notification's large icon and Arch's icon its badge (`SenderNotification`). The picture is the icon the page gave the notification, or else the icon a page of the site showed in the Persona (`SiteIconStore`); without either, or without the communication notifications entitlement, the notification shows with Arch's icon as before.
import Agent
import AppKit
import ARCHEngine
import Controls
import UserNotifications

@MainActor
enum WebNotificationSenders {
    /// Gives the engines' websites' notifications their senders from `session`'s site icons.
    static func install(for session: BrowserSession) {
        EngineWebNotifications.willPost = { [weak session] notification in
            guard let session else { return nil }
            return content(for: notification) { url, persona in session.siteIcons.icon(for: url, in: persona) }
        }
    }

    /// `notification`'s content from the site, or nil to post it as it is. `storedIcon` looks up the icon a page of a site showed in a Persona.
    static func content(for notification: EngineWebNotification, storedIcon: (URL, UUID) -> NSImage?) -> UNNotificationContent? {
        guard let origin = notification.origin, let site = AgentSite.of(origin) else { return nil }
        let pageIcon = notification.iconData.flatMap(NSImage.init(data:)).flatMap { $0.isValid ? $0 : nil }
        // A private window's pages leave no record, so their notifications use no stored icon.
        let persona: UUID? = switch notification.profile {
        case .defaultStorage: Persona.defaultID
        case let .storage(identifier): identifier
        case .other: nil
        }
        guard let picture = pageIcon ?? persona.flatMap({ notification.isOffTheRecord ? nil : storedIcon(origin, $0) }) else { return nil }
        guard let content = notification.content.mutableCopy() as? UNMutableNotificationContent else { return nil }
        // The page's icon is the sender's picture, so it does not show again as the notification's attachment.
        if pageIcon != nil { content.attachments = [] }
        let sender = SenderNotification.Sender(id: origin.absoluteString, name: site, picture: picture)
        let updated = SenderNotification.content(content, from: sender, conversation: origin.absoluteString)
        // Where the app may not send messages' notifications, the engine posts its own content, attachment and all.
        return updated === content ? nil : updated
    }
}

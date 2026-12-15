// Which picture a website's notification gets as its sender (`WebNotificationSenders`): the icon a page of the site showed in the notification's Persona, or else the page's icon, never a stored icon for a private window, and none for a page without a web origin.
import AppKit
import ARCHEngine
import Foundation
import Testing
import UserNotifications
@testable import Browsing

@MainActor @Suite struct WebNotificationSendersTests {
    private func notification(origin: String? = "https://chat.example.com", profile: EngineWebNotification.Profile, offTheRecord: Bool = false,
                              iconData: Data? = nil) -> EngineWebNotification {
        let content = UNMutableNotificationContent()
        content.title = "New message"
        content.body = "Hello"
        return EngineWebNotification(content: content, origin: origin.flatMap(URL.init(string:)), profile: profile, isOffTheRecord: offTheRecord, iconData: iconData)
    }

    @Test func storedIconsAreLookedUpInTheNotificationsPersona() {
        let persona = UUID()
        var lookups: [(URL, UUID)] = []
        let lookup: (URL, UUID) -> NSImage? = { url, id in
            lookups.append((url, id))
            return nil
        }
        #expect(WebNotificationSenders.content(for: notification(profile: .storage(persona)), storedIcon: lookup) == nil)
        #expect(WebNotificationSenders.content(for: notification(profile: .defaultStorage), storedIcon: lookup) == nil)
        #expect(lookups.map(\.0) == [URL(string: "https://chat.example.com")!, URL(string: "https://chat.example.com")!])
        #expect(lookups.map(\.1) == [persona, Persona.defaultID])
    }

    @Test func privateAndUnknownProfilesUseNoStoredIcon() {
        var lookups = 0
        let lookup: (URL, UUID) -> NSImage? = { _, _ in
            lookups += 1
            return NSImage(size: NSSize(width: 16, height: 16))
        }
        #expect(WebNotificationSenders.content(for: notification(profile: .storage(UUID()), offTheRecord: true), storedIcon: lookup) == nil)
        #expect(WebNotificationSenders.content(for: notification(profile: .other), storedIcon: lookup) == nil)
        #expect(lookups == 0)
    }

    @Test func aPageWithoutAWebOriginHasNoSender() {
        var lookups = 0
        let lookup: (URL, UUID) -> NSImage? = { _, _ in
            lookups += 1
            return nil
        }
        #expect(WebNotificationSenders.content(for: notification(origin: nil, profile: .defaultStorage), storedIcon: lookup) == nil)
        #expect(WebNotificationSenders.content(for: notification(origin: "file:///tmp", profile: .defaultStorage), storedIcon: lookup) == nil)
        #expect(lookups == 0)
    }

    private func pngData(_ color: NSColor) -> Data {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            color.setFill()
            rect.fill()
            return true
        }
        return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    }

    /// The site's stored icon is the sender's picture even when the page gave the notification its own icon, which stays its attachment.
    @Test func theSitesIconComesBeforeThePagesIcon() throws {
        let siteIcon = NSImage(data: pngData(.blue))!
        let picture = try #require(WebNotificationSenders.picture(for: notification(profile: .defaultStorage, iconData: pngData(.red)),
                                                                  storedIcon: { _, _ in siteIcon }))
        #expect(!picture.isPageIcon)
        #expect(picture.image.size == NSSize(width: 128, height: 128))
    }

    @Test func thePagesIconIsThePictureWithoutAStoredIcon() throws {
        let picture = try #require(WebNotificationSenders.picture(for: notification(profile: .defaultStorage, iconData: pngData(.red)), storedIcon: { _, _ in nil }))
        #expect(picture.isPageIcon)
        let privatePicture = try #require(WebNotificationSenders.picture(for: notification(profile: .other, offTheRecord: true, iconData: pngData(.red)),
                                                                         storedIcon: { _, _ in NSImage(data: self.pngData(.blue)) }))
        #expect(privatePicture.isPageIcon)
        #expect(WebNotificationSenders.picture(for: notification(profile: .defaultStorage), storedIcon: { _, _ in nil }) == nil)
    }

    /// The engine's content stays as it was: the sender goes on a copy, which a process without the entitlement does not return.
    @Test func theEnginesContentIsNeverChanged() {
        let original = notification(profile: .defaultStorage, iconData: nil)
        let attachment = original.content.attachments
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let result = WebNotificationSenders.content(for: original, storedIcon: { _, _ in image })
        #expect(result.map { $0 !== original.content } ?? true)
        #expect(original.content.title == "New message")
        #expect(original.content.attachments == attachment)
    }
}

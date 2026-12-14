// Gives a notification its sender's picture, as Messages does: the sender's picture is the notification's large icon and the app's icon its badge. macOS draws it so only for an app with the communication notifications entitlement, which `scripts/bundle_app.sh` grants when the provisioning profile does; without it the notification shows as before, with the app's icon (`docs/agents.md`).
import AppKit
import Intents
import UserNotifications

public enum SenderNotification {
    /// The sender a notification names.
    public struct Sender {
        /// Stable across notifications from the same sender, such as a provider's or a website's identifier.
        public var id: String
        public var name: String
        public var picture: NSImage

        public init(id: String, name: String, picture: NSImage) {
            self.id = id
            self.name = name
            self.picture = picture
        }
    }

    /// `content` as a message from `sender`, or `content` itself where the app may not send such notifications or the picture has no image data. It donates the message and updates `content` at once, for a caller that cannot wait, such as the engine's call for a website's notification; `contentAfterDonating` waits for the donation first, as Apple's guide does.
    public static func content(_ content: UNMutableNotificationContent, from sender: Sender, conversation: String) -> UNNotificationContent {
        guard let (message, intent, interaction) = message(content, from: sender, conversation: conversation) else { return content }
        interaction.donate(completion: nil)
        // Throws where the app lacks the entitlement.
        return (try? message.updating(from: intent)) ?? content
    }

    /// `content` as a message from `sender` once the system has the donated message, or `content` itself where it does not take the donation or the app may not send such notifications.
    public static func contentAfterDonating(_ content: UNMutableNotificationContent, from sender: Sender, conversation: String) async -> UNNotificationContent {
        guard let (message, intent, interaction) = message(content, from: sender, conversation: conversation) else { return content }
        do { try await interaction.donate() } catch { return content }
        return (try? message.updating(from: intent)) ?? content
    }

    /// The message `content` makes: a copy whose title moves into its body, since a message's title names its sender, and the incoming interaction to donate.
    private static func message(_ content: UNMutableNotificationContent, from sender: Sender, conversation: String) -> (UNMutableNotificationContent, INSendMessageIntent, INInteraction)? {
        guard let data = pngData(of: sender.picture), let message = content.mutableCopy() as? UNMutableNotificationContent else { return nil }
        // The notice's own title, such as a website's, stays as the first line of the body.
        if !message.title.isEmpty {
            message.body = message.body.isEmpty ? message.title : message.title + "\n" + message.body
            message.title = ""
        }
        let picture = INImage(imageData: data)
        let person = INPerson(personHandle: INPersonHandle(value: sender.id, type: .unknown), nameComponents: nil, displayName: sender.name,
                              image: picture, contactIdentifier: nil, customIdentifier: sender.id)
        let intent = INSendMessageIntent(recipients: nil, outgoingMessageType: .outgoingMessageText, content: message.body,
                                         speakableGroupName: nil, conversationIdentifier: conversation, serviceName: nil, sender: person, attachments: nil)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        return (message, intent, interaction)
    }

    /// A template mark, such as a provider's, drawn in black on a white circle, the way a person's picture fills its circle.
    @MainActor public static func picture(ofMark mark: NSImage) -> NSImage {
        let side: CGFloat = 128
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath(ovalIn: rect).fill()
            let inset = rect.insetBy(dx: side * 0.22, dy: side * 0.22)
            let tinted = NSImage(size: inset.size, flipped: false) { box in
                mark.draw(in: box)
                NSColor.black.set()
                box.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: inset)
            return true
        }
    }

    /// An app's icon, which macOS draws in its own shape, as the picture at the size the other pictures use.
    @MainActor public static func picture(ofAppIcon icon: NSImage) -> NSImage {
        let side: CGFloat = 128
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            icon.draw(in: rect)
            return true
        }
    }

    /// Artwork in its own colors on a white circle, as `picture(ofMark:)` draws a template mark in black.
    @MainActor public static func picture(ofArtwork artwork: NSImage) -> NSImage {
        let side: CGFloat = 128
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath(ovalIn: rect).fill()
            artwork.draw(in: rect.insetBy(dx: side * 0.12, dy: side * 0.12))
            return true
        }
    }

    private static func pngData(of image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}

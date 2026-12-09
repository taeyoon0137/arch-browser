// Hands a website's notification to the app right before Arch's engine posts it. The engine posts the Foundation notification `ARCHWebNotificationWillPost` on the main thread and waits for its observers; one that puts another content under the dictionary's `content` key replaces the notification's content (`docs/plan.md`, engine changes table). An engine without the change never posts it, so the observer does nothing there.
import ARCHEngine
import Foundation
import UserNotifications

enum ChromiumWebNotifications {
    static let willPostName = Notification.Name("ARCHWebNotificationWillPost")
    /// The global request context's profile directory under the root cache path.
    static let defaultProfileName = "Default"
    private static var observer: NSObjectProtocol?

    /// Starts observing once, on the main thread, before any page can show a notification.
    static func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: willPostName, object: nil, queue: nil) { note in
            guard Thread.isMainThread, let box = note.object as? NSMutableDictionary else { return }
            MainActor.assumeIsolated { offer(box) }
        }
    }

    @MainActor
    static func offer(_ box: NSMutableDictionary) {
        guard let willPost = EngineWebNotifications.willPost, let content = box["content"] as? UNMutableNotificationContent else { return }
        let notification = EngineWebNotification(content: content, origin: (box["origin"] as? String).flatMap(URL.init(string:)),
                                                 profile: profile(named: box["profileId"] as? String),
                                                 isOffTheRecord: (box["incognito"] as? Bool) ?? false, iconData: box["iconData"] as? Data)
        if let replacement = willPost(notification) { box["content"] = replacement }
    }

    /// The storage a profile directory's name stands for: `Default` for the default storage, `Persona-<UUID>` for a named one (`ChromiumEngine.profileName(forStorage:)`).
    static func profile(named name: String?) -> EngineWebNotification.Profile {
        guard let name else { return .other }
        if name == defaultProfileName { return .defaultStorage }
        guard name.hasPrefix(ChromiumEngine.profileNamePrefix), let identifier = UUID(uuidString: String(name.dropFirst(ChromiumEngine.profileNamePrefix.count))) else { return .other }
        return .storage(identifier)
    }
}

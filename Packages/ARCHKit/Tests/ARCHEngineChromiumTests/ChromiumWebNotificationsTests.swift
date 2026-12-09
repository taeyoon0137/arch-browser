// The website notifications that Arch's engine offers the app before it posts them: the profile a directory name stands for, and the content the app gives back (`ChromiumWebNotifications`).
import ARCHEngine
import Foundation
import Testing
import UserNotifications
@testable import ARCHEngineChromium

@MainActor @Suite struct ChromiumWebNotificationsTests {
    @Test func profileNamesStandForTheirStorage() {
        let identifier = UUID()
        #expect(ChromiumWebNotifications.profile(named: "Default") == .defaultStorage)
        #expect(ChromiumWebNotifications.profile(named: "Persona-\(identifier.uuidString)") == .storage(identifier))
        #expect(ChromiumWebNotifications.profile(named: "Persona-not-a-uuid") == .other)
        #expect(ChromiumWebNotifications.profile(named: "Private") == .other)
        #expect(ChromiumWebNotifications.profile(named: nil) == .other)
    }

    @Test func theAppsContentReplacesTheEnginesAndNoAnswerKeepsIt() {
        let identifier = UUID()
        let content = UNMutableNotificationContent()
        content.title = "Engine"
        let icon = Data([1, 2, 3])
        let box: NSMutableDictionary = ["content": content, "origin": "https://chat.example.com", "profileId": "Persona-\(identifier.uuidString)",
                                        "incognito": true, "iconData": icon, "notificationId": "id"]
        let saved = EngineWebNotifications.willPost
        defer { EngineWebNotifications.willPost = saved }

        var offered: EngineWebNotification?
        let replacement = UNMutableNotificationContent()
        replacement.title = "App"
        EngineWebNotifications.willPost = { notification in
            offered = notification
            return replacement
        }
        ChromiumWebNotifications.offer(box)
        #expect(offered?.content === content)
        #expect(offered?.origin == URL(string: "https://chat.example.com"))
        #expect(offered?.profile == .storage(identifier))
        #expect(offered?.isOffTheRecord == true)
        #expect(offered?.iconData == icon)
        #expect((box["content"] as? UNNotificationContent) === replacement)

        box["content"] = content
        EngineWebNotifications.willPost = { _ in nil }
        ChromiumWebNotifications.offer(box)
        #expect((box["content"] as? UNNotificationContent) === content)
    }
}

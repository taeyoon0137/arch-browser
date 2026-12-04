import AgentControl
import AppKit
import SwiftUI
import Testing
@testable import Agent

@MainActor @Suite struct GrantSheetTests {
    private func request() -> AgentGrantRequest {
        let host = FakeHost()
        let path = "/opt/" + String(repeating: "long-directory/", count: 12) + "client"
        return AgentGrantRequest(client: AgentClientIdentity(key: .unsigned(path: path, codeHash: "00"), name: "client", executablePath: path,
                                                            host: "Terminal", isInterpreter: false),
                                 personas: host.personas, agentsSpaces: [], spacesByPersona: host.spacesByPersona)
    }

    private func keyEvent(in window: NSWindow, source: pid_t = getpid(), type: NSEvent.EventType = .keyDown,
                          characters: String = "\r", keyCode: UInt16 = 36, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                                isARepeat: false, keyCode: keyCode))
        let cgEvent = try #require(event.cgEvent)
        cgEvent.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(source))
        let result = try #require(NSEvent(cgEvent: cgEvent))
        #expect(result.window === window)
        #expect(result.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(source))
        return result
    }

    @Test func grantAllowIsTheNativeDefaultAndAcceptsOnlyTrackedTrustedReturn() throws {
        var choices: [AgentGrantChoice] = []
        let controller = NSHostingController(rootView: AgentGrantSheetView(request: request(), finish: { if let choice = $0 { choices.append(choice) } }))
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        controller.view.layoutSubtreeIfNeeded()
        func buttons(in view: NSView) -> [AgentPointerNSButton] {
            (view as? AgentPointerNSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
        }
        let allButtons = buttons(in: controller.view)
        let defaults = allButtons.filter { $0.keyEquivalent == "\r" }
        #expect(defaults.count == 1)
        let allow = try #require(defaults.first)
        #expect(allow.title == catalogText("Allow"))
        // Drawn as Arch's prominent text button, not a system push button.
        #expect(!allow.isBordered)
        #expect(allow.keyEquivalentModifierMask.isEmpty)
        #expect(!allow.acceptsFirstResponder)

        // The actual hosted sheet routes Return to its default native button without showing a window.
        #expect(controller.view.performKeyEquivalent(with: try keyEvent(in: window)))
        #expect(choices.count == 1)
        #expect(choices.first?.spaces == .own)
        #expect(!allow.isPressedByDefaultAction)
        allow.performClick(nil)
        _ = allow.accessibilityPerformPress()
        #expect(choices.count == 1)

        // A source that has exited cannot authorize a grant, even through the default key equivalent.
        _ = controller.view.performKeyEquivalent(with: try keyEvent(in: window, source: pid_t(Int32.max)))
        #expect(choices.count == 1)
        #expect(!allow.isPressedByDefaultAction)
        allow.isEnabled = false
        _ = allow.performKeyEquivalent(with: try keyEvent(in: window))
        #expect(choices.count == 1)
        #expect(!window.isVisible)
    }

    @Test func returnUsesThePointerSourcePolicy() throws {
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let button = NSButton()
        window.contentView = button
        for source in [pid_t(0), getpid()] {
            #expect(AgentPointerCheck.isReturnKey(try keyEvent(in: window, source: source), in: button, read: { _ in nil }))
        }
        let source = pid_t(Int32.max)
        let event = try keyEvent(in: window, source: source)
        for identifier in AgentPointerCheck.systemPointerPrograms {
            #expect(AgentPointerCheck.isReturnKey(event, in: button, read: { _ in .init(userID: getuid(), appleIdentifier: identifier) }))
        }
        #expect(AgentPointerCheck.isReturnKey(event, in: button, read: { _ in .init(userID: getuid() &+ 1, appleIdentifier: nil) }))
        for identifier: String? in [nil, "com.apple.osascript", "com.apple.systemevents", "com.apple.ScriptEditor2", "com.apple.automatorCLI"] {
            #expect(!AgentPointerCheck.isReturnKey(event, in: button, read: { _ in .init(userID: getuid(), appleIdentifier: identifier) }))
        }
        #expect(!AgentPointerCheck.isReturnKey(event, in: button, read: { _ in nil }))
    }

    @Test func onlyUnmodifiedReturnDownInTheButtonsWindowCounts() throws {
        let window = NSWindow()
        let other = NSWindow()
        window.isReleasedWhenClosed = false
        other.isReleasedWhenClosed = false
        defer { window.close(); other.close() }
        let button = NSButton()
        window.contentView = button
        #expect(!AgentPointerCheck.isReturnKey(nil, in: button))
        #expect(!AgentPointerCheck.isReturnKey(try keyEvent(in: other), in: button))
        #expect(!AgentPointerCheck.isReturnKey(try keyEvent(in: window, type: .keyUp), in: button))
        #expect(!AgentPointerCheck.isReturnKey(try keyEvent(in: window, characters: " ", keyCode: 49), in: button))
        for modifier: NSEvent.ModifierFlags in [.command, .control, .option, .shift] {
            #expect(!AgentPointerCheck.isReturnKey(try keyEvent(in: window, modifiers: modifier), in: button))
        }
    }

    @Test func sensitiveCardsStillRequireTheirTrackedClick() throws {
        var approved = false
        let button = AgentPointerButton(title: "Allow", requiresPointer: true) { approved = true }
        let controller = NSHostingController(rootView: button)
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        controller.view.layoutSubtreeIfNeeded()
        _ = controller.view.performKeyEquivalent(with: try keyEvent(in: window))
        _ = controller.view.performKeyEquivalent(with: try keyEvent(in: window, characters: " ", keyCode: 49))
        #expect(!approved)
        #expect(!window.isVisible)
    }

    @Test(arguments: [420.0, 1200.0])
    func sheetHasRoomForControlsAndStaysWithinDisplay(_ maximumHeight: Double) async throws {
        // Exercise the presenter's hosting path without showing a window.
        let controller = NSHostingController(rootView: AgentGrantSheetView(request: request(), maximumHeight: maximumHeight, finish: { _ in }))
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for _ in 0..<3 {
            controller.view.layoutSubtreeIfNeeded()
            let size = controller.view.fittingSize
            #expect(size.width == 560)
            #expect(size.height > 350)
            #expect(size.height <= maximumHeight)
            // A period in which nothing may change: the size stays within its bounds over later turns.
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!window.isVisible)
        #expect(window.contentLayoutRect.height > 350)
        #expect(window.contentLayoutRect.height <= maximumHeight)
        if maximumHeight == 1200 { #expect(controller.view.fittingSize.height < maximumHeight - 100) }
    }

    @Test func agentsOwnSpaceAndAllSpacesAreValidBeforePersonaCreation() {
        let request = request()
        for spaces in [AgentGrantChoice.SpaceChoice.own, .all] {
            let choice = AgentGrantChoice(duration: .once, spaces: spaces)
            #expect(AgentGrantSheetView.validationMessage(for: choice, request: request) == nil)
            #expect(!choice.needsAuthentication)
        }
    }

    @Test func emptyDeletedAndMismatchedSelectionsExplainWhyTheyAreInvalid() throws {
        let request = request()
        let home = try #require(request.spacesByPersona[FakeHost.defaultPersona.id]?.first)
        let office = try #require(request.spacesByPersona[FakeHost.workPersona.id]?.first)
        let invalid: [AgentGrantChoice] = [
            .init(persona: .selected([]), spaces: .own),
            .init(persona: .selected([UUID()]), spaces: .own),
            .init(persona: .existing(UUID()), spaces: .own),
            .init(spaces: .selected([])),
            .init(persona: .selected([FakeHost.defaultPersona.id]), spaces: .selected([home.id, office.id])),
            .init(persona: .selected([FakeHost.defaultPersona.id]), spaces: .selected([UUID()])),
        ]
        for choice in invalid {
            #expect(AgentGrantSheetView.validationMessage(for: choice, request: request) != nil)
        }
        let valid = AgentGrantChoice(persona: .selected([FakeHost.defaultPersona.id, FakeHost.workPersona.id]), spaces: .selected([home.id, office.id]))
        #expect(AgentGrantSheetView.validationMessage(for: valid, request: request) == nil)
        var empty = request
        empty.spacesByPersona = [:]
        #expect(AgentGrantSheetView.validationMessage(for: .init(persona: .all, spaces: .all), request: empty) != nil)
        #expect(AgentGrantSheetView.validationMessage(for: .init(persona: .all, spaces: .own), request: empty) == nil)
    }
}

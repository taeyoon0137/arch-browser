// The media card's AirPlay button (`ArchRoutePicker`): AVKit's route picker drawn without its border, in the card's control color, and in the accent color while AirPlay is active.
import AppKit
import AVKit
import Controls
import Testing

@MainActor @Suite struct ArchRoutePickerTests {
    @Test func thePickerTakesTheCardsColorsWithoutABorder() {
        let picker = AVRoutePickerView(frame: .zero)
        let color = NSColor.black.withAlphaComponent(0.5)
        ArchRoutePickerStyle.apply(color: color, to: picker)
        #expect(!picker.isRoutePickerButtonBordered)
        #expect(picker.routePickerButtonColor(for: .normal) == color)
        #expect(picker.routePickerButtonColor(for: .normalHighlighted) == color)
        #expect(picker.routePickerButtonColor(for: .active) == .controlAccentColor)
        #expect(picker.routePickerButtonColor(for: .activeHighlighted) == .controlAccentColor)
        #expect(picker.player == nil)
    }

    @Test func onlyThePickersOwnListAnimates() throws {
        let picker = AVRoutePickerView(frame: .zero)
        let other = NSPopover()
        other.animates = false
        #expect(!ArchRoutePickerList.prepare(other, shownBy: picker))
        #expect(!other.animates)
        // AVKit makes the picker the delegate of the popover that lists the devices.
        let list = NSPopover()
        list.animates = false
        list.delegate = try #require(picker as? NSPopoverDelegate)
        #expect(ArchRoutePickerList.prepare(list, shownBy: picker))
        #expect(list.animates)
    }
}

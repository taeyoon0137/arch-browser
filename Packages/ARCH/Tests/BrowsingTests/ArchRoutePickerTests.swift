// The media card's AirPlay button (`ArchRoutePicker`): only the picker's own list of devices animates.
import AppKit
import AVKit
import Controls
import Testing

@MainActor @Suite struct ArchRoutePickerTests {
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

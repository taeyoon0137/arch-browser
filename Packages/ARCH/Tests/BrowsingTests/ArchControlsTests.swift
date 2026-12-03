// Arch's shared controls: the button and field size tables and the looks each button role takes, which the sidebar and the agent panel share.
import Controls
import SwiftUI
import Testing
@testable import Browsing

struct ArchControlsTests {
    @Test func iconButtonSizesMatchTheTable() {
        #expect(ArchButtonSize.regular.iconWidth == 30 && ArchButtonSize.regular.height == 28 && ArchButtonSize.regular.symbolSize == 15)
        #expect(ArchButtonSize.small.iconWidth == 22 && ArchButtonSize.small.height == 22 && ArchButtonSize.small.symbolSize == 11)
        #expect(ArchButtonSize.regular.cornerRadius == 8 && ArchButtonSize.small.cornerRadius == 6)
        #expect(ArchButtonSize.small.roundDiameter == 24)
    }

    @Test func fieldSizesMatchTheTable() {
        #expect([ArchFieldSize.small, .regular, .row, .large].map(\.height) == [22, 28, 28, 36])
        #expect([ArchFieldSize.small, .regular, .row, .large].map(\.cornerRadius) == [6, 8, 8, 13])
        #expect([ArchFieldSize.small, .regular, .row, .large].map(\.fontSize) == [13, 13, 14, 14])
    }

    @Test func anIconButtonFillsUnderThePointerAndWhileOn() {
        #expect(ArchButtonLook.of(.icon(), isHovering: false, isPressed: false).fill == .none)
        #expect(ArchButtonLook.of(.icon(), isHovering: true, isPressed: false).fill == .hover)
        #expect(ArchButtonLook.of(.icon(), isHovering: false, isPressed: true).fill == .on)
        let on = ArchButtonLook.of(.icon(isOn: true), isHovering: false, isPressed: false)
        #expect(on.fill == .on && on.text == .primary && !on.isCapsule)
    }

    @Test func aRoundButtonTurnsGrayWhileDisabled() {
        #expect(ArchButtonLook.of(.round, isHovering: false, isPressed: false).fill == .accent)
        #expect(ArchButtonLook.of(.round, isHovering: false, isPressed: false, isEnabled: false).fill == .disabled)
    }

    /// A rename in place keeps the text's size: a tab's or folder's 14-point row title, and a Space's 13-point name.
    @Test func inlineFieldsMatchTheTextTheyRename() {
        #expect(ArchFieldSize.row.fontSize == 14)
        #expect(ArchFieldSize.small.fontSize == 13 && ArchFieldSize.small.height == 22)
    }

    /// A private window hands its palette to every control.
    @Test func aPrivateWindowPassesItsPaletteToTheControls() {
        let colors = SpaceTheme.privateControlColors
        for scheme in [ColorScheme.light, .dark] {
            #expect(colors.fieldFill(in: scheme) == SpaceTheme.PrivatePalette.field.color)
            #expect(colors.rowHoverFill(in: scheme) == SpaceTheme.PrivatePalette.hover.color)
            #expect(colors.rowSelectedFill(in: scheme) == SpaceTheme.PrivatePalette.selected.color)
            #expect(colors.hoverFill(in: scheme) == SpaceTheme.PrivatePalette.buttonHover)
        }
    }
}

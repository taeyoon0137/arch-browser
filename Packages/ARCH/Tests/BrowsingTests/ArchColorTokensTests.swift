// Arch's color tokens: every role resolves in both appearances, follows the Space's tint and the appearance, and reads as CSS colors.
import AppKit
import ARCHEngine
import Foundation
import SwiftUI
import Testing
@testable import Browsing

@MainActor
@Suite struct ArchColorTokensTests {
    private let blue = ArchColorTokens(tint: .blue, strength: .medium, isPrivate: false)

    @Test func everyRoleHasAColorInBothAppearances() {
        for role in ArchColorTokens.roles {
            #expect(blue.light[role]?.isEmpty == false, "light \(role)")
            #expect(blue.dark[role]?.isEmpty == false, "dark \(role)")
        }
        #expect(Set(blue.light.keys) == Set(ArchColorTokens.roles))
    }

    @Test func tokensFollowTheAppearance() {
        for role in ["surface-window", "divider", "text", "syntax-keyword", "fill-row-selected"] {
            #expect(blue.light[role] != blue.dark[role], "\(role)")
        }
    }

    @Test func surfacesFollowTheSpacesTintAndSyntaxDoesNot() {
        let green = ArchColorTokens(tint: .green, strength: .medium, isPrivate: false)
        for role in ["surface-window", "divider", "surface-raised"] {
            #expect(blue.light[role] != green.light[role], "light \(role)")
            #expect(blue.dark[role] != green.dark[role], "dark \(role)")
        }
        #expect(blue.light["syntax-string"] == green.light["syntax-string"])
        #expect(blue.dark["fill-field"] == green.dark["fill-field"])
    }

    @Test func theWindowSurfaceIsTheSpaceThemesWindowBackground() {
        let theme = SpaceTheme(tint: .blue, strength: .medium, colorScheme: .dark)
        #expect(blue.dark["surface-window"] == ArchColorTokens.cssColor(theme.windowBackground))
        #expect(blue.dark["divider"] == ArchColorTokens.cssColor(theme.divider))
    }

    @Test func buttonFillsResolveInTheirOwnAppearance() {
        // The primary color at 8%, 10%, and 16%: a near-black over the light appearance and a near-white over the dark one, whatever the app's own appearance.
        func channels(_ css: String) -> [Int] {
            stride(from: 1, to: 7, by: 2).map { Int(css.dropFirst($0).prefix(2), radix: 16)! }
        }
        for role in ["fill-hover", "fill-on", "fill-pressed"] {
            let light = blue.light[role]!
            let dark = blue.dark[role]!
            #expect(light.count == 9 && dark.count == 9, "\(role) \(light) \(dark)")
            #expect(channels(light).allSatisfy { $0 < 0x20 }, "\(role) \(light)")
            #expect(channels(dark).allSatisfy { $0 > 0xE0 }, "\(role) \(dark)")
        }
        #expect(blue.light["fill-hover"] != blue.light["fill-pressed"])
    }

    @Test func aColorReadsAsCSSHex() {
        #expect(ArchColorTokens.cssColor(SRGBColor(red: 1, green: 0.5, blue: 0)) == "#ff8000")
        #expect(ArchColorTokens.cssColor(SRGBColor(red: 0, green: 0, blue: 0, alpha: 0.5)) == "#00000080")
    }
}

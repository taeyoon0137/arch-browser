// The AppKit forms of Arch's color roles, which AppKit views that draw themselves use, against their SwiftUI roles: each side computes its color on its own, and both must resolve to the same color in each appearance.
import AppKit
import Controls
import SwiftUI
import Testing
@testable import Browsing

@MainActor
@Suite struct ArchColorTests {
    private func css(_ color: Color, _ scheme: ColorScheme) -> String {
        ArchColorTokens.cssColor(SRGBColor(NSColor(color), in: scheme))
    }

    private func css(_ color: NSColor, _ scheme: ColorScheme) -> String {
        ArchColorTokens.cssColor(SRGBColor(color, in: scheme))
    }

    @Test func appKitFormsDrawTheirSwiftUIRoles() {
        let colors = ArchControlColors()
        for scheme in [ColorScheme.light, .dark] {
            let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!
            #expect(css(ArchControlColors.nsFieldFill(for: appearance), scheme) == css(colors.fieldFill(in: scheme), scheme), "\(scheme)")
            #expect(css(ArchControlColors.nsHoverFill(for: appearance), scheme) == css(colors.hoverFill(in: scheme), scheme), "\(scheme)")
            #expect(css(ArchControlColors.nsOnFill(for: appearance), scheme) == css(colors.onFill(in: scheme), scheme), "\(scheme)")
            #expect(css(ArchControlColors.nsPressedFill(for: appearance), scheme) == css(colors.pressedFill(in: scheme), scheme), "\(scheme)")
            #expect(css(ArchControlColors.nsEdge(for: appearance), scheme) == css(ArchControlColors.edge(contrast: .increased)!, scheme), "\(scheme)")
            #expect(css(ArchColor.nsAccentPressed, scheme) == css(ArchColor.accentPressed, scheme), "\(scheme)")
            #expect(css(ArchColor.nsAccent, scheme) == css(ArchColor.accent, scheme), "\(scheme)")
            #expect(css(ArchColor.nsLabel, scheme) == css(ArchColor.label, scheme), "\(scheme)")
            #expect(css(ArchColor.nsSecondaryLabel, scheme) == css(ArchColor.secondaryLabel, scheme), "\(scheme)")
            #expect(css(ArchColor.nsTextSurface, scheme) == css(ArchColor.textSurface, scheme), "\(scheme)")
            #expect(css(ArchColor.nsCodeSpanFill, scheme) == css(ArchColor.codeSpanFill, scheme), "\(scheme)")
        }
    }
}

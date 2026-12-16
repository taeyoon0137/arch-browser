// What the app hands the developer tools' front-end before they open: the colors as CSS reads them, the settings as JavaScript strings, and the SF Symbols that stand in for the front-end's icons. The scripts' effect on the front-end needs Arch's engine and shows only in the app.
import AppKit
import ARCHEngine
import Foundation
import Testing
@testable import ARCHEngineChromium

@MainActor
@Suite struct ChromiumDevToolsFrontendTests {
    @Test func colorTokensReachTheFrontEndAsCSS() {
        let tokens = EngineColorTokens(light: ["text": "#000000", "accent": "#007aff"], dark: ["text": "#ffffff"])
        #expect(tokens.css(lightSelector: ":root", darkSelector: ":root.dark") ==
                ":root {\n  --arch-accent: #007aff;\n  --arch-text: #000000;\n}\n:root.dark {\n  --arch-text: #ffffff;\n}")
        // A selector that opens a block of its own gets its closing brace.
        #expect(tokens.css(lightSelector: ":root", darkSelector: "@media (prefers-color-scheme: dark) { :root") ==
                ":root {\n  --arch-accent: #007aff;\n  --arch-text: #000000;\n}\n@media (prefers-color-scheme: dark) { :root {\n  --arch-text: #ffffff;\n} }")
    }

    @Test func theSettingsAheadOfTheScriptsAreJavaScriptStrings() {
        #expect(ChromiumDevToolsFrontend.javaScriptString("a'b\"c\n</script>") == "\"a'b\\\"c\\n</script>\"")
    }

    @Test func everyReplacedIconHasItsSymbol() {
        for entry in ChromiumDevToolsFrontend.iconSymbols {
            #expect(NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil) != nil, "\(entry.symbol)")
        }
        #expect(Set(ChromiumDevToolsFrontend.iconSymbols.map(\.icon)).count == ChromiumDevToolsFrontend.iconSymbols.count)
    }

    @Test func aSymbolDrawsCenteredInTheIconBox() throws {
        let data = try #require(ChromiumDevToolsFrontend.symbolPNG("plus", size: 12, weight: .semibold, turns: false))
        let bitmap = try #require(NSBitmapImageRep(data: data))
        #expect(bitmap.pixelsWide == 40 && bitmap.pixelsHigh == 40)
        // The plus crosses the center and leaves the corners clear.
        #expect((bitmap.colorAt(x: 20, y: 20)?.alphaComponent ?? 0) > 0.5)
        #expect((bitmap.colorAt(x: 1, y: 1)?.alphaComponent ?? 1) < 0.1)
    }
}

#!/bin/bash
# Render the DMG window's background, resources/dmg/background.svg, to resources/dmg/background.tiff: a 640×400 image and its 1280×800 Retina version in one file, which Finder picks between. Run it after editing the SVG and commit both files; scripts/release_app.sh uses the TIFF.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SVG="$ROOT/resources/dmg/background.svg"
TIFF="$ROOT/resources/dmg/background.tiff"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# WebKit draws the SVG, gradients and shadows included, and takes a snapshot at each scale.
swift - "$SVG" "$WORK" <<'SWIFT'
import AppKit
import WebKit

let arguments = CommandLine.arguments
let svg = URL(fileURLWithPath: arguments[1])
let work = URL(fileURLWithPath: arguments[2])
let size = CGSize(width: 640, height: 400)

final class Loader: NSObject, WKNavigationDelegate {
    var loaded = false
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let view = WKWebView(frame: CGRect(origin: .zero, size: size))
view.setValue(false, forKey: "drawsBackground")
let loader = Loader()
view.navigationDelegate = loader
// The SVG goes into the page itself, since a page loaded from a string cannot read files.
let markup = try String(contentsOf: svg, encoding: .utf8)
view.loadHTMLString("<html><body style=\"margin:0;overflow:hidden\">\(markup)</body></html>", baseURL: nil)
while !loader.loaded { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
RunLoop.main.run(until: Date().addingTimeInterval(0.5))

for (scale, name) in [(1, "background.png"), (2, "background@2x.png")] {
    let configuration = WKSnapshotConfiguration()
    configuration.rect = CGRect(origin: .zero, size: size)
    configuration.snapshotWidth = NSNumber(value: Double(size.width) * Double(scale))
    var done = false
    view.takeSnapshot(with: configuration) { image, error in
        let pixels = (width: Int(size.width) * scale, height: Int(size.height) * scale)
        guard let image, let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels.width, pixelsHigh: pixels.height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            FileHandle.standardError.write("error: WebKit gave no snapshot: \(String(describing: error))\n".data(using: .utf8)!)
            exit(1)
        }
        // The snapshot drawn at exactly the scale's pixels, whatever the screen's scale, and marked as 640×400 points so that Finder draws it at the window's size.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = size
        try! bitmap.representation(using: .png, properties: [:])!.write(to: work.appendingPathComponent(name))
        done = true
    }
    while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
}
SWIFT

tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" -out "$TIFF"
echo "Wrote ${TIFF#"$ROOT"/}"

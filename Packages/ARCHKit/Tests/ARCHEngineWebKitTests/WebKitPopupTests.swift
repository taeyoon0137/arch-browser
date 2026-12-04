// Which new windows WebKit reports as a script's popup, as Chromium does for `window.open`'s features, and which a click's modifiers open as a tab.
@testable import ARCHEngineWebKit
import AppKit
import ARCHEngine
import Foundation
import Testing
import WebKit

@Suite struct WebKitPopupTests {
    @Test func aScriptWindowThatNamesAFeatureIsAPopup() {
        func popup(_ type: WKNavigationType, x: NSNumber? = nil, width: NSNumber? = nil, toolbars: NSNumber? = nil, menuBar: NSNumber? = nil,
                   statusBar: NSNumber? = nil, resizing: NSNumber? = nil) -> Bool {
            WebKitDelegateBridge.requestsPopup(navigationType: type, x: x, width: width, height: nil, toolbars: toolbars, menuBar: menuBar, statusBar: statusBar, resizing: resizing)
        }
        #expect(popup(.other, width: 500))
        #expect(popup(.other, x: 10))
        #expect(popup(.other, toolbars: false))
        #expect(popup(.other, resizing: false))
        // Naming one bar turns the others off, as in Chromium.
        #expect(popup(.other, toolbars: true))
        #expect(popup(.other, toolbars: true, menuBar: true, statusBar: true, resizing: false))
        // Scroll bars stay off unless named, which WebKit does not report, so turning on the other bars still makes a popup, as in Chromium.
        #expect(popup(.other, toolbars: true, menuBar: true, statusBar: true))
        // `window.open` without features opens a tab, and a link's new window is never a popup.
        #expect(!popup(.other))
        #expect(!popup(.linkActivated, width: 500))
    }

    @Test func aScriptWindowFromACommandOrMiddleClickIsATab() {
        let middle = 1 << CGMouseButton.center.rawValue
        #expect(WebKitDelegateBridge.scriptTabDisposition(navigationType: .other, modifiers: .command, buttonNumber: 1) == .newBackgroundTab)
        #expect(WebKitDelegateBridge.scriptTabDisposition(navigationType: .other, modifiers: [.command, .shift], buttonNumber: 1) == .newForegroundTab)
        #expect(WebKitDelegateBridge.scriptTabDisposition(navigationType: .other, modifiers: [], buttonNumber: middle) == .newBackgroundTab)
        #expect(WebKitDelegateBridge.scriptTabDisposition(navigationType: .other, modifiers: [], buttonNumber: 1) == nil)
        #expect(WebKitDelegateBridge.scriptTabDisposition(navigationType: .linkActivated, modifiers: .command, buttonNumber: 1) == nil)
    }
}

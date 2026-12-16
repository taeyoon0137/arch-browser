// A style sheet of the user origin, which an engine that has them applies to every document of a web contents (`EngineWebContents.setUserStyleSheets(_:)`).
import Foundation

/// A style sheet of the user origin for every document of a web contents. Its normal declarations lose to every declaration of the page, and its `!important` ones win over every declaration of the page, the page's inline `!important` styles included. It applies inside shadow roots too, and a page's `style-src` policy does not govern it.
public struct EngineUserStyleSheet: Hashable, Sendable {
    public var source: String

    public init(source: String) {
        self.source = source
    }
}

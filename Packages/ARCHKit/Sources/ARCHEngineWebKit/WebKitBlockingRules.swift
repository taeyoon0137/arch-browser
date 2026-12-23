// Blocking rules on WebKit: a content rule list on the web contents' content controller blocks the requests its rules match, navigations and subresources included. A web contents a page opens shares its opener's controller, and so its rules.
import ARCHEngine
import WebKit

extension WebKitWebContents {
    /// Compiles the rules in a store of their own in the temporary folder and puts them on the content controller in place of those set before.
    public func setBlockingRules(_ encodedRules: String?, completion: @escaping (Bool) -> Void) {
        guard let controller = webView.configuration.userContentController as? WebKitUserContentController else { return completion(false) }
        controller.blockingRulesGeneration += 1
        let generation = controller.blockingRulesGeneration
        if let previous = controller.blockingRules {
            controller.remove(previous)
            controller.blockingRules = nil
            WebKitBlockingRules.store?.removeContentRuleList(forIdentifier: previous.identifier) { _ in }
        }
        guard let encodedRules else { return completion(true) }
        guard let store = WebKitBlockingRules.store else { return completion(false) }
        store.compileContentRuleList(forIdentifier: "ARCHBlockingRules.\(UUID().uuidString)", encodedContentRuleList: encodedRules) { [weak controller] list, _ in
            DispatchQueue.main.async {
                // A later call replaced these rules while they compiled.
                guard let controller, let list, controller.blockingRulesGeneration == generation else {
                    if let list { store.removeContentRuleList(forIdentifier: list.identifier) { _ in } }
                    return completion(false)
                }
                controller.add(list)
                controller.blockingRules = list
                completion(true)
            }
        }
    }
}

enum WebKitBlockingRules {
    /// A store apart from the default one, in the temporary folder. Rules still set when Arch quit stay there under random names that nothing reads again, so its first use in a launch deletes them.
    static let store: WKContentRuleListStore? = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ARCHBlockingRules", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for rules in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: rules)
        }
        return WKContentRuleListStore(url: folder)
    }()
}

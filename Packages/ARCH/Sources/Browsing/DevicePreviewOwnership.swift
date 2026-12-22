// Each tab's developer tools own their own device preview settings, so one tab's preview never affects another's.
import ARCHEngine
import Foundation

extension DeviceSimulationSettings {
    /// Settings by tools identity. Keys are weak so closed tabs release them; values are strong. The settings hold their tools only weakly (`follow(_:)`), so no entry keeps its own key alive.
    private static let ownedByTools = NSMapTable<AnyObject, DeviceSimulationSettings>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: [.strongMemory, .objectPersonality])

    /// Settings for when no tools exist, as the Developer menu shows them. Nothing follows them, so the preview stays off.
    private static let withoutTools = makeForTools()

    /// The settings the tools own, made on first request with the preview off; other values start as the user last chose them. With no tools, the same disabled settings come back. Call it on the main thread.
    public static func forTools(_ tools: (any EngineDevTools)?) -> DeviceSimulationSettings {
        guard let tools else { return withoutTools }
        if let owned = ownedByTools.object(forKey: tools) { return owned }
        let settings = makeForTools()
        ownedByTools.setObject(settings, forKey: tools)
        return settings
    }

    /// New settings for one tools object.
    private static func makeForTools() -> DeviceSimulationSettings {
        DeviceSimulationSettings(defaults: .standard, templates: DeviceTemplates.builtIn, styles: DeviceBrowserStyles.builtIn)
    }
}

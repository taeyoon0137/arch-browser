// The plugin tools' browser side (docs/agents.md, Tools ▸ Plugins from agents): an agent's change runs the manager call that Settings ▸ Extensions or the site settings popover runs for the user, so that the switch and the removal also revoke the plugin's agent grant, as they do there.
import Agent
import ARCHEngine
import Combine
import Extensions
import Foundation
import Plugins

extension BrowserAgentHost: AgentPluginHost {
    public func installedPlugins(inPersona personaID: UUID) -> [AgentPluginInfo] {
        guard hasPlugins(personaID) else { return [] }
        let plugins = session.plugins(in: personaID)
        // A pair lists once, at the place of its lead version, as Settings ▸ Extensions lists it.
        return plugins.plugins.filter { plugins.leadVersion(of: $0.id)?.id == $0.id }.map { plugin in
            let settings = plugin.manifest.contributions.settings.map { setting -> AgentPluginSettingInfo in
                let (kind, choices): (String, [String]) = switch setting.kind {
                case .toggle: ("toggle", [])
                case .text: ("text", [])
                case .number: ("number", [])
                case let .choice(_, options): ("choice", options)
                case .secret: ("secret", [])
                }
                return AgentPluginSettingInfo(key: setting.key, title: setting.title, kind: kind, value: plugins.value(of: setting, for: plugin.id).flatMap(Self.text(of:)), choices: choices)
            }
            let webStoreID: String? = if case let .webStore(id) = plugin.origin { id } else { nil }
            return AgentPluginInfo(id: plugin.id.rawValue, name: plugin.manifest.name,
                                   kind: plugin.kind == .webExtension ? "extension" : plugin.kind.rawValue, version: plugin.manifest.version,
                                   isEnabled: versions(of: plugin, in: plugins).contains(where: \.isEnabled), isRemovable: plugin.origin != .bundled,
                                   allowsPrivateWindows: plugins.privateWindowPlugins.contains(plugin.id),
                                   privateWindowEngines: Self.privateWindowEngines(of: plugin.kind, runningOn: versions(of: plugin, in: plugins).reduce(into: Set<EngineKind>()) { $0.formUnion($1.engines) },
                                                                                   answeredBy: versions(of: plugin, in: plugins).reduce(into: Set<EngineKind>()) { $0.formUnion($1.engineChecks.keys) },
                                                                                   runtimes: Set(session.extensionRuntimeVersions.keys),
                                                                                   refusedOnChromium: versions(of: plugin, in: plugins).filter { $0.engines.contains(.chromium) }.allSatisfy(\.manifest.refusesPrivateWindows)),
                                   permissions: plugin.grant.permissions.map(\.rawValue).sorted(), sites: plugin.grant.sites.map(\.description),
                                   siteAccess: plugin.grant.siteAccess == .whenInvoked ? "whenInvoked" : "listedSites", webStoreID: webStoreID, settings: settings,
                                   problem: plugin.failure ?? plugin.unavailability)
        }
    }

    /// The engines whose private tabs run the plugin once it is allowed there: both for Arch's own plugins, which run in Arch's runtime, and for a web extension the engines it runs on whose in-memory profile runs extensions. None for a web extension when no engine on this Mac whose in-memory profile runs extensions runs web extensions at all (`runtimes`, the engines with an extension runtime, without WebKit's before macOS 15.4 or when its application did not start), since none will ever answer. Nil for a web extension while such an engine runs but none has answered whether it runs the package (`answered`, the versions' `engineChecks` keys), since its engines are not known yet, as Settings shows no engine note then. Chromium is left out when `refusedOnChromium`, as for an extension whose manifest sets `incognito` to `not_allowed` (`PluginManifest.refusesPrivateWindows`), which Chromium does not run off the record.
    static func privateWindowEngines(of kind: PluginKind, runningOn engines: Set<EngineKind>, answeredBy answered: Set<EngineKind>, runtimes: Set<EngineKind>, refusedOnChromium: Bool = false) -> [String]? {
        guard kind == .webExtension else { return EngineKind.allCases.map(\.rawValue) }
        let privateRuntimes = runtimes.intersection(BrowserSession.privateExtensionEngineKinds)
        guard !privateRuntimes.isEmpty else { return [] }
        guard !answered.isDisjoint(with: privateRuntimes) else { return nil }
        var running = engines.intersection(privateRuntimes)
        if refusedOnChromium { running.remove(.chromium) }
        return EngineKind.allCases.filter(running.contains).map(\.rawValue)
    }

    public func setPluginEnabled(_ id: String, _ isEnabled: Bool, inPersona personaID: UUID) -> Result<Void, AgentPluginRefusal> {
        guard let (plugins, plugin) = installed(id, in: personaID) else { return .failure(AgentPluginRefusal("The plugin is not installed.")) }
        plugins.setEnabled(isEnabled, for: plugin.id)
        return plugins.plugins.first { $0.id == plugin.id }?.isEnabled == isEnabled ? .success(()) : .failure(AgentPluginRefusal("The plugin's switch did not change."))
    }

    public func removePlugin(_ id: String, inPersona personaID: UUID) -> Result<Void, AgentPluginRefusal> {
        guard let (plugins, plugin) = installed(id, in: personaID) else { return .failure(AgentPluginRefusal("The plugin is not installed.")) }
        guard plugin.origin != .bundled else { return .failure(AgentPluginRefusal("Built-in plugins are not removed; turn it off instead.")) }
        // Every version, the one installed first last, as Remove in Settings ▸ Extensions does, so that a failure leaves the plugin in its place.
        let all = versions(of: plugin, in: plugins)
        do {
            for version in all.filter({ $0.id != plugin.id }) + [plugin] { try plugins.remove(version.id) }
        } catch {
            return .failure(AgentPluginRefusal(error.localizedDescription))
        }
        return .success(())
    }

    public func setPluginAllowsPrivateWindows(_ id: String, _ isAllowed: Bool, inPersona personaID: UUID) -> Result<Void, AgentPluginRefusal> {
        guard let (plugins, plugin) = installed(id, in: personaID) else { return .failure(AgentPluginRefusal("The plugin is not installed.")) }
        plugins.setAllowsPrivateWindows(isAllowed, for: plugin.id)
        return plugins.privateWindowPlugins.contains(plugin.id) == isAllowed ? .success(()) : .failure(AgentPluginRefusal("The setting did not change."))
    }

    public func revokePluginAccess(_ id: String, site: String?, permission: String?, inPersona personaID: UUID) -> Result<Void, AgentPluginRefusal> {
        guard let (plugins, plugin) = installed(id, in: personaID) else { return .failure(AgentPluginRefusal("The plugin is not installed.")) }
        if let site {
            guard let pattern = plugin.grant.sites.first(where: { $0.description == site }) else {
                return .failure(AgentPluginRefusal("\(site) is not among the plugin's granted sites."))
            }
            plugins.revoke(pattern, from: plugin.id)
            let after = plugins.plugins.first { $0.id == plugin.id }?.grant.sites ?? []
            return after.contains(pattern) ? .failure(AgentPluginRefusal("The plugin's sites did not change: \(plugin.origin == .bundled ? "a built-in plugin keeps its grant" : "Arch could not save the change").")) : .success(())
        } else if let permission {
            guard let granted = plugin.grant.permissions.first(where: { $0.rawValue == permission }) else {
                return .failure(AgentPluginRefusal("\(permission) is not among the plugin's granted permissions."))
            }
            plugins.revoke(granted, from: plugin.id)
            let after = plugins.plugins.first { $0.id == plugin.id }?.grant.permissions ?? []
            return after.contains(granted) ? .failure(AgentPluginRefusal("The plugin's permissions did not change: \(plugin.origin == .bundled ? "a built-in plugin keeps its grant" : "Arch could not save the change").")) : .success(())
        }
        return .failure(AgentPluginRefusal("Name a site or a permission to take."))
    }

    public func allowExtensionOnSite(_ id: String, tab tabID: UUID) -> Result<Void, AgentPluginRefusal> {
        guard let (runtime, tab, plugin) = extensionOnTab(id, tabID) else { return .failure(AgentPluginRefusal("No web extension of that id runs on the tab's engine.")) }
        return runtime.grantSiteAccess(of: plugin, for: tab.webContents) ? .success(()) : .failure(AgentPluginRefusal("The tab's engine runs no version of the extension."))
    }

    public func runExtensionAction(_ id: String, tab tabID: UUID) -> Result<Void, AgentPluginRefusal> {
        guard let (runtime, tab, plugin) = extensionOnTab(id, tabID) else { return .failure(AgentPluginRefusal("No web extension of that id runs on the tab's engine.")) }
        return runtime.performAgentAction(of: plugin, for: tab.webContents) ? .success(()) : .failure(AgentPluginRefusal("The extension has no action on this tab's engine."))
    }

    /// The action's popup goes to the owner, hosted out of sight, when the engine gives access to its page, also when it opens after the call stopped waiting, within `AgentExtensionPopups.expectationSeconds`, which the owner then hears of as an event of the tab. On Chromium the popup shows for the user.
    public func runExtensionAction(_ id: String, tab tabID: UUID, for ownerID: UUID) async -> Result<AgentExtensionActionPopup, AgentPluginRefusal> {
        guard let (runtime, tab, plugin) = extensionOnTab(id, tabID) else { return .failure(AgentPluginRefusal("No web extension of that id runs on the tab's engine.")) }
        let manager = session.plugins(in: tab.privateSessionID ?? tab.personaID)
        let installed = manager.plugins.first { $0.id == plugin }
        let versions = Set([plugin] + (installed?.counterpart.map { [$0] } ?? []))
        let isEnabled = manager.$plugins.map { $0.contains { versions.contains($0.id) && $0.isEnabled } }.eraseToAnyPublisher()
        let popups = session.agentExtensionPopups
        popups.popupOpenedLate = { [weak self] popup in self?.agentTabDidReport?(popup.ownerID, popup.tab.id, .extensionPopupOpened(popup: popup.id)) }
        popups.popupClosed = { [weak self] popup, reason in self?.agentTabDidReport?(popup.ownerID, popup.tab.id, .extensionPopupClosed(popup: popup.id, reason: reason)) }
        let expectation = popups.expect(ownerID: ownerID, tab: tab, plugins: versions, name: installed?.manifest.name ?? "", isEnabled: isEnabled)
        guard runtime.performAgentAction(of: plugin, for: tab.webContents) else {
            popups.cancelExpectation(expectation)
            return .failure(AgentPluginRefusal("The extension has no action on this tab's engine."))
        }
        if let popup = await popups.waitForPopup(expectation) { return .success(.opened(AgentExtensionPopups.info(of: popup))) }
        guard tab.engineKind == .webKit, popups.isExpecting(expectation) else {
            popups.cancelExpectation(expectation)
            return .success(.forTheUser)
        }
        return .success(.mayFollow(seconds: AgentExtensionPopups.expectationSeconds))
    }

    public func extensionPopupSources(of ownerID: UUID) -> [(popup: UUID, tab: UUID)] {
        session.agentExtensionPopups.popups(of: ownerID).map { ($0.id, $0.tab.id) }
    }

    public func endExtensionPopups(of ownerID: UUID) {
        session.agentExtensionPopups.end(owner: ownerID)
    }

    public func setPluginSetting(_ id: String, key: String, value: String?, inPersona personaID: UUID) async -> Result<Void, AgentPluginRefusal> {
        guard let (plugins, plugin) = installed(id, in: personaID) else { return .failure(AgentPluginRefusal("The plugin is not installed.")) }
        guard let setting = plugin.manifest.contributions.settings.first(where: { $0.key == key }) else {
            return .failure(AgentPluginRefusal("The plugin has no setting \(key)."))
        }
        do {
            if setting.kind == .secret {
                try await plugins.setSecret(value, of: setting, for: plugin.id)
                return .success(())
            }
            guard let value else {
                try plugins.setValue(nil, of: setting, for: plugin.id)
                return .success(())
            }
            let parsed: PluginValue
            switch setting.kind {
            case .toggle:
                guard let flag = Bool(value.lowercased()) else { return .failure(AgentPluginRefusal("\(key) takes true or false.")) }
                parsed = .bool(flag)
            case let .number(_, range):
                guard let number = Double(value), range.map({ $0.contains(number) }) ?? true else {
                    return .failure(AgentPluginRefusal("\(key) takes a number\(range.map { " from \($0.lowerBound) to \($0.upperBound)" } ?? "")."))
                }
                parsed = .number(number)
            case let .choice(_, options):
                guard options.contains(value) else { return .failure(AgentPluginRefusal("\(key) takes one of \(options.joined(separator: ", ")).")) }
                parsed = .string(value)
            case .text, .secret:
                parsed = .string(value)
            }
            try plugins.setValue(parsed, of: setting, for: plugin.id)
            return .success(())
        } catch {
            return .failure(AgentPluginRefusal(error.localizedDescription))
        }
    }

    public func pluginOwnerID(ofTab tabID: UUID) -> UUID? {
        openTab(tabID).map { $0.privateSessionID ?? $0.personaID }
    }

    public func installFromWebStore(_ extensionID: String, inPersona personaID: UUID) async -> Result<AgentInstalledPlugin, AgentPluginRefusal> {
        guard hasPlugins(personaID) else { return .failure(AgentPluginRefusal("The Persona is gone.")) }
        let plugins = session.plugins(in: personaID)
        do {
            // Staging checks the store's signature and the identifier as the store sheet's does; the grant is the one its review offers at first.
            let package = try await session.webStore.stage(WebStore.extensionID(from: extensionID) ?? extensionID, in: plugins)
            let installed = package.updates.flatMap { id in plugins.plugins.first { $0.id == id } }
            let grant = installed.map { PluginGrant(updating: $0, to: package.manifest) } ?? PluginGrant(offeredBy: package.manifest, kind: package.kind)
            let id: PluginID
            do {
                id = try plugins.install(package, grant: grant, isEnabled: true)
            } catch {
                plugins.discard(package)
                throw error
            }
            return .success(AgentInstalledPlugin(id: id.rawValue, name: plugins.plugins.first { $0.id == id }?.manifest.name ?? id.rawValue,
                                                 usesAgentTools: grant.permissions.contains(.agentBrowse)))
        } catch {
            return .failure(AgentPluginRefusal((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
        }
    }

    // MARK: Helpers

    /// The Persona's manager and the plugin with the id, or the lead version of a pair the id names.
    private func installed(_ id: String, in personaID: UUID) -> (PluginManager, InstalledPlugin)? {
        guard hasPlugins(personaID) else { return nil }
        let plugins = session.plugins(in: personaID)
        guard let plugin = plugins.plugins.first(where: { $0.id.rawValue == id }).flatMap({ plugins.leadVersion(of: $0.id) }) else { return nil }
        return (plugins, plugin)
    }

    /// The pair's versions, or the plugin alone.
    private func versions(of plugin: InstalledPlugin, in plugins: PluginManager) -> [InstalledPlugin] {
        guard let counterpart = plugin.counterpart.flatMap({ id in plugins.plugins.first { $0.id == id } }) else { return [plugin] }
        return [plugin, counterpart]
    }

    /// Whether the ID names a Persona or an open private window's session, whose copy of its Persona's plugins its tabs run.
    private func hasPlugins(_ id: UUID) -> Bool {
        session.personas.contains { $0.id == id } || session.hasPrivateSession(id)
    }

    /// An open tab: a space's, a favorite's, a small window's, or a private window's.
    private func openTab(_ tabID: UUID) -> Tab? {
        session.allTabs.first { $0.id == tabID } ?? session.windows.lazy.flatMap(\.privateTabs).first { $0.id == tabID }
    }

    /// The web extension runtime of the tab's Persona, or of its private window's session for a private tab, the tab, and the extension's plugin ID.
    private func extensionOnTab(_ id: String, _ tabID: UUID) -> (WebExtensionRuntime, Tab, PluginID)? {
        guard let tab = openTab(tabID) else { return nil }
        let owner = tab.privateSessionID ?? tab.personaID
        guard let runtime = session.webExtensions(in: owner),
              let plugin = session.plugins(in: owner).plugins.first(where: { $0.id.rawValue == id && $0.kind == .webExtension }) else { return nil }
        return (runtime, tab, plugin.id)
    }

    private static func text(of value: PluginValue) -> String? {
        switch value {
        case .null: return nil
        case let .bool(flag): return flag ? "true" : "false"
        case let .number(number): return number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
        case let .string(text): return text
        case .array, .object: return nil
        }
    }
}

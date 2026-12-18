// The extensions installed in a Chromium-format profile. The profile records each under `extensions.settings`, keyed by identifier, in `Secure Preferences`, or in `Preferences` in profiles that keep no protected copy; an entry holds the install `location` (Chromium's `ManifestLocation` number), `from_webstore`, `was_installed_by_default`, `was_installed_by_oem`, `disable_reasons` (a list of reasons, or one bit mask in older profiles), `path`, and a copy of the extension's `manifest`, whose `update_url` names the store that updates it. A name of the form `__MSG_<key>__` is looked up in the extension folder's `_locales/<locale>/messages.json`, with the key in any case, as Chromium does.
import Extensions
import Foundation

/// An extension that the user installed in a Chromium-format profile.
struct ChromiumExtension: Equatable {
    /// The extension's identifier, 32 letters from `a` to `p`.
    let id: String
    let name: String
    /// Whether the extension came from the Web Store, which Arch can install it from; one from another store or loaded from a folder cannot.
    let isFromWebStore: Bool
}

extension ChromiumExtension {
    /// The install locations of extensions the user installed: from a store or a package (`kInternal`), placed by another app (`kExternalPref`, `kExternalRegistry`, `kExternalPrefDownload`), or loaded from a folder (`kUnpacked`). Components, policy installs, and command-line loads are left out.
    static let userLocations: Set<Int> = [1, 2, 3, 4, 6]
    /// `DISABLE_EXTERNAL_EXTENSION`: another app placed the extension and the user never turned it on.
    static let externalExtensionReason = 1 << 13

    /// The user-installed extensions that the profile at `folder` lists, by name and then identifier, or nil when it lists none. Built-in, default, and manufacturer extensions, policy installs, apps, themes, extensions another app placed that the user never turned on, and entries without a manifest are left out; a turned-off extension the user installed stays. `Secure Preferences` wins over `Preferences` for an identifier both list. The user's preferred languages order the locales tried for a localized name, before the extension's default locale. Throws `ImportError.blockedByPrivacy` or `.notPermitted` for a file macOS or its permissions keep closed, and `ImportError.unreadableFile` for one that does not parse.
    static func extensions(inProfile folder: URL) throws -> [ChromiumExtension]? {
        let languages: [String] = Locale.preferredLanguages
        var settings: [String: Any] = [:]
        for name in ["Preferences", "Secure Preferences"] {
            let listed = try FileAccess.parse(folder.appendingPathComponent(name)) { data -> [String: Any]? in
                guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
                return ((root["extensions"] as? [String: Any])?["settings"] as? [String: Any]) ?? [:]
            }
            settings.merge(listed ?? [:]) { $1 }
        }
        let found = settings.compactMap { id, entry in
            (entry as? [String: Any]).flatMap { extensionEntry(id: id, entry: $0, profile: folder, languages: languages) }
        }
        guard !found.isEmpty else { return nil }
        return found.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// The extension that one `extensions.settings` entry describes, or nil when the user did not install it or it is not an extension.
    static func extensionEntry(id: String, entry: [String: Any], profile: URL, languages: [String]) -> ChromiumExtension? {
        guard let manifest = entry["manifest"] as? [String: Any], let location = entry["location"] as? Int, userLocations.contains(location),
              entry["was_installed_by_default"] as? Bool != true, entry["was_installed_by_oem"] as? Bool != true,
              manifest["app"] == nil, manifest["theme"] == nil,
              !disableReasons(entry["disable_reasons"]).contains(externalExtensionReason) else { return nil }
        let isFromWebStore: Bool
        if let updateURL = manifest["update_url"] as? String {
            isFromWebStore = WebStore.isUpdateURL(updateURL)
        } else {
            isFromWebStore = location != 4 && entry["from_webstore"] as? Bool == true
        }
        let listedName = (manifest["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = messageKey(in: listedName).flatMap { key in
            localizedName(key: key, folder: extensionFolder(entry["path"] as? String, profile: profile), defaultLocale: manifest["default_locale"] as? String, languages: languages)
        } ?? listedName
        return ChromiumExtension(id: id, name: name.isEmpty || messageKey(in: name) != nil ? id : name, isFromWebStore: isFromWebStore)
    }

    /// The reasons a `disable_reasons` value holds: each number of a list, or each bit of an older single mask.
    static func disableReasons(_ value: Any?) -> Set<Int> {
        if let list = value as? [Int] { return Set(list) }
        guard let mask = value as? Int else { return [] }
        return Set((0..<63).map { 1 << $0 }.filter { mask & $0 != 0 })
    }

    /// The message key in a `__MSG_<key>__` name, or nil for a plain name.
    static func messageKey(in name: String) -> String? {
        guard name.hasPrefix("__MSG_"), name.hasSuffix("__"), name.count > 8 else { return nil }
        return String(name.dropFirst(6).dropLast(2))
    }

    /// The extension's folder: `path` below the profile's `Extensions` folder, or `path` itself when it is absolute.
    static func extensionFolder(_ path: String?, profile: URL) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true) }
        return profile.appendingPathComponent("Extensions", isDirectory: true).appendingPathComponent(path, isDirectory: true)
    }

    /// The message `key` from the first of the extension's locales that has it: each of `languages` as written and then without its region, with `-` as `_`, then `defaultLocale`. Nil when no locale file has it.
    static func localizedName(key: String, folder: URL?, defaultLocale: String?, languages: [String]) -> String? {
        guard let folder else { return nil }
        var locales: [String] = []
        for language in languages {
            let locale = language.replacingOccurrences(of: "-", with: "_")
            locales.append(locale)
            if let base = locale.split(separator: "_").first { locales.append(String(base)) }
        }
        if let defaultLocale { locales.append(defaultLocale) }
        var tried = Set<String>()
        for locale in locales where tried.insert(locale).inserted {
            let file = folder.appendingPathComponent("_locales", isDirectory: true).appendingPathComponent(locale, isDirectory: true).appendingPathComponent("messages.json")
            // Some extensions write the file with a byte order mark.
            guard var data = try? Data(contentsOf: file) else { continue }
            if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = data.dropFirst(3) }
            guard let messages = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let entry = messages[key] ?? messages.first { $0.key.lowercased() == key.lowercased() }?.value
            let message = (entry as? [String: Any])?["message"] as? String
            if let message = message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty { return message }
        }
        return nil
    }
}

// Compact model labels and provider marks for the agent panel (docs/agents.md).
import AI
import AppKit
import SwiftUI

enum AgentModelPresentation {
    /// Known families get a readable name; an unrecognized identifier stays intact.
    static func modelName(_ id: String) -> String {
        guard !id.isEmpty, id.lowercased() != "default" else { return localized("Default") }
        let contextRange = id.range(of: #"\[[0-9]+[kKmM]\]$"#, options: .regularExpression)
        let base = contextRange.map { String(id[..<$0.lowerBound]) } ?? id
        let context = contextRange.map { " " + id[$0].uppercased() } ?? ""
        let lower = base.lowercased()
        let pieces = lower.split(separator: "-").map(String.init)
        let families = ["luna", "sol", "astra", "terra", "fable", "mythos", "opus", "sonnet", "haiku"]
        if pieces.count == 3, pieces[0] == "gpt", isVersion(pieces[1]), families.contains(pieces[2]) {
            return "\(pieces[2].capitalized) \(pieces[1])\(context)"
        }
        if pieces.count == 2, pieces[0] == "gpt", isVersion(pieces[1]) { return "GPT-\(pieces[1])\(context)" }
        let parts = pieces.first == "claude" ? Array(pieces.dropFirst()) : pieces
        if let family = parts.first, families.contains(family) {
            if parts.count == 1 { return family.capitalized + context }
            let version = parts.dropFirst().joined(separator: ".")
            if isVersion(version), !parts.dropFirst().contains(where: { $0.count == 8 && $0.allSatisfy(\.isNumber) }) {
                return "\(family.capitalized) \(version)\(context)"
            }
        }
        return id
    }

    static func effortName(_ effort: String?) -> String {
        switch effort?.lowercased() {
        case nil, "", "default": return localized("Default")
        case "none": return localized("None")
        case "minimal": return localized("Minimal")
        case "low": return localized("Low")
        case "medium": return localized("Medium")
        case "high": return localized("High")
        case "xhigh": return localized("Extra High")
        case "max": return localized("Max")
        default: return effort.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? localized("Default")
        }
    }

    private static func isVersion(_ value: String) -> Bool {
        value.range(of: #"^[0-9]+(?:\.[0-9]+)*$"#, options: .regularExpression) != nil
    }

    enum ProviderBrand: Equatable { case openAI, anthropic, other }

    /// The connection identifies its provider; model names and user-written labels do not.
    static func providerBrand(for provider: AIProviderConfiguration?) -> ProviderBrand {
        switch provider?.kind {
        case .commandLine(let tool):
            switch tool.agent {
            case .codex: return .openAI
            case .claudeCode: return .anthropic
            case nil: return .other
            }
        case .http(let http):
            switch http.baseURL.host?.lowercased() {
            case "api.openai.com": return .openAI
            case "api.anthropic.com": return .anthropic
            default: return .other
            }
        case nil: return .other
        }
    }

    /// The provider's own Mac apps, by bundle identifier, in the order their icons are preferred; the identifiers were read from the apps' `Info.plist`.
    static func appBundleIdentifiers(for brand: ProviderBrand) -> [String] {
        switch brand {
        case .anthropic: return ["com.anthropic.claudefordesktop"]
        case .openAI: return ["com.openai.chat", "com.openai.codex"]
        case .other: return []
        }
    }

    /// The icon of the provider's own app where one is installed, through the public workspace calls, so a notice shows the icon the user knows without Arch shipping it.
    @MainActor
    static func installedAppIcon(for brand: ProviderBrand) -> NSImage? {
        for identifier in appBundleIdentifiers(for: brand) {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) { return NSWorkspace.shared.icon(forFile: url.path) }
        }
        return nil
    }

    /// The provider's original artwork in its own colors, not as a template.
    @MainActor
    static func artwork(for brand: ProviderBrand) -> NSImage? {
        guard let image = logo(for: brand)?.copy() as? NSImage else { return nil }
        image.isTemplate = false
        return image
    }

    @MainActor
    static func logo(for brand: ProviderBrand) -> NSImage? {
        let resource: String
        switch brand {
        case .openAI:
            // Original artwork and clear space from https://cdn.openai.com/brand/OpenAI-Logos-2025.zip.
            resource = "OpenAI-black-monoblossom"
        case .anthropic:
            // Original path from https://platform.claude.com/docs/en/manage-claude/oauth-apps/linked-billing/link-button.
            resource = "Claude"
        case .other: return nil
        }
        guard let url = Bundle.module.url(forResource: resource, withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        // Native menus use the NSImage's size, not the enclosing SwiftUI frame. Both marks have about 12.7pt of ink.
        image.size = NSSize(width: 19, height: 19)
        image.isTemplate = true
        return image
    }
}

/// Original provider artwork, or the agents mark (sparkles) when none is bundled, so every place that marks a provider uses the same fallback. `Browsing`'s agents indicator shows it too.
public struct AgentProviderLogo: View {
    let provider: AIProviderConfiguration?

    public init(provider: AIProviderConfiguration?) {
        self.provider = provider
    }

    /// Whether the provider has a mark of its own, rather than the agents mark.
    public static func hasMark(_ provider: AIProviderConfiguration?) -> Bool {
        AgentModelPresentation.logo(for: AgentModelPresentation.providerBrand(for: provider)) != nil
    }

    /// One provider for each mark the providers show, in their order: connections of one brand share a mark, and so do those without one.
    public static func distinctMarks(_ providers: [AIProviderConfiguration?]) -> [AIProviderConfiguration?] {
        var brands: [AgentModelPresentation.ProviderBrand] = []
        var result: [AIProviderConfiguration?] = []
        for provider in providers {
            let brand = AgentModelPresentation.providerBrand(for: provider)
            guard !brands.contains(brand) else { continue }
            brands.append(brand)
            result.append(provider)
        }
        return result
    }

    public var body: some View {
        Group {
            if let logo = AgentModelPresentation.logo(for: AgentModelPresentation.providerBrand(for: provider)) {
                Image(nsImage: logo).renderingMode(.template).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "sparkles").font(.system(size: 13, weight: .medium))
            }
        }
        .foregroundStyle(.secondary)
        .frame(width: 19, height: 19)
        .accessibilityHidden(true)
    }
}

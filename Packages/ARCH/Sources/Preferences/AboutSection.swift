// Settings ▸ About Arch, below the sidebar's sections, which the app menu's About Arch opens: the app's version with Check for Updates, then Welcome to Arch again, the repository, and Licenses and Agreements (`LicensesPage`), then, under Build, Engines, and Installation, the build and commit, its engines' versions, when Arch was first opened on this Mac, and when this copy was installed.
import AI
import AppKit
import ARCHEngine
import Controls
import Onboarding
import SwiftUI

/// What Settings ▸ About Arch shows, read once when the section is made; every value comes from the bundle, the engines, or the file system, and a value Arch cannot read is left out.
struct AboutFacts: Equatable {
    var version: String
    var build: String?
    var commit: String?
    /// Chromium's version, CEF's, and the pinned release of Arch's engine, as "156.0.8078.129 (CEF 156.0.108, arch-8078-20)".
    var chromium: String?
    /// The WebKit framework's bundle version, which macOS updates.
    var webKit: String?
    /// When Arch made its data folder, at its first launch on this Mac for this user.
    var firstOpened: Date?
    /// When this copy of the app was added to its folder; an update replaces the copy and so moves this date.
    var installed: Date?

    /// The value of CEF's `CEF_VERSION`, such as `156.0.108-arch-8078.3754+g41ab757+chromium-156.0.8078.129`, as Chromium's version and CEF's, with the release the bundle names.
    static func chromiumLine(cefVersion: String?, release: String?) -> String? {
        guard let cefVersion, !cefVersion.isEmpty else { return nil }
        let chromium = cefVersion.range(of: "+chromium-").map { String(cefVersion[$0.upperBound...]) }
        let cef = String(cefVersion.prefix { $0 != "-" && $0 != "+" })
        let details = ["CEF " + cef, release].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        guard let chromium, !chromium.isEmpty else { return cefVersion }
        return "\(chromium) (\(details))"
    }

    static func current() -> AboutFacts {
        let bundle: Bundle = Bundle.main
        let registry: EngineRegistry = EngineRegistry.shared
        let info = bundle.infoDictionary ?? [:]
        func text(_ key: String) -> String? { (info[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("Arch", isDirectory: true)
        let isApp = bundle.bundleURL.pathExtension == "app"
        let added = isApp ? try? bundle.bundleURL.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey]) : nil
        return AboutFacts(
            version: text("CFBundleShortVersionString") ?? "",
            build: text("CFBundleVersion"),
            commit: text("ArchBuildCommit"),
            chromium: chromiumLine(cefVersion: registry.engine(for: .chromium)?.extensionRuntimeVersion, release: text("ArchEngineRelease")),
            webKit: registry.engine(for: .webKit)?.extensionRuntimeVersion,
            firstOpened: support.flatMap { try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate },
            installed: added?.addedToDirectoryDate ?? added?.creationDate)
    }
}

struct AboutSection: View {
    let updates: AppUpdateControls?
    /// Help ▸ Welcome to Arch, which the app shell sets.
    let showOnboarding: (() -> Void)?
    private let facts = AboutFacts.current()

    var body: some View {
        SettingsPage(title: localized("About Arch")) {
            SettingsGroup(localized("Arch")) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 64, height: 64)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Arch").font(.system(size: 17, weight: .bold))
                        if !facts.version.isEmpty {
                            Text(localized("Version \(facts.version)")).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    Spacer()
                    if let updates {
                        AboutUpdateButton(controls: updates)
                            .settingsAnchor("about.checkForUpdates")
                    }
                }
                .padding(.vertical, 4)
                .settingsAnchor("about.version")
            }
            SettingsGroup(localized("Resources")) {
                if let showOnboarding {
                    LabeledContent(localized("Welcome to Arch")) {
                        Button(localized("Show Again")) { showOnboarding() }
                    }
                    .settingsAnchor("about.welcome")
                }
                LabeledContent(localized("Source Code")) {
                    Button(OnboardingLinks.repository.host().map { $0 + OnboardingLinks.repository.path() } ?? OnboardingLinks.repository.absoluteString) {
                        NSWorkspace.shared.open(OnboardingLinks.repository)
                    }
                    .buttonStyle(.arch(.link, size: .small))
                }
                .settingsAnchor("about.sourceCode")
                SettingsNavigationRow(title: localized("Licenses and Agreements"), route: .licenses)
                    .settingsAnchor("about.licenses")
            }
            // The facts a report needs: build, commit, engines, and dates, as rows of their own group, with the note on the dates below it.
            SettingsGroup(localized("Build, Engines, and Installation"),
                          footer: facts.firstOpened != nil || facts.installed != nil ? localized("First opened is when Arch made its data folder on this Mac. This copy installed is when this copy of Arch was added to its folder, which an update moves.") : nil) {
                if let build = facts.build { row("about.build", localized("Build"), build) }
                if let commit = facts.commit { row("about.commit", localized("Commit"), commit) }
                if let chromium = facts.chromium { row("about.chromium", localized("Chromium Engine"), chromium) }
                if let webKit = facts.webKit { row("about.webKit", localized("WebKit Engine"), webKit) }
                if let date = facts.firstOpened { row("about.firstOpened", localized("First Opened on This Mac"), AppLocale.string(from: date, date: .long, time: .omitted)) }
                if let date = facts.installed { row("about.installed", localized("This Copy Installed"), AppLocale.string(from: date, date: .long, time: .omitted)) }
            }
        }
    }

    /// A label with a value the user can select and copy, as for a report.
    private func row(_ anchor: String, _ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(verbatim: value).textSelection(.enabled).monospacedDigit()
        }
        .settingsAnchor(anchor)
    }
}

/// Check for Updates, the pane's one prominent action, beside the version it would replace.
private struct AboutUpdateButton: View {
    @ObservedObject var controls: AppUpdateControls

    var body: some View {
        Button(localized("Check for Updates")) { controls.checkNow() }
            .buttonStyle(.arch(.prominent, size: .small))
            .disabled(!controls.canCheckNow)
    }
}

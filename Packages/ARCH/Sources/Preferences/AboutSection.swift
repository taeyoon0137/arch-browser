// Settings ▸ About Arch, the window's first section, which the app menu's About Arch opens: the app's version, build, and commit, its engines' versions, when Arch was first opened on this Mac and when this copy was installed, the repository, Welcome to Arch again, and Check for Updates.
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

    static func current(bundle: Bundle = .main, registry: EngineRegistry = .shared, fileManager: FileManager = .default) -> AboutFacts {
        let info = bundle.infoDictionary ?? [:]
        func text(_ key: String) -> String? { (info[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("Arch", isDirectory: true)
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
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 64, height: 64)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Arch").font(.title2.weight(.semibold))
                        if !facts.version.isEmpty {
                            Text(localized("Version \(facts.version)")).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            }
            Section {
                if let build = facts.build { row(localized("Build"), build) }
                if let commit = facts.commit { row(localized("Commit"), commit) }
                if let chromium = facts.chromium { row(localized("Chromium engine"), chromium) }
                if let webKit = facts.webKit { row(localized("WebKit engine"), webKit) }
            }
            if facts.firstOpened != nil || facts.installed != nil {
                Section {
                    if let date = facts.firstOpened { row(localized("First opened on this Mac"), AppLocale.string(from: date, date: .long, time: .omitted)) }
                    if let date = facts.installed { row(localized("This copy installed"), AppLocale.string(from: date, date: .long, time: .omitted)) }
                } footer: {
                    formFootnote(localized("First opened is when Arch made its data folder on this Mac. This copy installed is when this copy of Arch was added to its folder, which an update moves."))
                }
            }
            Section {
                LabeledContent(localized("Source code")) {
                    Button(OnboardingLinks.repository.host().map { $0 + OnboardingLinks.repository.path() } ?? OnboardingLinks.repository.absoluteString) {
                        NSWorkspace.shared.open(OnboardingLinks.repository)
                    }
                    .buttonStyle(.arch(.link, size: .small))
                }
                if let showOnboarding {
                    LabeledContent(localized("Welcome to Arch")) {
                        Button(localized("Show Again")) { showOnboarding() }
                    }
                }
                if let updates {
                    AboutUpdateRow(controls: updates)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: sectionWidth)
        .frame(maxHeight: 600)
    }

    /// A label with a value the user can select and copy, as for a report.
    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(verbatim: value).textSelection(.enabled).monospacedDigit()
        }
    }
}

/// Check Now, as Settings ▸ General ▸ Updates offers it, beside the version it would replace.
private struct AboutUpdateRow: View {
    @ObservedObject var controls: AppUpdateControls

    var body: some View {
        LabeledContent(localized("Updates")) {
            Button(localized("Check Now")) { controls.checkNow() }
                .disabled(!controls.canCheckNow)
        }
    }
}

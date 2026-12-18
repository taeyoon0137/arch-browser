// Create a Feature with AI in Settings ▸ Extensions: the user describes a feature, the composer has AI write a plugin for it, and the review sheet shows the plugin, from which the user can ask for changes, install it, or discard it. Nothing of the plugin runs before the user installs and enables it.
import AI
import Controls
import Plugins
import SwiftUI

/// The request field, or the review of the version AI wrote last. Each change replaces the version under review once AI has written it.
struct PluginComposerSheet: View {
    @ObservedObject var plugins: PluginManager
    /// The review's sentence that names the Persona the plugin installs in, with two or more Personas.
    private let personaSentence: String?
    @Environment(\.dismiss) private var dismiss
    @State private var composer: PluginComposer
    /// The version under review, staged until the user installs or discards it.
    @State private var draft: PluginPackage?
    /// Whether the review shows the draft, rather than the field for a change to it.
    @State private var isReviewing = false
    /// The request, or the change the user asks for.
    @State private var text = ""
    @FocusState private var isTextFocused: Bool
    @State private var writing: Task<Void, Never>?
    /// Why the last request failed.
    @State private var failure: Error?

    init(plugins: PluginManager, personaSentence: String?) {
        self.plugins = plugins
        self.personaSentence = personaSentence
        _composer = State(initialValue: PluginComposer(plugins: plugins, service: .shared))
    }

    var body: some View {
        Group {
            if isReviewing, let draft {
                PluginInstallSheet(plugins: plugins, start: .review(PluginReview(package: draft)), personaSentence: personaSentence) { isReviewing = false }
                    .id(draft.id)
            } else {
                requestForm
            }
        }
        // Closing the sheet any way, such as deleting its Persona, stops the request and discards the draft, which an install has already moved.
        .onDisappear {
            writing?.cancel()
            if let draft { plugins.discard(draft) }
        }
    }

    private var requestForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(draft.map { localized("Change \u{201C}\($0.manifest.name)\u{201D}") } ?? localized("Create a Feature with AI"))
                    .font(.system(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(draft == nil
                     ? localized("Describe the feature. AI writes a plugin, then you review its permissions and code before it runs.")
                     : localized("Describe what to change. AI writes the plugin again, and you review it before any of it runs."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField(draft == nil ? localized("Feature") : localized("Change"), text: $text, axis: .vertical)
                .lineLimit(4...10)
                .focused($isTextFocused)
                .archField(isFocused: isTextFocused)
                .accessibilityLabel(draft == nil ? localized("Feature") : localized("Change"))
                .disabled(writing != nil)
            if writing != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Writing the plugin\u{2026}", bundle: .module).foregroundStyle(.secondary)
                }
            } else if let failure {
                Text(AIService.shared.settings.message(for: failure))
                    .foregroundStyle(ArchColor.error)
                    .fixedSize(horizontal: false, vertical: true)
                if Self.isFixedInSettings(failure) {
                    Button(localized("Open AI Settings")) {
                        dismiss()
                        PreferencesWindowController.shared.showAISection()
                    }
                }
            }
            // Back to Review goes to another step rather than ending the sheet, so it leads, as Don’t Ask Again does in the install sheet's last step.
            HStack {
                if draft != nil {
                    Button(localized("Back to Review")) { isReviewing = true }
                        .disabled(writing != nil)
                }
                Spacer()
                Button(draft == nil ? localized("Cancel") : localized("Discard"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if writing != nil {
                    Button(localized("Stop")) { writing?.cancel() }
                } else {
                    Button(localized("Write Plugin"), action: write)
                        .buttonStyle(.arch(.prominent))
                        .keyboardShortcut(.defaultAction)
                        .disabled(request.isEmpty)
                }
            }
            .settingsSheetButtons()
        }
        .padding(20)
        .frame(width: ExtensionSheet.width)
        .interactiveDismissDisabled()
    }

    private var request: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Writes the plugin, or the change to the draft, and shows the new version's review. A stopped request leaves the field as it was.
    private func write() {
        let request = request
        failure = nil
        writing = Task {
            do {
                let package = try await composer.write(request)
                if let draft { plugins.discard(draft) }
                draft = package
                text = ""
                isReviewing = true
            } catch AIError.cancelled {
                // Stopped by the user.
            } catch {
                failure = error
            }
            writing = nil
        }
    }

    /// Whether Settings ▸ AI fixes the failure, as it does the AI interface's errors about models, keys, and limits.
    private static func isFixedInSettings(_ failure: Error) -> Bool {
        switch failure as? AIError {
        case .notConfigured?, .authentication?, .budgetReached?: return true
        default: return false
        }
    }
}

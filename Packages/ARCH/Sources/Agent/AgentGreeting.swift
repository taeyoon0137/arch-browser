// One short greeting for a new agent draft, using only the local date, time, and locale.
import AI
import Combine
import Foundation

@MainActor
public final class AgentGreeting: ObservableObject {
    public static let feature = AIFeature(id: AIFeatureID(rawValue: "agentGreeting"), name: localized("Agent Greeting"),
        summary: localized("Writes a short greeting from the date, time, and language, using a connected lightweight model."),
        trigger: .automatic, data: .textOnly, routing: .perRequest)

    @Published public private(set) var text: String
    private var hasLoaded = false

    public init(date: Date = Date(), calendar: Calendar = .current) {
        switch calendar.component(.hour, from: date) {
        case 5..<12: text = localized("Good morning")
        case 12..<18: text = localized("Good afternoon")
        case 18..<22: text = localized("Good evening")
        default: text = localized("Late night")
        }
    }

    /// The draft owns this object. Even a failed or cancelled request never restarts on a model change.
    public func loadOnce(client: any AIClient, selectedModel: AIModelRef?, providers: [AIProviderConfiguration],
                         fastModels: [AIModelRef], date: Date = Date(), locale: Locale = .current) async {
        guard !hasLoaded else { return }
        hasLoaded = true
        guard let model = Self.model(for: selectedModel, providers: providers, fastModels: fastModels), !Task.isCancelled else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE yyyy-MM-dd HH:mm"
        // The language Arch's own text is shown in, which the region alone does not say.
        let language = Bundle.module.preferredLocalizations.first ?? locale.language.languageCode?.identifier ?? "en"
        let languageName = Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
        let request = AIRequest(feature: Self.feature.id,
            instructions: """
                Write one short greeting for the top of a browser's new-task composer, written entirely in \(languageName).
                Make it specific to this exact moment: the weekday, the part of the day (early morning, lunch, late night), the season, or a holiday or notable date close to it. A reader should be able to tell roughly when it was written.
                Do not write generic lines that fit any time, such as "Hello", "How can I help you today?", or "Have a nice day".
                No emoji or symbols. At most 40 characters. Return only the greeting on one line, without quotes, markup, or claims about the user's activity.
                """,
            messages: [AIMessage(role: .user, parts: [.text("Local date and time: \(formatter.string(from: date))\nLanguage: \(language)\nLocale: \(locale.identifier)")])],
            maxOutputTokens: 64, route: .models([model]), recordsContent: false)
        var reply = ""
        do {
            for try await event in client.stream(request) {
                try Task.checkCancellation()
                if case .text(let part) = event { reply += part }
            }
            guard !Task.isCancelled, let greeting = Self.parse(reply) else { return }
            text = greeting
        } catch { }
    }

    /// Prefer a known lightweight model in the selected connection. Fast chooses among them or supplies a user-configured fallback.
    static func model(for selected: AIModelRef?, providers: [AIProviderConfiguration], fastModels: [AIModelRef]) -> AIModelRef? {
        guard let selected, let provider = providers.first(where: { $0.id == selected.provider }) else { return nil }
        let names = Set(provider.models.map(\.name))
        let fast = fastModels.first(where: { $0.provider == provider.id && !$0.model.isEmpty && names.contains($0.model) })
        let lightweight = provider.models.filter { weight($0.name) != nil }
        if let fast, lightweight.contains(where: { $0.name == fast.model }) { return fast }
        if let name = lightweight.min(by: { weight($0.name)! < weight($1.name)! })?.name {
            return AIModelRef(provider: provider.id, model: name)
        }
        // A connection without a known small model greets with the Fast route's model, or else the one the user chose.
        return fast ?? selected
    }

    /// How light a known small model is, lightest first; nil for any other model.
    private static func weight(_ model: String) -> Int? {
        let tokens = Set(model.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        return [["nano"], ["mini"], ["haiku", "luna"]].firstIndex { !tokens.isDisjoint(with: $0) }
    }

    static func parse(_ reply: String) -> String? {
        let value = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        // A reply with an emoji keeps the local greeting, as the panel's text never carries one.
        guard !value.isEmpty, value.count <= 80, !value.contains(where: \.isNewline),
              !value.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0xFF) }) else { return nil }
        return value
    }
}

// One short greeting for new agent drafts, using only the local date, time, and locale.
// One store for the whole app asks for it in the background about every 14 minutes and shows a received one for 15; a draft takes the greeting the store holds when it is first shown and keeps it.
import AI
import AppKit
import Combine
import Foundation

@MainActor
public final class AgentGreeting {
    public static let feature = AIFeature(id: AIFeatureID(rawValue: "agentGreeting"), name: localized("Agent Greeting"),
        summary: localized("Writes a short greeting from the date, time, and language, using a connected lightweight model."),
        trigger: .automatic, data: .textOnly, routing: .perRequest)

    public static let shared = AgentGreeting()
    /// How long a greeting may be shown, counted from the start of the request that wrote it, the moment its text describes; a slow reply only shortens it.
    static let lifetime: TimeInterval = 15 * 60
    /// How long after a request the next one starts: a little under the lifetime, so that in steady use a new greeting arrives before the shown one expires, despite timer tolerance and reply time.
    static let refreshInterval: TimeInterval = 14 * 60

    /// Where a request's client, switch, and models come from.
    struct Source {
        var client: () -> (any AIClient)?
        var isEnabled: () -> Bool
        var selectedModel: () -> AIModelRef?
        var providers: () -> [AIProviderConfiguration]
        var fastModels: () -> [AIModelRef]
    }

    private let clock: () -> Date
    private var source: Source?
    /// The last greeting received and when its request started.
    private(set) var latest: (text: String, date: Date)?
    /// When the last request started, which spaces requests apart whether it succeeded or failed.
    private var lastAttempt: Date?
    /// The one request in flight.
    private(set) var inFlight: Task<Void, Never>?
    /// When the one-shot timer set at the last request fires.
    private(set) var nextRefresh: Date?
    private(set) var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var settingsChange: AnyCancellable?
    private var timer: Timer?
    /// Sets the one-shot timer; nil uses a run-loop timer.
    typealias Schedule = (Date, @escaping @MainActor () -> Void) -> Void
    private let schedule: Schedule?

    init(clock: @escaping () -> Date = Date.init, schedule: Schedule? = nil) {
        self.clock = clock
        self.schedule = schedule
    }

    /// Starts the background refresh once the app has its agent service: a request now if a model is ready, then 14 minutes after each request, and on waking from sleep, on activation, or on a change to the AI settings once the last request is 14 minutes old.
    public func start(service: AgentService) {
        guard source == nil else { return }
        AIService.shared.register(Self.feature)
        let settings = AIService.shared.settings
        start(source: Source(client: { service.dependencies.titleClient },
                             isEnabled: { settings.route(for: Self.feature.id).isEnabled },
                             selectedModel: { service.newSessionModel ?? service.agentModels().first },
                             providers: { settings.providers },
                             fastModels: { settings.route(for: .tier(.fast)).models }),
              settingsChanges: settings.objectWillChange.map { _ in }.eraseToAnyPublisher(),
              workspace: NSWorkspace.shared.notificationCenter, app: .default)
    }

    /// Starts once; a later call changes nothing.
    func start(source: Source, settingsChanges: AnyPublisher<Void, Never>, workspace: NotificationCenter, app: NotificationCenter) {
        guard self.source == nil else { return }
        self.source = source
        // A model that appears later, such as a command-line catalog read after launch, starts the first request. Settings announce a change before making it, so the check runs on the next pass.
        settingsChange = settingsChanges.receive(on: DispatchQueue.main).sink { [weak self] in
            MainActor.assumeIsolated { _ = self?.refreshIfDue() }
        }
        // The timer may be held back while the Mac sleeps or the app is suspended.
        for (center, name) in [(workspace, NSWorkspace.didWakeNotification), (app, NSApplication.didBecomeActiveNotification)] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.refreshIfDue() }
            }
            observers.append((center, token))
        }
        refreshIfDue()
    }

    /// The greeting a draft opening now shows and keeps: the received one while it is under 15 minutes old, or else the local one for the time of day while a request starts if one is due.
    public func textForNewDraft(calendar: Calendar = .current) -> String {
        let now = clock()
        if let latest, case let age = now.timeIntervalSince(latest.date), age >= 0, age < Self.lifetime { return latest.text }
        refreshIfDue()
        return Self.localText(at: now, calendar: calendar)
    }

    /// The local greeting for the time of day.
    static func localText(at date: Date, calendar: Calendar) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<12: localized("Good morning")
        case 12..<18: localized("Good afternoon")
        case 18..<22: localized("Good evening")
        default: localized("Late night")
        }
    }

    /// Starts one request when none is in flight, the last request is at least 14 minutes old, the feature is on, and a model is ready, and sets the timer for the next. A failure keeps the previous greeting.
    @discardableResult
    func refreshIfDue(locale: Locale = .current) -> Task<Void, Never>? {
        let now = clock()
        guard inFlight == nil, let source else { return nil }
        if let lastAttempt, case let elapsed = now.timeIntervalSince(lastAttempt), elapsed >= 0, elapsed < Self.refreshInterval { return nil }
        guard source.isEnabled(), let client = source.client(),
              let model = Self.model(for: source.selectedModel(), providers: source.providers(), fastModels: source.fastModels()) else { return nil }
        lastAttempt = now
        scheduleRefresh(at: now.addingTimeInterval(Self.refreshInterval))
        let task = Task { [weak self] in
            let greeting = await Self.request(client: client, model: model, date: now, locale: locale)
            guard let self else { return }
            if let greeting { latest = (greeting, now) }
            inFlight = nil
        }
        inFlight = task
        return task
    }

    private func scheduleRefresh(at date: Date) {
        nextRefresh = date
        let fire: @MainActor () -> Void = { [weak self] in _ = self?.refreshIfDue() }
        if let schedule { return schedule(date, fire) }
        timer?.invalidate()
        let timer = Timer(fire: date, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { fire() }
        }
        timer.tolerance = 30
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private static func request(client: any AIClient, model: AIModelRef, date: Date, locale: Locale) async -> String? {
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
        } catch { return nil }
        return Task.isCancelled ? nil : parse(reply)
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

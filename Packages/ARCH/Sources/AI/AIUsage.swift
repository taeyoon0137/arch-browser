// Token usage, prices, and spending limits, and the usage totals in `ai-usage.json`. Arch ships no price list; costs come from the prices the user enters and are estimates.
import Foundation

/// Token counts reported for one or more model requests.
public struct AIUsage: Codable, Sendable, Equatable {
    /// Input tokens that were not read from the provider's cache.
    public var inputTokens: Int
    public var outputTokens: Int
    public var cachedInputTokens: Int

    public init(inputTokens: Int, outputTokens: Int, cachedInputTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
    }

    public static func + (lhs: AIUsage, rhs: AIUsage) -> AIUsage {
        AIUsage(inputTokens: lhs.inputTokens + rhs.inputTokens, outputTokens: lhs.outputTokens + rhs.outputTokens, cachedInputTokens: lhs.cachedInputTokens + rhs.cachedInputTokens)
    }
}

/// An amount in a named currency for a spending limit.
public struct AIMoney: Codable, Sendable, Equatable {
    public var currency: String
    public var amount: Decimal

    public init(currency: String, amount: Decimal) {
        self.currency = currency
        self.amount = amount
    }

    /// A currency code as costs are counted under it: trimmed and in uppercase, so that a price in `usd` counts toward a limit in `USD`.
    public static func normalizedCurrency(_ code: String) -> String {
        code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }
}

/// User-entered prices for a model's input and output tokens.
public struct AIPrice: Codable, Sendable, Equatable {
    public var currency: String
    public var inputPerMillion: Decimal
    public var outputPerMillion: Decimal
    /// nil uses `inputPerMillion`.
    public var cachedInputPerMillion: Decimal?

    public init(currency: String, inputPerMillion: Decimal, outputPerMillion: Decimal) {
        self.currency = currency
        self.inputPerMillion = inputPerMillion
        self.outputPerMillion = outputPerMillion
        self.cachedInputPerMillion = nil
    }

    /// The estimated cost of `usage` in `currency`.
    public func cost(of usage: AIUsage) -> Decimal {
        let input = Decimal(usage.inputTokens) * inputPerMillion
        let output = Decimal(usage.outputTokens) * outputPerMillion
        let cached = Decimal(usage.cachedInputTokens) * (cachedInputPerMillion ?? inputPerMillion)
        return (input + output + cached) / 1_000_000
    }
}

/// Daily automatic request and optional monthly spending limits.
public struct AILimits: Codable, Sendable, Equatable {
    public static let defaultAutomaticRequestsPerDay = 300

    /// Per automatic feature.
    public var automaticRequestsPerDay: Int
    /// nil means no limit.
    public var monthlySpendingLimit: AIMoney?

    public init() {
        self.automaticRequestsPerDay = AILimits.defaultAutomaticRequestsPerDay
        self.monthlySpendingLimit = nil
    }

    private enum CodingKeys: String, CodingKey {
        case automaticRequestsPerDay, monthlySpendingLimit
    }

    /// Limits written by hand may lack the daily limit, which then takes the default.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        automaticRequestsPerDay = try container.decodeIfPresent(Int.self, forKey: .automaticRequestsPerDay) ?? Self.defaultAutomaticRequestsPerDay
        monthlySpendingLimit = try container.decodeIfPresent(AIMoney.self, forKey: .monthlySpendingLimit)
    }
}

// MARK: - Usage store

/// Usage totals without content or addresses: per month (the last 13), per feature, provider, and model, plus the current day's automatic request counts for the daily limit. Names are kept with each total so a removed feature or provider still reads well.
@MainActor
public final class AIUsageStore: ObservableObject {
    /// Usage and estimated costs for one feature, provider, and model.
    public struct Total: Codable, Sendable, Identifiable {
        public var id: String { "\(feature)\u{1F}\(provider)\u{1F}\(model)" }
        public var feature: String
        public var featureName: String
        public var provider: String
        public var providerName: String
        public var model: String
        public var requests: Int
        public var errors: Int
        public var usage: AIUsage
        /// Estimated cost by currency, for models with a price.
        public var costs: [String: Decimal]
    }

    /// The usage totals recorded for one calendar month.
    public struct Month: Codable, Sendable {
        /// `yyyy-MM` in the Gregorian calendar, in the local time zone.
        public var month: String
        public var totals: [Total]
    }

    /// The contents of the usage file.
    private struct File: Codable {
        var version = 1
        var months: [Month]
        var day: String
        var automaticRequests: [String: Int]
        var agentRuns: [String: Int]?
    }

    public static let keptMonths = 13

    /// Newest last.
    @Published public private(set) var months: [Month] = []
    private var day = ""
    private var automaticRequests: [String: Int] = [:]
    private var agentRuns: [String: Int] = [:]
    let fileURL: URL
    private var pendingSave: DispatchWorkItem?

    /// Loads usage totals, merging repeated months and setting unreadable data aside.
    init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL) {
            if let file = try? JSONDecoder().decode(File.self, from: data) {
                months = Self.oneEntryPerMonth(file.months.map { Month(month: Self.gregorianKey($0.month), totals: $0.totals) })
                day = Self.gregorianKey(file.day)
                automaticRequests = file.automaticRequests
                agentRuns = file.agentRuns ?? [:]
            } else {
                // Like `ai.json`, a file that does not decode is set aside, so the first save does not overwrite its totals.
                let unreadable = fileURL.appendingPathExtension("unreadable")
                try? FileManager.default.removeItem(at: unreadable)
                try? FileManager.default.moveItem(at: fileURL, to: unreadable)
            }
        }
        NotificationCenter.default.addObserver(forName: Notification.Name("NSApplicationWillTerminateNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
    }

    /// The months in order, the last `keptMonths` of them, with the entries for one month added together. An earlier version could list a month twice, after a clock or time zone went back past the start of a month, and recorded into the last of them.
    private static func oneEntryPerMonth(_ months: [Month]) -> [Month] {
        var merged: [Month] = []
        for month in months {
            guard let monthIndex = merged.firstIndex(where: { $0.month == month.month }) else {
                merged.append(month)
                continue
            }
            for total in month.totals {
                guard let index = merged[monthIndex].totals.firstIndex(where: { $0.id == total.id }) else {
                    merged[monthIndex].totals.append(total)
                    continue
                }
                var sum = merged[monthIndex].totals[index]
                sum.featureName = total.featureName
                sum.providerName = total.providerName
                sum.requests += total.requests
                sum.errors += total.errors
                sum.usage = sum.usage + total.usage
                sum.costs.merge(total.costs, uniquingKeysWith: +)
                merged[monthIndex].totals[index] = sum
            }
        }
        return Array(merged.sorted { $0.month < $1.month }.suffix(keptMonths))
    }

    /// The totals `monthsAgo` months before the current one; empty when none were recorded.
    public func totals(monthsAgo: Int) -> [Total] {
        let key = Self.monthKey(Self.calendar.date(byAdding: .month, value: -monthsAgo, to: Date()) ?? Date())
        return months.first(where: { $0.month == key })?.totals ?? []
    }

    /// Adds one request to the totals of its feature and model. A failed request counts as an error and adds the tokens the provider reported before it failed.
    func record(feature: AIFeature, provider: AIProviderConfiguration, model: AIModelConfiguration, usage: AIUsage?, isError: Bool) {
        let key = Self.monthKey(Date())
        if !months.contains(where: { $0.month == key }) {
            // A clock or time zone that went back past the start of a month finds that month again, so each month has one entry and the months stay in order.
            months.insert(Month(month: key, totals: []), at: months.firstIndex(where: { $0.month > key }) ?? months.endIndex)
            if months.count > Self.keptMonths { months.removeFirst(months.count - Self.keptMonths) }
        }
        // A month older than every kept one, after the clock went back by more than a year, keeps nothing.
        guard let monthIndex = months.firstIndex(where: { $0.month == key }) else { return }
        let total = Total(feature: feature.id.rawValue, featureName: feature.name, provider: provider.id.rawValue, providerName: provider.name, model: model.name, requests: 0, errors: 0, usage: AIUsage(inputTokens: 0, outputTokens: 0), costs: [:])
        var totals = months[monthIndex].totals
        let index = totals.firstIndex(where: { $0.id == total.id }) ?? {
            totals.append(total)
            return totals.count - 1
        }()
        totals[index].featureName = feature.name
        totals[index].providerName = provider.name
        totals[index].requests += 1
        if isError { totals[index].errors += 1 }
        if let usage {
            totals[index].usage = totals[index].usage + usage
            if let price = model.price {
                totals[index].costs[AIMoney.normalizedCurrency(price.currency), default: 0] += price.cost(of: usage)
            }
        }
        months[monthIndex].totals = totals
        scheduleSave()
    }

    /// Automatic requests the feature made today.
    func automaticRequestCount(for feature: AIFeatureID) -> Int {
        day == Self.dayKey(Date()) ? automaticRequests[feature.rawValue] ?? 0 : 0
    }

    /// Counts another automatic request toward today's limit for the feature.
    func countAutomaticRequest(for feature: AIFeatureID) {
        beginToday()
        automaticRequests[feature.rawValue, default: 0] += 1
        scheduleSave()
    }

    /// Reserves one agent run before its first request. A run can span several requests.
    public func reserveAgentRun(for feature: AIFeatureID, dailyLimit: Int) -> Bool {
        beginToday()
        let count = agentRuns[feature.rawValue, default: 0]
        guard count >= 0, count < dailyLimit else { return false }
        agentRuns[feature.rawValue] = count + 1
        scheduleSave()
        return true
    }

    /// Resets daily request and agent run counts when the calendar day changes.
    private func beginToday() {
        let today = Self.dayKey(Date())
        if day != today {
            day = today
            automaticRequests.removeAll()
            agentRuns.removeAll()
        }
    }

    /// The current month's estimated cost in `currency`, whatever the case of the codes the costs were counted under.
    func estimatedCost(in currency: String) -> Decimal {
        let key = Self.monthKey(Date())
        let currency = AIMoney.normalizedCurrency(currency)
        guard let month = months.first(where: { $0.month == key }) else { return 0 }
        return month.totals.reduce(0) { sum, total in
            total.costs.reduce(sum) { $0 + (AIMoney.normalizedCurrency($1.key) == currency ? $1.value : 0) }
        }
    }

    /// Combines rapid changes into one file write, like the session store.
    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Writes the current usage totals atomically after canceling a pending save.
    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        let file = File(months: months, day: day, automaticRequests: automaticRequests, agentRuns: agentRuns.isEmpty ? nil : agentRuns)
        guard let data = try? JSONEncoder.aiFiles.encode(file) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    /// A key that an earlier version wrote in the Mac's calendar, such as 2569-12 in the Buddhist one, as the Gregorian month or day that it starts in. Arch has no usage from before 2026, so a year from then on is already Gregorian.
    private static func gregorianKey(_ key: String) -> String {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 || parts.count == 3, !(2026...2100).contains(parts[0]) else { return key }
        var components = Calendar.current.dateComponents([.era], from: Date())
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts.count == 3 ? parts[2] : 1
        guard let date = Calendar.current.date(from: components) else { return key }
        return parts.count == 3 ? dayKey(date) : monthKey(date)
    }

    /// Formats the date's calendar month as the usage file's key.
    private static func monthKey(_ date: Date) -> String {
        let components = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", components.year ?? 0, components.month ?? 0)
    }

    /// Formats the date's calendar day as the daily count key.
    private static func dayKey(_ date: Date) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }
}

extension JSONEncoder {
    /// Readable output for the files the user may inspect: `ai.json` and `ai-usage.json`.
    static var aiFiles: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

// Settings ▸ AI ▸ Usage and Activity: the month's totals by feature and by model with estimated costs, the spending and daily limits, and the requests made since launch.
import AI
import Controls
import SwiftUI

/// Settings ▸ AI ▸ Usage: a month's requests, errors, tokens, and costs by feature and by model.
struct AIUsagePage: View {
    @ObservedObject var usage: AIUsageStore
    @ObservedObject var settings: AISettingsStore
    @State private var monthsAgo = 0

    /// One feature's or model's totals for the month.
    private struct Row: Identifiable {
        var id: String
        var title: String
        var requests = 0
        var errors = 0
        var tokens = 0
        var costs: [String: Decimal] = [:]
    }

    var body: some View {
        let totals = usage.totals(monthsAgo: monthsAgo)
        Section {
            Picker(localized("Month"), selection: $monthsAgo) {
                Text("This Month", bundle: .module).tag(0)
                Text("Last Month", bundle: .module).tag(1)
            }
            .pickerStyle(.segmented)
        }
        Section(localized("By Feature")) {
            rows(Self.group(totals, by: { ($0.feature, $0.featureName) }))
        }
        Section(localized("By Model")) {
            rows(Self.group(totals, by: { ("\($0.provider)/\($0.model)", "\($0.providerName) \u{2014} \(aiModelTitle($0.model))") }))
        }
        Section {
            Stepper(localized("Automatic requests per day: \(settings.limits.automaticRequestsPerDay)"), value: $settings.limits.automaticRequestsPerDay, in: 10...10_000, step: 10)
            Toggle(localized("Monthly spending limit"), isOn: Binding(
                get: { settings.limits.monthlySpendingLimit != nil },
                set: { settings.limits.monthlySpendingLimit = $0 ? AIMoney(currency: Locale.current.currency?.identifier ?? "USD", amount: 20) : nil }))
            if let limit = settings.limits.monthlySpendingLimit {
                TextField(localized("Amount"), value: Binding(
                    get: { limit.amount },
                    set: { settings.limits.monthlySpendingLimit?.amount = $0 }), format: .number)
                TextField(localized("Currency"), text: Binding(
                    get: { limit.currency },
                    set: { settings.limits.monthlySpendingLimit?.currency = $0.uppercased() }))
            }
        } header: {
            Text("Limits", bundle: .module)
        } footer: {
            formFootnote(localized("The daily limit applies to each feature that runs on its own. At the spending limit, every AI request stops until the next month or a higher limit. Costs are estimates from the prices entered for each model."))
        }
    }

    @ViewBuilder private func rows(_ rows: [Row]) -> some View {
        if rows.isEmpty {
            Text("No requests", bundle: .module).foregroundStyle(.secondary)
        }
        ForEach(rows) { row in
            LabeledContent(row.title) {
                Text(Self.summary(of: row)).foregroundStyle(.secondary)
            }
        }
    }

    private static func group(_ totals: [AIUsageStore.Total], by key: (AIUsageStore.Total) -> (id: String, title: String)) -> [Row] {
        var rows: [String: Row] = [:]
        for total in totals {
            let (id, title) = key(total)
            var row = rows[id] ?? Row(id: id, title: title)
            row.requests += total.requests
            row.errors += total.errors
            row.tokens += total.usage.inputTokens + total.usage.outputTokens + total.usage.cachedInputTokens
            row.costs.merge(total.costs, uniquingKeysWith: +)
            rows[id] = row
        }
        return rows.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private static func summary(of row: Row) -> String {
        var parts = [row.requests == 1 ? localized("1 request") : localized("\(row.requests) requests")]
        if row.errors > 0 { parts.append(localized("\(row.errors) failed")) }
        parts.append(localized("\(row.tokens.formatted()) tokens"))
        // Single requests often cost a fraction of a cent.
        parts += row.costs.sorted { $0.key < $1.key }.map { localized("about \($0.value.formatted(.currency(code: $0.key).precision(.fractionLength(2...4)).locale(AppLocale.current)))") }
        return parts.joined(separator: " \u{00B7} ")
    }
}

/// The last 50 requests, kept in memory only, newest first. Show Content reveals what was sent.
struct AIActivityPage: View {
    @ObservedObject var service: AIService
    @ObservedObject var settings: AISettingsStore
    @State private var shownContent: Set<UUID> = []

    var body: some View {
        Section {
            if service.activity.isEmpty {
                Text("No requests since Arch started", bundle: .module).foregroundStyle(.secondary)
            }
            ForEach(service.activity.reversed()) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    // The time is secondary, as in the History window. A failure's reason takes a line of its own, so that a long one cannot squeeze the feature's name.
                    HStack(alignment: .firstTextBaseline) {
                        Text(service.features.first(where: { $0.id == entry.feature })?.name ?? entry.feature.rawValue)
                        Text(AppLocale.string(from: entry.date, date: .omitted, time: .shortened))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Spacer()
                        Text(Self.result(of: entry)).foregroundStyle(Self.isFailure(entry) ? .red : .secondary)
                    }
                    if case .failed(let error) = entry.result {
                        Text(settings.message(for: error)).font(.callout).foregroundStyle(.red)
                    }
                    Text(details(of: entry)).font(.subheadline).foregroundStyle(.secondary)
                    // A request that records no content, as an agent hook's run at Keep Nothing, has nothing to show.
                    if !entry.content.isEmpty {
                        Button(shownContent.contains(entry.id) ? localized("Hide Content") : localized("Show Content")) {
                            if shownContent.contains(entry.id) { shownContent.remove(entry.id) } else { shownContent.insert(entry.id) }
                        }
                        .buttonStyle(.arch(.link, size: .small))
                        .font(.subheadline)
                    }
                    if shownContent.contains(entry.id), !entry.content.isEmpty {
                        ScrollView {
                            Text(entry.content)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 160)
                    }
                }
            }
        } header: {
            Text("Recent Requests", bundle: .module)
        } footer: {
            formFootnote(localized("Kept in memory until Arch quits. Replies are not kept."))
        }
    }

    private func details(of entry: AIActivityEntry) -> String {
        var parts = [entry.model.map(settings.title(of:)) ?? localized("No model")]
        parts += entry.parts.map { part in
            let kind = Self.partName(part.kind)
            return part.characters == 1 ? localized("\(kind) 1 character") : localized("\(kind) \(part.characters.formatted()) characters")
        }
        if let usage = entry.usage {
            parts.append(localized("\((usage.inputTokens + usage.cachedInputTokens).formatted()) input and \(usage.outputTokens.formatted()) output tokens"))
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// The name the row shows for a part's kind as `AIService` records it. An unknown kind shows as recorded.
    static func partName(_ kind: String) -> String {
        switch kind {
        case "text": return localized("text")
        case "page": return localized("page")
        case "selection": return localized("selection")
        case "file": return localized("file")
        case "download": return localized("download")
        case "tool call": return localized("tool call")
        case "tool result": return localized("tool result")
        default: return kind
        }
    }

    private static func result(of entry: AIActivityEntry) -> String {
        switch entry.result {
        case .completed(.lengthLimit): return localized("Cut at the length limit")
        case .completed: return localized("Answered")
        case .cancelled: return localized("Cancelled")
        // The reason shows on its own line under the row's first line.
        case .failed: return localized("Failed")
        }
    }

    private static func isFailure(_ entry: AIActivityEntry) -> Bool {
        if case .failed = entry.result { return true }
        return false
    }
}

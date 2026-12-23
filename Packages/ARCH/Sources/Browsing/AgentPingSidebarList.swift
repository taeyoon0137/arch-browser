// The agent panel sidebar's list of scheduled pings (docs/agents.md, Earlier conversations and Scheduled pings): the window's Persona's pings, soonest first, each with its message, its schedule in plain words, its next run, and its session, and a menu that opens the session, runs, pauses, edits, or deletes the ping, whatever the agent does.
import AI
import Agent
import AppKit
import Controls
import SwiftUI

/// The Persona's scheduled pings under a search field, in the sidebar's rows.
struct AgentPingSidebarList: View {
    @ObservedObject var agents: AgentService
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let personaID: UUID
    @State private var query = ""
    @State private var editing: AgentPing?
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        let rows = Self.rows(agents.pingRows(in: personaID), matching: query)
        ArchSearchField(localized("Search Scheduled Pings"), text: $query, isFocused: $isSearchFocused)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(rows) { row in
                    AgentPingRowView(row: row,
                                     open: { windowModel.openAgentConversation(row.sessionID) },
                                     runNow: { runNow(row) },
                                     setPaused: { agents.setPingPaused(row.id, $0) },
                                     edit: { editing = agents.ping(withID: row.id) },
                                     delete: { confirmDelete(row) })
                }
                if rows.isEmpty {
                    Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? localized("No Scheduled Pings") : localized("No Results"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
            }
        }
        .scrollIndicators(.never)
        .sheet(item: $editing) { ping in AgentPingEditor(agents: agents, ping: ping) }
    }

    /// The rows whose message, schedule, or session title contains every word of `query`, ignoring case and accents.
    static func rows(_ rows: [AgentPingRow], matching query: String) -> [AgentPingRow] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return rows }
        return rows.filter { row in
            let text = [row.message, row.schedule, row.sessionTitle].joined(separator: "\n")
            return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    private func runNow(_ row: AgentPingRow) {
        guard !agents.runPingNow(row.id), let window = windowModel.nsWindow else { return }
        WindowCards.show(.notice(title: localized("The ping could not run."), message: localized("Its session cannot take it now. Resume the ping, or try again once the session is free.")), on: window) { _ in }
    }

    private func confirmDelete(_ row: AgentPingRow) {
        guard let window = windowModel.nsWindow, !windowModel.showsSheetOrCard else { return }
        WindowCards.show(.confirm(title: localized("Delete \u{201C}\(row.message)\u{201D}?"), message: localized("The scheduled ping no longer runs. This cannot be undone."),
                                  action: localized("Delete"), isDestructive: true, symbol: "trash"), on: window) { [agents] answer in
            guard answer?.isAction == true else { return }
            agents.deletePing(row.id)
        }
    }
}

/// A ping's row: its message and next run, and below them its schedule and its session, on the sidebar's two-line row.
private struct AgentPingRowView: View {
    let row: AgentPingRow
    let open: () -> Void
    let runNow: () -> Void
    let setPaused: (Bool) -> Void
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text(row.message)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Text(nextRun)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Text(verbatim: [row.schedule, row.sessionTitle].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .buttonStyle(.archRow(.twoLine))
        .help(help)
        .contextMenu {
            Button(localized("Open Session"), action: open)
            Button(localized("Run Now"), action: runNow)
            Button(row.isPaused ? localized("Resume") : localized("Pause")) { setPaused(!row.isPaused) }
            Button(localized("Edit…"), action: edit)
            Divider()
            Button(localized("Delete…"), role: .destructive, action: delete)
        }
    }

    /// The next run: Paused, Waiting while its session cannot take it, a time today, or a day and time.
    private var nextRun: String {
        if row.isPaused { return localized("Paused") }
        if row.isWaiting { return localized("Waiting") }
        if Calendar.current.isDateInToday(row.nextRun) { return AppLocale.string(from: row.nextRun, date: .omitted, time: .shortened) }
        return row.nextRun.formatted(Date.FormatStyle(locale: AppLocale.current).month(.abbreviated).day().hour().minute())
    }

    private var help: String {
        let next = AppLocale.string(from: row.nextRun, date: .abbreviated, time: .shortened)
        return [row.message, row.schedule, row.isPaused ? localized("Paused") : localized("Next run: \(next)"), row.sessionTitle].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// Edit…: the ping's message and schedule, on Arch's fields and buttons. Save keeps them; a schedule that changed runs next at its first time after now.
private struct AgentPingEditor: View {
    @ObservedObject var agents: AgentService
    let ping: AgentPing
    @State private var draft: AgentPingDraft
    @FocusState private var focused: Field?
    @Environment(\.dismiss) private var dismiss

    private enum Field: Hashable {
        case message, kind, every, unit
    }

    init(agents: AgentService, ping: AgentPing) {
        self.agents = agents
        self.ping = ping
        _draft = State(initialValue: AgentPingDraft(ping))
    }

    private var problem: String? { draft.problem(for: ping, now: Date()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(localized("Edit Scheduled Ping")).font(.headline)
                Text(agents.pingRows(in: ping.personaID).first { $0.id == ping.id }?.sessionTitle ?? "")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            labeled(localized("Message")) {
                TextField(localized("What the session receives"), text: $draft.message, axis: .vertical)
                    .lineLimit(2...6)
                    .focused($focused, equals: .message)
                    .archField(isFocused: focused == .message)
            }
            labeled(localized("Repeat")) {
                ArchPopUp(localized("Repeat"), selection: $draft.kind, options: [
                    (AgentPingDraft.Kind.once, localized("Once")),
                    (.interval, localized("At an Interval")),
                    (.daily, localized("Every Day")),
                    (.weekly, localized("Every Week")),
                ], isFocused: focused == .kind)
                .focused($focused, equals: .kind)
            }
            switch draft.kind {
            case .once:
                labeled(localized("Date and Time")) {
                    DatePicker(localized("Date and Time"), selection: $draft.date, displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden()
                        .environment(\.locale, AppLocale.current)
                }
            case .interval:
                labeled(localized("Every")) {
                    HStack(spacing: 8) {
                        TextField(localized("Every"), value: $draft.every, format: .number)
                            .focused($focused, equals: .every)
                            .archField(isFocused: focused == .every)
                            .frame(width: 80)
                        ArchPopUp(localized("Unit"), selection: $draft.unit, options: [
                            (AgentPingUnit.minutes, localized("Minutes")),
                            (.hours, localized("Hours")),
                            (.days, localized("Days")),
                        ], isFocused: focused == .unit)
                        .focused($focused, equals: .unit)
                    }
                }
            case .daily, .weekly:
                if draft.kind == .weekly {
                    labeled(localized("Days of the Week")) {
                        HStack(spacing: 4) {
                            ForEach(weekdays, id: \.number) { day in
                                Button(day.name) { toggle(day.number) }
                                    .buttonStyle(.arch(.chip(isOn: draft.weekdays.contains(day.number)), size: .small))
                                    .accessibilityAddTraits(draft.weekdays.contains(day.number) ? .isSelected : [])
                            }
                        }
                    }
                }
                labeled(localized("Time")) {
                    DatePicker(localized("Time"), selection: $draft.time, displayedComponents: [.hourAndMinute])
                        .labelsHidden()
                        .environment(\.locale, AppLocale.current)
                }
            }
            if let problem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer()
                Button(localized("Cancel")) { dismiss() }
                    .buttonStyle(.arch(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button(localized("Save")) {
                    if agents.editPing(ping.id, draft) { dismiss() }
                }
                .buttonStyle(.arch(.prominent))
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { focused = .message }
    }

    /// The week's days from the first weekday of the user's region, by their short names in Arch's language.
    private var weekdays: [(number: Int, name: String)] {
        var calendar = Calendar.current
        calendar.locale = AppLocale.current
        return (0..<7).map { offset in
            let number = (calendar.firstWeekday - 1 + offset) % 7 + 1
            return (number, calendar.shortStandaloneWeekdaySymbols[number - 1])
        }
    }

    private func toggle(_ day: Int) {
        if draft.weekdays.contains(day) { draft.weekdays.remove(day) } else { draft.weekdays.insert(day) }
    }

    private func labeled<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            content()
        }
    }
}

// The agent panel's sidebar of earlier conversations (docs/agents.md, Earlier conversations): it slides in from the panel's leading edge and pushes the composer or conversation aside, and lists the window's Persona's conversations by day as the library's history does, with search, Archive, an archived list of their own, and the list of scheduled pings (`AgentPingSidebarList`).
import AI
import Agent
import AppKit
import Controls
import SwiftUI

/// The list of the Persona's conversations, of its archived ones, or of its scheduled pings, with a search field above and the switches between them below.
struct AgentConversationSidebar: View {
    /// Which list the sidebar shows.
    enum Shown {
        case tasks, archived, pings
    }

    @ObservedObject var agents: AgentService
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let personaID: UUID
    /// The conversation the panel shows, which its row marks.
    let currentID: UUID?
    @State private var query = ""
    @State private var shown = Shown.tasks
    private var showsArchived: Bool { shown == .archived }
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: SidebarView.rowSpacing) {
            if shown != .tasks {
                Text(shown == .archived ? localized("Archived Tasks") : localized("Scheduled Pings"))
                    .font(.headline)
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
            }
            if shown == .pings {
                AgentPingSidebarList(agents: agents, personaID: personaID)
            } else {
                conversationList
            }
            if shown == .tasks {
                LibraryToolRow(symbol: "alarm", title: localized("Scheduled Pings")) { shown = .pings }
                if !windowModel.isPrivate {
                    LibraryToolRow(symbol: "archivebox", title: localized("Archived Tasks")) { shown = .archived }
                }
            } else {
                LibraryToolRow(symbol: "chevron.backward", title: localized("All Tasks")) { shown = .tasks }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
    }

    /// The conversations, or the archived ones, by day under a search field.
    @ViewBuilder private var conversationList: some View {
        let rows = agents.conversations(in: personaID, archived: showsArchived, matching: query)
        ArchSearchField(localized("Search Tasks"), text: $query, isFocused: $isSearchFocused)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                // The Persona's connected outside clients come first, each opening its own conversation, as long as they stay connected.
                if !showsArchived {
                    ForEach(clients) { grant in
                        AgentClientRowView(agents: agents, approvals: agents.approvals, grant: grant, isCurrent: grant.id == currentID,
                                           open: { windowModel.showClientPanel(grant.id) })
                    }
                }
                ForEach(Self.days(of: rows), id: \.date) { day in
                    Text(LibraryHistoryDay.title(of: day.date))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(day.rows) { row in
                        AgentConversationRowView(row: row, isCurrent: row.id == currentID, isArchived: showsArchived,
                                                 open: { windowModel.openAgentConversation(row.id) },
                                                 rename: row.clientName == nil ? { rename(row) } : nil,
                                                 // A private window's conversations stay in memory and go with the window, and an outside client's are never kept, so neither is archived.
                                                 archive: windowModel.isPrivate || row.clientName != nil ? nil : { Task<Void, Never> { await agents.archiveConversation(row.id) } },
                                                 unarchive: { agents.unarchiveConversation(row.id) },
                                                 delete: { confirmDelete(row) })
                    }
                }
                if rows.isEmpty && (showsArchived || clients.isEmpty) {
                    Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (showsArchived ? localized("No Archived Tasks") : localized("No Tasks")) : localized("No Results"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
            }
        }
        .scrollIndicators(.never)
    }

    /// The connected outside clients of the Persona whose names contain the search's words.
    private var clients: [AgentGrant] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        return agents.connectedClients.filter { grant in
            let name = grant.client.displayName.lowercased()
            return grant.personaID == personaID && words.allSatisfy { name.contains($0) }
        }
    }

    /// Rows by the calendar day of their dates, newest first.
    static func days(of rows: [AgentConversationRow]) -> [(date: Date, rows: [AgentConversationRow])] {
        let calendar: Calendar = .current
        var days: [(date: Date, rows: [AgentConversationRow])] = []
        for row in rows {
            let day = calendar.startOfDay(for: row.date)
            if days.last?.date == day { days[days.count - 1].rows.append(row) } else { days.append((day, [row])) }
        }
        return days
    }

    /// A card with the name in a field, as Rename does elsewhere in Arch.
    private func rename(_ row: AgentConversationRow) {
        guard let window = windowModel.nsWindow, !windowModel.showsSheetOrCard else { return }
        WindowCards.show(.textInput(title: localized("Rename Task"), message: nil, label: localized("Name"), value: row.title, action: localized("Rename")), on: window) { [agents] answer in
            guard let answer, answer.isAction else { return }
            agents.renameConversation(row.id, to: answer.fieldValues[WindowCard.textFieldID] ?? "")
        }
    }

    private func confirmDelete(_ row: AgentConversationRow) {
        guard let window = windowModel.nsWindow, !windowModel.showsSheetOrCard else { return }
        WindowCards.show(.confirm(title: localized("Delete \u{201C}\(row.title)\u{201D}?"), message: localized("The conversation and its steps are deleted. This cannot be undone."),
                                  action: localized("Delete"), isDestructive: true, symbol: "trash"), on: window) { [agents] answer in
            guard answer?.isAction == true else { return }
            Task { await agents.deleteSession(row.id) }
        }
    }
}

/// A conversation's row: its title, a mark while its turn runs, and the time, on the history row's measures.
private struct AgentConversationRowView: View {
    let row: AgentConversationRow
    let isCurrent: Bool
    let isArchived: Bool
    let open: () -> Void
    /// Nil for an outside client's conversation, which keeps the client's own words as its title.
    let rename: (() -> Void)?
    /// Nil where conversations are not archived, as in a private window or for an outside client's conversation.
    let archive: (() -> Void)?
    let unarchive: () -> Void
    let delete: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                if row.clientName != nil {
                    Image(systemName: "terminal")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(row.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if row.isRunning {
                    ProgressView().controlSize(.mini)
                }
                Text(AppLocale.string(from: row.date, date: .omitted, time: .shortened))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        // A panel's compact row, selected while the panel shows its conversation.
        .buttonStyle(.archRow(.compact, isSelected: isCurrent))
        .help(row.clientName.map { "\(row.title)\n\($0)" } ?? row.title)
        .contextMenu {
            Button(localized("Open"), action: open)
            if let rename { Button(localized("Rename…"), action: rename) }
            if isArchived {
                Button(localized("Unarchive"), action: unarchive)
            } else if let archive {
                Button(localized("Archive"), action: archive)
            }
            Divider()
            Button(localized("Delete…"), role: .destructive, action: delete)
        }
    }
}

/// A connected outside client's row: its mark, its name with its access and place, a mark while its calls run or a dot while its card waits, selected while the panel shows it, and Disconnect, which keeps its grant and cancels its work.
private struct AgentClientRowView: View {
    @ObservedObject var agents: AgentService
    /// Observed so that the row says when the client's cards wait.
    @ObservedObject var approvals: AgentApprovals
    let grant: AgentGrant
    let isCurrent: Bool
    let open: () -> Void

    var body: some View {
        let name = grant.client.displayName
        let waits = approvals.pending.contains { $0.ownerID == grant.id }
        let access = "\(grant.level.localizedTitle) \u{00B7} \(agents.place(of: grant))"
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: agents.pluginGrants.contains { $0.id == grant.id } ? "puzzlepiece.extension" : "terminal")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if waits {
                    Circle().fill(ArchColor.attention).frame(width: 6, height: 6).accessibilityHidden(true)
                } else if agents.workingClientIDs.contains(grant.id) {
                    ProgressView().controlSize(.mini)
                }
            }
        }
        .buttonStyle(.archRow(.compact, isSelected: isCurrent))
        .help("\(name)\n\(access)")
        .accessibilityLabel(localized("Show \(name)"))
        .accessibilityValue(waits ? localized("Waiting for You") : access)
        .contextMenu {
            Button(localized("Open"), action: open)
            Divider()
            Button(localized("Disconnect \(name)"), role: .destructive) { agents.stopClient(grant.id) }
        }
    }
}

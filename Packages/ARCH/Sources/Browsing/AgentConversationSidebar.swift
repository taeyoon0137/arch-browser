// The agent panel's sidebar of earlier conversations (docs/agents.md, Earlier conversations): it slides in from the panel's leading edge and pushes the composer or conversation aside, and lists the window's Persona's conversations by day as the library's history does, with search, Archive, and an archived list of their own.
import Agent
import AppKit
import SwiftUI

/// The list of the Persona's conversations, or of its archived ones, with a search field above and the switch between the two below.
struct AgentConversationSidebar: View {
    @ObservedObject var agents: AgentService
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let personaID: UUID
    /// The conversation the panel shows, which its row marks.
    let currentID: UUID?
    @State private var query = ""
    @State private var showsArchived = false
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        let rows = agents.conversations(in: personaID, archived: showsArchived, matching: query)
        VStack(alignment: .leading, spacing: SidebarView.rowSpacing) {
            if showsArchived {
                Text(localized("Archived Tasks"))
                    .font(.headline)
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                TextField(localized("Search Tasks"), text: $query)
                    .focused($isSearchFocused)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .onExitCommand { isSearchFocused = false }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(SidebarFill.field.color(in: colorScheme)))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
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
                                                     rename: { rename(row) },
                                                     // A private window's conversations stay in memory and go with the window, so none is archived.
                                                     archive: windowModel.isPrivate ? nil : { Task { await agents.archiveConversation(row.id) } },
                                                     unarchive: { agents.unarchiveConversation(row.id) },
                                                     delete: { confirmDelete(row) })
                        }
                    }
                    if rows.isEmpty {
                        Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (showsArchived ? localized("No Archived Tasks") : localized("No Tasks")) : localized("No Results"))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                    }
                }
            }
            .scrollIndicators(.never)
            if !windowModel.isPrivate {
                LibraryToolRow(symbol: showsArchived ? "chevron.backward" : "archivebox", title: showsArchived ? localized("All Tasks") : localized("Archived Tasks")) {
                    showsArchived.toggle()
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
    }

    /// Rows by the calendar day of their dates, newest first.
    static func days(of rows: [AgentConversationRow], calendar: Calendar = .current) -> [(date: Date, rows: [AgentConversationRow])] {
        var days: [(date: Date, rows: [AgentConversationRow])] = []
        for row in rows {
            let day = calendar.startOfDay(for: row.date)
            if days.last?.date == day { days[days.count - 1].rows.append(row) } else { days.append((day, [row])) }
        }
        return days
    }

    /// A sheet with the name in a field, as Rename does elsewhere in Arch.
    private func rename(_ row: AgentConversationRow) {
        guard let window = windowModel.nsWindow, window.attachedSheet == nil else { return }
        let field = NSTextField(string: row.title)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        let alert = NSAlert()
        alert.messageText = localized("Rename Task")
        alert.accessoryView = field
        alert.addButton(withTitle: localized("Rename"))
        alert.addButton(withTitle: localized("Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [agents] response in
            guard response == .alertFirstButtonReturn else { return }
            agents.renameConversation(row.id, to: field.stringValue)
        }
    }

    private func confirmDelete(_ row: AgentConversationRow) {
        guard let window = windowModel.nsWindow, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = localized("Delete \u{201C}\(row.title)\u{201D}?")
        alert.informativeText = localized("The conversation and its steps are deleted. This cannot be undone.")
        alert.addButton(withTitle: localized("Delete")).hasDestructiveAction = true
        alert.addButton(withTitle: localized("Cancel"))
        alert.beginSheetModal(for: window) { [agents] response in
            guard response == .alertFirstButtonReturn else { return }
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
    let rename: () -> Void
    /// Nil where conversations are not archived, as in a private window.
    let archive: (() -> Void)?
    let unarchive: () -> Void
    let delete: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Text(row.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if row.isRunning {
                    ProgressView().controlSize(.mini)
                }
                Text(row.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isCurrent ? SidebarFill.selected.color(in: colorScheme) : isHovering ? SidebarFill.hover.color(in: colorScheme) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(row.title)
        .contextMenu {
            Button(localized("Open"), action: open)
            Button(localized("Rename…"), action: rename)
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

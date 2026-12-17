// The bottom-left button opens the library and pushes the sidebar aside. Downloads and history share the top of the panel, with other tools below. The button shows download progress and a badge for unseen finished downloads.
import AppKit
import Controls
import SwiftUI

/// A library column with room for the window buttons. The library button stays in its sidebar position, under the pointer.
struct LibraryPanel: View {
    @ObservedObject var session: BrowserSession
    let windowButtons: WindowButtonMetrics
    @EnvironmentObject private var windowModel: BrowserWindowModel

    var body: some View {
        VStack(alignment: .leading, spacing: SidebarView.rowSpacing) {
            Color.clear
                .frame(height: SidebarTopRow.height)
                .padding(.top, SidebarTopRow.topPadding(below: windowButtons))
            LibraryView(session: session)
                .frame(maxHeight: .infinity)
            HStack {
                LibraryButton(session: session, isFlightTarget: windowModel.isLibraryVisible)
                Spacer(minLength: 0)
            }
            .frame(height: SidebarBottomBar.height)
        }
        .padding(.horizontal, SidebarView.inset)
        .padding(.bottom, SidebarView.bottomMargin)
    }
}

/// The library's two lists share one panel and keep the window's last selection.
struct LibraryView: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sidebarIsFloating) private var isFloating
    /// The history the closed library keeps while the window moves to another Persona's space, until the pages' spring comes to rest. The closed library would otherwise build the other Persona's list in the middle of the move.
    @State private var closedHistory: LibraryHistoryModel?
    @State private var closedHistoryGeneration = 0

    /// The history the list shows: the window's Persona's while the library is open, and the one it kept while closed.
    private var shownHistory: LibraryHistoryModel {
        windowModel.isLibraryVisible ? windowModel.libraryHistoryModel : closedHistory ?? windowModel.libraryHistoryModel
    }

    /// Whether this host shows the history list now: the open library in the sidebar's host for the window's state, docked or floating, on its History tab.
    private var isHistoryHost: Bool {
        shownHistory.persona == windowModel.personaID && windowModel.isLibraryVisible
            && windowModel.libraryTab == .history && !windowModel.isPageFullscreen
            && (isFloating ? !windowModel.isSidebarVisible : windowModel.isSidebarVisible)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LibrarySectionHeader()
            ZStack(alignment: .top) {
                // The lists sit side by side in the order of their tabs: the one leaving slides out toward its tab's side as the selection moves, and the other comes in from its own.
                if windowModel.libraryTab == .downloads {
                    DownloadsSectionView(session: session)
                        .transition(.move(edge: .leading))
                } else {
                    // Keep the selected history list alive while its containing panel slides closed.
                    LibraryHistoryView(model: shownHistory, window: windowModel, isActiveHost: isHistoryHost)
                        .equatable()
                        .id(shownHistory.persona)
                        .transition(.move(edge: .trailing))
                }
            }
            // A closed library takes the new Persona's history once the move between spaces has come to rest.
            .onChange(of: windowModel.personaID) { _, persona in
                guard !windowModel.isLibraryVisible else { return }
                closedHistoryGeneration &+= 1
                let generation = closedHistoryGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + SidebarView.pageSpringSettleDelay) {
                    guard closedHistoryGeneration == generation, windowModel.personaID == persona else { return }
                    closedHistory = windowModel.libraryHistoryModel
                }
            }
            .onChange(of: windowModel.isLibraryVisible) { _, isVisible in
                if !isVisible { closedHistory = windowModel.libraryHistoryModel }
            }
            .onAppear { closedHistory = windowModel.libraryHistoryModel }
            .frame(maxHeight: .infinity, alignment: .top)
            // The sliding lists leave and enter the library's area at its visible edges: the line between the library and the sidebar, past the panel's inset and the divider's margin, and the window's edge on the other side. Above and below, the room is for the rows' focus rings.
            .mask {
                Rectangle()
                    .padding(.leading, -SidebarView.inset)
                    .padding(.trailing, -(SidebarView.inset + SidebarColumn.dividerMargin))
                    .padding(.vertical, -4)
            }
            .animation(reduceMotion ? nil : SidebarView.pageSpring, value: windowModel.libraryTab)
            Divider().padding(.horizontal, 10)
            VStack(spacing: 2) {
                LibraryToolRow(symbol: "arrow.uturn.backward", title: localized("Reopen Last Closed Tab"), action: session.reopenLastClosedTab)
                    .disabled(!session.hasClosedTabs)
                LibraryToolRow(symbol: "gearshape", title: localized("Settings")) { session.showSettings?() }
            }
        }
    }
}

/// The two library tabs fill the panel width; list actions stay below their contents.
struct LibrarySectionHeader: View {
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.archControlColors) private var controlColors
    @Environment(\.sidebarIsFloating) private var isFloating
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @FocusState private var focusedTab: LibraryTab?
    @State private var usesKeyboardFocus = false

    private var isActiveHost: Bool {
        windowModel.isLibraryVisible && !windowModel.isPageFullscreen
            && (isFloating ? !windowModel.isSidebarVisible : windowModel.isSidebarVisible)
    }

    var body: some View {
        HStack(spacing: 0) {
            segment(.downloads, title: localized("Downloads"))
            segment(.history, title: localized("History"))
        }
        .background {
            GeometryReader { geometry in
                let width = geometry.size.width / 2
                let isLeading = windowModel.libraryTab == .downloads
                let isLeft = isLeading == (layoutDirection == .leftToRight)
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .inset(by: 1)
                    .fill(controlColors.rowSelectedFill(in: colorScheme))
                    .frame(width: width, height: geometry.size.height)
                    .offset(x: isLeft ? 0 : width)
                    // The selection moves with the lists, on the sidebar's spring.
                    .animation(reduceMotion ? nil : SidebarView.pageSpring, value: windowModel.libraryTab)
            }
            .environment(\.layoutDirection, .leftToRight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        // Match the address and search field; the selected surface is its one-point inset.
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(controlColors.fieldFill(in: colorScheme)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localized("Library"))
        .disabled(!isActiveHost)
        .onMoveCommand { direction in
            guard isActiveHost else { return }
            switch direction {
            case .left: select(layoutDirection == .leftToRight ? .downloads : .history)
            case .right: select(layoutDirection == .leftToRight ? .history : .downloads)
            default: break
            }
        }
        .onChange(of: isActiveHost) { _, active in
            if !active {
                focusedTab = nil
                usesKeyboardFocus = false
            }
        }
        .onChange(of: focusedTab) { _, tab in
            if tab != nil, NSApp.currentEvent?.type == .keyDown || NSApp.currentEvent?.type == .keyUp {
                usesKeyboardFocus = true
            }
        }
        .onChange(of: windowModel.libraryTab) { _, tab in
            if isActiveHost, usesKeyboardFocus, focusedTab != nil { focusedTab = tab }
        }
    }

    private func select(_ tab: LibraryTab) {
        usesKeyboardFocus = true
        windowModel.libraryTab = tab
        focusedTab = tab
    }

    private func segment(_ tab: LibraryTab, title: String) -> some View {
        let isSelected = windowModel.libraryTab == tab
        return Button {
            switch NSApp.currentEvent?.type {
            case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
                usesKeyboardFocus = false
                focusedTab = nil
                windowModel.libraryTab = tab
            case .keyDown, .keyUp:
                select(tab)
            default:
                windowModel.libraryTab = tab
            }
        } label: {
            Text(title)
                .font(.system(size: 14))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 13, style: .continuous).inset(by: 1))
        .focusable(interactions: .activate)
        .focusEffectDisabled(!usesKeyboardFocus)
        .focused($focusedTab, equals: tab)
        .foregroundStyle(isSelected ? .primary : .secondary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// One tool row at the bottom of `LibraryView`: a symbol and a title that run `action`, with the sidebar rows' hover fill.
struct LibraryToolRow: View {
    let symbol: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 14))
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.archRow(isSecondary: true))
    }
}

/// Opens and closes the library. While files download it shows a download symbol over their combined progress. The sidebar's and the library's buttons are where a download's icon flies (`DownloadFlight`).
struct LibraryButton: View {
    @ObservedObject var session: BrowserSession
    /// The downloads' progress, which redraws this button without the views that follow the session.
    @ObservedObject private var downloads: DownloadSummary
    let activityOnly: Bool
    /// Whether the button floats over the page while the sidebar is hidden: in the find bar's square (`FindBarView.side`, `FindBarView.shape`) with its edge and shadow, on the sidebar's glass and Space tint (`SpaceBackgroundView`) in the sidebar's appearance (`SidebarAppearance`).
    let floatsOverPage: Bool
    /// Whether a download's icon flies to this button: the sidebar's, while the library's own does not cover it, the library's, and a small window's.
    let isFlightTarget: Bool
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.sidebarIsFloating) private var isFloating
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(session: BrowserSession, activityOnly: Bool = false, floatsOverPage: Bool = false, isFlightTarget: Bool = false) {
        self.session = session
        self.activityOnly = activityOnly
        self.floatsOverPage = floatsOverPage
        self.isFlightTarget = isFlightTarget
        _downloads = ObservedObject(wrappedValue: session.downloadSummary)
    }

    /// In the floating sidebar, the library opens in the card. Elsewhere, it also reveals a hidden sidebar.
    private func toggle() {
        if isFloating {
            windowModel.isLibraryVisible.toggle()
        } else {
            windowModel.toggleLibrary()
        }
    }

    private var label: String { windowModel.isLibraryVisible ? localized("Hide Library") : localized("Show Library") }

    private var accessibilityValue: String {
        if downloads.isDownloading {
            return downloads.progressDescription
        }
        let count = session.unseenDownloadIDs.count
        return count == 0 ? "" : count == 1 ? localized("1 new download") : localized("\(count) new downloads")
    }

    // A flight's target shows while a download's icon flies to it, also before the download reports its progress.
    var body: some View {
        FlightPresence(center: windowModel.downloadFlights) { isFlying in
            let shows = !activityOnly || downloads.isDownloading || !session.unseenDownloadIDs.isEmpty || (isFlightTarget && isFlying)
            if floatsOverPage {
                // Over the page it grows out of its corner as the find bar's magnifier does, with the prompts' arrival, and leaves whole toward that corner, fading as it goes, with the prompts' departure; with Reduce Motion it only fades as it leaves.
                ZStack {
                    if shows {
                        button
                            .frame(width: FindBarView.side, height: FindBarView.side)
                            .background(SpaceBackgroundView(cornerRadius: FindBarView.cornerRadius))
                            .overlay(FindBarView.shape.strokeBorder(ArchColor.edge))
                            .archShadow(.floatingPageButton)
                            .modifier(SidebarAppearance())
                            .transition(.asymmetric(insertion: .scale(scale: 0.1, anchor: .bottomLeading),
                                                    removal: (reduceMotion ? .opacity : AnyTransition.offset(x: -Self.cornerTravel, y: Self.cornerTravel).combined(with: .opacity))
                                                        .animation(PromptMotion.departure(reduceMotion: reduceMotion))))
                    }
                }
                .animation(PromptMotion.arrival(reduceMotion: reduceMotion), value: shows)
            } else if shows {
                button
            }
        }
    }

    /// How far the button over the page moves toward the page's corner as it leaves: its side and its distance from the page frame's edges (`BrowserWindowView.pageMargin`), so it ends wholly past both edges, where the frame cuts it (`BrowserWindowView`).
    private static let cornerTravel = FindBarView.side + BrowserWindowView.pageMargin

    private var button: some View {
        Button(action: toggle) {
            Group {
                if !downloads.isDownloading {
                    Image(systemName: "archivebox")
                        .font(.system(size: 15, weight: .medium))
                        .accessibilityHidden(true)
                } else {
                    VStack(spacing: 3) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 12, weight: .semibold))
                            .accessibilityHidden(true)
                        DownloadProgressBar(progress: downloads.progress)
                            .frame(width: 16, height: 3)
                    }
                }
            }
            // The badge sits on the button's corner, not the symbol's.
            .frame(width: ArchButtonSize.regular.iconWidth, height: ArchButtonSize.regular.height)
            .overlay(alignment: .topTrailing) {
                if !downloads.isDownloading, !session.unseenDownloadIDs.isEmpty {
                    Text("\(session.unseenDownloadIDs.count)")
                        .font(.system(size: 9, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(ArchColor.onAccent)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 14, minHeight: 14)
                        .background(Capsule().fill(ArchColor.attention))
                        .offset(x: 3, y: -2)
                }
            }
        }
        // The sidebar's toolbar icon button, on while the library is open.
        .buttonStyle(.arch(.icon(isOn: windowModel.isLibraryVisible)))
        .help(session.menuShortcut("toggleDownloads").map { "\(label) (\($0))" } ?? label)
        .accessibilityLabel(label)
        .accessibilityValue(accessibilityValue)
        .archFlightTarget(windowModel.downloadFlights, isTarget: isFlightTarget)
    }
}

/// Tells its content whether its target should show for a flight on its way or a highlight (`ArchFlightCenter.wantsTargetShown`).
private struct FlightPresence<Content: View>: View {
    @ObservedObject var center: ArchFlightCenter
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(center.wantsTargetShown)
    }
}

/// A thin bar for the library button. Without a known size a short segment slides back and forth.
struct DownloadProgressBar: View {
    let progress: Double?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(ArchColor.trackFill)
                if let progress {
                    Capsule().fill(ArchColor.progressFill).frame(width: max(geometry.size.height, geometry.size.width * progress))
                } else {
                    SlidingSegment(width: geometry.size.width)
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: progress)
    }
}

/// Starts sliding each time it appears, so the motion returns when a download's size becomes unknown again.
private struct SlidingSegment: View {
    let width: CGFloat
    @State private var isSliding = false

    var body: some View {
        Capsule().fill(ArchColor.progressFill)
            .frame(width: width * 0.4)
            .offset(x: isSliding ? width * 0.6 : 0)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { isSliding = true }
            }
    }
}

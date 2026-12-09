//
//  PlaylistTrackRowsSection.swift
//  myPlayer2
//
//  Track-specific adapter for the shared multiselect/reorder row shell.
//

import AppKit
import SwiftUI
import MotionKit

struct PlaylistTrackRowsSection: View {
    @Environment(PlaybackCoordinator.self) private var playbackCoordinator
    @Environment(LibraryViewModel.self) private var libraryVM
    @Environment(LibraryCacheServices.self) private var cacheServices
    @Environment(AppSettings.self) private var settings
    @EnvironmentObject private var themeStore: ThemeStore
    @Environment(\.motionTokens) private var motionTokens
    @Environment(\.motionPolicy) private var motionPolicy

    let rows: [PlaylistPageRowModel]
    let queueTracks: [Track]
    let selection: LibrarySelection
    let selectionIdentity: String
    let currentTrackID: UUID?
    let pageController: PlaylistPageController
    let menuBuilder: (UUID) -> AnyView
    var rowPrimaryColor: Color = ColorTokens.textPrimary
    var rowSecondaryColor: Color = ColorTokens.textSecondary
    var rowTertiaryColor: Color = ColorTokens.textTertiary

    // Table cells are separate hosting roots. Their foregrounds and appearance
    // must come from the same owner, including during an AppKit appearance change.
    private var colorScheme: ColorScheme { themeStore.colorScheme }

    var body: some View {
        let _ = LyricsRuntimeProfile.markBody("PlaylistTrackRowsSection.body")
        let _ = ContextMenuDiagnostics.markBodyUpdate(
            "contextMenu.hostBodyUpdate",
            detail: "surface=PlaylistTrackRowsSection, rows=\(rows.count), current=\(FirstUseHitchDiagnostics.trackIDPrefix(currentTrackID))"
        )

        reorderableRows
    }

    private var reorderableRows: some View {
        Group {
            if pageController.isMultiselectMode {
                swiftUIRows
                    .transition(.identity)
            } else {
                appKitRows
                    .transition(.identity)
            }
        }
        .animation(nil, value: pageController.isMultiselectMode)
    }

    private var swiftUIRows: some View {
        let trackNumbers = albumRowNumbers
        return ReorderableMultiselectRowsSection(
            rows: rows,
            isMultiselectMode: pageController.isMultiselectMode,
            selectedIDs: pageController.selectedTrackIDs,
            canReorder: pageController.canManuallyReorderCurrentTracks,
            trackDragPayload: { ids in
                LibraryTrackDragPayload(
                    sessionID: libraryVM.trackDragSessionID,
                    sourceSelectionIdentity: selectionIdentity,
                    trackIDs: ids
                )
            },
            isSearchFiltering: pageController.isSearchFilteringTracks,
            coordinateSpaceName: "playlistTrackReorderSpace",
            rowCornerRadius: Constants.Layout.TrackRow.cornerRadius,
            bottomSpacerHeight: 160,
            badgeText: { "\($0)" },
            rowHeight: rowHeight(for:),
            onClearSelection: {
                guard libraryVM.currentSelection == selection,
                      pageController.toolbarSelectionIdentity == selectionIdentity else { return }
                pageController.clearMultiselectState()
            },
            onBeginReorder: {
                pageController.setNativeTrackDragActive(true)
            },
            onEndReorder: {
                pageController.setNativeTrackDragActive(false)
            },
            onCommitOrder: { orderedIDs in
                pageController.commitManualTrackOrder(
                    orderedTrackIDs: orderedIDs,
                    reason: "manual-track-reorder"
                )
            },
            rowContent: { row, isSelected, continuity in
                trackRow(
                    row,
                    isSelected: isSelected,
                    selectionContinuity: continuity,
                    leadingIndexText: trackNumbers?[row.id]
                )
            },
            floatingContent: { row in
                floatingTrackCard(row, leadingIndexText: trackNumbers?[row.id])
            }
        )
    }

    private var appKitRows: some View {
        let trackNumbers = albumRowNumbers
        let layout = playlistTrackRowsLayout(rows, albumNumbers: trackNumbers, rowHeight: rowHeight(for:))
        let bottomSpacerHeight: CGFloat = 160
        let contentHeight = layout.height + bottomSpacerHeight
        let dataRevision = AppKitPlaylistRowsDataRevision(
            selectionIdentity: selectionIdentity,
            searchText: pageController.searchText,
            sourceFingerprint: pageController.page?.sourceFingerprint ?? "",
            layoutFingerprint: layout.fingerprint
        )
        let presentation = AppKitPlaylistRowsPresentation(
            currentTrackID: currentTrackID,
            revealHighlightTrackID: pageController.revealHighlightTrackID,
            interactionsEnabled: pageController.areRowSecondaryInteractionsEnabled,
            artworkLoadingEnabled: pageController.areRowArtworkLoadsEnabled,
            trackDragActive: pageController.isNativeTrackDragActive,
            colorScheme: colorScheme,
            accentColor: themeStore.accentColor,
            primaryColor: rowPrimaryColor,
            secondaryColor: rowSecondaryColor,
            tertiaryColor: rowTertiaryColor,
            artworkTintMode: settings.artworkTintMode
        )

        return ZStack(alignment: .topLeading) {
            // Keep lightweight, eagerly measured anchors so scroll targets
            // retain exact cumulative row positions as the AppKit table reuses
            // cells. AppKit draws the rows over these transparent anchors.
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: rowHeight(for: row))
                        .id(row.id)
                }
                Color.clear.frame(height: bottomSpacerHeight)
            }
            .frame(height: contentHeight, alignment: .top)
            .scrollTargetLayout()
            .accessibilityHidden(true)
            .allowsHitTesting(false)

            AppKitPlaylistTrackRowsTable(
                rows: rows,
                dataRevision: dataRevision,
                presentation: presentation,
                rowHeight: rowHeight(for:),
                rowContent: { row in
                    trackRow(
                        row,
                        isSelected: false,
                        selectionContinuity: .isolated,
                        leadingIndexText: trackNumbers?[row.id]
                    )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: rowHeight(for: row), alignment: .leading)
                },
                onRowPrepared: { index in
                    pageController.prepareRowArtwork(at: index)
                }
            )
            .frame(maxWidth: .infinity)
            .frame(height: contentHeight)
        }
    }

    private func trackRow(
        _ row: PlaylistPageRowModel,
        isSelected: Bool,
        selectionContinuity: TrackRowSelectionContinuity,
        leadingIndexText: String?
    ) -> some View {
        TrackRowView(
            model: row.trackRowModel,
            isPlaying: currentTrackID == row.id,
            isSelected: isSelected,
            selectionContinuity: selectionContinuity,
            showsSelectionBackground: false,
            enableSecondaryInteractions: pageController.areRowSecondaryInteractionsEnabled,
            enableArtworkLoading: pageController.areRowArtworkLoadsEnabled,
            revealHighlight: pageController.revealHighlightTrackID == row.id,
            leadingIndexText: leadingIndexText,
            showsArtwork: showsTrackArtwork,
            onTap: { isShiftPressed in
                if LibraryRowInput.selectionModifiersHeld { pageController.updateSelectionModifiers(held: true) }
                if pageController.isMultiselectMode {
                    pageController.handleMultiselectRowTap(
                        trackID: row.id,
                        extendingRange: isShiftPressed
                    )
                } else {
                    guard let track = pageController.latestTrackFromLibrary(trackID: row.id),
                          let page = pageController.page,
                          page.selection == libraryVM.currentSelection,
                          page.selectionIdentity == selectionIdentity,
                          let startIndex = page.queueIndexMap[row.id],
                          page.queueTracks.indices.contains(startIndex),
                          page.queueTracks[startIndex].id == row.id,
                          track.availability.isPlayable
                    else { return }
                    if case .album = selection {
                        playbackCoordinator.playTracks(
                            page.queueTracks,
                            startingAt: startIndex,
                            libraryQueueSource: .librarySelection(selectionIdentity),
                            startPolicy: .forceSequentialTemporary
                        )
                        return
                    }
                    playbackCoordinator.playTrack(
                        track,
                        inQueueFrom: page.queueTracks,
                        libraryQueueSource: .librarySelection(selectionIdentity)
                    )
                }
            },
            onLyricSnippetTap: {
                guard let startTime = row.lyricSnippetStartTime else { return }
                guard let track = pageController.latestTrackFromLibrary(trackID: row.id),
                      let page = pageController.page,
                      page.selection == libraryVM.currentSelection,
                      page.selectionIdentity == selectionIdentity,
                      let startIndex = page.queueIndexMap[row.id],
                      page.queueTracks.indices.contains(startIndex),
                      page.queueTracks[startIndex].id == row.id,
                      track.availability.isPlayable
                else { return }
                if case .album = selection {
                    playbackCoordinator.playTracks(
                        page.queueTracks,
                        startingAt: startIndex,
                        seekTo: startTime,
                        libraryQueueSource: .librarySelection(selectionIdentity),
                        startPolicy: .forceSequentialTemporary
                    )
                    return
                }
                playbackCoordinator.playTrack(
                    track,
                    inQueueFrom: page.queueTracks,
                    seekTo: startTime,
                    libraryQueueSource: .librarySelection(selectionIdentity)
                )
            },
            onRevealHighlightFinished: {
                pageController.clearRevealHighlight(for: row.id)
            },
            rowPrimaryColor: rowPrimaryColor,
            rowSecondaryColor: rowSecondaryColor,
            rowTertiaryColor: rowTertiaryColor,
            artworkTintMode: settings.artworkTintMode,
            rowColorScheme: colorScheme
        ) {
            menuBuilder(row.id)
        }
        .equatable()
        .libraryTrackDrag(
            isEnabled: !pageController.isMultiselectMode,
            title: row.trackRowModel.title,
            onSessionChanged: { pageController.setNativeTrackDragActive($0) },
            onSinkDropCompleted: {
                guard libraryVM.currentSelection == selection,
                      pageController.toolbarSelectionIdentity == selectionIdentity else { return }
                pageController.clearMultiselectState()
            },
            previewContent: { AnyView(floatingTrackCard(row, leadingIndexText: leadingIndexText)) },
            previewHeight: rowHeight(for: row)
        ) {
            LibraryTrackDragPayload(
                sessionID: libraryVM.trackDragSessionID,
                sourceSelectionIdentity: selectionIdentity,
                trackIDs: LibraryTrackDragPayload.draggedIDs(
                    startingAt: row.id,
                    selectedIDs: pageController.selectedTrackIDs,
                    orderedIDs: rows.map(\.id)
                )
            )
        }
        // NSHostingView does not inherit SwiftUI environment values from the
        // view that created its rootView. Keep the hosted AppKit table cells
        // in the same presentation and service environment as native rows.
        .environment(playbackCoordinator)
        .environment(libraryVM)
        .environment(settings)
        .environment(cacheServices)
        .environmentObject(themeStore)
        .environment(\.libraryPresentedAccentColor, themeStore.accentColor)
        .tint(themeStore.accentColor)
        .accentColor(themeStore.accentColor)
        .environment(\.colorScheme, colorScheme)
        .environment(\.motionTokens, motionTokens)
        .environment(\.motionPolicy, motionPolicy)
    }

    private func floatingTrackCard(
        _ row: PlaylistPageRowModel,
        leadingIndexText: String?
    ) -> some View {
        TrackRowView(
            model: row.trackRowModel,
            isPlaying: currentTrackID == row.id,
            isSelected: true,
            enableSecondaryInteractions: false,
            enableArtworkLoading: pageController.areRowArtworkLoadsEnabled,
            leadingIndexText: leadingIndexText,
            showsArtwork: showsTrackArtwork,
            onTap: { _ in },
            rowPrimaryColor: rowPrimaryColor,
            rowSecondaryColor: rowSecondaryColor,
            rowTertiaryColor: rowTertiaryColor,
            artworkTintMode: settings.artworkTintMode,
            rowColorScheme: colorScheme
        ) {
            EmptyView()
        }
        .equatable()
        .environment(cacheServices)
        .environmentObject(themeStore)
        .environment(\.libraryPresentedAccentColor, themeStore.accentColor)
        .tint(themeStore.accentColor)
        .accentColor(themeStore.accentColor)
        .environment(\.colorScheme, colorScheme)
        .environment(\.motionTokens, motionTokens)
        .environment(\.motionPolicy, motionPolicy)
    }

    /// Album pages use the catalog position as the row's identifying mark.
    /// Repeating the album cover on every row adds no information there, so
    /// the shared row leaves that column to the number.
    private var showsTrackArtwork: Bool {
        if case .album = selection { return false }
        return true
    }

    /// Album pages number their rows. After an online catalog lookup the
    /// number is the absolute catalog position, so missing tracks leave gaps;
    /// an album that never consulted the catalog uses 1...n without gaps.
    private var albumRowNumbers: [UUID: String]? {
        guard case .album(let key) = selection else { return nil }
        if libraryVM.trackSortKey == .custom,
           let entry = libraryVM.albumEntries.first(where: { $0.canonicalKey == key }),
           let catalogNumbers = entry.catalogTrackNumbers,
           !catalogNumbers.isEmpty {
            var numbers: [UUID: String] = [:]
            numbers.reserveCapacity(queueTracks.count)
            for track in queueTracks {
                numbers[track.id] = catalogNumbers[track.id].map(String.init) ?? "–"
            }
            return numbers
        }

        var numbers: [UUID: String] = [:]
        numbers.reserveCapacity(queueTracks.count)
        for (index, track) in queueTracks.enumerated() {
            numbers[track.id] = String(index + 1)
        }
        return numbers
    }

    private func rowHeight(for row: PlaylistPageRowModel) -> CGFloat {
        let snippet = row.lyricSnippetLine?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return snippet.isEmpty
            ? Constants.Layout.TrackRow.height
            : Constants.Layout.TrackRow.lyricSnippetHeight
    }
}

private struct AppKitPlaylistRowsDataRevision: Equatable {
    let selectionIdentity: String
    let searchText: String
    let sourceFingerprint: String
    let layoutFingerprint: Int
}

private struct AppKitPlaylistRowsPresentation: Equatable {
    let currentTrackID: UUID?
    let revealHighlightTrackID: UUID?
    let interactionsEnabled: Bool
    let artworkLoadingEnabled: Bool
    let trackDragActive: Bool
    let colorScheme: ColorScheme
    let accentColor: Color
    let primaryColor: Color
    let secondaryColor: Color
    let tertiaryColor: Color
    let artworkTintMode: AppSettings.ArtworkTintMode
}

extension AppKitPlaylistRowsPresentation {
    func refreshScope(comparedTo previous: Self) -> PlaylistTrackRefreshScope {
        let globalChanged = interactionsEnabled != previous.interactionsEnabled
            || artworkLoadingEnabled != previous.artworkLoadingEnabled
            || trackDragActive != previous.trackDragActive
            || colorScheme != previous.colorScheme
            || accentColor != previous.accentColor
            || primaryColor != previous.primaryColor
            || secondaryColor != previous.secondaryColor
            || tertiaryColor != previous.tertiaryColor
            || artworkTintMode != previous.artworkTintMode
        return playlistTrackRefreshScope(
            previousTrackID: previous.currentTrackID,
            currentTrackID: currentTrackID,
            previousHighlightID: previous.revealHighlightTrackID,
            currentHighlightID: revealHighlightTrackID,
            globalPresentationChanged: globalChanged
        )
    }
}

private struct AppKitPlaylistTrackRowsTable<RowContent: View>: NSViewRepresentable {
    let rows: [PlaylistPageRowModel]
    let dataRevision: AppKitPlaylistRowsDataRevision
    let presentation: AppKitPlaylistRowsPresentation
    let rowHeight: (PlaylistPageRowModel) -> CGFloat
    let rowContent: (PlaylistPageRowModel) -> RowContent
    let onRowPrepared: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AppKitPlaylistRowsContainerView {
        let container = AppKitPlaylistRowsContainerView()
        let tableView = container.tableView
        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        context.coordinator.attach(tableView: tableView)
        return container
    }

    func updateNSView(_ nsView: AppKitPlaylistRowsContainerView, context: Context) {
        context.coordinator.update(
            rows: rows,
            dataRevision: dataRevision,
            presentation: presentation,
            rowHeight: rowHeight,
            rowContent: rowContent,
            onRowPrepared: onRowPrepared
        )
    }

    static func dismantleNSView(_ nsView: AppKitPlaylistRowsContainerView, coordinator: Coordinator) {
        nsView.tableView.delegate = nil
        nsView.tableView.dataSource = nil
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private weak var tableView: NSTableView?
        private var rows: [PlaylistPageRowModel] = []
        private var rowHeight: ((PlaylistPageRowModel) -> CGFloat)?
        private var rowContent: ((PlaylistPageRowModel) -> RowContent)?
        private var dataRevision: AppKitPlaylistRowsDataRevision?
        private var presentation: AppKitPlaylistRowsPresentation?
        private var onRowPrepared: ((Int) -> Void)?
        private var refreshOwedFromDrag = false

        private let cellIdentifier = NSUserInterfaceItemIdentifier("PlaylistTrackHostingCell")
        private let cells = NSHashTable<AppKitPlaylistTrackCellView<RowContent>>.weakObjects()

        func attach(tableView: NSTableView) {
            self.tableView = tableView
        }

        func detach() {
            // Include cells already held by AppKit's reuse queue.
            for cell in cells.allObjects { cell.releaseHostedContent() }
            cells.removeAllObjects()
            tableView = nil
            rows = []
            rowHeight = nil
            rowContent = nil
            dataRevision = nil
            presentation = nil
            onRowPrepared = nil
            refreshOwedFromDrag = false
        }

        func update(
            rows: [PlaylistPageRowModel],
            dataRevision: AppKitPlaylistRowsDataRevision,
            presentation: AppKitPlaylistRowsPresentation,
            rowHeight: @escaping (PlaylistPageRowModel) -> CGFloat,
            rowContent: @escaping (PlaylistPageRowModel) -> RowContent,
            onRowPrepared: @escaping (Int) -> Void
        ) {
            // Reloading a hosting cell destroys its active SwiftUI gesture.
            // Apply playback/library presentation changes after mouse-up and
            // the drop animation, using the latest inputs from SwiftUI.
            //
            // Returning here also leaves the stored presentation unadvanced,
            // so a drag end would otherwise look like "nothing changed". Record
            // that a refresh is owed and apply it, unscoped, once the drag is over.
            if presentation.trackDragActive, self.dataRevision != nil {
                refreshOwedFromDrag = true
                return
            }
            let previousPresentation = self.presentation
            let dataChanged = self.dataRevision != dataRevision
            let presentationChanged = previousPresentation != presentation
            let owedFromDrag = refreshOwedFromDrag
            refreshOwedFromDrag = false

            self.rows = rows
            self.rowHeight = rowHeight
            self.rowContent = rowContent
            self.dataRevision = dataRevision
            self.presentation = presentation
            self.onRowPrepared = onRowPrepared

            guard let tableView else { return }
            switch playlistTrackTableUpdateAction(
                dataChanged: dataChanged,
                owedFromDrag: owedFromDrag,
                presentationChanged: presentationChanged,
                scopedRefresh: {
                    previousPresentation.map { presentation.refreshScope(comparedTo: $0) } ?? .all
                }
            ) {
            case .none:
                break
            case .reloadData:
                tableView.reloadData()
            case .refresh(let scope):
                refreshHostedRows(in: tableView, scope: scope)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard rows.indices.contains(row), let rowHeight else { return Constants.Layout.TrackRow.height }
            return rowHeight(rows[row])
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row), let rowContent else { return nil }
            let cell = (tableView.makeView(withIdentifier: cellIdentifier, owner: self) as? AppKitPlaylistTrackCellView<RowContent>)
                ?? AppKitPlaylistTrackCellView<RowContent>(identifier: cellIdentifier)
            cells.add(cell)
            let rowModel = rows[row]
            cell.setRootView(rowContent(rowModel), trackModel: rowModel.trackRowModel)
            // Lets the cover warmup follow the rows the table is building.
            onRowPrepared?(row)
            return cell
        }

        func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
            // Keep the hosted SwiftUI graph while the cell waits in the reuse
            // queue. Rebuilding it for every row that scrolls back in costs a
            // full hosting-view setup per row and drops the cover the row had
            // already decoded. The pool stays bounded by the visible height.
        }

        func selectionShouldChange(in tableView: NSTableView) -> Bool {
            false
        }

        private func refreshHostedRows(in tableView: NSTableView, scope: PlaylistTrackRefreshScope) {
            guard let rowContent else { return }
            tableView.enumerateAvailableRowViews { rowView, index in
                guard self.rows.indices.contains(index),
                      let cell = rowView.view(atColumn: 0) as? AppKitPlaylistTrackCellView<RowContent>
                else { return }
                let row = self.rows[index]
                let trackModel = row.trackRowModel
                guard shouldRefreshPlaylistTrackRow(
                    trackID: row.id,
                    scope: scope,
                    rowChanged: cell.representedTrackModel != trackModel
                ) else { return }
                cell.setRootView(rowContent(row), trackModel: trackModel)
            }
        }
    }
}

@MainActor
private final class AppKitPlaylistRowsContainerView: NSView {
    let tableView = NSTableView(frame: .zero)
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("PlaylistTrackColumn"))

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        tableView.style = .plain
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .none
        tableView.gridStyleMask = []
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.allowsColumnSelection = false
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = false
        tableView.usesAutomaticRowHeights = false
        tableView.rowHeight = Constants.Layout.TrackRow.height
        tableView.focusRingType = .none
        tableView.autoresizingMask = [.width, .height]
        addSubview(tableView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        if tableView.frame != bounds { tableView.frame = bounds }
        if column.width != bounds.width { column.width = bounds.width }
    }
}

@MainActor
private final class AppKitPlaylistTrackCellView<Content: View>: NSTableCellView {
    private var hostingView: NSHostingView<Content>?
    private var hostingConstraints: [NSLayoutConstraint] = []
    private(set) var representedTrackModel: TrackRowModel?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func setRootView(_ rootView: Content, trackModel: TrackRowModel) {
        representedTrackModel = trackModel
        if let hostingView {
            hostingView.rootView = rootView
            return
        }

        let hostingView = NSHostingView(rootView: rootView)
        // NSTableView and the cell constraints own this row's dimensions.
        hostingView.sizingOptions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        hostingConstraints = [
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ]
        NSLayoutConstraint.activate(hostingConstraints)
        self.hostingView = hostingView
    }

    func releaseHostedContent() {
        guard let hostingView else { return }
        representedTrackModel = nil
        if let responder = window?.firstResponder as? NSView,
           responder === hostingView || responder.isDescendant(of: hostingView) {
            window?.makeFirstResponder(nil)
        }
        NSLayoutConstraint.deactivate(hostingConstraints)
        hostingConstraints.removeAll()
        hostingView.removeFromSuperview()
        self.hostingView = nil
    }
}

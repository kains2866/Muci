import Foundation

enum PlaylistTrackRefreshScope: Equatable {
    case all
    case tracks(Set<UUID>)
}

func playlistTrackRefreshScope(
    previousTrackID: UUID?,
    currentTrackID: UUID?,
    previousHighlightID: UUID?,
    currentHighlightID: UUID?,
    globalPresentationChanged: Bool
) -> PlaylistTrackRefreshScope {
    guard !globalPresentationChanged else { return .all }

    var affected = Set<UUID>()
    if previousTrackID != currentTrackID {
        affected.formUnion([previousTrackID, currentTrackID].compactMap { $0 })
    }
    if previousHighlightID != currentHighlightID {
        affected.formUnion([previousHighlightID, currentHighlightID].compactMap { $0 })
    }
    return .tracks(affected)
}

func shouldRefreshPlaylistTrackRow(
    trackID: UUID,
    scope: PlaylistTrackRefreshScope,
    rowChanged: @autoclosure () -> Bool
) -> Bool {
    switch scope {
    case .all:
        return true
    case .tracks(let ids):
        return ids.contains(trackID) || rowChanged()
    }
}

func playlistTrackRowsLayout<Row: Identifiable>(
    _ rows: [Row],
    albumNumbers: [UUID: String]?,
    rowHeight: (Row) -> CGFloat
) -> (height: CGFloat, fingerprint: Int) where Row.ID == UUID {
    var hasher = Hasher()
    hasher.combine(rows.count)
    var height: CGFloat = 0
    for row in rows {
        let itemHeight = rowHeight(row)
        hasher.combine(row.id)
        hasher.combine(itemHeight)
        if let albumNumbers { hasher.combine(albumNumbers[row.id]) }
        height += itemHeight
    }
    return (height, hasher.finalize())
}

enum TrackRowReuseResolver {
    static func resolvedArtwork<Image>(
        currentIdentity: String,
        loadedIdentity: String?,
        loadedImage: Image?,
        cachedImage: () -> Image?
    ) -> Image? {
        if loadedIdentity == currentIdentity, let loadedImage {
            return loadedImage
        }
        return cachedImage()
    }

    static func resolvedAccent<Accent>(
        isRichMode: Bool,
        isMissing: Bool,
        currentCacheKey: String,
        loadedCacheKey: String?,
        loadedAccent: Accent?,
        cachedAccent: () -> Accent?
    ) -> Accent? {
        guard isRichMode, !isMissing else { return nil }
        if loadedCacheKey == currentCacheKey, let loadedAccent {
            return loadedAccent
        }
        return cachedAccent()
    }
}

enum PlaylistTrackTableUpdateAction: Equatable {
    case none
    case reloadData
    case refresh(PlaylistTrackRefreshScope)
}

/// Resolves what `NSTableView` update work is needed after SwiftUI delivers
/// new inputs. `update` returns early while a native drag is active so the
/// hosted SwiftUI gesture is never torn down, which leaves the stored
/// presentation unadvanced. Once the drag ends, `owedFromDrag` forces a full
/// refresh unless `dataChanged` already triggers `reloadData()`.
func playlistTrackTableUpdateAction(
    dataChanged: Bool,
    owedFromDrag: Bool,
    presentationChanged: Bool,
    scopedRefresh: () -> PlaylistTrackRefreshScope
) -> PlaylistTrackTableUpdateAction {
    if dataChanged { return .reloadData }
    if owedFromDrag { return .refresh(.all) }
    if presentationChanged { return .refresh(scopedRefresh()) }
    return .none
}

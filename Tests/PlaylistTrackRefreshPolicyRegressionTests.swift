import Foundation

@main
struct PlaylistTrackRefreshPolicyRegressionTests {
    private struct StubRow: Identifiable {
        let id: UUID
        let height: CGFloat
    }

    static func main() {
        var failures: [String] = []
        let trackA = UUID()
        let trackB = UUID()
        let trackC = UUID()

        // 1. Playback change scopes to old and new tracks only.
        let playbackScope = playlistTrackRefreshScope(
            previousTrackID: trackA,
            currentTrackID: trackB,
            previousHighlightID: nil,
            currentHighlightID: nil,
            globalPresentationChanged: false
        )
        if playbackScope != .tracks([trackA, trackB]) {
            failures.append("Expected playback change scope to target only previous and current track IDs")
        }

        // 2. Highlight change scopes to affected track IDs only.
        let highlightScope = playlistTrackRefreshScope(
            previousTrackID: trackA,
            currentTrackID: trackA,
            previousHighlightID: nil,
            currentHighlightID: trackC,
            globalPresentationChanged: false
        )
        if highlightScope != .tracks([trackC]) {
            failures.append("Expected reveal highlight change to target only highlighted track")
        }

        // 3. Global presentation change forces full refresh.
        let globalScope = playlistTrackRefreshScope(
            previousTrackID: trackA,
            currentTrackID: trackA,
            previousHighlightID: nil,
            currentHighlightID: nil,
            globalPresentationChanged: true
        )
        if globalScope != .all {
            failures.append("Expected global presentation change to return .all")
        }

        // 4. shouldRefreshPlaylistTrackRow honors scope and rowChanged fallback.
        if !shouldRefreshPlaylistTrackRow(trackID: trackA, scope: playbackScope, rowChanged: false) {
            failures.append("Affected track should refresh")
        }
        if shouldRefreshPlaylistTrackRow(trackID: trackC, scope: playbackScope, rowChanged: false) {
            failures.append("Unaffected unchanged track should not refresh")
        }
        if !shouldRefreshPlaylistTrackRow(trackID: trackC, scope: playbackScope, rowChanged: true) {
            failures.append("Unaffected track with changed row data must refresh")
        }
        if !shouldRefreshPlaylistTrackRow(trackID: trackC, scope: .all, rowChanged: false) {
            failures.append(".all scope must refresh every row")
        }

        // 5. playlistTrackRowsLayout reflects heights and album numbers in fingerprint.
        let rows = [StubRow(id: trackA, height: 52), StubRow(id: trackB, height: 68)]
        let layout1 = playlistTrackRowsLayout(rows, albumNumbers: nil, rowHeight: \.height)
        let layout2 = playlistTrackRowsLayout(rows, albumNumbers: [trackA: "1", trackB: "2"], rowHeight: \.height)
        let rowsTaller = [StubRow(id: trackA, height: 52), StubRow(id: trackB, height: 80)]
        let layout3 = playlistTrackRowsLayout(rowsTaller, albumNumbers: nil, rowHeight: \.height)
        if layout1.height != 120 {
            failures.append("Expected layout height 120, got \(layout1.height)")
        }
        if layout1.fingerprint == layout2.fingerprint {
            failures.append("Expected album number change to alter layout fingerprint")
        }
        if layout1.fingerprint == layout3.fingerprint || layout3.height != 132 {
            failures.append("Expected row height change to alter layout height and fingerprint")
        }

        // 6. TrackRowReuseResolver prevents stale artwork when cell is reused.
        var cacheLookups = 0
        let sameIdentityImage = TrackRowReuseResolver.resolvedArtwork(
            currentIdentity: "art-A",
            loadedIdentity: "art-A",
            loadedImage: "img-A",
            cachedImage: {
                cacheLookups += 1
                return "cached-A"
            }
        )
        if sameIdentityImage != "img-A" || cacheLookups != 0 {
            failures.append("Matching loaded identity should reuse loadedImage without cache lookup")
        }

        let reusedUncachedImage: String? = TrackRowReuseResolver.resolvedArtwork(
            currentIdentity: "art-B",
            loadedIdentity: "art-A",
            loadedImage: "img-A",
            cachedImage: { nil }
        )
        if reusedUncachedImage != nil {
            failures.append("Reused cell with uncached new identity must NOT return stale previous image")
        }

        let reusedCachedImage = TrackRowReuseResolver.resolvedArtwork(
            currentIdentity: "art-B",
            loadedIdentity: "art-A",
            loadedImage: "img-A",
            cachedImage: { "cached-B" }
        )
        if reusedCachedImage != "cached-B" {
            failures.append("Reused cell with cached new identity must synchronously return cached image")
        }

        // 7. TrackRowReuseResolver prevents stale rich accent on reuse or missing/non-rich rows.
        let reusedStaleAccent: String? = TrackRowReuseResolver.resolvedAccent(
            isRichMode: true,
            isMissing: false,
            currentCacheKey: "key-B",
            loadedCacheKey: "key-A",
            loadedAccent: "accent-A",
            cachedAccent: { nil }
        )
        if reusedStaleAccent != nil {
            failures.append("Reused cell must not leak previous track's rich accent color")
        }

        let nonRichAccent: String? = TrackRowReuseResolver.resolvedAccent(
            isRichMode: false,
            isMissing: false,
            currentCacheKey: "key-A",
            loadedCacheKey: "key-A",
            loadedAccent: "accent-A",
            cachedAccent: { "cached-A" }
        )
        if nonRichAccent != nil {
            failures.append("Non-rich mode must return nil accent")
        }

        let missingAccent: String? = TrackRowReuseResolver.resolvedAccent(
            isRichMode: true,
            isMissing: true,
            currentCacheKey: "key-A",
            loadedCacheKey: "key-A",
            loadedAccent: "accent-A",
            cachedAccent: { "cached-A" }
        )
        if missingAccent != nil {
            failures.append("Missing track must return nil accent")
        }

        let reusedCachedAccent = TrackRowReuseResolver.resolvedAccent(
            isRichMode: true,
            isMissing: false,
            currentCacheKey: "key-B",
            loadedCacheKey: "key-A",
            loadedAccent: "accent-A",
            cachedAccent: { "accent-B" }
        )
        if reusedCachedAccent != "accent-B" {
            failures.append("Reused cell in rich mode must synchronously resolve new cached accent")
        }

        // 8. playlistTrackRowsRefreshOwed forces a full refresh after a drag.
        let owedAfterDrag = playlistTrackRowsRefreshOwed(
            dataChanged: false, presentationChanged: false, refreshOwedFromDrag: true
        )
        if owedAfterDrag != .all {
            failures.append("A drag that swallowed updates must owe a full refresh afterwards")
        }
        let owedForPresentationChange = playlistTrackRowsRefreshOwed(
            dataChanged: false, presentationChanged: true, refreshOwedFromDrag: false
        )
        if owedForPresentationChange != .all {
            failures.append("A presentation change must owe a full refresh")
        }
        let nothingOwed = playlistTrackRowsRefreshOwed(
            dataChanged: false, presentationChanged: false, refreshOwedFromDrag: false
        )
        if nothingOwed != nil {
            failures.append("No row scan is owed when nothing changed")
        }
        let reloadHandlesIt = playlistTrackRowsRefreshOwed(
            dataChanged: true, presentationChanged: false, refreshOwedFromDrag: true
        )
        if reloadHandlesIt != nil {
            failures.append("reloadData already rebuilds every cell, so no extra scan is owed")
        }

        if !failures.isEmpty {
            for failure in failures {
                fputs("FAIL: \(failure)\n", stderr)
            }
            exit(1)
        }
        print("PASS: PlaylistTrackRefreshPolicyRegressionTests")
    }
}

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

        // 4. shouldRefreshPlaylistTrackRow honors scope, rowChanged fallback, and lazy short-circuiting.
        var rowChangedEvalCount = 0
        func evaluateRowChanged(_ value: Bool) -> Bool {
            rowChangedEvalCount += 1
            return value
        }

        if !shouldRefreshPlaylistTrackRow(trackID: trackA, scope: playbackScope, rowChanged: evaluateRowChanged(false)) {
            failures.append("Affected track should refresh")
        }
        if rowChangedEvalCount != 0 {
            failures.append("Affected track in scope must short-circuit rowChanged autoclosure")
        }
        if shouldRefreshPlaylistTrackRow(trackID: trackC, scope: playbackScope, rowChanged: evaluateRowChanged(false)) {
            failures.append("Unaffected unchanged track should not refresh")
        }
        if rowChangedEvalCount != 1 {
            failures.append("Unaffected track must evaluate rowChanged autoclosure once")
        }
        if !shouldRefreshPlaylistTrackRow(trackID: trackC, scope: playbackScope, rowChanged: evaluateRowChanged(true)) {
            failures.append("Unaffected track with changed row data must refresh")
        }
        if rowChangedEvalCount != 2 {
            failures.append("Unaffected track with changed row data must evaluate rowChanged autoclosure")
        }
        if !shouldRefreshPlaylistTrackRow(trackID: trackC, scope: .all, rowChanged: evaluateRowChanged(false)) {
            failures.append(".all scope must refresh every row")
        }
        if rowChangedEvalCount != 2 {
            failures.append(".all scope must short-circuit rowChanged autoclosure")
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

        // 8. playlistTrackTableUpdateAction matches Coordinator.update decisions.
        var scopeEvalCount = 0
        func nextScopedRefresh() -> PlaylistTrackRefreshScope {
            scopeEvalCount += 1
            return .tracks([trackA, trackB])
        }

        let reloadAction = playlistTrackTableUpdateAction(
            dataChanged: true,
            owedFromDrag: true,
            presentationChanged: true,
            scopedRefresh: nextScopedRefresh
        )
        if reloadAction != .reloadData || scopeEvalCount != 0 {
            failures.append("dataChanged must reloadData without evaluating scopedRefresh")
        }

        let dragOwedAction = playlistTrackTableUpdateAction(
            dataChanged: false,
            owedFromDrag: true,
            presentationChanged: false,
            scopedRefresh: nextScopedRefresh
        )
        if dragOwedAction != .refresh(.all) || scopeEvalCount != 0 {
            failures.append("A drag that swallowed updates must force .refresh(.all) without evaluating scopedRefresh")
        }

        let dragOwedWithPresentationAction = playlistTrackTableUpdateAction(
            dataChanged: false,
            owedFromDrag: true,
            presentationChanged: true,
            scopedRefresh: nextScopedRefresh
        )
        if dragOwedWithPresentationAction != .refresh(.all) || scopeEvalCount != 0 {
            failures.append("Post-drag owed refresh must take precedence over scoped presentation refresh")
        }

        let scopedAction = playlistTrackTableUpdateAction(
            dataChanged: false,
            owedFromDrag: false,
            presentationChanged: true,
            scopedRefresh: nextScopedRefresh
        )
        if scopedAction != .refresh(.tracks([trackA, trackB])) || scopeEvalCount != 1 {
            failures.append("Presentation change without drag debt must use scopedRefresh")
        }

        let idleAction = playlistTrackTableUpdateAction(
            dataChanged: false,
            owedFromDrag: false,
            presentationChanged: false,
            scopedRefresh: nextScopedRefresh
        )
        if idleAction != .none || scopeEvalCount != 1 {
            failures.append("Unchanged update must return .none without evaluating scopedRefresh")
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

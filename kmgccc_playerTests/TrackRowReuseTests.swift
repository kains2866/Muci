import AppKit
import SwiftUI
import XCTest
@testable import kmgccc_player

@MainActor
final class TrackRowReuseTests: XCTestCase {
    private func makeTestImage(color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 8, height: 8))
        image.lockFocus()
        color.setFill()
        NSBezierPath.fill(NSRect(x: 0, y: 0, width: 8, height: 8))
        image.unlockFocus()
        return image
    }

    private func makeRowModel(
        id: UUID,
        title: String,
        artworkIdentity: String,
        artworkData: Data? = nil,
        isMissing: Bool = false
    ) -> TrackRowModel {
        TrackRowModel(
            id: id,
            title: title,
            artist: "Artist",
            lyricSnippetLine: nil,
            lyricSnippetStartTime: nil,
            lyricHighlightRanges: [],
            durationText: "3:00",
            artworkData: artworkData,
            artworkFileURL: nil,
            artworkIdentity: artworkIdentity,
            isMissing: isMissing
        )
    }

    func testTrackRowModelEqualitySkipsArtworkDataBytes() {
        let id = UUID()
        let lhs = makeRowModel(id: id, title: "Song", artworkIdentity: "id-1", artworkData: Data([0x01, 0x02]))
        let rhs = makeRowModel(id: id, title: "Song", artworkIdentity: "id-1", artworkData: Data([0xFF, 0xFE]))
        XCTAssertEqual(lhs, rhs)
    }

    func testReuseResolverWithFastArtworkMemoryCacheReturnsNewCachedCoverSynchronously() {
        let cache = FastArtworkMemoryCache.shared
        let trackA = makeRowModel(id: UUID(), title: "A", artworkIdentity: "reuse-test-A-\(UUID().uuidString)")
        let trackB = makeRowModel(id: UUID(), title: "B", artworkIdentity: "reuse-test-B-\(UUID().uuidString)")
        let trackC = makeRowModel(id: UUID(), title: "C", artworkIdentity: "reuse-test-C-\(UUID().uuidString)")

        let imageA = makeTestImage(color: .systemRed)
        let imageB = makeTestImage(color: .systemBlue)
        cache.store(imageA, forKey: trackA.highArtworkCacheKey)
        cache.store(imageB, forKey: trackB.highArtworkCacheKey)

        // Recycled from A -> B (B is cached): immediately resolves imageB.
        let resolvedB = TrackRowReuseResolver.resolvedArtwork(
            currentIdentity: trackB.artworkIdentity,
            loadedIdentity: trackA.artworkIdentity,
            loadedImage: imageA,
            cachedImage: { cache.image(forKey: trackB.highArtworkCacheKey) }
        )
        XCTAssertTrue(resolvedB === imageB)

        // Recycled from A -> C (C is not cached): returns nil instead of stale imageA.
        let resolvedC = TrackRowReuseResolver.resolvedArtwork(
            currentIdentity: trackC.artworkIdentity,
            loadedIdentity: trackA.artworkIdentity,
            loadedImage: imageA,
            cachedImage: { cache.image(forKey: trackC.highArtworkCacheKey) }
        )
        XCTAssertNil(resolvedC)
    }

    func testReuseResolverWithFastArtworkMemoryCacheResolvesRichAccent() {
        let cache = FastArtworkMemoryCache.shared
        let trackA = makeRowModel(id: UUID(), title: "A", artworkIdentity: "accent-test-A-\(UUID().uuidString)")
        let trackB = makeRowModel(id: UUID(), title: "B", artworkIdentity: "accent-test-B-\(UUID().uuidString)")
        let trackC = makeRowModel(id: UUID(), title: "C", artworkIdentity: "accent-test-C-\(UUID().uuidString)")

        cache.storeAccent(.systemRed, forKey: trackA.highArtworkCacheKey)
        cache.storeAccent(.systemGreen, forKey: trackB.highArtworkCacheKey)

        let resolvedB = TrackRowReuseResolver.resolvedAccent(
            isRichMode: true,
            isMissing: false,
            currentCacheKey: trackB.highArtworkCacheKey,
            loadedCacheKey: trackA.highArtworkCacheKey,
            loadedAccent: NSColor.systemRed,
            cachedAccent: { cache.accent(forKey: trackB.highArtworkCacheKey)?.color }
        )
        XCTAssertEqual(resolvedB, .systemGreen)

        let resolvedC = TrackRowReuseResolver.resolvedAccent(
            isRichMode: true,
            isMissing: false,
            currentCacheKey: trackC.highArtworkCacheKey,
            loadedCacheKey: trackA.highArtworkCacheKey,
            loadedAccent: NSColor.systemRed,
            cachedAccent: { cache.accent(forKey: trackC.highArtworkCacheKey)?.color }
        )
        XCTAssertNil(resolvedC)
    }

    func testThumbnailArrivalIsAdoptedOnlyWhenStoredIdentityIsStale() {
        let identity = "thumbnail-test-\(UUID().uuidString)"
        // Row rendered a placeholder (nothing stored) and its own cover arrives: adopt.
        XCTAssertTrue(TrackRowView<EmptyView>.shouldAdoptThumbnail(
            notificationCacheKey: "key-B", currentCacheKey: "key-B",
            loadedIdentity: nil, currentIdentity: identity
        ))
        // Recycled row still holds track A's cover, track B's cover arrives: adopt.
        XCTAssertTrue(TrackRowView<EmptyView>.shouldAdoptThumbnail(
            notificationCacheKey: "key-B", currentCacheKey: "key-B",
            loadedIdentity: "identity-A", currentIdentity: identity
        ))
        // The row already shows this identity's cover: ignore (no needless redraw).
        XCTAssertFalse(TrackRowView<EmptyView>.shouldAdoptThumbnail(
            notificationCacheKey: "key-B", currentCacheKey: "key-B",
            loadedIdentity: identity, currentIdentity: identity
        ))
        // A notification for a different cache key (e.g. another scale): ignore.
        XCTAssertFalse(TrackRowView<EmptyView>.shouldAdoptThumbnail(
            notificationCacheKey: "key-other", currentCacheKey: "key-B",
            loadedIdentity: nil, currentIdentity: identity
        ))
    }

    func testRevealChangeActionAvoidsDuplicateAnimationOnReuse() {
        let trackA = UUID()
        let trackB = UUID()

        // Recycled cell moving from non-highlighted A to highlighted B triggers one reset+play action.
        XCTAssertEqual(
            TrackRowView<EmptyView>.revealChangeAction(
                previousTrackID: trackA,
                currentTrackID: trackB,
                currentHighlighted: true
            ),
            .resetForReuse(playReveal: true)
        )
        // Recycled cell moving from A to non-highlighted B resets without playing.
        XCTAssertEqual(
            TrackRowView<EmptyView>.revealChangeAction(
                previousTrackID: trackA,
                currentTrackID: trackB,
                currentHighlighted: false
            ),
            .resetForReuse(playReveal: false)
        )
        // Same track becoming highlighted plays reveal once.
        XCTAssertEqual(
            TrackRowView<EmptyView>.revealChangeAction(
                previousTrackID: trackA,
                currentTrackID: trackA,
                currentHighlighted: true
            ),
            .play
        )
        // Same track clearing highlight does not interrupt natural fade-out.
        XCTAssertEqual(
            TrackRowView<EmptyView>.revealChangeAction(
                previousTrackID: trackA,
                currentTrackID: trackA,
                currentHighlighted: false
            ),
            .none
        )
    }
}

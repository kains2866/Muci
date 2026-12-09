import AppKit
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
    }
}

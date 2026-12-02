import AppKit
import SwiftUI
import XCTest
@testable import kmgccc_player

@MainActor
final class MusicSettingsRenderTests: XCTestCase {
    func testNativeEnrichmentStatusContentDoesNotRenderAnInnerSurface() throws {
        let fixture = try makeEnrichmentStatusFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let size = NSSize(width: 560, height: 520)
        let dialog = EnrichmentStatusDialogView(service: fixture.service, onClose: {})
        XCTAssertFalse(dialog.rendersSurface)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let panel = AppPopupWindowChrome.makeUtilityPanel(title: "Enrichment", contentSize: size, closable: true)
            defer { panel.close() }
            panel.appearance = NSAppearance(named: appearance)
            let root = dialog
                .environmentObject(ThemeStore.shared)
                .preferredColorScheme(appearance == .darkAqua ? .dark : .light)
                .frame(width: size.width, height: size.height)
            let hosting = NSHostingView(rootView: root)
            hosting.sizingOptions = []
            panel.contentView = hosting
            hosting.layoutSubtreeIfNeeded()

            let image = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: image)
            let topCenter = try XCTUnwrap(image.colorAt(x: image.pixelsWide / 2, y: 4))
            XCTAssertEqual(topCenter.alphaComponent, 0, accuracy: 0.01, "\(appearance.rawValue) content top edge")
        }
    }

    func testLongPathContentRendersNonblankAt500Points() throws {
        let size = NSSize(width: 500, height: 620)
        let root = MusicSettingsContent(model: MusicSettingsContent.longPathFixture)
            .frame(width: size.width)
            .padding(16)
            .environmentObject(ThemeStore.shared)
            .foregroundStyle(Color.black)
            .background(Color.white)
        let hosting = NSHostingView(rootView: root.preferredColorScheme(.light))
        hosting.appearance = NSAppearance(named: .aqua)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()

        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let bitmap = try XCTUnwrap(rep.bitmapData)
        let byteCount = rep.bytesPerRow * rep.pixelsHigh
        let bytes = UnsafeBufferPointer(start: bitmap, count: byteCount)
        let samplingStride = max(1, byteCount / 20_000)
        let sampledBytes = stride(from: 0, to: byteCount, by: samplingStride).map { bytes[$0] }

        XCTAssertEqual(hosting.bounds.width, 500)
        XCTAssertEqual(rep.pixelsWide, 500 * Int(NSScreen.main?.backingScaleFactor ?? 2))
        XCTAssertGreaterThan(Set(sampledBytes).count, 8)
        XCTAssertGreaterThan(png.count, 10_000)

        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "music-settings-500pt"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func makeEnrichmentStatusFixture() throws -> (root: URL, service: ImportEnrichmentService) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let paths = kmgccc_player.LibraryPaths(rootURL: root)
        try paths.createRequiredDirectories()
        let caches = LibraryCacheServices(paths: paths)
        let service = ImportEnrichmentService(
            repository: StubLibraryRepository(),
            qqMusicCoverService: caches.qqMusicCoverService,
            artistArtworkProviderCoordinator: caches.artistArtworkProviderCoordinator,
            lyricsSearchCoordinator: caches.lyricsSearchCoordinator,
            amllDBService: caches.amllDBService
        )
        return (root, service)
    }
}

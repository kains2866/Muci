import AppKit
import SwiftUI
import XCTest
@testable import kmgccc_player

@MainActor
final class LibrarySetupRenderTests: XCTestCase {
    func testStorageStepFillsNativeWindowInLightAndDarkAppearances() throws {
        let size = NSSize(width: 500, height: 430)
        let flow = LibrarySetupViewModel()
        flow.present(.setup(.referenced))

        for scheme in [ColorScheme.light, .dark] {
            let root = LibrarySetupFlow(flow: flow, registry: MusicLibraryRegistry(), onChange: {})
                .environmentObject(ThemeStore.shared)
                .environment(\.colorScheme, scheme)
                .frame(width: size.width, height: size.height)
            let renderer = ImageRenderer(content: root)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            let scale = bitmap.pixelsWide / Int(size.width)
            XCTAssertTrue(
                containsVisiblePixels(in: bitmap, x: (72 * scale)..<(220 * scale), y: (24 * scale)..<(46 * scale)),
                "The storage heading must sit directly under the native title bar in \(scheme)"
            )
            let middle = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide - 8, y: bitmap.pixelsHigh / 2))
            XCTAssertEqual(middle.alphaComponent, 0, accuracy: 0.01, "The window edge stays clear in \(scheme)")
        }
    }

    private func containsVisiblePixels(in bitmap: NSBitmapImageRep, x: Range<Int>, y: Range<Int>) -> Bool {
        for row in stride(from: y.lowerBound, to: y.upperBound, by: 2) {
            for column in stride(from: x.lowerBound, to: x.upperBound, by: 2) {
                if let pixel = bitmap.colorAt(x: column, y: row), pixel.alphaComponent > 0.5 {
                    return true
                }
            }
        }
        return false
    }
}

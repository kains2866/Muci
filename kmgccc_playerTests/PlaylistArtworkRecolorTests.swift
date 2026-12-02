import AppKit
import XCTest
@testable import kmgccc_player

final class PlaylistArtworkRecolorTests: XCTestCase {
    func testRecolorPreservesLegacyPixelValuesIncludingAlpha() throws {
        let width = 256
        let height = 17
        let input = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB, bitmapFormat: .alphaNonpremultiplied,
            bytesPerRow: width * 4, bitsPerPixel: 32
        ))
        let bytes = try XCTUnwrap(input.bitmapData)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * input.bytesPerRow + 4 * x
                bytes[i] = UInt8(x)
                bytes[i + 1] = UInt8(255 - x)
                bytes[i + 2] = UInt8(x / 3)
                bytes[i + 3] = UInt8(255 * y / (height - 1))
            }
        }

        let base = NSImage(size: NSSize(width: width, height: height))
        base.addRepresentation(input)
        let lut = (0..<256).map { index in
            NSColor(calibratedRed: CGFloat(index) / 255, green: 0.6,
                    blue: CGFloat(255 - index) / 255, alpha: 1)
        }
        let actualImage = try XCTUnwrap(PlaylistArtworkGenerator.recolor(baseImage: base, lut: lut))
        let actual = try XCTUnwrap(actualImage.representations.first as? NSBitmapImageRep)
        let source = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(base.tiffRepresentation)))
        let expected = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        for y in 0..<height {
            for x in 0..<width {
                let sample = try XCTUnwrap(source.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                let level = Int(max(0, min(255, round(sample.redComponent * 255))))
                let mapped = lut[level].usingColorSpace(.deviceRGB) ?? .gray
                expected.setColor(NSColor(calibratedRed: mapped.redComponent, green: mapped.greenComponent,
                                          blue: mapped.blueComponent, alpha: sample.alphaComponent), atX: x, y: y)
            }
        }
        XCTAssertEqual(actual.pixelsWide, width)
        XCTAssertEqual(actual.pixelsHigh, height)
        for y in 0..<height {
            let actualRow = try XCTUnwrap(actual.bitmapData).advanced(by: y * actual.bytesPerRow)
            let expectedRow = try XCTUnwrap(expected.bitmapData).advanced(by: y * expected.bytesPerRow)
            XCTAssertEqual(Data(bytes: actualRow, count: width * 4),
                           Data(bytes: expectedRow, count: width * 4), "Row \(y)")
        }
    }
}

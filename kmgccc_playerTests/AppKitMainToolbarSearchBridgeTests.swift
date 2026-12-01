import AppKit
import XCTest
@testable import kmgccc_player

@MainActor
final class AppKitMainToolbarSearchBridgeTests: XCTestCase {
    func testToolbarSearchUsesItsOwnFocusIndicatorAndKeepsNativeEditing() throws {
        let bridge = AppKitMainToolbarSearchBridge()
        let item = bridge.makeToolbarItem(isHistoryMode: false, generation: 1)
        let field = try XCTUnwrap(item.view?.subviews.compactMap { $0 as? NSSearchField }.first)

        XCTAssertEqual(field.focusRingType, NSFocusRingType.none)
        XCTAssertEqual(field.cell?.focusRingType, NSFocusRingType.none)
        XCTAssertTrue(field.isEditable)
        XCTAssertTrue(field.sendsSearchStringImmediately)
        XCTAssertTrue(field.delegate === bridge)
    }

    func testToolbarSearchFocusChangesThePerimeterWithoutFillingTheInterior() throws {
        let bridge = AppKitMainToolbarSearchBridge()
        let item = bridge.makeToolbarItem(isHistoryMode: false, generation: 1)
        let container = try XCTUnwrap(item.view)
        let field = try XCTUnwrap(container.subviews.compactMap { $0 as? NSSearchField }.first)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 80),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let contentView = try XCTUnwrap(window.contentView)
        contentView.addSubview(container)
        container.centerXAnchor.constraint(equalTo: contentView.centerXAnchor).isActive = true
        container.centerYAnchor.constraint(equalTo: contentView.centerYAnchor).isActive = true
        contentView.layoutSubtreeIfNeeded()
        field.placeholderString = ""

        func sampleFocusColors() throws -> (center: CGFloat, perimeter: CGFloat) {
            let bitmap = try XCTUnwrap(field.bitmapImageRepForCachingDisplay(in: field.bounds))
            field.cacheDisplay(in: field.bounds, to: bitmap)
            let midX = bitmap.pixelsWide / 2
            let perimeterY = 2 * bitmap.pixelsHigh / Int(field.bounds.height)
            let center = try XCTUnwrap(bitmap.colorAt(x: midX, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
            let perimeter = try XCTUnwrap(bitmap.colorAt(x: midX, y: perimeterY)?.usingColorSpace(.deviceRGB))
            return (center.redComponent, perimeter.redComponent)
        }

        window.makeFirstResponder(nil)
        let unfocused = try sampleFocusColors()
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertTrue(window.firstResponder === field || window.firstResponder === field.currentEditor())
        let focused = try sampleFocusColors()
        XCTAssertEqual(focused.center, unfocused.center, accuracy: 0.02)
        XCTAssertGreaterThan(abs(focused.perimeter - unfocused.perimeter), 0.04)
    }
}

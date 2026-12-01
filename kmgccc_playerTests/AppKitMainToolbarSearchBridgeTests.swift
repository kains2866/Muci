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
}

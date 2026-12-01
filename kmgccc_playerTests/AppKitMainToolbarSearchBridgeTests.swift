import AppKit
import XCTest
@testable import kmgccc_player

@MainActor
final class AppKitMainToolbarSearchBridgeTests: XCTestCase {
    func testToolbarSearchUsesNativeToolbarItemAndKeepsLiveEditing() throws {
        let bridge = AppKitMainToolbarSearchBridge()
        let item = try XCTUnwrap(bridge.makeToolbarItem(isHistoryMode: false, generation: 1) as? NSSearchToolbarItem)
        let field = item.searchField

        XCTAssertTrue(field.isEditable)
        XCTAssertTrue(field.sendsSearchStringImmediately)
        XCTAssertTrue(field.delegate === bridge)
        XCTAssertNil(field.searchMenuTemplate)
    }

    func testHistoryScopeMenuKeepsSelectionAndTargetsCurrentGeneration() throws {
        let bridge = AppKitMainToolbarSearchBridge()
        let delegate = SearchDelegate()
        bridge.delegate = delegate
        let item = try XCTUnwrap(bridge.makeToolbarItem(isHistoryMode: true, generation: 1) as? NSSearchToolbarItem)
        let selectedRange = try XCTUnwrap(PlaybackHistorySearchRange.allCases.last)
        bridge.attach(to: item, generation: 2)
        bridge.sync(text: "test", placeholder: "History", historyRange: selectedRange)

        let menuItems = try XCTUnwrap(item.searchField.searchMenuTemplate?.items)
        XCTAssertEqual(menuItems.map(\.title), PlaybackHistorySearchRange.allCases.map(\.title))
        let selected = try XCTUnwrap(menuItems.last)
        XCTAssertEqual(menuItems.filter { $0.state == .on }, [selected])
        let action = try XCTUnwrap(selected.action)
        XCTAssertTrue(NSApp.sendAction(action, to: selected.target, from: selected))
        XCTAssertEqual(delegate.selectedRange, selectedRange)
        XCTAssertEqual(delegate.generation, 2)
    }

    private final class SearchDelegate: AppKitMainToolbarSearchBridgeDelegate {
        var selectedRange: PlaybackHistorySearchRange?
        var generation: Int?

        func toolbarSearchBridge(
            _ bridge: AppKitMainToolbarSearchBridge, didChangeText text: String, generation: Int
        ) {}

        func toolbarSearchBridgeDidBeginEditing(_ bridge: AppKitMainToolbarSearchBridge, generation: Int) {}

        func toolbarSearchBridge(
            _ bridge: AppKitMainToolbarSearchBridge, didSelectHistoryRange range: PlaybackHistorySearchRange, generation: Int
        ) {
            selectedRange = range
            self.generation = generation
        }
    }
}

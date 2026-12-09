import Foundation
import XCTest
@testable import miuz

final class TrackSortOptimizationTests: XCTestCase {
    func testCompareUUIDAscendingMatchesUUIDStringLexicographicalOrder() {
        let uuids = (0..<200).map { _ in UUID() }
        for lhs in uuids.prefix(40) {
            for rhs in uuids.suffix(40) {
                XCTAssertEqual(
                    LibraryViewModel.compareUUIDAscending(lhs, rhs),
                    lhs.uuidString < rhs.uuidString,
                    "UUID byte comparison must match RFC 4122 uppercase uuidString ordering"
                )
            }
        }
        // Equal UUIDs must always return false (strict weak ordering).
        for id in uuids.prefix(10) {
            XCTAssertFalse(LibraryViewModel.compareUUIDAscending(id, id))
        }
    }
}

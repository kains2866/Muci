import Foundation
import XCTest
@testable import miuz

@MainActor
final class UnifiedEnrichmentPipelineTests: XCTestCase {

    // MARK: - Cover Art Archive

    func testCoverArtArchiveFrontURLValidatesUUIDAndFormatsSize() {
        let mbid = "A1B2C3D4-E5F6-4789-ABCD-0123456789AB"
        let url500 = CoverArtArchiveService.frontCoverURL(releaseMBID: mbid, size: 500)
        XCTAssertEqual(
            url500?.absoluteString,
            "https://coverartarchive.org/release/a1b2c3d4-e5f6-4789-abcd-0123456789ab/front-500"
        )
        let urlFull = CoverArtArchiveService.frontCoverURL(releaseMBID: mbid, size: 0)
        XCTAssertEqual(
            urlFull?.absoluteString,
            "https://coverartarchive.org/release/a1b2c3d4-e5f6-4789-abcd-0123456789ab/front"
        )
        XCTAssertNil(CoverArtArchiveService.frontCoverURL(releaseMBID: "not-a-uuid"))
    }

    func testCoverArtArchiveParseBestReleasePrefersStudioAlbumOverCompilation() throws {
        let json = """
        {
          "releases": [
            {
              "id": "11111111-1111-4111-8111-111111111111",
              "title": "Greatest Hits",
              "score": 100,
              "release-group": { "secondary-types": ["Compilation"] },
              "artist-credit": [{ "name": "Various Artists" }]
            },
            {
              "id": "22222222-2222-4222-8222-222222222222",
              "title": "Abbey Road",
              "score": 92,
              "release-group": { "secondary-types": [] },
              "artist-credit": [{ "name": "The Beatles" }]
            }
          ]
        }
        """
        let match = try XCTUnwrap(CoverArtArchiveService.parseBestRelease(from: Data(json.utf8)))
        XCTAssertEqual(match.releaseMBID, "22222222-2222-4222-8222-222222222222")
        XCTAssertEqual(match.title, "Abbey Road")
        XCTAssertFalse(match.isCompilation)
    }

    // MARK: - Multi-Artist Splitting & Duo Protection

    func testSuggestedPerformerNamesSplitsCommonCollaborationDelimiters() {
        XCTAssertEqual(
            TrackCredit.suggestedPerformerNames(from: "周杰伦 / 费玉清"),
            ["周杰伦", "费玉清"]
        )
        XCTAssertEqual(
            TrackCredit.suggestedPerformerNames(from: "林俊杰、蔡卓妍"),
            ["林俊杰", "蔡卓妍"]
        )
        XCTAssertEqual(
            TrackCredit.suggestedPerformerNames(from: "Daft Punk feat. Pharrell Williams"),
            ["Daft Punk", "Pharrell Williams"]
        )
        XCTAssertEqual(
            TrackCredit.suggestedPerformerNames(from: "YOASOBI × Ayase"),
            ["YOASOBI", "Ayase"]
        )
        XCTAssertEqual(
            TrackCredit.suggestedPerformerNames(from: "Artist A & Artist B"),
            ["Artist A", "Artist B"]
        )
    }

    func testSuggestedPerformerNamesProtectsKnownIndivisibleBandsAndDuos() {
        XCTAssertNil(TrackCredit.suggestedPerformerNames(from: "Simon & Garfunkel"))
        XCTAssertNil(TrackCredit.suggestedPerformerNames(from: "Earth, Wind & Fire"))
        XCTAssertNil(TrackCredit.suggestedPerformerNames(from: "K/DA"))
        XCTAssertNil(TrackCredit.suggestedPerformerNames(from: "AC/DC"))
    }

    // MARK: - Evidence-Backed Artist Alias Detection

    private func makeArtist(
        canonicalName: String,
        displayName: String,
        foreignName: String = "",
        qqMusicSingerMid: String? = nil,
        trackCount: Int
    ) -> ArtistEntry {
        let now = Date()
        return ArtistEntry(
            id: UUID(),
            canonicalName: canonicalName,
            displayName: displayName,
            foreignName: foreignName,
            qqMusicSingerMid: qqMusicSingerMid,
            createdAt: now,
            updatedAt: now,
            trackCount: trackCount,
            albumCount: 1,
            totalDuration: 200,
            isOrphaned: false
        )
    }

    func testArtistAliasDetectorFindsSharedCatalogIDAndForeignNameMatches() throws {
        let gdChinese = makeArtist(
            canonicalName: "权志龙",
            displayName: "权志龙",
            foreignName: "G-DRAGON",
            qqMusicSingerMid: "000t2G2K123456",
            trackCount: 12
        )
        let gdEnglish = makeArtist(
            canonicalName: "g-dragon",
            displayName: "G-DRAGON",
            qqMusicSingerMid: "000t2G2K123456",
            trackCount: 3
        )
        let jay = makeArtist(
            canonicalName: "周杰伦",
            displayName: "周杰伦",
            foreignName: "Jay Chou",
            trackCount: 20
        )
        let jayEn = makeArtist(
            canonicalName: "jay chou",
            displayName: "Jay Chou",
            trackCount: 2
        )
        let unrelated = makeArtist(
            canonicalName: "陈奕迅",
            displayName: "陈奕迅",
            trackCount: 8
        )

        let suggestions = ArtistAliasDetector.detectSuggestions(in: [gdChinese, gdEnglish, jay, jayEn, unrelated])
        XCTAssertEqual(suggestions.count, 2)

        let gdSuggestion = try XCTUnwrap(suggestions.first { $0.primaryCanonicalName == "权志龙" })
        XCTAssertEqual(gdSuggestion.aliasCanonicalName, "g-dragon")
        XCTAssertEqual(gdSuggestion.reason, .sharedCatalogID)

        let jaySuggestion = try XCTUnwrap(suggestions.first { $0.primaryCanonicalName == "周杰伦" })
        XCTAssertEqual(jaySuggestion.aliasCanonicalName, "jay chou")
        XCTAssertEqual(jaySuggestion.reason, .foreignNameMatch)
    }
}

import Foundation
@testable import kmgccc_player
import XCTest

final class MetadataMatchScorerTests: XCTestCase {
    private func titleAccepted(_ query: String, _ candidate: String) -> Bool {
        ExternalPlaybackTextNormalizer.titleAccepted(query: query, candidate: candidate)
    }

    private func titleScore(_ query: String, _ candidate: String) -> Double {
        ExternalPlaybackTextNormalizer.stringSimilarity(
            ExternalPlaybackTextNormalizer.normalize(query),
            ExternalPlaybackTextNormalizer.normalize(candidate)
        )
    }

    private func editDistance(_ lhs: String, _ rhs: String) -> Int {
        ExternalPlaybackTextNormalizer.levenshteinDistance(
            ExternalPlaybackTextNormalizer.normalize(lhs).compact,
            ExternalPlaybackTextNormalizer.normalize(rhs).compact
        )
    }

    func testColorsDoesNotMatchCloser() {
        XCTAssertFalse(titleAccepted("Colors", "Closer"))
        XCTAssertLessThan(
            titleScore("Colors", "Closer"),
            ExternalPlaybackTextNormalizer.shortTitleFuzzyFloor
        )
    }

    func testExactTitleMatch() {
        XCTAssertTrue(titleAccepted("Colors", "Colors"))
    }

    func testVersionSuffixVariants() {
        let cases = [
            "Colors - Single",
            "Colors (Stripped)",
            "Colors (Live)",
            "Colors (Acoustic)",
            "Colors (Remastered)",
            "Colors (Deluxe Edition)",
        ]
        for candidate in cases {
            XCTAssertTrue(titleAccepted("Colors", candidate), candidate)
        }
    }

    func testArtistTypoTolerance() {
        XCTAssertTrue(titleAccepted("Colors", "Colors"))
        let source = ExternalPlaybackTextNormalizer.normalizeArtist("Halsy")
        let candidate = ExternalPlaybackTextNormalizer.normalizeArtist("Halsey")
        XCTAssertGreaterThanOrEqual(
            ExternalPlaybackTextNormalizer.artistSimilarity(source, candidate),
            0.80
        )
    }

    func testShortTitleConflicts() {
        let cases = [
            ("Stay", "Star"),
            ("Home", "Hope"),
            ("Hello", "Holla"),
            ("Light", "Night"),
            ("Flame", "Frame"),
            ("Yours", "Hours"),
            ("Sorry", "Story"),
        ]
        for (query, candidate) in cases {
            XCTAssertFalse(
                titleAccepted(query, candidate),
                "edit distance: \(editDistance(query, candidate))"
            )
        }
    }

    func testExactTitleWithMinorArtistDifference() {
        XCTAssertTrue(titleAccepted("Colors", "Colors"))
    }

    func testDifferentTitleWithExactArtist() {
        XCTAssertFalse(titleAccepted("Colors", "Closer"))
        XCTAssertFalse(titleAccepted("Stay", "Star"))
    }

    func testFeaturingTextIsIgnored() {
        XCTAssertTrue(titleAccepted("Colors feat. SZA", "Colors"))
        XCTAssertTrue(titleAccepted("Colors", "Colors ft. SZA"))
        XCTAssertTrue(titleAccepted("Colors featuring SZA", "Colors"))
    }

    func testVersionMarkersDoNotHideDifferentCoreTitles() {
        XCTAssertTrue(titleAccepted("Colors", "Colors (Acoustic Version)"))
        XCTAssertTrue(titleAccepted("Colors", "Colors - Live"))
        XCTAssertFalse(titleAccepted("Colors", "Closer (Remix)"))
    }

    func testOneEditNearVariants() {
        XCTAssertTrue(titleAccepted("Color", "Colour"))
        XCTAssertTrue(titleAccepted("Colors", "Colours"))
    }

    func testManualSearchExpandsMetadataAndPreservesAlternateTitle() {
        let queries = ManualMusicSearch.queries(title: "Song (Live)", artist: "Artist", album: "Album")
        XCTAssertEqual(queries.first, .init(title: "Song (Live)", artist: "Artist", album: "Album"))
        XCTAssertTrue(queries.contains(.init(title: "Song (Live)", artist: "Artist", album: "")))
        XCTAssertTrue(queries.contains(.init(title: "song", artist: "Artist", album: "")))
        XCTAssertTrue(queries.contains(.init(title: "song", artist: "", album: "")))

        let alternate = ManualMusicSearch.queries(title: "故乡（Hometown）", artist: "Artist", album: nil)
        XCTAssertTrue(alternate.contains(.init(title: "Hometown", artist: "Artist", album: "")))
        XCTAssertFalse(queries.contains { $0.title.lowercased() == "live" })

        let album = ManualMusicSearch.queries(title: "", artist: "Artist", album: "Album (Deluxe)")
        XCTAssertTrue(album.contains(.init(title: "", artist: "", album: "album")))
    }

    func testFuzzyCoverSuggestionNeedsExplicitSelection() {
        let fuzzy = CoverCandidate(imageData: Data(), source: .qqmusic, sourceItemId: "fuzzy",
            width: 1200, height: 1200, confidence: 0.95, matchedTitle: "Closer", matchedArtist: "Artist")
        let exact = CoverCandidate(imageData: Data(), source: .qqmusic, sourceItemId: "exact",
            width: 1200, height: 1200, confidence: 0.95, matchedTitle: "Colors", matchedArtist: "Artist")
        XCTAssertFalse(ManualMusicSearch.canAutomaticallyPreview(fuzzy, title: "Colors", artist: "Artist", album: ""))
        XCTAssertTrue(ManualMusicSearch.canAutomaticallyPreview(exact, title: "Colors", artist: "Artist", album: ""))
        XCTAssertFalse(ManualMusicSearch.canAutomaticallyPreview(exact, title: "Colors", artist: "Other", album: ""))
        XCTAssertFalse(ManualMusicSearch.canAutomaticallyPreview(exact, title: "Colors", artist: "", album: ""))
    }

    func testMetadataSuggestionsPreferOriginalTitleAndDeduplicateSongIDs() {
        func candidate(_ id: String, _ title: String) -> QQMusicArtworkCandidate {
            QQMusicArtworkCandidate(source: "qqmusic", title: title, artist: "Artist", album: "Album",
                artistName: nil, singerMid: nil, songMid: id, albumMid: nil, imageURL: nil,
                duration: nil, confidence: 0.9)
        }
        let similar = candidate("2", "Closer")
        let exact = candidate("1", "Colors")
        let sorted = ManualMusicSearch.sortMetadataCandidates(
            [similar, exact, similar], title: "Colors", artist: "Artist", album: "Album"
        )
        XCTAssertEqual(sorted.compactMap(\.songMid), ["1", "2"])
    }

    @MainActor
    func testManualLyricsRescoreAndDeduplicateAgainstOriginalTitle() {
        let similar = LDDCCandidate(source: "QM", songId: "2", score: 100, title: "Closer",
            artist: "Artist", album: nil, durationMs: nil, extra: nil)
        let exact = LDDCCandidate(source: "NE", songId: "1", score: 30, title: "Colors",
            artist: "Artist", album: nil, durationMs: nil, extra: nil)
        let results = LyricsSearchHelper.mergeManualSuggestions(
            amlldb: [], lddc: [similar, exact, similar], title: "Colors", artist: "Artist", album: nil
        )
        XCTAssertEqual(results.map(\.id), [exact.id, similar.id])
        XCTAssertGreaterThan(results[0].normalizedScore(), results[1].normalizedScore())
        XCTAssertLessThan(results[1].normalizedScore(), 100)
    }

    @MainActor
    func testManualLyricsDemoteExplicitlyDifferentVersions() throws {
        let pairs = [
            ("Song（中文版）", "Song（英文版）"),
            ("Song (English Version)", "Song (Chinese Version)"),
            ("Song (Live at Wembley)", "Song [Remix]"),
            ("Song", "Song - Live"),
            ("Song (Remix)", "Song"),
            ("Song (Club Remix)", "Song (Radio Remix)"),
            ("Song國語版", "Song粵語版"),
            ("Song", "Song (Live 2024)"),
            ("Song (Live 2024)", "Song [2023 Live]"),
            ("Song", "Song - Live 2024-05-01"),
            ("Song", "Song（2024現場版）"),
        ]

        for (title, otherVersion) in pairs {
            let compatible = LDDCCandidate(source: "NE", songId: "correct", score: 90, title: title,
                artist: "Artist", album: nil, durationMs: nil, extra: nil)
            let incompatible = LDDCCandidate(source: "AMLLDB", songId: "different", score: 1,
                title: otherVersion, artist: "Artist", album: nil, durationMs: nil, extra: nil)

            let results = LyricsSearchHelper.mergeManualSuggestions(
                amlldb: [incompatible], lddc: [compatible], title: title, artist: "Artist", album: nil
            )

            XCTAssertEqual(results.map(\.id), [compatible.id, incompatible.id])
            let alternative = try XCTUnwrap(results.last)
            XCTAssertLessThan(alternative.normalizedScore(), LyricsSearchHelper.automaticMatchMinimumScore,
                "\(otherVersion) should be a low-confidence suggestion for \(title)")
        }
    }

    @MainActor
    func testBareDatedLiveSuffixRequiresMatchingVersion() async {
        let studioTitle = "Adventure of a Lifetime"
        let liveTitle = "Adventure of a Lifetime Live 2024"
        let live = LDDCCandidate(source: "NE", songId: "live", score: 90.18, title: liveTitle,
            artist: "Coldplay", album: nil, durationMs: 264_000, extra: nil)

        let ranked = LyricsSearchHelper.mergeAndSortResults(
            amlldb: [], lddc: [live], title: studioTitle, duration: 264
        )
        XCTAssertLessThan(ranked[0].normalizedScore(), LyricsSearchHelper.automaticMatchMinimumScore)
        for minimumScore in [nil, LyricsSearchHelper.automaticMatchMinimumScore] {
            let result = await LyricsSearchHelper.fetchBestLyrics(
                candidates: [live], title: studioTitle, duration: 264, mode: .verbatim, minimumScore: minimumScore
            ) { _ in
                XCTFail("A studio track must not fetch the dated live version")
                return .failed
            }
            XCTAssertEqual(result.status, .thresholdRejected)
        }

        let matchedLive = LyricsSearchHelper.mergeAndSortResults(
            amlldb: [], lddc: [live], title: "Adventure of a Lifetime (Live 2024)", duration: 264
        )
        XCTAssertEqual(matchedLive.first?.normalizedScore(), 90.18)
        let distinctTitle = LDDCCandidate(source: "NE", songId: "title", score: 100, title: "Live Forever",
            artist: "Oasis", album: nil, durationMs: nil, extra: nil)
        XCTAssertEqual(LyricsSearchHelper.mergeAndSortResults(
            amlldb: [], lddc: [distinctTitle], title: "Live Forever", duration: nil
        ), [distinctTitle])
    }

    @MainActor
    func testLyricsRankingUsesDurationInBothSearchModes() throws {
        let title = "Adventure of a Lifetime"
        let short = LDDCCandidate(source: "NE", songId: "short", score: 100, title: title,
            artist: "Coldplay", album: nil, durationMs: 223_000, extra: nil)
        let correct = LDDCCandidate(source: "QM", songId: "correct", score: 100, title: title,
            artist: "Coldplay", album: nil, durationMs: 264_000, extra: nil)
        let close = LDDCCandidate(source: "LRCLIB", songId: "close", score: 100, title: title,
            artist: "Coldplay", album: nil, durationMs: 268_000, extra: nil)

        let automatic = LyricsSearchHelper.mergeAndSortResults(
            amlldb: [], lddc: [short, close, correct], title: title, duration: 264
        )
        let manual = LyricsSearchHelper.mergeManualSuggestions(
            amlldb: [], lddc: [short, close, correct], title: title, artist: "Coldplay", album: nil, duration: 264
        )

        for results in [automatic, manual] {
            XCTAssertEqual(results.map(\.id), [correct.id, close.id, short.id])
            XCTAssertEqual(results.first?.normalizedScore(), 100)
            XCTAssertGreaterThan(try XCTUnwrap(results.dropFirst().first).normalizedScore(), 75)
            XCTAssertLessThan(try XCTUnwrap(results.last).normalizedScore(), 75)
        }
    }

    @MainActor
    func testAutomaticLyricsOnlyPreferCompatibleHighConfidenceAMLLDB() throws {
        let title = "Song（國語版）"
        let provider = LDDCCandidate(source: "QM", songId: "provider", score: 93, title: title,
            artist: "Artist", album: nil, durationMs: 264_000, extra: nil)
        let amll = LDDCCandidate(source: "AMLLDB", songId: "correct", score: 0.86,
            title: "Song (Mandarin Version)", artist: "Artist", album: nil, durationMs: 264_000, extra: nil)
        let wrongVersion = LDDCCandidate(source: "AMLLDB", songId: "language", score: 1,
            title: "Song (English Version)", artist: "Artist", album: nil, durationMs: nil, extra: nil)
        let wrongDuration = LDDCCandidate(source: "AMLLDB", songId: "duration", score: 1, title: title,
            artist: "Artist", album: nil, durationMs: 223_000, extra: nil)

        let results = LyricsSearchHelper.mergeAndSortResults(
            amlldb: [wrongVersion, wrongDuration, amll], lddc: [provider], title: title, duration: 264
        )

        XCTAssertEqual(Array(results.prefix(2)), [amll, provider])
        XCTAssertEqual(Set(results.dropFirst(2).map(\.id)), [wrongVersion.id, wrongDuration.id])
        for candidate in results.dropFirst(2) {
            XCTAssertLessThan(candidate.normalizedScore(), LyricsSearchHelper.automaticMatchMinimumScore)
            XCTAssertLessThan(candidate.score, 1)
        }
        XCTAssertEqual(LyricsSearchHelper.mergeAndSortResults(
            amlldb: [], lddc: [provider], title: title, duration: nil
        ), [provider])
    }

    @MainActor
    func testLyricsRankingPrefersConfirmedDurationOverComparableUnknownDuration() {
        let title = "Song"
        let unknown = LDDCCandidate(source: "AMLLDB", songId: "unknown", score: 0.95, title: title,
            artist: "Artist", album: nil, durationMs: nil, extra: nil)
        let confirmed = LDDCCandidate(source: "QM", songId: "confirmed", score: 95, title: title,
            artist: "Artist", album: nil, durationMs: 264_000, extra: nil)

        XCTAssertEqual(LyricsSearchHelper.mergeAndSortResults(
            amlldb: [unknown], lddc: [confirmed], title: title, duration: 264
        ), [confirmed, unknown])
        XCTAssertEqual(LyricsSearchHelper.mergeManualSuggestions(
            amlldb: [unknown], lddc: [confirmed], title: title, artist: "Artist", album: nil, duration: 264
        ).map(\.id), [confirmed.id, unknown.id])
    }

    @MainActor
    func testAMLLDBSearchCarriesIndexedDurationThroughToLyricsCandidates() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = """
            {"metadata":[["musicName",["Known Duration"]],["artists",["Artist"]],["duration",["264000"]]],"rawLyricFile":"known.ttml"}
            {"metadata":[["musicName",["Unknown Duration"]],["artists",["Artist"]]],"rawLyricFile":"unknown.ttml"}
            """
        try index.write(to: directory.appendingPathComponent("raw-lyrics-index.jsonl"), atomically: true, encoding: .utf8)
        let cache = AMLLDBRawIndexCache(cacheDirectory: directory)
        let ready = await cache.ensureReady()
        XCTAssertTrue(ready)
        let service = AMLLDBService(cache: cache)
        defer { service.close() }

        let known = try XCTUnwrap(service.search(title: "Known Duration", artist: "Artist")
            .first { $0.rawLyricFile == "known.ttml" }).toLDDCCandidate()
        let unknown = try XCTUnwrap(service.search(title: "Unknown Duration", artist: "Artist")
            .first { $0.rawLyricFile == "unknown.ttml" }).toLDDCCandidate()

        XCTAssertEqual(known.durationMs, 264_000)
        XCTAssertNil(unknown.durationMs)
    }

    @MainActor
    func testCleanedLyricsRetryKeepsBestScoreForTheSameProviderID() throws {
        let first = LDDCCandidate(source: "NE", songId: "same", score: 70, title: "Song",
            artist: "Artist", album: nil, durationMs: 268_000, extra: nil)
        let retry = LDDCCandidate(source: "NE", songId: "same", score: 98, title: "Song",
            artist: "Artist", album: nil, durationMs: 268_000, extra: nil)

        let results = LyricsSearchHelper.mergeAndSortResults(
            amlldb: [], lddc: [first, retry], title: "Song (OST)", duration: 264
        )

        XCTAssertEqual(results.map(\.id), [retry.id])
        XCTAssertEqual(try XCTUnwrap(results.first).normalizedScore(), 90.8, accuracy: 0.001)
    }

    @MainActor
    func testLyricsFetchGuardsEveryAttemptEvenWithoutMinimumScore() async {
        let title = "Live Forever"
        let first = LDDCCandidate(source: "QM", songId: "first", score: 100, title: title,
            artist: "Artist", album: nil, durationMs: 264_000, extra: nil)
        let wrongDuration = LDDCCandidate(source: "NE", songId: "duration", score: 100, title: title,
            artist: "Artist", album: nil, durationMs: 223_000, extra: nil)
        let wrongVersion = LDDCCandidate(source: "AMLLDB", songId: "live", score: 1, title: "Live Forever (Live 2024)",
            artist: "Artist", album: nil, durationMs: 264_000, extra: nil)
        let lineSynced = LDDCCandidate(source: "LRCLIB", songId: "lines", score: 82, title: title,
            artist: "Artist", album: nil, durationMs: nil, extra: nil)
        let wordSynced = LDDCCandidate(source: "KG", songId: "words", score: 81, title: title,
            artist: "Artist", album: nil, durationMs: 264_000, extra: nil)
        let lineTTML = #"<tt><body><div><p begin="1s" end="3s">Line synced</p></div></body></tt>"#
        let wordTTML = #"<tt><body><div><p begin="1s" end="3s"><span begin="1s" end="2s">Word</span><span begin="2s" end="3s">synced</span></p></div></body></tt>"#

        for minimumScore in [nil, LyricsSearchHelper.automaticMatchMinimumScore] {
            var attempted: [String] = []
            let result = await LyricsSearchHelper.fetchBestLyrics(
                candidates: [first, wrongDuration, wrongVersion, lineSynced, wordSynced],
                title: title, duration: 264, mode: .verbatim, minimumScore: minimumScore
            ) { candidate in
                attempted.append(candidate.id)
                if candidate == first { return .failed }
                return .success(candidate == wordSynced ? wordTTML : lineTTML)
            }

            XCTAssertEqual(attempted, [first.id, lineSynced.id, wordSynced.id])
            XCTAssertEqual(result.status, .matched)
            XCTAssertEqual(result.ttml, wordTTML)
            XCTAssertEqual(result.fetchedCandidate?.source, wordSynced.source)
        }
    }

    @MainActor
    func testVerbatimUpgradeRequiresAnAbsoluteFloorAndComparableConfidence() async {
        let title = "Song"
        let lineTTML = #"<tt><body><div><p begin="1s" end="3s">Line synced</p></div></body></tt>"#
        let wordTTML = #"<tt><body><div><p begin="1s" end="3s"><span begin="1s" end="2s">Word</span><span begin="2s" end="3s">synced</span></p></div></body></tt>"#
        for (lineScore, wordScore, shouldUpgrade) in [
            (100.0, 72.5, false), (75, 72.5, false), (100, 90, false), (80, 75, true),
        ] {
            let line = LDDCCandidate(source: "NE", songId: "line", score: lineScore, title: title,
                artist: "Artist", album: nil, durationMs: 264_000, extra: nil)
            let word = LDDCCandidate(source: "QM", songId: "word", score: wordScore, title: title,
                artist: "Artist", album: nil, durationMs: 264_000, extra: nil)
            var attempted: [String] = []

            let result = await LyricsSearchHelper.fetchBestLyrics(
                candidates: [line, word], title: title, duration: 264, mode: .verbatim, minimumScore: nil
            ) { candidate in
                attempted.append(candidate.id)
                return .success(candidate == line ? lineTTML : wordTTML)
            }

            XCTAssertEqual(attempted, shouldUpgrade ? [line.id, word.id] : [line.id])
            XCTAssertEqual(result.ttml, shouldUpgrade ? wordTTML : lineTTML)
        }
    }

    @MainActor
    func testVerbatimUpgradeCancelsSlowFetchAndKeepsReadyLineLyrics() async {
        let title = "Song"
        let line = LDDCCandidate(source: "NE", songId: "line", score: 100, title: title,
            artist: "Artist", album: nil, durationMs: 264_000, extra: nil)
        let slow = LDDCCandidate(source: "QM", songId: "slow", score: 100, title: title,
            artist: "Artist", album: nil, durationMs: 264_000, extra: nil)
        let lineTTML = #"<tt><body><div><p begin="1s" end="3s">Line synced</p></div></body></tt>"#
        var cancelled = false

        let result = await LyricsSearchHelper.fetchBestLyrics(
            candidates: [line, slow], title: title, duration: 264, mode: .verbatim, minimumScore: nil
        ) { candidate in
            if candidate == line { return .success(lineTTML) }
            do {
                try await Task.sleep(for: .seconds(5))
            } catch is CancellationError {
                cancelled = true
            } catch {
                XCTFail("Unexpected sleep error: \(error)")
            }
            return .failed
        }

        XCTAssertTrue(cancelled)
        XCTAssertEqual(result.ttml, lineTTML)
    }

    @MainActor
    func testLyricsVerbatimFetchIsBoundedAndKeepsFirstLineSyncedResult() async {
        let title = "Song"
        let candidates = (1...7).map { index in
            LDDCCandidate(source: "QM", songId: "\(index)", score: 100, title: title,
                artist: "Artist", album: nil, durationMs: 0, extra: nil)
        }
        var attempted: [String] = []
        let result = await LyricsSearchHelper.fetchBestLyrics(
            candidates: candidates, title: title, duration: 264, mode: .verbatim, minimumScore: nil
        ) { candidate in
            attempted.append(candidate.songId)
            if candidate.songId == "2" { return .noLyrics }
            return .success("<tt><body><div><p begin=\"1s\" end=\"3s\">Line \(candidate.songId)</p></div></body></tt>")
        }

        XCTAssertEqual(attempted, ["1", "2", "3", "4", "5"])
        XCTAssertEqual(result.status, .matched)
        XCTAssertEqual(result.ttml, #"<tt><body><div><p begin="1s" end="3s">Line 1</p></div></body></tt>"#)
    }

    @MainActor
    func testLyricsFetchRejectsHighConfidenceWrongVersionWhenItIsTheOnlyCandidate() async {
        let wrongVersion = LDDCCandidate(source: "QM", songId: "english", score: 100,
            title: "Song (English Version)", artist: "Artist", album: nil, durationMs: nil, extra: nil)
        let result = await LyricsSearchHelper.fetchBestLyrics(
            candidates: [wrongVersion], title: "Song（中文版）", duration: 264, mode: .verbatim,
            minimumScore: LyricsSearchHelper.automaticMatchMinimumScore
        ) { _ in
            XCTFail("A version conflict must never be fetched automatically")
            return .failed
        }

        XCTAssertEqual(result.status, .thresholdRejected)
        XCTAssertEqual(result.topCandidate?.title, wrongVersion.title)
        XCTAssertNil(result.fetchedCandidate)
    }

    @MainActor
    func testAMLLDBOneCharacterToleranceIsManualOnly() {
        let entry = AMLLDBRawIndexEntry(titles: ["Colours"], artists: ["Artist"], albums: [],
            ncmMusicId: nil, qqMusicId: nil, appleMusicId: nil, spotifyId: nil,
            rawLyricFile: "colours.ttml", durationMs: nil)
        let params = AMLLDBSearchParams(title: "Colors", artists: ["Artist"])
        XCTAssertTrue(AMLLDBSearcher.search(entries: [entry], params: params).isEmpty)
        XCTAssertEqual(AMLLDBSearcher.search(entries: [entry], params: params, allowFuzzy: true).map(\.id), [entry.rawLyricFile])

        let chinese = AMLLDBRawIndexEntry(titles: ["故郷"], artists: [], albums: [],
            ncmMusicId: nil, qqMusicId: nil, appleMusicId: nil, spotifyId: nil,
            rawLyricFile: "home.ttml", durationMs: nil)
        XCTAssertEqual(AMLLDBSearcher.search(entries: [chinese], params: .init(title: "故乡"), allowFuzzy: true).map(\.id), [chinese.rawLyricFile])
    }

    @MainActor
    func testAMLLDBKeepsExactTitlesAheadOfFuzzyMatchesBeforeTheLimit() {
        let alternatives = (0..<510).map { index in
            AMLLDBRawIndexEntry(titles: ["Colors Live \(index)"], artists: ["Artist"], albums: [],
                ncmMusicId: nil, qqMusicId: nil, appleMusicId: nil, spotifyId: nil,
                rawLyricFile: "\(index).ttml", durationMs: nil)
        }
        let exact = AMLLDBRawIndexEntry(titles: ["Colors"], artists: ["Other"], albums: [],
            ncmMusicId: nil, qqMusicId: nil, appleMusicId: nil, spotifyId: nil,
            rawLyricFile: "exact.ttml", durationMs: nil)
        let results = AMLLDBSearcher.search(entries: alternatives + [exact],
            params: .init(title: "Colors", artists: ["Artist"]), allowFuzzy: true)
        XCTAssertEqual(results.first?.id, exact.rawLyricFile)
    }

    @MainActor
    func testMotionSuggestionsMergeVariantsAndPreferOriginalName() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let client = MotionSuggestionClient()
        let service = MusicEnrichmentService(store: MusicEnrichmentStore(rootURL: root), client: client)
        let query = MusicEnrichmentQuery(key: "test", title: "Colors", artist: "Artist", album: "Wrong album", duration: 0)
        let results = try await service.searchMotionCandidates(query: query)
        XCTAssertEqual(results.compactMap(\.albumID), ["1", "2"])
        let attempts = await client.queries
        XCTAssertTrue(attempts.contains { $0.album.isEmpty && $0.artist.isEmpty })
        await service.close()
    }
}

private actor MotionSuggestionClient: MusicEnrichmentFetching {
    private(set) var queries: [MusicEnrichmentQuery] = []

    func fetch(provider: String, query: MusicEnrichmentQuery) async throws -> MusicEnrichmentResult? { nil }
    func materialize(_ descriptor: MotionArtworkDescriptor, destination: URL) async throws -> MusicEnrichmentHelperClient.MaterializedMotion {
        throw URLError(.unsupportedURL)
    }
    func searchMotion(query: MusicEnrichmentQuery) async throws -> [MusicEnrichmentResult] {
        queries.append(query)
        if !query.album.isEmpty { throw URLError(.timedOut) }
        func result(_ id: String, title: String) -> MusicEnrichmentResult {
            MusicEnrichmentResult(source: "appleWeb", albumID: id,
                attributes: ["name": .string(title), "albumName": .string(title), "artistName": .string("Artist")],
                motion: [.init(kind: "square", url: "https://example.com/\(id).m3u8")])
        }
        return [result("2", title: "Closer"), result("1", title: "Colors")]
    }
}

/// Placeholder identities (未知艺人 / 群星 / 未知专辑) must not become provider
/// seeds, and a match made without an artist has to be confirmed by duration.
final class PlaceholderIdentitySeedTests: XCTestCase {
    func testDetectsPlaceholderArtists() {
        for value in [
            "未知艺人", "未知歌手", "未知", "群星", "合辑",
            "Unknown Artist", "unknown", "UNKOWN", "Various Artists", "V.A.", "VA",
            "未知艺人 (Unknown)", "Various Artists [Compilation]", "",
        ] {
            XCTAssertTrue(
                LibraryNormalization.isUnknownArtist(value),
                "\(value) should read as a placeholder artist"
            )
        }
    }

    func testDetectsPlaceholderAlbums() {
        for value in ["未知专辑", "未知专辑、、、", "未知唱片", "未命名专辑", "Unknown Album", ""] {
            XCTAssertTrue(
                LibraryNormalization.isUnknownAlbum(value),
                "\(value) should read as a placeholder album"
            )
        }
    }

    func testKeepsRealNames() {
        for value in ["福梦", "福梦 (FUMON)", "DOUDOU", "司南", "AURORA & Bear McCreary"] {
            XCTAssertFalse(LibraryNormalization.isUnknownArtist(value), value)
        }
        for value in ["苦难里的祝福", "天空"] {
            XCTAssertFalse(LibraryNormalization.isUnknownAlbum(value), value)
        }
    }

    func testPlaceholdersNeverBecomeSeeds() {
        XCTAssertEqual(LibraryNormalization.searchSeedArtist("未知艺人"), "")
        XCTAssertEqual(LibraryNormalization.searchSeedArtist("群星"), "")
        XCTAssertEqual(LibraryNormalization.searchSeedAlbum("未知专辑"), "")
        XCTAssertEqual(LibraryNormalization.searchSeedArtist("  福梦  "), "福梦")
        XCTAssertEqual(LibraryNormalization.searchSeedAlbum("苦难里的祝福"), "苦难里的祝福")
    }

    func testArtistlessMatchNeedsTheDurationToAgree() {
        // 背叛 runs 291s; the 曹格 version runs 321s.
        XCTAssertTrue(
            ExternalPlaybackTextNormalizer.durationSupportsArtistlessMatch(source: 291, candidate: 291)
        )
        XCTAssertFalse(
            ExternalPlaybackTextNormalizer.durationSupportsArtistlessMatch(source: 291, candidate: 321)
        )
        XCTAssertFalse(
            ExternalPlaybackTextNormalizer.durationSupportsArtistlessMatch(source: 291, candidate: 0)
        )
    }
}

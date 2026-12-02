//
//  LibraryNormalizationRegressionTests.swift
//  myPlayer2
//
//  Standalone regression checks for artist collaboration grouping and the
//  §10.3 album-identity key composition.
//  Run with:
//    Tests/run_library_normalization_regression.sh
//

import Foundation

// Minimal stand-ins keep this regression check independent from the full
// SwiftData/AppKit application target. They mirror only the members
// LibraryNormalization actually reads.
struct AlbumSection {
    let key: String
    let name: String
    let artistName: String
    let artistCanonicalName: String
    let memberArtistCanonicalNames: [String]
    let trackCount: Int
}

struct UserMetadataOverride {
    var albumGroupKey: String?
    var artistCreditAlbumBaseline: TrackCreditAlbumBaseline?
    var manuallyEditedFields: Set<String>?
    var editedAt = Date()
}

/// Mirrors the app's shared-media album context (Services/Import/AudioProgramAlbumContext.swift).
struct AudioProgramAlbumContext {
    var id: UUID
    var key: String
    var artist: String
}

final class Track {
    let id = UUID()
    var title = ""
    private var artistStorage = ""
    private(set) var artistReadCount = 0
    var artist: String {
        get {
            artistReadCount += 1
            return artistStorage
        }
        set { artistStorage = newValue }
    }
    var album = ""
    var albumArtist: String?
    var artistCredits: [TrackCredit] = []
    var musicBrainzReleaseID: String?
    var embeddedReleaseYear: Int?
    var embeddedCompilation: Bool?
    var userMetadataOverride: UserMetadataOverride?
    var audioProgramAlbum: AudioProgramAlbumContext?
}

// Logging shim so LibraryNormalization.swift compiles outside the app target.
enum LogCategory {
    case library
}

enum Log {
    static func error(_ message: @autoclosure () -> String, category: LogCategory) {}
}

@main
struct LibraryNormalizationRegressionTests {
    static func main() {
        if CommandLine.arguments.contains("--benchmark-artist-candidates") {
            benchmarkArtistCandidates()
            return
        }
        expectComponents("福梦, Marz23", ["福梦", "Marz23"])
        expectComponents("吴青峰, AURORA", ["吴青峰", "AURORA"])

        let fumengKey = LibraryNormalization.normalizeArtist("福梦")
        expect(
            LibraryNormalization.containsArtist(fumengKey, in: "福梦, Marz23"),
            "Expected the first artist to match a comma-separated collaboration"
        )

        let renamed = LibraryNormalization.replacingArtistComponent(
            in: "福梦, Marz23",
            matching: fumengKey,
            with: "Fumeng"
        )
        expect(renamed == "Fumeng, Marz23", "Expected comma-separated artist replacement to preserve the other artist")

        expectCollaborationMembership()
        expectBoundedArtistArtworkCandidates()
        expectManualCreditResolution()
        expectDisplayArtistEdits()
        expectAlbumKeyContract()
        print("LibraryNormalizationRegressionTests passed")
    }

    private static func benchmarkArtistCandidates() {
        for matchingPrefix in [true, false] {
            let tracks = (0..<5_000).map { index in
                let track = Track()
                track.artist = matchingPrefix && index < 8 ? "BIGBANG, 2NE1" : "Other"
                return track
            }
            var eagerTimes: [Double] = []
            var boundedTimes: [Double] = []
            for _ in 0..<10 {
                let eagerStart = ProcessInfo.processInfo.systemUptime
                let eager = Array(tracks.filter { LibraryNormalization.containsArtist("2ne1", in: $0) }.prefix(8))
                eagerTimes.append((ProcessInfo.processInfo.systemUptime - eagerStart) * 1_000)
                let boundedStart = ProcessInfo.processInfo.systemUptime
                let bounded = LibraryNormalization.firstArtistTracks("2ne1", in: tracks, limit: 8)
                boundedTimes.append((ProcessInfo.processInfo.systemUptime - boundedStart) * 1_000)
                expect(eager.map(\.id) == bounded.map(\.id), "Expected equal eager and bounded candidates")
            }
            print(String(
                format: "artist-candidates %@: eager median %.3f ms, bounded median %.3f ms",
                matchingPrefix ? "early matches" : "no matches",
                eagerTimes.sorted()[eagerTimes.count / 2],
                boundedTimes.sorted()[boundedTimes.count / 2]
            ))
        }
    }

    private static func expectBoundedArtistArtworkCandidates() {
        let tracks = (0..<2_000).map { index in
            let track = Track()
            track.artist = index < 12 ? "BIGBANG, 2NE1" : "Other"
            return track
        }
        let matches = LibraryNormalization.firstArtistTracks(
            "2ne1", in: tracks, limit: 8
        )
        expect(matches.map(\.id) == tracks.prefix(8).map(\.id), "Expected the first eight matching collaboration tracks")
        expect(tracks[8...].allSatisfy { $0.artistReadCount == 0 }, "Expected matching to stop after eight results")
        expect(
            LibraryNormalization.firstArtistTracks("missing", in: tracks, limit: 8).isEmpty,
            "Expected no results when the artist is absent"
        )
        expect(
            LibraryNormalization.firstArtistTracks("2ne1", in: tracks, limit: 0).isEmpty,
            "Expected no results for a zero limit"
        )
        expect(
            LibraryNormalization.firstArtistTracks("2ne1", in: tracks, limit: -1).isEmpty,
            "Expected no results for a negative limit"
        )
    }

    private static func expectCollaborationMembership() {
        let track = Track()
        track.artist = "BIGBANG & 2NE1"
        track.artistCredits = TrackCredit.fallback(for: track.artist)
        expect(
            LibraryNormalization.artistCanonicalNames(for: track) == ["bigbang & 2ne1"],
            "Unresolved ampersand credits must remain intact"
        )

        track.artistCredits = TrackCredit.fromNCMArtists([["BIGBANG", "1"], ["2NE1", "2"]]) + [
            TrackCredit(displayName: "2NE1", role: .remixer),
            TrackCredit(displayName: "Writer", role: .composer),
            TrackCredit(displayName: "Producer", role: .producer)
        ]
        expect(
            LibraryNormalization.artistCanonicalNames(for: track) == ["bigbang", "2ne1"],
            "Structured credits must index each performer once"
        )
        expect(
            TrackCredit.supersededArtistKey(
                rawArtist: track.artist, indexedArtistKeys: LibraryNormalization.artistCanonicalNames(for: track)
            ) == "bigbang & 2ne1",
            "A resolved composite must be identifiable for retirement from the Artists list"
        )

        track.artistCredits = [TrackCredit(displayName: "Earth, Wind & Fire")]
        track.artist = "Earth, Wind & Fire"
        expect(
            LibraryNormalization.artistCanonicalNames(for: track) == ["earth, wind & fire"],
            "An explicit single artist credit must preserve the full group name"
        )

        track.artistCredits = TrackCredit.fallback(for: "福梦, Marz23")
        track.artist = "福梦, Marz23"
        expect(
            LibraryNormalization.artistCanonicalNames(for: track) == ["福梦", "marz23"],
            "A synthesized credit must retain the legacy comma projection"
        )
        let legacy = Data(#"[{"id":"AB8CE903-57E7-49C4-8819-26CFE12BA6DE","displayName":"福梦,  Marz23","canonicalName":"福梦, marz23","role":"primary"}]"#.utf8)
        track.artistCredits = try! JSONDecoder().decode([TrackCredit].self, from: legacy)
        expect(
            LibraryNormalization.artistCanonicalNames(for: track) == ["福梦", "marz23"],
            "An old single compatibility credit without provenance must retain its membership"
        )
        track.userMetadataOverride = UserMetadataOverride(manuallyEditedFields: ["artist", "artistCredits"], editedAt: Date())
        expect(
            LibraryNormalization.artistCanonicalNames(for: track) == ["福梦", "marz23"],
            "An old raw import override must retain the legacy comma projection"
        )

        track.artist = ""
        track.artistCredits = [
            TrackCredit(displayName: "Writer", role: .composer),
            TrackCredit(displayName: "Producer", role: .producer)
        ]
        expect(
            LibraryNormalization.artistCanonicalNames(for: track) == [LibraryNormalization.normalizeArtist(nil)],
            "Non-performing credits must never supply the artist index"
        )
    }

    private static func expectManualCreditResolution() {
        let track = Track()
        track.artist = "imase & なとり"
        track.album = "Same title"
        let producer = TrackCredit(displayName: "Producer", role: .producer)
        track.artistCredits = TrackCredit.fallback(for: track.artist) + [producer]
        let sibling = Track()
        sibling.artist = track.artist
        sibling.album = track.album
        let otherRelease = (0..<2).map { _ in
            let otherTrack = Track()
            otherTrack.artist = "Other artist"
            otherTrack.album = track.album
            return otherTrack
        }
        let tracks = [track, sibling] + otherRelease
        let before = LibraryNormalization.buildAlbumGrouping(tracks: tracks)
        let suggestion = TrackCredit.suggestedPerformerNames(from: track.artist)
        expect(suggestion == ["imase", "なとり"], "Expected a reviewable suggestion for a spaced ampersand")
        expect(TrackCredit.suggestedPerformerNames(from: "AC/DC") == nil, "Do not suggest splitting a slash")
        expect(TrackCredit.suggestedPerformerNames(from: "A&B") == nil, "Do not suggest splitting an unspaced name")
        expect(TrackCredit.suggestedPerformerNames(from: "A ＆ B") == ["A", "B"], "Recognize a spaced full-width ampersand")
        expect(
            TrackCredit.suggestedPerformerNames(from: "A＆B & Guest") == ["A＆B", "Guest"],
            "A suggestion must preserve punctuation inside an individual name"
        )
        expect(TrackCredit.suggestedPerformerNames(from: "A & ") == nil, "Reject an incomplete suggestion")
        expect(LibraryNormalization.artistCanonicalNames(for: track) == ["imase & なとり"], "Previewing a split must keep the index intact")

        TrackCredit.applyPerformerEdit(["imase", "なとり", "IMASE"], to: track)
        let after = LibraryNormalization.buildAlbumGrouping(tracks: tracks)
        expect(track.artist == "imase & なとり", "Saving credits must retain the raw display")
        expect(track.artistCredits.contains(producer), "Saving performers must retain producer credits")
        expect(LibraryNormalization.artistCanonicalNames(for: track) == ["imase", "なとり"], "Save must deduplicate confirmed performers")
        expect(before.albumKeyByTrackID == after.albumKeyByTrackID, "Confirming a collaboration must retain both same-title album assignments")
        let afterNames = Dictionary(uniqueKeysWithValues: after.sections.map { ($0.key, $0.artistName) })
        expect(before.sections.allSatisfy { afterNames[$0.key] == $0.artistName }, "Confirming credits must retain album display artists")

        TrackCredit.applyPerformerEdit(["imase & なとり"], to: track)
        expect(LibraryNormalization.artistCanonicalNames(for: track) == ["imase & なとり"], "A confirmed group name must remain one artist")
    }

    private static func expectDisplayArtistEdits() {
        let track = Track()
        track.artist = "BIGBANG & 2NE1"
        let producer = TrackCredit(displayName: "Producer", role: .producer)
        track.artistCredits = TrackCredit.fallback(for: track.artist) + [producer]
        TrackCredit.applyPerformerEdit(["BIGBANG", "2NE1"], to: track)
        let confirmed = track.artistCredits
        let baseline = LibraryNormalization.activeAlbumArtistCreditBaseline(for: track)

        TrackCredit.applyDisplayArtistEdit("Collaboration billing", to: track)
        expect(track.artist == "Collaboration billing", "Display edits must save the new label")
        expect(track.artistCredits == confirmed, "Display edits must preserve confirmed credit IDs, names and roles")
        expect(LibraryNormalization.artistCanonicalNames(for: track) == ["bigbang", "2ne1"], "Display edits must preserve performer membership")
        let updatedBaseline = LibraryNormalization.activeAlbumArtistCreditBaseline(for: track)
        expect(updatedBaseline?.rawArtist == "Collaboration billing", "The existing album grouping baseline must follow the edited display")
        expect(updatedBaseline?.clusterKey == baseline?.clusterKey, "Display-only edits must retain album grouping")

        TrackCredit.applyPerformerEdit([], to: track)
        expect(LibraryNormalization.artistCanonicalNames(for: track) == ["collaboration billing"], "Reset must restore fallback membership")
        expect(track.artistCredits.contains(producer), "Reset must preserve non-performer credits")
        TrackCredit.applyDisplayArtistEdit("A & B", to: track)
        expect(track.artistCredits.first?.displayName == "A & B", "Fallback credits must follow the display label")
        expect(LibraryNormalization.artistCanonicalNames(for: track) == ["a & b"], "Fallback edits must preserve a literal ampersand")

        var legacyCredit = TrackCredit(displayName: "A")
        legacyCredit.isCompatibilityFallback = nil
        track.artistCredits = [legacyCredit]
        TrackCredit.applyDisplayArtistEdit("A", to: track)
        track.userMetadataOverride?.manuallyEditedFields = ["artist", "artistCredits"]
        expect(TrackCredit.structuredPerformers(for: track).map(\.id) == [legacyCredit.id], "A recognized legacy structured credit must remain structured when the label matches")
    }

    // §10.3 evidence ordering for composeAlbumKey. Default parameters must
    // keep every legacy caller byte-compatible; explicit evidence must win in
    // the documented priority (mbid > year > folder).
    private static func expectAlbumKeyContract() {
        let base = LibraryNormalization.composeAlbumKey(album: "Greatest Hits")
        expect(
            base == LibraryNormalization.normalizedAlbumKey(album: "Greatest Hits"),
            "Expected default parameters to keep the plain normalized album key"
        )

        let mbidKey = LibraryNormalization.composeAlbumKey(
            album: "Greatest Hits",
            musicBrainzReleaseID: "4d1c8a54-9f61-4e0b-9d5f-3f7c2b1a0e99"
        )
        expect(
            mbidKey.hasSuffix("•mbid:4d1c8a54-9f61-4e0b-9d5f-3f7c2b1a0e99"),
            "Expected the MusicBrainz release id to dominate the composed key"
        )
        expect(
            LibraryNormalization.composeAlbumKey(
                album: "Greatest Hits",
                musicBrainzReleaseID: "4d1c8a54-9f61-4e0b-9d5f-3f7c2b1a0e99",
                releaseYear: 1998,
                folderHint: "/Volumes/A"
            ) == mbidKey,
            "Expected the MusicBrainz release id to suppress year and folder hints"
        )

        let yearKey = LibraryNormalization.composeAlbumKey(album: "Greatest Hits", releaseYear: 1998)
        expect(yearKey.hasSuffix("•year:1998"), "Expected a year disambiguation suffix when no album artist exists")
        expect(
            LibraryNormalization.composeAlbumKey(album: "Greatest Hits", releaseYear: 1998, folderHint: "/Volumes/A")
                == yearKey,
            "Expected the folder hint to be suppressed once a year is present"
        )

        let folderKey = LibraryNormalization.composeAlbumKey(
            album: "Greatest Hits",
            folderHint: "/Volumes/Music/VA Mix"
        )
        expect(folderKey.contains("•folder:"), "Expected a folder suffix marker for the last-resort hint")
        expect(
            folderKey != LibraryNormalization.composeAlbumKey(
                album: "Greatest Hits",
                folderHint: "/Volumes/Music/Other"
            ),
            "Expected different folders to produce different last-resort keys"
        )

        let albumArtistKey = LibraryNormalization.composeAlbumKey(
            album: "Greatest Hits",
            disambiguation: .albumArtist("nirvana")
        )
        expect(
            albumArtistKey.hasSuffix("•albumartist:nirvana"),
            "Expected the trusted album-artist disambiguation to stay unchanged"
        )
        expect(
            !LibraryNormalization.composeAlbumKey(
                album: "Greatest Hits",
                disambiguation: .albumArtist("nirvana"),
                releaseYear: 1998
            ).contains("•year:"),
            "Expected the year hint to be skipped when an album artist already disambiguates"
        )
    }

    private static func expectComponents(_ value: String, _ expected: [String]) {
        let actual = LibraryNormalization.artistComponents(value).map { $0.displayName }
        expect(actual == expected, "Expected \(value) to split as \(expected), got \(actual)")
    }

    private static func expect(_ condition: Bool, _ message: String) {
        guard !condition else { return }
        fputs("FAIL: \(message)\n", stderr)
        Foundation.exit(1)
    }
}

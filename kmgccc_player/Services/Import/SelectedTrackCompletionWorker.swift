import Foundation

nonisolated enum SelectedCompletionLookup: Sendable {
    case lyrics(String)
    case artwork(Data)
    case metadata(TrackMetadataDetail)
    case unresolved(SelectedCompletionPartResult)
}

nonisolated struct SelectedCompletionMetadataValues {
    private let album: String
    private let genreTags: [String]
    private let language: String
    private let labelOrCompany: String
    private let releaseDate: Date?
    private let metadataSource: String?
    private let metadataFetchedAt: Date?
    private let metadataConfidence: Double?

    init(_ track: Track) {
        album = track.album
        genreTags = track.genreTags
        language = track.language
        labelOrCompany = track.labelOrCompany
        releaseDate = track.releaseDate
        metadataSource = track.metadataSource
        metadataFetchedAt = track.metadataFetchedAt
        metadataConfidence = track.metadataConfidence
    }

    func restore(on track: Track, ifUnchangedFrom proposed: Self) {
        func restoreField<Value: Equatable>(_ field: String, _ keyPath: ReferenceWritableKeyPath<Track, Value>,
                                           _ previous: Value, _ proposed: Value) {
            if !track.isMetadataFieldManual(field), track[keyPath: keyPath] == proposed {
                track[keyPath: keyPath] = previous
            }
        }
        restoreField("album", \.album, album, proposed.album)
        restoreField("genreTags", \.genreTags, genreTags, proposed.genreTags)
        restoreField("language", \.language, language, proposed.language)
        restoreField("labelOrCompany", \.labelOrCompany, labelOrCompany, proposed.labelOrCompany)
        restoreField("releaseDate", \.releaseDate, releaseDate, proposed.releaseDate)
        restoreField("metadataSource", \.metadataSource, metadataSource, proposed.metadataSource)
        restoreField("metadataFetchedAt", \.metadataFetchedAt, metadataFetchedAt, proposed.metadataFetchedAt)
        restoreField("metadataConfidence", \.metadataConfidence, metadataConfidence, proposed.metadataConfidence)
    }
}

nonisolated struct SelectedTrackLookupQuery: Sendable {
    let title: String
    let artist: String
    let album: String
    let albumArtist: String
    let duration: Double?

    init(track: Track) {
        title = track.title
        artist = LibraryNormalization.searchSeedArtist(track.artist)
        album = LibraryNormalization.searchSeedAlbum(track.album)
        let creditedAlbumArtist = LibraryNormalization.searchSeedArtist(track.albumArtist)
        albumArtist = creditedAlbumArtist.isEmpty ? artist : creditedAlbumArtist
        duration = track.duration.isFinite && track.duration > 0 ? track.duration : nil
    }

    func confirmsRecording(title: String?, artist: String?, album: String?, duration: Double?) -> Bool {
        guard Self.sameIdentity(self.title, title), Self.sameIdentity(self.artist, artist) else { return false }
        let hasAlbum = !LibraryNormalization.searchSeedAlbum(album).isEmpty
        let confirmsAlbum = Self.sameIdentity(self.album, album)
        if !self.album.isEmpty && hasAlbum && !confirmsAlbum { return false }
        if let expected = self.duration, let duration, duration > 0 {
            return abs(expected - duration) <= 5
        }
        return confirmsAlbum
    }

    static func sameIdentity(_ expected: String, _ candidate: String?) -> Bool {
        let key = ExternalPlaybackTextNormalizer.normalizedKey(expected)
        return !key.isEmpty && key == ExternalPlaybackTextNormalizer.normalizedKey(candidate)
    }
}

nonisolated enum SelectedTrackCompletionWorker {
    @MainActor
    static func lyricMatches(
        _ candidates: [LDDCCandidate], for query: SelectedTrackLookupQuery
    ) -> [SelectedCompletionMatchCandidate] {
        let signatures = candidates.map { candidate -> String? in
            let album = ExternalPlaybackTextNormalizer.normalizedKey(candidate.album)
            guard !album.isEmpty, let duration = candidate.durationMs, duration > 0 else { return nil }
            return "\(duration / 1_000):\(album)"
        }
        let groups = Dictionary(grouping: candidates.indices.compactMap { index in
            signatures[index].map { (signature: $0, index: index) }
        }, by: \.signature)
        let corroborated = Set(groups.compactMap { signature, entries -> String? in
            let bySource = Dictionary(grouping: entries.map { candidates[$0.index] }, by: \.source)
            guard bySource.count > 1,
                  bySource.values.allSatisfy({ Set($0.map(\.songId)).count == 1 })
            else { return nil }
            return signature
        })
        return candidates.enumerated().map { index, candidate in
            let recording = signatures[index].flatMap { corroborated.contains($0) ? "match:\($0)" : nil }
                ?? "source:\(candidate.id)"
            let duration = candidate.durationMs.map { Double($0) / 1_000 }
            let confirmed = query.confirmsRecording(
                title: candidate.title, artist: candidate.artist, album: candidate.album, duration: duration
            )
            return SelectedCompletionMatchCandidate(recording: recording, score: confirmed ? candidate.normalizedScore() : 0)
        }
    }

    @MainActor
    static func fetchLyrics(
        _ query: SelectedTrackLookupQuery, coordinator: LyricsSearchCoordinator, amllDB: AMLLDBService
    ) async -> SelectedCompletionLookup {
        var candidates: [LDDCCandidate] = []
        var searchSucceeded = false
        for await update in coordinator.search(
            title: query.title, artist: query.artist, album: query.album, duration: query.duration,
            lddcSources: LyricsSearchHelper.defaultLDDCSources, enableAMLLDB: true, mode: .verbatim, translation: true,
            amlldbLimit: 20, lddcLimitPerSource: 5
        ) {
            guard !Task.isCancelled else { return .unresolved(.skipped) }
            switch update {
            case .amlldbResults(let results):
                candidates.append(contentsOf: results)
                searchSucceeded = true
            case .lddc(let result):
                candidates.append(contentsOf: result.results)
                searchSucceeded = searchSucceeded || result.status == .completed
            case .amlldbStatus, .amlldbFailure:
                break
            }
        }
        guard !candidates.isEmpty else { return .unresolved(searchSucceeded ? .unmatched : .failed) }

        let matches = lyricMatches(candidates, for: query)
        let minimum = LyricsSearchHelper.automaticMatchMinimumScore
        switch SelectedCompletionMatchCandidate.choose(matches, minimumScore: minimum) {
        case .match(let index):
            let best = matches[index]
            let matching = candidates.indices.filter {
                matches[$0].recording == best.recording && matches[$0].score >= minimum
            }.sorted { matches[$0].score > matches[$1].score }.map { candidates[$0] }
            let result = await LyricsSearchHelper.fetchBestLyrics(
                candidates: matching, title: query.title, duration: query.duration, mode: .verbatim,
                minimumScore: minimum
            ) { candidate in
                if let text = await LyricsSearchHelper.fetchTTMLForAutomation(
                    candidate: candidate, mode: .verbatim, translation: true, amllDBService: amllDB
                ) {
                    return .success(text)
                }
                return .failed
            }
            switch result.status {
            case .matched:
                return result.ttml.map(SelectedCompletionLookup.lyrics) ?? .unresolved(.failed)
            case .noCandidates, .noLyrics:
                return .unresolved(.unmatched)
            case .thresholdRejected:
                return .unresolved(.ambiguous)
            case .allCandidatesFailed:
                return .unresolved(.failed)
            }
        case .ambiguous:
            return .unresolved(.ambiguous)
        case .unmatched:
            return .unresolved(.unmatched)
        }
    }

    static func fetchCover(_ query: SelectedTrackLookupQuery, qqMusic: QQMusicCoverService) async -> SelectedCompletionLookup {
        guard !query.album.isEmpty, !query.albumArtist.isEmpty else { return .unresolved(.ambiguous) }
        do {
            let candidate = try await withCoverLookupTimeout(CoverLookupConfiguration.importPerTrackTimeout) {
                try await AutomaticCoverLookup.search(
                    title: nil, artist: query.albumArtist, album: query.album, duration: nil,
                    qqMusic: qqMusic, requiresMatchedAlbum: true
                )
            }
            guard let candidate else { return .unresolved(.unmatched) }
            guard let original = ArtworkDataNormalizer.originalData(from: candidate.imageData) else {
                return .unresolved(.failed)
            }
            return .artwork(original)
        } catch is CancellationError {
            return .unresolved(.skipped)
        } catch {
            return .unresolved(.failed)
        }
    }

    static func fetchMetadata(_ query: SelectedTrackLookupQuery) async -> SelectedCompletionLookup {
        let expectedDuration = query.duration.flatMap { Int(exactly: $0.rounded()) }
        do {
            let candidates = try await withCoverLookupTimeout(MetadataEnrichmentWorker.metadataTimeout) {
                try await QQMusicHelperProcess.shared.searchTrackArtwork(
                    title: query.title, artist: query.artist, album: query.album, duration: expectedDuration
                )
            }
            let matches = candidates.map { candidate in
                let confirmed = query.confirmsRecording(
                    title: candidate.title, artist: candidate.artist ?? candidate.artistName, album: candidate.album,
                    duration: candidate.duration.map(Double.init)
                )
                let score = confirmed && candidate.songMid?.isEmpty == false ? 90.0 : 0
                return SelectedCompletionMatchCandidate(recording: candidate.songMid ?? "", score: score)
            }
            switch SelectedCompletionMatchCandidate.choose(matches, minimumScore: 90) {
            case .match(let index):
                let songMid = candidates[index].songMid
                let detail = try await withCoverLookupTimeout(MetadataEnrichmentWorker.metadataTimeout) {
                    try await MetadataDetailCoordinator.shared.fetchTrackDetail(
                        title: query.title, artist: query.artist, album: query.album, songMid: songMid, duration: expectedDuration
                    )
                }
                guard detail.qqMusicSongMid == songMid,
                      detail.confidence >= 0.70,
                      query.confirmsRecording(
                        title: detail.title, artist: detail.artist, album: detail.album, duration: detail.duration.map(Double.init)
                      ) else { return .unresolved(.ambiguous) }
                return .metadata(detail)
            case .ambiguous:
                return .unresolved(.ambiguous)
            case .unmatched:
                return .unresolved(.unmatched)
            }
        } catch is CancellationError {
            return .unresolved(.skipped)
        } catch MetadataDetailError.noResults {
            return .unresolved(.unmatched)
        } catch {
            return .unresolved(.failed)
        }
    }
}

//
//  LyricsSearchHelper.swift
//  myPlayer2
//
//  kmgccc_player - Shared Lyrics Search Helper
//  Provides lyric search and result merging for automatic and manual flows.
//

import Foundation
import os.log

/// Shared helper for lyrics search operations.
/// Used by both import enrichment and manual LDDC search UI.
/// Note: This runs on MainActor since AMLLDBService requires it.
@MainActor
struct LyricsSearchHelper {

    // MARK: - Logger

    private static let logger = Logger(subsystem: "com.kmgccc.player", category: "LyricsSearchHelper")

    // MARK: - Search Configuration

    /// Default sources for LDDC search (nonisolated because it's just a configuration constant)
    nonisolated static let defaultLDDCSources: Set<LDDCSource> = [.QM, .KG, .NE, .LRCLIB]
    nonisolated static let automaticMatchMinimumScore = 75.0
    private static let verbatimFetchCandidateLimit = 5
    private static let verbatimUpgradeScoreMargin = 5.0
    private static let verbatimUpgradeTimeBudget: Duration = .seconds(3)

    struct AutomaticFetchCandidateSummary: Sendable, Equatable {
        let title: String
        let source: String
        let normalizedScore: Double
    }

    struct AutomaticFetchResult: Sendable, Equatable {
        enum Status: String, Sendable, Equatable {
            case matched
            case noLyrics
            case noCandidates
            case thresholdRejected
            case allCandidatesFailed
        }

        let status: Status
        let ttml: String?
        let topCandidate: AutomaticFetchCandidateSummary?
        let fetchedCandidate: AutomaticFetchCandidateSummary?
        let threshold: Double?
    }

    /// Search result containing merged and ranked candidates
    struct SearchResult: Sendable {
        let candidates: [LDDCCandidate]
        let amlldbCount: Int
        let lddcCount: Int
        let topCandidate: LDDCCandidate?
        let queryTitle: String
        let queryArtist: String?
        let queryAlbum: String?
    }

    enum FetchLyricsContentResult: Sendable {
        case success(String)
        case noLyrics
        case failed
    }

    // MARK: - Full Search

    /// Strips OST/soundtrack annotations and version tags from a song title for cleaner lyrics lookup.
    nonisolated static func cleanSearchTitle(_ title: String) -> String {
        var cleaned = title
        // Remove soundtrack/OST brackets: e.g. （电影《匿杀》插曲）, (电视剧《何以笙箫默》片尾曲), (OST), etc.
        let ostBracketPattern = #"[（\(][^）\)]*(?:电影|电视剧|网剧|剧集|动漫|游戏|插曲|片尾曲|片头曲|主题曲|同名曲|推广曲|原声|影视原声|OST)[^）\)]*[）\)]"#
        cleaned = cleaned.replacingOccurrences(of: ostBracketPattern, with: "", options: [.regularExpression, .caseInsensitive])

        // Remove trailing dash soundtrack tags: e.g. - 电影《匿杀》插曲
        let ostDashPattern = #"\s*-\s*(?:电影|电视剧|网剧|剧集|动漫|游戏|插曲|片尾曲|片头曲|主题曲|推广曲|原声|影视原声|OST).*$"#
        cleaned = cleaned.replacingOccurrences(of: ostDashPattern, with: "", options: [.regularExpression, .caseInsensitive])

        // Remove special version tags in brackets if needed, e.g. (stripped), (acoustic)
        let versionBracketPattern = #"[（\(]\s*(?:stripped|acoustic|live|现场版)\s*[）\)]"#
        cleaned = cleaned.replacingOccurrences(of: versionBracketPattern, with: "", options: [.regularExpression, .caseInsensitive])

        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? title : cleaned
    }

    private static func executeSearch(
        title: String,
        artist: String? = nil,
        album: String? = nil,
        duration: Double? = nil,
        lddcSources: Set<LDDCSource> = defaultLDDCSources,
        enableAMLLDB: Bool = true,
        mode: LDDCMode = .verbatim,
        translation: Bool = true,
        amlldbLimit: Int = 20,
        lddcLimitPerSource: Int = 5,
        searchCoordinator: LyricsSearchCoordinator
    ) async -> (amlldb: [LDDCCandidate], lddc: [LDDCCandidate]) {
        Log.info("[LyricsLookup] event=attempt providers=\(lddcSources.map(\.rawValue).sorted().joined(separator: ",")) amllDB=\(enableAMLLDB) title=\(title) artist=\(artist ?? "") album=\(album ?? "")", category: .lyrics)
        var amlldbResults: [LDDCCandidate] = []
        var lddcResults: [LDDCCandidate] = []

        let updates = searchCoordinator.search(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            lddcSources: lddcSources,
            enableAMLLDB: enableAMLLDB,
            mode: mode,
            translation: translation,
            amlldbLimit: amlldbLimit,
            lddcLimitPerSource: lddcLimitPerSource
        )

        for await update in updates {
            guard !Task.isCancelled else { break }

            switch update {
            case .amlldbStatus(let message, _):
                Self.logger.debug("[LyricsSearchHelper] AMLLDB status: \(message)")

            case .amlldbResults(let results):
                Log.info("[LyricsLookup] provider=amllDB event=result count=\(results.count)", category: .lyrics)
                amlldbResults = results

            case .amlldbFailure(let message):
                Log.info("[LyricsLookup] provider=amllDB event=failed", category: .lyrics)
                Self.logger.warning("[LyricsSearchHelper] AMLLDB search failed: \(message)")

            case .lddc(let outcome):
                Log.info("[LyricsLookup] provider=\(outcome.source.rawValue) event=result count=\(outcome.results.count) errors=\(outcome.errors.count)", category: .lyrics)
                lddcResults.append(contentsOf: outcome.results)
                if !outcome.errors.isEmpty {
                    Self.logger.warning(
                        "[LyricsSearchHelper] \(outcome.source.rawValue) partial errors: \(outcome.errors.joined(separator: ", "))"
                    )
                }
            }
        }
        return (amlldbResults, lddcResults)
    }

    /// Perform a full lyrics search using both AMLLDB and LDDC sources.
    /// Returns merged and ranked results for automatic matching.
    /// - Parameters:
    ///   - title: Song title to search
    ///   - artist: Artist name (optional)
    ///   - album: Album name (optional)
    ///   - duration: Duration in seconds (optional, improves AMLLDB matching)
    ///   - lddcSources: LDDC sources to search (default: QM, KG, NE)
    ///   - mode: LDDC mode (default: verbatim for word-by-word)
    ///   - translation: Include translation (default: true)
    ///   - amlldbLimit: Maximum AMLLDB results (default: 20)
    ///   - lddcLimitPerSource: Maximum results per LDDC source (default: 5)
    /// - Returns: SearchResult with merged, ranked candidates
    static func performFullSearch(
        title: String,
        artist: String? = nil,
        album: String? = nil,
        duration: Double? = nil,
        lddcSources: Set<LDDCSource> = defaultLDDCSources,
        enableAMLLDB: Bool = true,
        mode: LDDCMode = .verbatim,
        translation: Bool = true,
        amlldbLimit: Int = 20,
        lddcLimitPerSource: Int = 5,
        searchCoordinator: LyricsSearchCoordinator
    ) async -> SearchResult {
        guard !Task.isCancelled else {
            return SearchResult(
                candidates: [],
                amlldbCount: 0,
                lddcCount: 0,
                topCandidate: nil,
                queryTitle: title,
                queryArtist: artist,
                queryAlbum: album
            )
        }
        Self.logger.debug("[LyricsSearchHelper] Starting full search - title: '\(title)', artist: '\(artist ?? "nil")', album: '\(album ?? "nil")'")

        let (amlldbResults, lddcResults) = await executeSearch(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            lddcSources: lddcSources,
            enableAMLLDB: enableAMLLDB,
            mode: mode,
            translation: translation,
            amlldbLimit: amlldbLimit,
            lddcLimitPerSource: lddcLimitPerSource,
            searchCoordinator: searchCoordinator
        )

        guard !Task.isCancelled else {
            return SearchResult(
                candidates: [],
                amlldbCount: amlldbResults.count,
                lddcCount: lddcResults.count,
                topCandidate: nil,
                queryTitle: title,
                queryArtist: artist,
                queryAlbum: album
            )
        }

        var mergedResults = mergeAndSortResults(
            amlldb: amlldbResults, lddc: lddcResults, title: title, duration: duration
        )
        var amlldbCount = amlldbResults.count
        var lddcCount = lddcResults.count

        // Fallback search with cleaned title if title contains soundtrack/noise tags and top result is absent/low
        let cleanedTitle = cleanSearchTitle(title)
        if cleanedTitle != title,
           (mergedResults.first?.normalizedScore() ?? 0) <= automaticMatchMinimumScore {
            Self.logger.info("[LyricsSearchHelper] Top candidate below threshold; falling back to clean title search: '\(cleanedTitle)'")
            let (fallbackAMLL, fallbackLDDC) = await executeSearch(
                title: cleanedTitle,
                artist: artist,
                album: album,
                duration: duration,
                lddcSources: lddcSources,
                enableAMLLDB: enableAMLLDB,
                mode: mode,
                translation: translation,
                amlldbLimit: amlldbLimit,
                lddcLimitPerSource: lddcLimitPerSource,
                searchCoordinator: searchCoordinator
            )
            if !Task.isCancelled {
                mergedResults = mergeAndSortResults(
                    amlldb: amlldbResults + fallbackAMLL, lddc: lddcResults + fallbackLDDC,
                    title: title, duration: duration
                )
                amlldbCount = mergedResults.count { $0.source == "AMLLDB" }
                lddcCount = mergedResults.count - amlldbCount
            }
        }

        let topCandidate = mergedResults.first
        if let top = topCandidate {
            Self.logger.info("[LyricsSearchHelper] Top candidate selected: '\(top.title)' source=\(top.source) normalizedScore=\(top.normalizedScore())")
        } else {
            Self.logger.warning("[LyricsSearchHelper] No candidates found for query")
        }

        return SearchResult(
            candidates: mergedResults,
            amlldbCount: amlldbCount,
            lddcCount: lddcCount,
            topCandidate: topCandidate,
            queryTitle: title,
            queryArtist: artist,
            queryAlbum: album
        )
    }

    // MARK: - Result Merging & Sorting

    @MainActor
    private struct TrackMatch {
        let versions: Set<String>
        let duration: Double?

        init(title: String, duration: Double?) {
            versions = LyricsSearchHelper.explicitVersions(in: title)
            self.duration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }

        func compatibility(with candidate: LDDCCandidate) -> CandidateCompatibility {
            let hasVersionConflict = versions != LyricsSearchHelper.explicitVersions(in: candidate.title)
            guard let duration, let durationMs = candidate.durationMs, durationMs > 0 else {
                return CandidateCompatibility(durationScore: nil, hasDurationConflict: false,
                    hasVersionConflict: hasVersionConflict)
            }
            let candidateDuration = Double(durationMs) / 1_000
            return CandidateCompatibility(
                durationScore: ExternalPlaybackTextNormalizer.durationScore(source: duration, candidate: candidateDuration),
                hasDurationConflict: abs(duration - candidateDuration) > 12,
                hasVersionConflict: hasVersionConflict
            )
        }
    }

    private struct CandidateCompatibility {
        let durationScore: Double?
        let hasDurationConflict: Bool
        let hasVersionConflict: Bool

        var allowsAutomaticMatch: Bool { !hasDurationConflict && !hasVersionConflict }
        var confirmsDuration: Bool { durationScore == 1 }

        func adjustedScore(_ score: Double) -> Double {
            let durationPenalty = durationScore.map { 40 * (1 - $0) } ?? 0
            let versionPenalty = hasVersionConflict ? 40.0 : 0
            return max(0, score - durationPenalty - versionPenalty)
        }
    }

    private static let versionPatterns: [(String, Regex<Substring>)] = [
        ("mandarin", #/(?:(?:mandarin|chinese)(?: (?:version|ver\.?))?|(?:中文|国语|國語|普通话|普通話)(?:版本?)?)/#),
        ("english", #/(?:english(?: (?:version|ver\.?))?|英文(?:版本?)?|英语版|英語版)/#),
        ("cantonese", #/(?:cantonese(?: (?:version|ver\.?))?|(?:粤语|粵語|广东话|廣東話)(?:版本?)?)/#),
        ("japanese", #/(?:japanese(?: (?:version|ver\.?))?|(?:日语|日語|日文)(?:版本?)?)/#),
        ("korean", #/(?:korean(?: (?:version|ver\.?))?|(?:韩语|韓語|韩文|韓文)(?:版本?)?)/#),
        ("live", #/(?:live(?: version| recording| performance)?|(?:现场|現場)(?:版本?)?)/#),
        ("remix", #/(?:remix(?:ed)?(?: version)?|混音(?:版本?)?)/#),
        ("acoustic", #/acoustic(?: version)?/#),
        ("stripped", #/stripped(?: version)?/#),
        ("instrumental", #/(?:instrumental(?: version)?|伴奏(?:版本?)?)/#),
        ("karaoke", #/karaoke(?: version)?/#),
        ("radio edit", #/radio (?:edit|version)/#),
        ("extended", #/(?:extended (?:edit|mix|version)|加长版|加長版)/#),
        ("demo", #/demo(?: version)?/#),
    ]

    private static func explicitVersions(in title: String) -> Set<String> {
        let normalized = AMLLDBTitleNormalizer.normalize(title)
        let bracketed = normalized.matches(of: #/[\[(]([^\[\]()]+)[\])]/#).map(\.1)
        let dashed = normalized.matches(of: #/(?:\s+-\s*|[–—])([^\[\]()]+)/#).map(\.1)
        let bareDatedLive = normalized.matches(of: #/\s+(live\s+(?:19|20)\d{2}(?:[-./]\d{1,2}){0,2}(?: version)?)$/#).map(\.1)
        let attachedLanguage = normalized.matches(of: #/(?:\b(?:mandarin|chinese|english|cantonese|japanese|korean) (?:version|ver\.?)|(?:中文|国语|國語|普通话|普通話|英文|英语|英語|粤语|粵語|广东话|廣東話|日语|日語|日文|韩语|韓語|韩文|韓文)版本?)$/#).map(\.0)
        return Set((bracketed + dashed + bareDatedLive + attachedLanguage).compactMap { value in
            let annotation = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if let marker = versionPatterns.first(where: { annotation.wholeMatch(of: $0.1) != nil }) {
                return marker.0
            }
            if let datedLive = annotation.wholeMatch(of: #/(?:live\s+((?:19|20)\d{2}(?:[-./]\d{1,2}){0,2})(?: version)?|((?:19|20)\d{2}(?:[-./]\d{1,2}){0,2})\s*(?:live(?: version)?|(?:现场|現場)(?:版本?)?))/#),
               let date = datedLive.1 ?? datedLive.2 {
                return "live:\(AMLLDBTitleNormalizer.compactNormalize(String(date)))"
            }
            if let venue = annotation.wholeMatch(of: #/live (?:at|from|in|on) (.+)/#) {
                return "live:\(AMLLDBTitleNormalizer.compactNormalize(String(venue.1)))"
            }
            if let remix = annotation.wholeMatch(of: #/(.+) (?:remix|mix)(?: version)?/#) {
                return "remix:\(AMLLDBTitleNormalizer.compactNormalize(String(remix.1)))"
            }
            return nil
        })
    }

    private static func rescored(_ candidate: LDDCCandidate, normalizedScore: Double) -> LDDCCandidate {
        guard normalizedScore != candidate.normalizedScore() else { return candidate }
        return LDDCCandidate(
            source: candidate.source, songId: candidate.songId,
            score: candidate.source == "AMLLDB" ? normalizedScore / 100 : normalizedScore,
            title: candidate.title, artist: candidate.artist, album: candidate.album,
            durationMs: candidate.durationMs, extra: candidate.extra
        )
    }

    /// Keep provider confidence as the automatic score baseline and prefer compatible, high-confidence AMLLDB results.
    static func mergeAndSortResults(
        amlldb: [LDDCCandidate], lddc: [LDDCCandidate], title: String, duration: Double?
    ) -> [LDDCCandidate] {
        let track = TrackMatch(title: title, duration: duration)
        let ordered = (amlldb + lddc).map { candidate in
            let match = track.compatibility(with: candidate)
            let adjustedScore = match.adjustedScore(candidate.normalizedScore())
            let preferredAMLLDB = candidate.source == "AMLLDB" && adjustedScore >= 80
                && match.allowsAutomaticMatch && (track.duration == nil || match.durationScore != nil)
            return (
                candidate: rescored(candidate, normalizedScore: adjustedScore),
                compatible: match.allowsAutomaticMatch,
                preferredAMLLDB: preferredAMLLDB,
                confirmedDuration: match.confirmsDuration
            )
        }.sorted { lhs, rhs in
            if lhs.compatible != rhs.compatible { return lhs.compatible }
            if lhs.preferredAMLLDB != rhs.preferredAMLLDB { return lhs.preferredAMLLDB }
            let leftScore = lhs.candidate.normalizedScore()
            let rightScore = rhs.candidate.normalizedScore()
            if leftScore != rightScore { return leftScore > rightScore }
            return lhs.confirmedDuration && !rhs.confirmedDuration
        }
        var seen = Set<String>()
        return ordered.compactMap { match in
            seen.insert(match.candidate.id).inserted ? match.candidate : nil
        }
    }

    /// Rank manual suggestions against the original query and show each provider ID once.
    static func mergeManualSuggestions(
        amlldb: [LDDCCandidate], lddc: [LDDCCandidate], title: String, artist: String?, album: String?,
        duration: Double? = nil
    ) -> [LDDCCandidate] {
        let cleanArtist = ManualMusicSearch.cleanArtist(artist)
        let cleanAlbum = ManualMusicSearch.cleanAlbum(album)
        let track = TrackMatch(title: title, duration: duration)
        let ordered = (amlldb + lddc).map { candidate in
            let rank = ManualMusicSearch.rank(
                title: title, artist: cleanArtist, album: cleanAlbum,
                candidateTitle: candidate.title, candidateArtist: candidate.artist, candidateAlbum: candidate.album
            )
            let titleScore = candidate.title.isEmpty ? 0 : max(
                AMLLDBTitleNormalizer.compareTitles(title, candidate.title),
                ManualMusicSearch.similarity(title, candidate.title)
            )
            var weightedScore = titleScore * 70
            var weight = 70.0
            if !cleanArtist.isEmpty {
                weightedScore += rank.artistSimilarity * 20
                weight += 20
            }
            if !cleanAlbum.isEmpty, candidate.album?.isEmpty == false {
                weightedScore += rank.albumSimilarity * 10
                weight += 10
            }
            let match = track.compatibility(with: candidate)
            let adjustedCandidate = rescored(
                candidate, normalizedScore: match.adjustedScore(weightedScore / weight * 100)
            )
            return (
                candidate: adjustedCandidate, compatible: match.allowsAutomaticMatch,
                exact: rank.exactTitle, confirmedDuration: match.confirmsDuration
            )
        }.sorted { lhs, rhs in
            if lhs.compatible != rhs.compatible { return lhs.compatible }
            if lhs.exact != rhs.exact { return lhs.exact }
            let leftScore = lhs.candidate.normalizedScore()
            let rightScore = rhs.candidate.normalizedScore()
            if leftScore != rightScore { return leftScore > rightScore }
            if lhs.confirmedDuration != rhs.confirmedDuration { return lhs.confirmedDuration }
            let leftAMLLDB = lhs.candidate.source == "AMLLDB"
            let rightAMLLDB = rhs.candidate.source == "AMLLDB"
            if leftAMLLDB != rightAMLLDB { return leftAMLLDB }
            return lhs.candidate.id < rhs.candidate.id
        }
        var seen = Set<String>()
        return ordered.compactMap { match in
            seen.insert(match.candidate.id).inserted ? match.candidate : nil
        }
    }

    // MARK: - Lyrics Fetch

    /// Fetch lyrics content for a candidate
    /// - Parameters:
    ///   - candidate: The candidate to fetch lyrics for
    ///   - mode: LDDC mode (for conversion)
    ///   - translation: Whether to include translation
    ///   - stripMetadata: Whether to strip metadata from converted TTML
    /// - Returns: TTML lyrics content, no-lyrics marker, or failed marker.
    private static func fetchLyricsContent(
        candidate: LDDCCandidate,
        mode: LDDCMode = .verbatim,
        translation: Bool = true,
        stripMetadata: Bool = true,
        fixTimingIssues: Bool = UserDefaults.standard.object(forKey: "lddc.fixTimingProblems") as? Bool ?? true,
        amllDBService: AMLLDBService
    ) async -> FetchLyricsContentResult {
        guard !Task.isCancelled else { return .failed }
        Self.logger.info("[LyricsSearchHelper] Fetching lyrics for candidate: '\(candidate.title)' source=\(candidate.source)")

        do {
            // AMLLDB candidates are already TTML
            if candidate.source == "AMLLDB" {
                let rawLyricFile = candidate.songId
                let ttml = try await amllDBService.downloadLyricsByRawFile(rawLyricFile)
                guard !Task.isCancelled else { return .failed }
                guard let normalized = LyricsFormatSupport.normalizedTTMLText(ttml) else {
                    Self.logger.warning("[LyricsSearchHelper] AMLLDB TTML invalid: \(rawLyricFile)")
                    return .failed
                }
                Self.logger.info("[LyricsSearchHelper] AMLLDB TTML fetched: \(rawLyricFile), \(normalized.count) bytes")
                return .success(normalized)
            }

            // LDDC candidates need conversion
            let client = LDDCClient.shared

            if translation {
                let (origLyrics, transLyrics) = try await client.fetchByIdSeparate(
                    candidate: candidate,
                    mode: mode,
                    requestTimeout: LDDCSourceHealthStore.slowSourceTimeout,
                    policy: .adaptive
                )
                guard !Task.isCancelled else { return .failed }

                let ttml: String
                if let trans = transLyrics, !trans.isEmpty {
                    do {
                        ttml = try await TTMLConverter.shared.convertToTTMLWithTranslation(
                            origLyrics: origLyrics,
                            transLyrics: trans,
                            stripMetadata: stripMetadata,
                            fixTimingIssues: fixTimingIssues
                        )
                    } catch {
                        throw error
                    }
                    guard let normalized = LyricsFormatSupport.normalizedTTMLText(ttml) else {
                        Self.logger.warning("[LyricsSearchHelper] LDDC conversion with translation produced invalid TTML")
                        return .failed
                    }
                    Self.logger.info("[LyricsSearchHelper] LDDC converted with translation: \(normalized.count) bytes")
                    return .success(normalized)
                } else {
                    do {
                        ttml = try await TTMLConverter.shared.convertToTTML(
                            rawLyrics: origLyrics,
                            stripMetadata: stripMetadata,
                            fixTimingIssues: fixTimingIssues
                        )
                    } catch {
                        throw error
                    }
                    guard let normalized = LyricsFormatSupport.normalizedTTMLText(ttml) else {
                        Self.logger.warning("[LyricsSearchHelper] LDDC conversion produced invalid TTML")
                        return .failed
                    }
                    Self.logger.info("[LyricsSearchHelper] LDDC converted (no translation): \(normalized.count) bytes")
                    return .success(normalized)
                }
            } else {
                let lyrics: String
                do {
                    lyrics = try await client.fetchById(
                        candidate: candidate,
                        mode: mode,
                        translation: false,
                        requestTimeout: LDDCSourceHealthStore.slowSourceTimeout,
                        policy: .adaptive
                    )
                } catch {
                    throw error
                }
                guard !Task.isCancelled else { return .failed }
                let ttml: String
                do {
                    ttml = try await TTMLConverter.shared.convertToTTML(
                        rawLyrics: lyrics,
                        stripMetadata: stripMetadata,
                        fixTimingIssues: fixTimingIssues
                    )
                } catch {
                    throw error
                }
                guard let normalized = LyricsFormatSupport.normalizedTTMLText(ttml) else {
                    Self.logger.warning("[LyricsSearchHelper] LDDC conversion produced invalid TTML")
                    return .failed
                }
                Self.logger.info("[LyricsSearchHelper] LDDC converted: \(normalized.count) bytes")
                return .success(normalized)
            }
        } catch LRCConversionError.instrumentalPlaceholderLyrics {
            Self.logger.info("[LyricsSearchHelper] LDDC returned instrumental placeholder lyrics; treating as no lyrics")
            return .noLyrics
        } catch {
            guard !Task.isCancelled else { return .failed }
            Self.logger.error("[LyricsSearchHelper] Lyrics fetch failed: \(error.localizedDescription)")
            return .failed
        }
    }

    // MARK: - Convenience: Search and Fetch Best

    /// Perform full search and fetch lyrics for the best candidate.
    /// Falls back to subsequent candidates if the top candidate returns empty or fails.
    /// This is the one-shot method for import-time lyrics lookup.
    /// - Parameters:
    ///   - title: Song title to search
    ///   - artist: Artist name (optional)
    ///   - album: Album name (optional)
    ///   - duration: Duration in seconds (optional)
    /// - Returns: TTML lyrics content for the first valid candidate, or nil if all fail
    static func searchAndFetchBestLyrics(
        title: String,
        artist: String?,
        album: String?,
        duration: Double?,
        mode: LDDCMode = .verbatim,
        searchCoordinator: LyricsSearchCoordinator,
        amllDBService: AMLLDBService
    ) async -> String? {
        let result = await searchAndFetchLyrics(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            mode: mode,
            minimumTopCandidateScore: nil,
            searchCoordinator: searchCoordinator,
            amllDBService: amllDBService
        )
        return result.ttml
    }

    /// Perform search and fetch for AM automatic online matching only.
    /// A minimum top-candidate score is enforced to avoid bad auto-applies.
    static func searchAndFetchAutomaticallyMatchedLyrics(
        title: String,
        artist: String?,
        album: String?,
        duration: Double?,
        searchCoordinator: LyricsSearchCoordinator,
        amllDBService: AMLLDBService
    ) async -> AutomaticFetchResult {
        await searchAndFetchLyrics(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            minimumTopCandidateScore: automaticMatchMinimumScore,
            searchCoordinator: searchCoordinator,
            amllDBService: amllDBService
        )
    }

    /// Fetches one explicitly selected candidate for the App-owned automation
    /// surface. Search/ranking stays centralized here so MCP/CLI candidate
    /// application cannot invent a second provider conversion path.
    static func fetchTTMLForAutomation(
        candidate: LDDCCandidate,
        mode: LDDCMode,
        translation: Bool,
        amllDBService: AMLLDBService
    ) async -> String? {
        guard case .success(let ttml) = await fetchLyricsContent(
            candidate: candidate,
            mode: mode,
            translation: translation,
            amllDBService: amllDBService
        ) else {
            return nil
        }
        return ttml
    }

    private static func searchAndFetchLyrics(
        title: String,
        artist: String?,
        album: String?,
        duration: Double?,
        mode: LDDCMode = .verbatim,
        minimumTopCandidateScore: Double?,
        searchCoordinator: LyricsSearchCoordinator,
        amllDBService: AMLLDBService
    ) async -> AutomaticFetchResult {
        Self.logger.info("[LyricsSearchHelper] searchAndFetchBestLyrics called for: '\(title)' by '\(artist ?? "unknown")'")
        // 未知艺人 / 群星 / 未知专辑 name nothing; carrying them into the query
        // only narrows the search.
        let seedArtist = LibraryNormalization.searchSeedArtist(artist)
        let seedAlbum = LibraryNormalization.searchSeedAlbum(album)
        guard !Task.isCancelled else {
            return AutomaticFetchResult(
                status: .allCandidatesFailed,
                ttml: nil,
                topCandidate: nil,
                fetchedCandidate: nil,
                threshold: minimumTopCandidateScore
            )
        }

        let searchResult = await performFullSearch(
            title: title,
            artist: seedArtist.isEmpty ? nil : seedArtist,
            album: seedAlbum.isEmpty ? nil : seedAlbum,
            duration: duration,
            mode: mode,
            searchCoordinator: searchCoordinator
        )

        return await fetchBestLyrics(
            candidates: searchResult.candidates,
            title: title,
            duration: duration,
            mode: mode,
            minimumScore: minimumTopCandidateScore
        ) { candidate in
            await fetchLyricsContent(
                candidate: candidate,
                mode: mode,
                amllDBService: amllDBService
            )
        }
    }

    static func fetchBestLyrics(
        candidates: [LDDCCandidate],
        title: String,
        duration: Double?,
        mode: LDDCMode,
        minimumScore: Double?,
        fetch: @escaping @MainActor @Sendable (LDDCCandidate) async -> FetchLyricsContentResult
    ) async -> AutomaticFetchResult {
        let topCandidate = candidateSummary(for: candidates.first)
        func result(
            _ status: AutomaticFetchResult.Status, ttml: String? = nil, candidate: LDDCCandidate? = nil
        ) -> AutomaticFetchResult {
            AutomaticFetchResult(
                status: status,
                ttml: ttml,
                topCandidate: topCandidate,
                fetchedCandidate: candidateSummary(for: candidate),
                threshold: minimumScore
            )
        }

        guard !Task.isCancelled else { return result(.allCandidatesFailed) }
        guard !candidates.isEmpty else {
            Self.logger.warning("[LyricsSearchHelper] No candidates found at all")
            return result(.noCandidates)
        }

        let track = TrackMatch(title: title, duration: duration)
        let eligible = candidates.filter { candidate in
            track.compatibility(with: candidate).allowsAutomaticMatch
                && (minimumScore.map { candidate.normalizedScore() > $0 } ?? true)
        }
        guard !eligible.isEmpty else {
            Self.logger.warning("[LyricsSearchHelper] All candidates rejected by compatibility or score for '\(title)'")
            return result(.thresholdRejected)
        }

        let attempts = mode == .verbatim ? eligible.prefix(verbatimFetchCandidateLimit) : eligible[...]
        let clock = ContinuousClock()
        var lineFallback: (match: AutomaticFetchResult, minimumUpgradeScore: Double, deadline: ContinuousClock.Instant)?
        for (index, candidate) in attempts.enumerated() {
            guard !Task.isCancelled else { return result(.allCandidatesFailed) }
            if let lineFallback {
                guard clock.now < lineFallback.deadline else { break }
                guard candidate.normalizedScore() >= lineFallback.minimumUpgradeScore else { continue }
            }
            Self.logger.info("[LyricsSearchHelper] Trying candidate #\(index + 1)/\(attempts.count): '\(candidate.title)' source=\(candidate.source)")
            let fetchResult: FetchLyricsContentResult
            if let lineFallback {
                guard let upgrade = await fetchBeforeUpgradeDeadline(candidate, until: lineFallback.deadline, fetch: fetch),
                      clock.now < lineFallback.deadline else { break }
                fetchResult = upgrade
            } else {
                fetchResult = await fetch(candidate)
            }
            guard !Task.isCancelled else { return result(.allCandidatesFailed) }
            switch fetchResult {
            case .success(let ttml) where !ttml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                let matched = result(.matched, ttml: ttml, candidate: candidate)
                if mode == .line || LyricsFormatSupport.isWordSyncedTTML(ttml) {
                    return matched
                }
                if lineFallback == nil {
                    let minimumUpgradeScore = max(automaticMatchMinimumScore,
                        candidate.normalizedScore() - verbatimUpgradeScoreMargin)
                    lineFallback = (matched, minimumUpgradeScore, clock.now.advanced(by: verbatimUpgradeTimeBudget))
                }
            case .noLyrics:
                if lineFallback == nil {
                    Self.logger.info("[LyricsSearchHelper] Candidate #\(index + 1) reports no lyrics; stopping fallback for '\(title)'")
                    return result(.noLyrics, candidate: candidate)
                }
            case .failed, .success:
                Self.logger.warning("[LyricsSearchHelper] Candidate #\(index + 1) rejected: fetch failed — '\(candidate.title)' source=\(candidate.source)")
            }
        }

        guard !Task.isCancelled else { return result(.allCandidatesFailed) }
        if let lineFallback { return lineFallback.match }
        Self.logger.warning("[LyricsSearchHelper] All \(attempts.count) fetch attempts failed for '\(title)'")
        return result(.allCandidatesFailed)
    }

    private static func fetchBeforeUpgradeDeadline(
        _ candidate: LDDCCandidate,
        until deadline: ContinuousClock.Instant,
        fetch: @escaping @MainActor @Sendable (LDDCCandidate) async -> FetchLyricsContentResult
    ) async -> FetchLyricsContentResult? {
        await withTaskGroup(of: FetchLyricsContentResult?.self) { group in
            group.addTask { await fetch(candidate) }
            group.addTask {
                try? await Task.sleep(until: deadline, clock: .continuous)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func candidateSummary(for candidate: LDDCCandidate?) -> AutomaticFetchCandidateSummary? {
        guard let candidate else { return nil }
        return AutomaticFetchCandidateSummary(
            title: candidate.title,
            source: candidate.source,
            normalizedScore: candidate.normalizedScore()
        )
    }

}

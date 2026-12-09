//
//  ArtistAliasDetector.swift
//  miuz
//
//  Evidence-backed detection of duplicate or alias ArtistEntry pairs via
//  shared catalog IDs (e.g. qqMusicSingerMid) or foreignName cross-matches.
//

import Foundation

nonisolated enum ArtistAliasMatchReason: String, Sendable, Equatable {
    case sharedCatalogID
    case foreignNameMatch
}

nonisolated struct ArtistAliasMergeSuggestion: Identifiable, Sendable, Equatable {
    let primaryCanonicalName: String
    let primaryDisplayName: String
    let aliasCanonicalName: String
    let aliasDisplayName: String
    let reason: ArtistAliasMatchReason
    let evidence: String

    var id: String { "\(primaryCanonicalName)->\(aliasCanonicalName)" }
}

nonisolated enum ArtistAliasDetector {
    /// Finds high-confidence duplicate/alias artist pairs without heuristic string guessing.
    /// The artist with more tracks (or manual edits, then lexicographically first canonical name)
    /// is suggested as the primary target.
    static func detectSuggestions(in artists: [ArtistEntry]) -> [ArtistAliasMergeSuggestion] {
        guard artists.count > 1 else { return [] }

        var suggestions: [ArtistAliasMergeSuggestion] = []
        var seenPairs = Set<String>()

        func record(_ a: ArtistEntry, _ b: ArtistEntry, reason: ArtistAliasMatchReason, evidence: String) {
            guard a.canonicalName != b.canonicalName else { return }
            let pairKey = a.canonicalName < b.canonicalName
                ? "\(a.canonicalName)|\(b.canonicalName)"
                : "\(b.canonicalName)|\(a.canonicalName)"
            guard seenPairs.insert(pairKey).inserted else { return }

            let (primary, alias) = pickPrimary(a, b)
            suggestions.append(
                ArtistAliasMergeSuggestion(
                    primaryCanonicalName: primary.canonicalName,
                    primaryDisplayName: primary.displayName,
                    aliasCanonicalName: alias.canonicalName,
                    aliasDisplayName: alias.displayName,
                    reason: reason,
                    evidence: evidence
                )
            )
        }

        // 1. Shared qqMusicSingerMid (highest confidence: exact external entity identity).
        var bySingerMid: [String: [ArtistEntry]] = [:]
        for artist in artists {
            let mid = artist.qqMusicSingerMid?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !mid.isEmpty else { continue }
            bySingerMid[mid, default: []].append(artist)
        }
        for (mid, group) in bySingerMid where group.count > 1 {
            let sorted = group.sorted(by: isPreferredPrimary)
            let primary = sorted[0]
            for alias in sorted.dropFirst() {
                record(primary, alias, reason: .sharedCatalogID, evidence: "qqMusicSingerMid:\(mid)")
            }
        }

        // 2. Normalized foreignName cross-match (e.g. "权志龙" foreignName="G-DRAGON" <-> "G-DRAGON").
        var byNormalizedKey: [String: ArtistEntry] = [:]
        for artist in artists {
            let key = LibraryNormalization.normalizeArtist(artist.displayName)
            if !key.isEmpty, byNormalizedKey[key] == nil {
                byNormalizedKey[key] = artist
            }
            let canonical = LibraryNormalization.normalizeArtist(artist.canonicalName)
            if !canonical.isEmpty, byNormalizedKey[canonical] == nil {
                byNormalizedKey[canonical] = artist
            }
        }
        for artist in artists {
            let foreign = artist.foreignName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !foreign.isEmpty else { continue }
            let foreignKey = LibraryNormalization.normalizeArtist(foreign)
            guard !foreignKey.isEmpty, let matched = byNormalizedKey[foreignKey],
                  matched.canonicalName != artist.canonicalName else { continue }
            record(artist, matched, reason: .foreignNameMatch, evidence: "foreignName:\(foreign)")
        }

        return suggestions.sorted { $0.id < $1.id }
    }

    private static func pickPrimary(_ a: ArtistEntry, _ b: ArtistEntry) -> (ArtistEntry, ArtistEntry) {
        isPreferredPrimary(a, b) ? (a, b) : (b, a)
    }

    private static func isPreferredPrimary(_ lhs: ArtistEntry, _ rhs: ArtistEntry) -> Bool {
        if lhs.trackCount != rhs.trackCount { return lhs.trackCount > rhs.trackCount }
        if lhs.hasUserEditedContent != rhs.hasUserEditedContent { return lhs.hasUserEditedContent }
        return lhs.canonicalName < rhs.canonicalName
    }
}

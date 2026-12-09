import Foundation

/// A structured contributor attached to a track. `Track.artist` remains the
/// original display string for compatibility; credits are the normalized,
/// role-aware projection used by artist and search surfaces.
nonisolated enum TrackCreditRole: String, Codable, Sendable, CaseIterable {
    case primary
    case featured
    case remixer
    case composer
    case producer
    case conductor
    case unknown

    var isArtistContributor: Bool {
        switch self {
        case .primary, .featured, .remixer, .unknown:
            return true
        case .composer, .producer, .conductor:
            return false
        }
    }
}

nonisolated struct TrackCredit: Codable, Sendable, Equatable, Hashable, Identifiable {
    let id: UUID
    var displayName: String
    var canonicalName: String
    var role: TrackCreditRole
    var isCompatibilityFallback: Bool?

    init(
        id: UUID = UUID(),
        displayName: String,
        role: TrackCreditRole = .primary,
        canonicalName: String? = nil,
        isCompatibilityFallback: Bool? = false
    ) {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let suppliedCanonical = canonicalName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.displayName = trimmed
        self.canonicalName = suppliedCanonical.flatMap { $0.isEmpty ? nil : $0 }
            ?? LibraryTextNormalization.normalize(
                trimmed,
                fallback: LibraryTextNormalization.unknownArtist
            )
        self.role = role
        self.isCompatibilityFallback = isCompatibilityFallback
    }

    static func fallback(for rawArtist: String) -> [TrackCredit] {
        let trimmed = rawArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return [TrackCredit(displayName: trimmed, isCompatibilityFallback: true)]
    }

    static func applyDisplayArtistEdit(_ artist: String, to track: Track) {
        guard artist != track.artist else { return }
        let performers = structuredPerformers(for: track)
        let baseline = LibraryNormalization.activeAlbumArtistCreditBaseline(for: track)
        track.artist = artist
        if performers.isEmpty {
            track.artistCredits = fallback(for: artist) + track.artistCredits.filter { !$0.role.isArtistContributor }
            return
        }
        if let baseline, var correction = track.userMetadataOverride {
            correction.artistCreditAlbumBaseline = TrackCreditAlbumBaseline(
                rawArtist: LibraryNormalization.displayArtist(artist),
                clusterKey: baseline.clusterKey,
                displayName: baseline.displayName
            )
            track.userMetadataOverride = correction
        }
        if performers.count == 1, let performer = performers.first,
           performer.isCompatibilityFallback == nil,
           LibraryNormalization.displayArtist(performer.displayName) == LibraryNormalization.displayArtist(artist),
           LibraryNormalization.normalizeArtist(performer.canonicalName) == LibraryNormalization.normalizeArtist(artist) {
            track.artistCredits = track.artistCredits.map { credit in
                guard credit.id == performer.id else { return credit }
                var confirmed = credit
                confirmed.isCompatibilityFallback = false
                return confirmed
            }
        }
    }

    /// NCM stores each contributor as an array whose first value is the
    /// display name. Preserve every name and make the first one primary while
    /// retaining the raw joined artist string separately on Track.
    static func fromNCMArtists(_ artists: [[String]]) -> [TrackCredit] {
        artists
            .compactMap { values in
                values.first?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .enumerated()
            .compactMap { index, name in
                guard !name.isEmpty else { return nil }
                return TrackCredit(
                    displayName: name,
                    role: index == 0 ? .primary : .featured
                )
            }
    }

    var isPrimaryArtist: Bool { role == .primary }

    static func structuredPerformers(for track: Track) -> [TrackCredit] {
        let credits = track.artistCredits.filter { $0.role.isArtistContributor && $0.isCompatibilityFallback != true }
        if let credit = credits.first, credits.count == 1, credit.isCompatibilityFallback == nil,
           credit.role == .primary,
           LibraryNormalization.displayArtist(credit.displayName) == LibraryNormalization.displayArtist(track.artist),
           LibraryNormalization.normalizeArtist(credit.canonicalName) == LibraryNormalization.normalizeArtist(track.artist) {
            let editedFields = track.userMetadataOverride?.manuallyEditedFields ?? []
            if !editedFields.contains("artistCredits") || editedFields.contains("artist") {
                return []
            }
        }
        return credits
    }

    static func normalizedPerformerNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.compactMap { value in
            let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !LibraryNormalization.isUnknownArtist(name),
                  seen.insert(LibraryNormalization.normalizeArtist(name)).inserted else { return nil }
            return name
        }
    }

    /// Known bands and duos whose canonical name contains a collaboration delimiter.
    private static let indivisibleArtistNames: Set<String> = [
        "simon & garfunkel",
        "earth, wind & fire",
        "k/da",
        "ac/dc",
        "above & beyond",
        "hall & oates",
        "daryl hall & john oates",
        "mumford & sons",
        "guns n' roses",
        "the mamas & the papas",
        "crosby, stills & nash",
        "crosby, stills, nash & young",
        "todd rundgren & utopia",
        "sly & the family stone",
        "tom petty & the heartbreakers",
        "bob marley & the wailers",
        "huey lewis & the news",
        "joan jett & the blackhearts",
        "nick cave & the bad seeds",
        "florence + the machine",
        "chase & status",
        "calvin harris & disciples",
    ]

    /// Delimiters recognized for multi-artist collaboration suggestions, ordered
    /// from most explicit to general.
    private static let collaborationDelimiterPattern =
        #"(?i)\s+(?:feat\.?|ft\.?|featuring|with)\s+|\s+[＆&]\s+|\s+/\s+|、|\s+×\s+|\s+x\s+|,\s+|，"#

    static func suggestedPerformerNames(from rawArtist: String) -> [String]? {
        let collapsed = LibraryTextNormalization.collapsedWhitespace(rawArtist)
        guard !collapsed.isEmpty else { return nil }
        if indivisibleArtistNames.contains(collapsed.lowercased()) {
            return nil
        }

        guard let regex = try? NSRegularExpression(pattern: collaborationDelimiterPattern) else {
            return nil
        }
        let nsString = collapsed as NSString
        let fullRange = NSRange(location: 0, length: nsString.length)
        let matches = regex.matches(in: collapsed, range: fullRange)
        guard !matches.isEmpty else { return nil }

        var parts: [String] = []
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                let segment = nsString.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                parts.append(segment)
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < nsString.length {
            let tail = nsString.substring(from: cursor).trimmingCharacters(in: .whitespacesAndNewlines)
            parts.append(tail)
        }

        let cleaned = parts.filter { !$0.isEmpty }
        guard cleaned.count > 1,
              cleaned.allSatisfy({ name in
                  !name.hasPrefix("&") && !name.hasSuffix("&")
                      && !name.hasPrefix("＆") && !name.hasSuffix("＆")
                      && !name.hasPrefix("/") && !name.hasSuffix("/")
              }),
              normalizedPerformerNames(cleaned).count == cleaned.count else {
            return nil
        }
        return cleaned
    }

    static func applyPerformerEdit(_ names: [String], to track: Track) {
        let performerNames = normalizedPerformerNames(names)
        guard !performerNames.isEmpty || (names.isEmpty && !structuredPerformers(for: track).isEmpty) else { return }
        let performers = performerNames.isEmpty ? fallback(for: track.artist) : performerNames.enumerated().map { index, name in
            let key = LibraryNormalization.normalizeArtist(name)
            let existing = track.artistCredits.first {
                $0.role.isArtistContributor && LibraryNormalization.normalizeArtist($0.displayName) == key
            }
            return TrackCredit(
                id: existing?.id ?? UUID(),
                displayName: name,
                role: existing?.role ?? (index == 0 ? .primary : .featured),
                canonicalName: existing?.canonicalName
            )
        }
        let credits = performers + track.artistCredits.filter { !$0.role.isArtistContributor }
        guard credits != track.artistCredits else { return }

        let now = Date()
        let baseline = LibraryNormalization.albumArtistCreditBaseline(for: track)
        var correction = track.userMetadataOverride ?? UserMetadataOverride(editedAt: now)
        correction.artistCreditAlbumBaseline = baseline
        correction.manuallyEditedFields = (correction.manuallyEditedFields ?? []).union(["artistCredits"])
        correction.editedAt = now
        track.userMetadataOverride = correction
        track.artistCredits = credits
    }

    static func supersededArtistKey(rawArtist: String, indexedArtistKeys: [String]) -> String? {
        guard indexedArtistKeys.count > 1 else { return nil }
        let legacyKeys = LibraryNormalization.artistCanonicalNames(rawArtist)
        guard legacyKeys.count == 1, let legacyKey = legacyKeys.first,
              !LibraryNormalization.isUnknownArtist(rawArtist),
              !indexedArtistKeys.contains(legacyKey) else { return nil }
        return legacyKey
    }
}

nonisolated struct TrackCreditAlbumBaseline: Codable, Equatable, Sendable {
    let rawArtist: String
    let clusterKey: String?
    let displayName: String

    func renamingArtist(matching canonicalName: String, to displayName: String, rawArtist: String) -> Self {
        let isClusterRename = clusterKey == canonicalName
        return Self(
            rawArtist: LibraryNormalization.displayArtist(rawArtist),
            clusterKey: isClusterRename ? LibraryNormalization.normalizeArtist(displayName) : clusterKey,
            displayName: isClusterRename ? LibraryNormalization.displayArtist(displayName) : self.displayName
        )
    }
}

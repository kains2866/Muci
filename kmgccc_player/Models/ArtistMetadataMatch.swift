import Foundation

nonisolated enum ArtistMetadataMatchSource: String, CaseIterable, Sendable {
    case qqMusic = "qqmusic"
    case wikidata
}

nonisolated struct ArtistMetadataMatchCandidate: Identifiable, Sendable {
    let source: ArtistMetadataMatchSource
    let sourceID: String
    let name: String
    let identityNote: String?
    let sourceURL: URL?
    let fields: WikidataArtistFields
    let biography: String?
    let singerMID: String?
    let fetchedAt: Date?
    let confidence: Double?

    var id: String { "\(source.rawValue):\(sourceID)" }

    @MainActor
    func missing(in entries: ArtistEntry...) -> ArtistMetadataMatchProposal {
        let canFillBiography = entries.allSatisfy {
            $0.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.manuallyEditedFields.contains("description")
        }
        let canFillMID = entries.allSatisfy {
            ($0.qqMusicSingerMid?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                && !$0.manuallyEditedFields.contains("qqMusicSingerMid")
        }
        return ArtistMetadataMatchProposal(
            fields: entries.reduce(fields) { $0.missing(in: $1) },
            biography: canFillBiography ? biography : nil,
            singerMID: canFillMID ? singerMID : nil
        )
    }
}

nonisolated struct ArtistMetadataMatchProposal {
    static let empty = Self(fields: .empty, biography: nil, singerMID: nil)

    let fields: WikidataArtistFields
    let biography: String?
    let singerMID: String?

    var isEmpty: Bool { fields.isEmpty && biography == nil && singerMID == nil }
}

nonisolated struct ArtistMetadataMatchSelection {
    let qqMusic: ArtistMetadataMatchCandidate?
    let wikidata: ArtistMetadataMatchCandidate?

    var isEmpty: Bool { qqMusic == nil && wikidata == nil }

    @MainActor
    func hasMissingFields(original: ArtistEntry, draft: ArtistEntry) -> Bool {
        qqMusic?.missing(in: original, draft).isEmpty == false
            || wikidata?.missing(in: original, draft).isEmpty == false
    }

    @MainActor
    func applying(
        to draft: ArtistEntry,
        basedOn original: ArtistEntry,
        latest: ArtistEntry,
        explicitClears: Set<String> = []
    ) -> ArtistEntry {
        var filled = WikidataArtistFields.empty.applying(
            to: draft, basedOn: original, latest: latest, explicitClears: explicitClears
        )
        if explicitClears.contains("description") { filled.description = draft.description }

        let qq: ArtistMetadataMatchProposal
        if let qqMusic, let latestMID = latest.qqMusicSingerMid, !latestMID.isEmpty, qqMusic.singerMID != latestMID {
            qq = .empty
        } else {
            qq = qqMusic?.missing(in: original, latest, draft, filled) ?? .empty
        }
        let wiki = wikidata?.missing(in: original, latest, draft, filled).fields ?? .empty
        filled.foreignName = wiki.foreignName ?? qq.fields.foreignName ?? filled.foreignName
        filled.region = wiki.region ?? qq.fields.region ?? filled.region
        let genres = wiki.genres.isEmpty ? qq.fields.genres : wiki.genres
        if !genres.isEmpty { filled.genreTags = genres }
        if let biography = qq.biography { filled.description = biography }
        if let singerMID = qq.singerMID { filled.qqMusicSingerMid = singerMID }

        let usedQQ = qq.biography != nil || qq.singerMID != nil
            || (wiki.foreignName == nil && qq.fields.foreignName != nil)
            || (wiki.region == nil && qq.fields.region != nil)
            || (wiki.genres.isEmpty && !qq.fields.genres.isEmpty)
        if usedQQ, let qqMusic {
            if (filled.metadataSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
               !filled.manuallyEditedFields.contains("metadataSource") {
                filled.metadataSource = qqMusic.source.rawValue
            }
            if filled.metadataFetchedAt == nil, !filled.manuallyEditedFields.contains("metadataFetchedAt") {
                filled.metadataFetchedAt = qqMusic.fetchedAt
            }
            if filled.metadataConfidence == nil, !filled.manuallyEditedFields.contains("metadataConfidence") {
                filled.metadataConfidence = qqMusic.confidence
            }
        }
        return filled
    }
}

extension ArtistMetadataMatchCandidate {
    nonisolated init(wikidata candidate: WikidataArtistMetadataCandidate) {
        self.init(
            source: .wikidata, sourceID: candidate.id, name: candidate.name, identityNote: candidate.description,
            sourceURL: candidate.sourceURL, fields: candidate.fields, biography: nil,
            singerMID: nil, fetchedAt: nil, confidence: nil
        )
    }
}

nonisolated struct ArtistMetadataMatchSearch: Sendable {
    enum Outcome: Sendable {
        case results([ArtistMetadataMatchCandidate])
        case failed

        var isFailed: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    var outcomes: [ArtistMetadataMatchSource: Outcome] = [:]

    var isLoading: Bool { outcomes.count < ArtistMetadataMatchSource.allCases.count }

    var candidates: [ArtistMetadataMatchCandidate] {
        ArtistMetadataMatchSource.allCases.flatMap { source -> [ArtistMetadataMatchCandidate] in
            if case .results(let candidates) = outcomes[source] { return candidates }
            return []
        }
    }

    func selectedCandidate(id: String?) -> ArtistMetadataMatchCandidate? {
        guard let id else { return nil }
        return candidates.first { $0.id == id }
    }

    func selection(ids: [ArtistMetadataMatchSource: String]) -> ArtistMetadataMatchSelection {
        ArtistMetadataMatchSelection(
            qqMusic: selectedCandidate(id: ids[.qqMusic]).flatMap { $0.source == .qqMusic ? $0 : nil },
            wikidata: selectedCandidate(id: ids[.wikidata]).flatMap { $0.source == .wikidata ? $0 : nil }
        )
    }

    @MainActor
    static func find(
        qqMusic: @escaping @Sendable () async throws -> [ArtistMetadataMatchCandidate],
        wikidata: @escaping @Sendable () async throws -> [ArtistMetadataMatchCandidate],
        receive: (ArtistMetadataMatchSource, Outcome) -> Void
    ) async {
        await withTaskGroup(of: (ArtistMetadataMatchSource, Outcome).self) { group in
            group.addTask { (.qqMusic, await lookup(qqMusic)) }
            group.addTask { (.wikidata, await lookup(wikidata)) }
            for await (source, outcome) in group {
                guard !Task.isCancelled else { return }
                receive(source, outcome)
            }
        }
    }

    private static func lookup(
        _ search: @Sendable () async throws -> [ArtistMetadataMatchCandidate]
    ) async -> Outcome {
        do {
            return .results(try await search())
        } catch {
            return .failed
        }
    }
}

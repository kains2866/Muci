import Foundation

nonisolated struct WikidataArtistFields: Equatable, Sendable {
    static let empty = Self(foreignName: nil, genres: [], region: nil)

    let foreignName: String?
    let genres: [String]
    let region: String?

    var isEmpty: Bool { foreignName == nil && genres.isEmpty && region == nil }

    func missing(in entry: ArtistEntry) -> Self {
        Self(
            foreignName: Self.isBlank(entry.foreignName) && !entry.manuallyEditedFields.contains("foreignName") ? foreignName : nil,
            genres: entry.genreTags.isEmpty && !entry.manuallyEditedFields.contains("genreTags") ? genres : [],
            region: Self.isBlank(entry.region) && !entry.manuallyEditedFields.contains("region") ? region : nil
        )
    }

    func applying(
        to draft: ArtistEntry,
        basedOn original: ArtistEntry,
        latest: ArtistEntry,
        explicitClears: Set<String> = []
    ) -> ArtistEntry {
        var filled = draft
        filled.manuallyEditedFields.formUnion(latest.manuallyEditedFields)
        filled.manuallyEditedFields.formUnion(explicitClears)
        if draft.displayName == original.displayName { filled.displayName = latest.displayName }
        if draft.description == original.description { filled.description = latest.description }
        if draft.qqMusicSingerMid == original.qqMusicSingerMid { filled.qqMusicSingerMid = latest.qqMusicSingerMid }
        if draft.metadataSource == original.metadataSource { filled.metadataSource = latest.metadataSource }
        if draft.metadataFetchedAt == original.metadataFetchedAt { filled.metadataFetchedAt = latest.metadataFetchedAt }
        if draft.metadataConfidence == original.metadataConfidence { filled.metadataConfidence = latest.metadataConfidence }
        let originalMissing = missing(in: original)
        let latestMissing = originalMissing.missing(in: latest).missing(in: filled)
        if draft.foreignName == original.foreignName, !explicitClears.contains("foreignName") {
            filled.foreignName = latestMissing.foreignName ?? latest.foreignName
        }
        if draft.genreTags == original.genreTags, !explicitClears.contains("genreTags") {
            filled.genreTags = latestMissing.genres.isEmpty ? latest.genreTags : latestMissing.genres
        }
        if draft.region == original.region, !explicitClears.contains("region") {
            filled.region = latestMissing.region ?? latest.region
        }
        return filled
    }

    private static func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

nonisolated struct WikidataArtistMetadataCandidate: Identifiable, Sendable {
    let id: String
    let name: String
    let description: String?
    let fields: WikidataArtistFields

    var sourceURL: URL? { URL(string: "https://www.wikidata.org/wiki/\(id)") }
}

nonisolated struct WikidataArtistMetadataService: Sendable {
    static let shared = Self(wikimedia: .shared)
    let wikimedia: WikimediaArtistArtworkService

    func search(name: String, alternateName: String, language: String) async throws -> [WikidataArtistMetadataCandidate] {
        let matches = try await wikimedia.searchItems(name: name, alternateName: alternateName, language: language, exactOnly: true)
        guard !matches.isEmpty else { return [] }
        let languageCode = language.split(separator: "-").first.map(String.init) ?? "en"
        let languages = [languageCode] + ["en", "zh", "ja", "ko"].filter { $0 != languageCode }
        let response: EntityResponse = try await entities(
            ids: matches.map(\.id), properties: "labels|claims", languages: languages
        )

        let artists = matches.compactMap { match -> ArtistFacts? in
            guard let entity = response.entities[match.id], entity.hasArtistEvidence else { return nil }
            return ArtistFacts(
                match: match,
                labels: entity.labels ?? [:],
                genres: Array(entity.itemIDs(for: "P136").prefix(8)),
                regions: Array(entity.itemIDs(for: entity.itemIDs(for: "P31").contains("Q5") ? "P27" : "P495").prefix(4))
            )
        }
        let relatedIDs = Set(artists.flatMap { $0.genres + $0.regions }).sorted()
        var labels: [String: Entity] = [:]
        for start in stride(from: 0, to: relatedIDs.count, by: 40) {
            let batch = Array(relatedIDs[start..<min(start + 40, relatedIDs.count)])
            let related: EntityResponse = try await entities(ids: batch, properties: "labels", languages: languages)
            labels.merge(related.entities) { first, _ in first }
        }

        func displayValues(_ ids: [String]) -> [String] {
            var seen = Set<String>()
            return ids.compactMap { id in
                let entity = labels[id]
                return languages.compactMap { Self.clean(entity?.labels?[$0]?.value) }.first
            }.filter { seen.insert($0.lowercased()).inserted }
        }

        let inputName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return artists.compactMap { artist in
            let foreignName = (["en"] + languages.filter { $0 != "en" }).compactMap {
                Self.clean(artist.labels[$0]?.value)
            }.first {
                $0.compare(inputName, options: [.caseInsensitive, .widthInsensitive]) != .orderedSame
            }
            let regions = displayValues(artist.regions)
            let fields = WikidataArtistFields(
                foreignName: foreignName,
                genres: displayValues(artist.genres),
                region: regions.isEmpty ? nil : regions.joined(separator: languageCode == "zh" ? "、" : ", ")
            )
            guard !fields.isEmpty else { return nil }
            return WikidataArtistMetadataCandidate(
                id: artist.match.id,
                name: Self.clean(artist.match.label) ?? artist.match.id,
                description: Self.clean(artist.match.description),
                fields: fields
            )
        }
    }

    private func entities(ids: [String], properties: String, languages: [String]) async throws -> EntityResponse {
        try await wikimedia.query([
            ("action", "wbgetentities"), ("ids", ids.joined(separator: "|")),
            ("props", properties), ("languages", languages.joined(separator: "|"))
        ])
    }

    private static func clean(_ value: String?) -> String? {
        guard let value, value.utf8.count <= 600 else { return nil }
        let cleaned = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return cleaned.isEmpty ? nil : cleaned
    }

    private struct ArtistFacts {
        let match: WikimediaArtistArtworkService.SearchResponse.Match
        let labels: [String: Entity.Label]
        let genres: [String]
        let regions: [String]
    }

    private struct EntityResponse: Decodable {
        let entities: [String: Entity]
    }

    private struct Entity: Decodable {
        struct Label: Decodable {
            let value: String
        }

        struct Claim: Decodable {
            struct Snak: Decodable {
                struct DataValue: Decodable {
                    struct Item: Decodable {
                        let id: String
                    }
                    let itemID: String?
                    let identifier: String?

                    init(from decoder: Decoder) throws {
                        let container = try decoder.container(keyedBy: CodingKeys.self)
                        itemID = (try? container.decode(Item.self, forKey: .value))?.id
                        identifier = try? container.decode(String.self, forKey: .value)
                    }

                    private enum CodingKeys: String, CodingKey { case value }
                }
                let datavalue: DataValue?
            }
            let rank: String
            let mainsnak: Snak
        }

        let labels: [String: Label]?
        private let claims: [String: [Claim]]?

        private enum CodingKeys: String, CodingKey { case labels, claims }
        private enum Property: String, CodingKey {
            case P31, P136, P27, P495, P434
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            labels = try? container.decode([String: Label].self, forKey: .labels)
            guard let properties = try? container.nestedContainer(keyedBy: Property.self, forKey: .claims) else {
                claims = nil
                return
            }
            claims = try Dictionary(uniqueKeysWithValues: properties.allKeys.map {
                ($0.rawValue, try properties.decode([Claim].self, forKey: $0))
            })
        }

        var hasArtistEvidence: Bool {
            bestStatements(for: "P434").contains {
                $0.mainsnak.datavalue?.identifier.flatMap(UUID.init(uuidString:)) != nil
            } || itemIDs(for: "P31").contains("Q215380")
        }

        func itemIDs(for property: String) -> [String] {
            bestStatements(for: property).compactMap(\.mainsnak.datavalue?.itemID)
                .filter(WikimediaArtistArtworkService.isItemID)
        }

        private func bestStatements(for property: String) -> [Claim] {
            let values = claims?[property] ?? []
            let preferred = values.filter { $0.rank == "preferred" }
            return preferred.isEmpty ? values.filter { $0.rank == "normal" } : preferred
        }
    }
}

import Foundation

private nonisolated struct RegressionFailure: Error {
    let message: String
}

private nonisolated func check(_ condition: Bool, _ message: String) throws {
    guard condition else { throw RegressionFailure(message: message) }
}

@main
private struct WikidataArtistMetadataRegressionTests {
    static func main() async throws {
        let wikimedia = WikimediaArtistArtworkService { url, _ in
            try check(url.host == "www.wikidata.org", "Metadata lookup must only use Wikidata")
            let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if parameters.contains(.init(name: "action", value: "wbsearchentities")) {
                return Data(#"""
                {"search":[
                    {"id":"Q1","label":"Group Name","description":"a group","match":{"type":"alias","language":"zh","text":"同名"}},
                    {"id":"Q2","label":"同名","description":"a soloist"},
                    {"id":"Q3","label":"同名","description":"a song"},
                    {"id":"Q4","label":"不同名","description":"a different artist"}
                ]}
                """#.utf8)
            }
            if parameters.contains(.init(name: "props", value: "labels")) {
                return Data(#"""
                {"entities":{
                    "Q10":{"labels":{"zh":{"value":"摇滚"},"en":{"value":"rock"}}},
                    "Q11":{"labels":{"zh":{"value":"日本"},"en":{"value":"Japan"}}},
                    "Q12":{"labels":{"zh":{"value":"韩国"},"en":{"value":"South Korea"}}},
                    "Q13":{"labels":{"en":{"value":"Canada"}}}
                }}
                """#.utf8)
            }
            return Data(#"""
            {"entities":{
                "Q1":{"labels":{"zh":{"value":"同名"},"en":{"value":"Group Name"}},"claims":{
                    "P31":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"id":"Q215380"}}}}],
                    "P434":[{"rank":"normal","mainsnak":{"datavalue":{"value":"1db68477-6bd1-40e6-a14c-56caaadb8367"}}}],
                    "P136":[{"rank":"deprecated","mainsnak":{"datavalue":{"value":{"id":"Q99"}}}},{"rank":"normal","mainsnak":{"datavalue":{"value":{"id":"Q10"}}}}],
                    "P495":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"id":"Q11"}}}}],
                    "P27":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"id":"Q12"}}}}]}},
                "Q2":{"labels":{"zh":{"value":"同名"},"en":{"value":"Solo Name"}},"claims":{
                    "P31":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"id":"Q5"}}}}],
                    "P434":[{"rank":"normal","mainsnak":{"datavalue":{"value":"0db68477-6bd1-40e6-a14c-56caaadb8367"}}}],
                    "P27":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"id":"Q12"}}}},{"rank":"normal","mainsnak":{"datavalue":{"value":{"id":"Q13"}}}}],
                    "P495":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"id":"Q11"}}}}]}},
                "Q3":{"claims":{"P31":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"id":"Q7366"}}}}],
                    "P136":[{"rank":"normal","mainsnak":{"datavalue":{"value":{"id":"Q10"}}}}]}},
                "Q4":{"claims":{"P434":[{"rank":"normal","mainsnak":{"datavalue":{"value":"2db68477-6bd1-40e6-a14c-56caaadb8367"}}}]}}
            }}
            """#.utf8)
        }
        let candidates = try await WikidataArtistMetadataService(wikimedia: wikimedia).search(
            name: "同名", alternateName: "", language: "zh"
        )
        try check(candidates.map(\.id) == ["Q1", "Q2"], "Keep separate artist candidates for confirmation and reject unrelated items")
        let group = candidates[0]
        try check(group.fields == WikidataArtistFields(foreignName: "Group Name", genres: ["摇滚"], region: "日本"), "Group facts or language were misread")
        let soloist = candidates[1]
        try check(soloist.fields.foreignName == "Solo Name" && soloist.fields.region == "韩国、Canada", "Use citizenship for an individual and translate available labels")

        let now = Date()
        let original = ArtistEntry(
            id: UUID(), canonicalName: "同名", displayName: "同名", description: "Existing biography",
            genreTags: ["Existing genre"], metadataSource: "qqmusic", manuallyEditedFields: ["region"],
            createdAt: now, updatedAt: now, trackCount: 1, albumCount: 1, totalDuration: 0, isOrphaned: false
        )
        let preview = group.fields.missing(in: original)
        try check(preview.foreignName == "Group Name" && preview.genres.isEmpty && preview.region == nil, "Preview must keep existing or deliberately blank fields")
        let filled = group.fields.applying(to: original, basedOn: original, latest: original)
        try check(filled.foreignName == "Group Name" && filled.description == original.description && filled.metadataSource == "qqmusic", "Fill the alternate name without changing unrelated fields")

        var latest = original
        latest.foreignName = "Existing alternate"
        latest.description = "New biography"
        latest.displayName = "Updated typography"
        let raced = group.fields.applying(to: original, basedOn: original, latest: latest)
        try check(raced.foreignName == "Existing alternate" && raced.description == "New biography"
            && raced.displayName == "Updated typography", "Values populated during the search must win")
        var deliberatelyCleared = original
        deliberatelyCleared.manuallyEditedFields.insert("foreignName")
        let cleared = group.fields.applying(to: original, basedOn: original, latest: deliberatelyCleared)
        try check(cleared.foreignName.isEmpty, "A manual clear during the search must win")
        var draft = original
        draft.foreignName = "Manual alternate"
        let manual = group.fields.applying(to: draft, basedOn: original, latest: latest)
        try check(manual.foreignName == "Manual alternate", "Explicit draft edits must win")
        var draftWithExplicitClear = original
        draftWithExplicitClear.manuallyEditedFields.insert("foreignName")
        let explicitClear = group.fields.applying(
            to: draftWithExplicitClear, basedOn: original, latest: latest, explicitClears: ["foreignName"]
        )
        try check(explicitClear.foreignName.isEmpty, "An explicit draft clear must win over a racing fill")
        let clearOnlySave = WikidataArtistFields.empty.applying(
            to: deliberatelyCleared, basedOn: deliberatelyCleared, latest: latest, explicitClears: ["foreignName"]
        )
        try check(clearOnlySave.foreignName.isEmpty && clearOnlySave.description == latest.description,
                  "Clearing an already protected blank must preserve both the clear and unrelated concurrent edits")

        let localizedAlias = WikimediaArtistArtworkService { url, _ in
            let language = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "language" })?.value
            return Data((language == "en"
                ? #"{"search":[{"id":"Q5","label":"Other alias"}]}"#
                : #"{"search":[{"id":"Q5","label":"本地艺名","match":{"text":"Localized alias"}}]}"#).utf8)
        }
        let localizedMatches = try await localizedAlias.searchItems(
            name: "Localized alias", alternateName: "", language: "zh-Hans", exactOnly: true
        )
        try check(localizedMatches.map(\.id) == ["Q5"], "Retry exact-name matching with the interface language")
        try await checkUnifiedSearch(group: group, soloist: soloist)
        print("Wikidata artist metadata regression passed")
    }

    private static func checkUnifiedSearch(
        group: WikidataArtistMetadataCandidate, soloist: WikidataArtistMetadataCandidate
    ) async throws {
        let wikidata = ArtistMetadataMatchCandidate(wikidata: group)
        let secondArtist = ArtistMetadataMatchCandidate(wikidata: soloist)
        let qqMusic = ArtistMetadataMatchCandidate(
            source: .qqMusic, sourceID: "abc", name: "同名", identityNote: nil, sourceURL: nil,
            fields: WikidataArtistFields(foreignName: "QQ Name", genres: ["Mandopop"], region: nil),
            biography: "QQ artist biography",
            singerMID: "abc", fetchedAt: Date(), confidence: 0.95
        )
        try check(ArtistMetadataMatchSearch().isLoading, "A fresh lookup starts with both providers pending")
        let bestie = ArtistMetadataMatchCandidate(wikidata: WikidataArtistMetadataCandidate(
            id: "bestie-fixture", name: "BESTie", description: "South Korean girl group",
            fields: WikidataArtistFields(foreignName: "베스티", genres: ["K-pop"], region: "South Korea")
        ))
        var oneProvider = ArtistMetadataMatchSearch()
        await ArtistMetadataMatchSearch.find(qqMusic: { [] }, wikidata: { [bestie] }) { source, outcome in
            oneProvider.outcomes[source] = outcome
        }
        try check(oneProvider.outcomes[.qqMusic]?.isFailed == false && oneProvider.candidates.map(\.id) == [bestie.id],
                  "An empty QQ Music lookup must leave the Wikidata-only match usable")

        var partial = ArtistMetadataMatchSearch()
        await ArtistMetadataMatchSearch.find(
            qqMusic: { throw RegressionFailure(message: "QQ unavailable") },
            wikidata: { [wikidata, secondArtist] }
        ) { source, outcome in
            partial.outcomes[source] = outcome
        }
        try check(partial.outcomes[.qqMusic]?.isFailed == true && !partial.isLoading,
                  "The failed provider must leave the completed provider usable")
        try check(partial.candidates.map(\.id) == [wikidata.id, secondArtist.id],
                  "Ambiguous artists must remain separate and available for confirmation")
        try check(partial.selectedCandidate(id: nil) == nil, "Ambiguous candidates must not auto-select")
        try check(partial.selectedCandidate(id: secondArtist.id)?.sourceID == soloist.id,
                  "Selection must use the provider identity")

        var both = ArtistMetadataMatchSearch()
        await ArtistMetadataMatchSearch.find(
            qqMusic: { [qqMusic] }, wikidata: { [wikidata] }
        ) { source, outcome in
            both.outcomes[source] = outcome
        }
        let now = Date()
        let empty = ArtistEntry(
            id: UUID(), canonicalName: "同名", displayName: "同名",
            createdAt: now, updatedAt: now, trackCount: 1, albumCount: 1, totalDuration: 0, isOrphaned: false
        )
        let fromQQ = both.selection(ids: [.qqMusic: qqMusic.id]).applying(to: empty, basedOn: empty, latest: empty)
        let fromWiki = both.selection(ids: [.wikidata: wikidata.id]).applying(to: empty, basedOn: empty, latest: empty)
        try check(fromQQ.genreTags == ["Mandopop"] && fromQQ.qqMusicSingerMid == "abc" && fromQQ.description == "QQ artist biography",
                  "QQ Music selection must use its overlapping suggestion")
        try check(fromWiki.genreTags == ["摇滚"] && fromWiki.qqMusicSingerMid == nil && fromWiki.description.isEmpty,
                  "Wikidata selection must use its own suggestion without applying QQ Music fields")
        let bothSelected = both.selection(ids: [.wikidata: wikidata.id, .qqMusic: qqMusic.id])
        let combined = bothSelected.applying(to: empty, basedOn: empty, latest: empty)
        try check(combined.genreTags == ["摇滚"] && combined.region == "日本"
            && combined.foreignName == "Group Name" && combined.description == "QQ artist biography"
            && combined.qqMusicSingerMid == "abc" && combined.metadataSource == "qqmusic",
            "Wikidata must win overlapping fields while QQ contributes biography and MID")
        let regionOnly = ArtistMetadataMatchCandidate(wikidata: WikidataArtistMetadataCandidate(
            id: "region-only", name: "同名", description: nil,
            fields: WikidataArtistFields(foreignName: nil, genres: [], region: "Japan")
        ))
        let withFallback = ArtistMetadataMatchSelection(qqMusic: qqMusic, wikidata: regionOnly)
            .applying(to: empty, basedOn: empty, latest: empty)
        try check(withFallback.genreTags == ["Mandopop"] && withFallback.foreignName == "QQ Name" && withFallback.region == "Japan",
                  "QQ Music must fill shared-field gaps left by the Wikidata candidate")

        var draft = empty
        draft.region = "My region"
        draft.manuallyEditedFields.insert("foreignName")
        var latest = empty
        latest.genreTags = ["Concurrent genre"]
        latest.foreignName = "Concurrent name"
        latest.description = "Concurrent biography"
        latest.qqMusicSingerMid = "newerMID"
        latest.metadataSource = "manual"
        let saved = bothSelected.applying(to: draft, basedOn: empty, latest: latest, explicitClears: ["foreignName"])
        try check(saved.genreTags == latest.genreTags && saved.foreignName.isEmpty && saved.region == draft.region
            && saved.qqMusicSingerMid == latest.qqMusicSingerMid && saved.metadataSource == latest.metadataSource
            && saved.description == latest.description,
            "Preserve manual edits, explicit clears and concurrent changes")
        let clearedBio = bothSelected.applying(to: empty, basedOn: empty, latest: latest, explicitClears: ["description"])
        try check(clearedBio.description.isEmpty && clearedBio.manuallyEditedFields.contains("description"),
                  "A deliberate biography clear wins over both the provider and a concurrent value")
        var manualBio = empty
        manualBio.description = "My biography"
        let editedBio = bothSelected.applying(to: manualBio, basedOn: empty, latest: empty)
        try check(editedBio.description == "My biography", "A typed biography must win over the QQ suggestion")
    }
}

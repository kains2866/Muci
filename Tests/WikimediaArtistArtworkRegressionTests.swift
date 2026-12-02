import Foundation
import ImageIO
import UniformTypeIdentifiers

private enum RegressionError: Error {
    case failed(String)
}

private nonisolated func check(_ condition: Bool, _ message: String) throws {
    guard condition else { throw RegressionError.failed(message) }
}

private actor WikimediaFixture {
    private let photo: Data
    private var hosts: [String] = []

    init() throws {
        let imageContext = CGContext(
            data: nil, width: 400, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
        let bytes = NSMutableData()
        guard let image = imageContext?.makeImage(),
              let output = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw RegressionError.failed("Fixture image creation failed") }
        CGImageDestinationAddImage(output, image, nil)
        try check(CGImageDestinationFinalize(output), "Fixture JPEG encoding failed")
        photo = bytes as Data
    }

    func response(_ url: URL, limit: Int) throws -> Data {
        try check(limit > 0, "Every request needs a byte limit")
        let host = url.host ?? ""
        hosts.append(host)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch host {
        case "www.wikidata.org":
            switch query.first(where: { $0.name == "action" })?.value {
            case "wbsearchentities":
                try check(query.contains(.init(name: "language", value: "ja")), "Query language was lost")
                try check(query.contains(.init(name: "search", value: "宇多田ヒカル")), "Query text was lost")
                return Data(#"{"search":[{"id":"Q1","label":"宇多田ヒカル","description":"Japanese musician"},{"id":"Q2","label":"An unrelated candidate"},{"id":"Q3","label":"Missing attribution"},{"id":"Q4","label":"Invalid thumbnail host"}]}"#.utf8)
            case "wbgetentities":
                return Data(#"{"entities":{"Q1":{"claims":{"P18":[{"rank":"normal","mainsnak":{"datavalue":{"value":"Portrait.jpg"}}}]}},"Q2":{"claims":{"P18":[{"rank":"deprecated","mainsnak":{"datavalue":{"value":"Unrelated.jpg"}}}]}},"Q3":{"claims":{"P18":[{"rank":"normal","mainsnak":{"datavalue":{"value":"Uncredited.jpg"}}}]}},"Q4":{"claims":{"P18":[{"rank":"normal","mainsnak":{"datavalue":{"value":"Invalid.jpg"}}}]}}}}"#.utf8)
            default:
                throw RegressionError.failed("Unexpected Wikidata action")
            }
        case "commons.wikimedia.org":
            try check(!query.contains(where: { $0.value?.contains("Unrelated.jpg") == true }), "Deprecated image was requested")
            return Data(#"""
            {"query":{"pages":[
                {"title":"File:Portrait.jpg","imageinfo":[{"descriptionurl":"https://commons.wikimedia.org/wiki/File:Portrait.jpg","thumburl":"https://thumb.wikimedia.org/wikipedia/commons/thumb/portrait.jpg","extmetadata":{"Artist":{"value":"<a href='https://example.org'>A &amp; B</a>"},"Attribution":{"value":"A &amp; B / Example project"},"LicenseShortName":{"value":"CC BY-SA 4.0"},"LicenseUrl":{"value":"https://creativecommons.org/licenses/by-sa/4.0/"}}}]},
                {"title":"File:Uncredited.jpg","imageinfo":[{"descriptionurl":"https://commons.wikimedia.org/wiki/File:Uncredited.jpg","thumburl":"https://upload.wikimedia.org/wikipedia/commons/thumb/uncredited.jpg","extmetadata":{"LicenseShortName":{"value":"CC BY 4.0"},"LicenseUrl":{"value":"https://creativecommons.org/licenses/by/4.0/"}}}]},
                {"title":"File:Invalid.jpg","imageinfo":[{"descriptionurl":"https://commons.wikimedia.org/wiki/File:Invalid.jpg","thumburl":"https://example.org/unrelated.jpg","extmetadata":{"Artist":{"value":"Credit"},"LicenseShortName":{"value":"Public domain"}}}]}
            ]}}
            """#.utf8)
        case "thumb.wikimedia.org":
            try check(url.lastPathComponent == "portrait.jpg", "An invalid candidate triggered a download")
            return photo
        default:
            throw RegressionError.failed("Unexpected network host \(host)")
        }
    }

    func requestedHosts() -> [String] { hosts }
}

@main
private struct WikimediaArtistArtworkRegressionTests {
    static func main() async throws {
        let fixture = try WikimediaFixture()
        let provider = WikimediaArtistArtworkService { url, limit in
            try await fixture.response(url, limit: limit)
        }
        let portraits = try await provider.search(name: "宇多田ヒカル", language: "ja")
        try check(portraits.count == 1, "Only the credited, valid portrait should be returned")
        let portrait = portraits[0]
        try check(portrait.artistName == "宇多田ヒカル", "An ambiguous result lost its artist name")
        try check(portrait.artistDescription == "Japanese musician", "Missing context for manual identification")
        try check(portrait.width == 400 && portrait.height == 500, "Dimensions must come from the downloaded image")
        let attribution = portrait.attribution
        try check(attribution.author == "A & B", "Author credit was not decoded as text")
        try check(attribution.credit == "A & B / Example project", "Specific attribution text was lost")
        try check(attribution.licenseName == "CC BY-SA 4.0", "Missing license")
        try check(attribution.filePage.host == "commons.wikimedia.org", "Missing original file page")
        try check(attribution.artistID == "Q1", "Missing Wikidata identity")
        let decoded = try JSONDecoder().decode(WikimediaArtistArtworkAttribution.self, from: JSONEncoder().encode(attribution))
        try check(decoded == attribution, "Attribution must survive persistence")
        let hosts = await fixture.requestedHosts()
        try check(hosts == ["www.wikidata.org", "www.wikidata.org", "commons.wikimedia.org", "thumb.wikimedia.org"], "Lookup must use the independently verified Wikimedia path")
        try await checkUnifiedArtwork(commons: portrait)
        print("Wikimedia artist artwork regression passed")
    }

    private static func checkUnifiedArtwork(commons: WikimediaArtistPortrait) async throws {
        let catalog = CoverCandidate(
            imageData: commons.data, source: .qqmusic, sourceItemId: "catalog",
            width: 400, height: 500, matchedArtist: "宇多田ヒカル"
        )
        var results = ArtistArtworkSearch()
        try check(!results.showsResults, "A pending search without replies must not display an empty results card")
        await ArtistArtworkSearch.find(catalog: { [catalog] }, commons: { [commons] }) { update in
            results.receive(update)
        }
        try check(results.showsResults, "Matching portraits must reveal the chooser")
        try check(!results.isLoading && results.candidates.count == 2, "Both sources must populate one chooser")
        let catalogChoice = try require(results.candidates.first)
        let commonsChoice = try require(results.candidates.last)
        try check(catalogChoice.id != commonsChoice.id && commonsChoice.attribution == commons.attribution
            && commonsChoice.width == 400 && commonsChoice.height == 500,
            "Both sources require distinct choices and Commons attribution")

        var partial = ArtistArtworkSearch()
        partial.receive(.init(source: .catalog, candidates: []))
        try check(!partial.showsResults, "An empty partial reply must not reveal a blank results card")
        partial.receive(.init(source: .commons, candidates: [.commons(commons)]))
        try check(partial.showsResults, "A usable portrait must be visible as soon as a source returns it")
        var empty = ArtistArtworkSearch()
        empty.receive(.init(source: .catalog, candidates: []))
        empty.receive(.init(source: .commons, candidates: []))
        try check(empty.showsResults, "A finished empty search needs its empty-state message")
        partial = ArtistArtworkSearch()
        await ArtistArtworkSearch.find(catalog: { throw RegressionError.failed("Offline") }, commons: { [commons] }) { update in
            partial.receive(update)
        }
        try check(partial.failures == [.catalog] && partial.candidates.map(\.id) == [commonsChoice.id],
                  "A failed catalog must leave the Commons portrait selectable")
        var catalogOnly = ArtistArtworkSearch()
        await ArtistArtworkSearch.find(catalog: { [catalog] }, commons: { [] }) { update in
            catalogOnly.receive(update)
        }
        try check(catalogOnly.failures.isEmpty && catalogOnly.candidates.map(\.id) == [catalogChoice.id],
                  "An empty Commons reply must leave the catalog portrait selectable")

        let now = Date()
        let original = ArtistEntry(
            id: UUID(), canonicalName: "artist", displayName: "Artist", artworkFileName: "artwork.png",
            artworkData: Data([1]), createdAt: now, updatedAt: now, trackCount: 1, albumCount: 1,
            totalDuration: 0, isOrphaned: false
        )
        try check(original.artworkData == Data([1]) && original.artworkAttribution == nil,
                  "Searching and previewing must leave the original artwork intact")
        let selection = ArtistArtworkSelection(commonsChoice)
        let updated = selection.applying(to: original)
        try check(updated.artworkData == commons.data && updated.artworkFileName?.hasPrefix("wikimedia-") == true
            && updated.artworkFileName?.hasSuffix(".\(commons.fileExtension)") == true
            && updated.artworkAttribution == commons.attribution,
            "The Commons draft must keep the image and attribution together for the sidecar writer")
        try check(selection.applying(to: original).artworkFileName == updated.artworkFileName,
                  "Saving the same selection must keep the filename stable")
        let replaced = ArtistArtworkSelection(catalogChoice).applying(to: updated)
        try check(replaced.artworkFileName == "artwork.png" && replaced.artworkAttribution == nil,
                  "Choosing a catalog portrait must remove the previous Commons credit")
    }

    private static func require<Value>(_ value: Value?) throws -> Value {
        guard let value else { throw RegressionError.failed("Missing expected artwork candidate") }
        return value
    }
}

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
        print("Wikimedia artist artwork regression passed")
    }
}

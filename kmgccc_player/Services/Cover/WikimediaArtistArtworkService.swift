import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated struct WikimediaArtistArtworkAttribution: Codable, Equatable, Sendable {
    let artistID: String
    let filePage: URL
    let author: String
    let credit: String?
    let licenseName: String
    let licenseURL: URL?
}

nonisolated struct WikimediaArtistPortrait: Identifiable, Sendable {
    let artistName: String
    let artistDescription: String?
    let attribution: WikimediaArtistArtworkAttribution
    let data: Data
    let fileExtension: String
    let width: Int
    let height: Int

    var id: String { "\(attribution.artistID):\(attribution.filePage.absoluteString)" }
}

nonisolated struct WikimediaArtistArtworkService: Sendable {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 7
        return URLSession(configuration: configuration)
    }()

    static let shared = Self { url, limit in
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("Muci/1.0 (https://github.com/kains2866/Muci)", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request, delegate: WikimediaRedirectPolicy())
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              (response.expectedContentLength <= 0 || response.expectedContentLength <= limit)
        else { throw URLError(.badServerResponse) }

        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    let download: @Sendable (URL, Int) async throws -> Data

    func search(name: String, alternateName: String = "", language: String) async throws -> [WikimediaArtistPortrait] {
        let deadline = ContinuousClock.now.advanced(by: .seconds(18))
        let matches = try await searchItems(name: name, alternateName: alternateName, language: language)
        guard !matches.isEmpty else { return [] }
        let entities: EntityResponse = try await query(host: "www.wikidata.org", [
            ("action", "wbgetentities"), ("ids", matches.map(\.id).joined(separator: "|")),
            ("props", "claims")
        ])
        let linkedFiles = matches.compactMap { match -> (SearchResponse.Match, String)? in
            let claims = entities.entities[match.id]?.claims?.portraits ?? []
            let eligible = claims.filter { $0.rank == "preferred" || $0.rank == "normal" }
            let filename = eligible.first(where: { $0.rank == "preferred" })?.mainsnak.datavalue?.value
                ?? eligible.first(where: { $0.mainsnak.datavalue != nil })?.mainsnak.datavalue?.value
            guard let filename, !filename.contains("|"), filename.utf8.count <= 255 else { return nil }
            return (match, Self.normalizedFileTitle("File:" + filename))
        }
        guard !linkedFiles.isEmpty else { return [] }

        let files: FileResponse = try await query(host: "commons.wikimedia.org", [
            ("action", "query"), ("titles", linkedFiles.map { $0.1 }.joined(separator: "|")),
            ("prop", "imageinfo"), ("iiprop", "url|extmetadata"), ("iiurlwidth", "960"),
            ("iiextmetadatafilter", "Artist|Attribution|LicenseShortName|LicenseUrl")
        ])
        var portraits: [WikimediaArtistPortrait] = []
        var failedDownload: Error?
        for (match, title) in linkedFiles {
            try Task.checkCancellation()
            guard portraits.count < 4, ContinuousClock.now < deadline else { break }
            guard let file = files.query.pages.first(where: { Self.normalizedFileTitle($0.title) == title })?.imageinfo?.first,
                  let attribution = file.attribution(artistID: match.id),
                  let imageURL = file.thumburl ?? file.url, Self.isPhotoURL(imageURL)
            else { continue }
            do {
                let data = try await download(imageURL, 5_000_000)
                guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceGetCount(image) == 1,
                      let type = CGImageSourceGetType(image),
                      let format = UTType(type as String), [.jpeg, .png].contains(format),
                      let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int,
                      let height = properties[kCGImagePropertyPixelHeight] as? Int,
                      (1...4096).contains(width), (1...4096).contains(height),
                      CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete,
                      CGImageSourceCreateImageAtIndex(image, 0, nil) != nil
                else { continue }
                portraits.append(WikimediaArtistPortrait(
                    artistName: Self.plainText(match.label) ?? match.id,
                    artistDescription: Self.plainText(match.description),
                    attribution: attribution,
                    data: data,
                    fileExtension: format == .jpeg ? "jpg" : "png",
                    width: width,
                    height: height
                ))
            } catch {
                try Task.checkCancellation()
                failedDownload = error
            }
        }
        if portraits.isEmpty, let failedDownload { throw failedDownload }
        return portraits
    }

    func searchItems(name: String, alternateName: String, language: String, exactOnly: Bool = false) async throws -> [SearchResponse.Match] {
        let names = [name, alternateName].map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty && $0.utf8.count <= 480 }
        var matches: [SearchResponse.Match] = []
        var searched = Set<String>()
        for name in names where searched.insert(name.lowercased()).inserted {
            let fallback = language.split(separator: "-").first.map(String.init) ?? "en"
            let primary = Self.searchLanguage(for: name, fallback: fallback)
            let secondary = primary == fallback ? "en" : fallback
            let languages = exactOnly && secondary != primary ? [primary, secondary] : [primary]
            for language in languages {
                let response: SearchResponse = try await query([
                    ("action", "wbsearchentities"), ("search", name), ("language", language),
                    ("uselang", language), ("type", "item"), ("limit", "4")
                ])
                let matching = response.search.prefix(4).filter {
                    Self.isItemID($0.id) && (!exactOnly || $0.matchesName(name))
                }
                for candidate in matching where !matches.contains(where: { $0.id == candidate.id }) {
                    matches.append(candidate)
                }
            }
        }
        return Array(matches.prefix(8))
    }

    func query<Response: Decodable>(host: String = "www.wikidata.org", _ parameters: [(String, String)]) async throws -> Response {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/w/api.php"
        components.queryItems = (parameters + [("format", "json"), ("formatversion", "2")])
            .map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = components.url else { throw URLError(.badURL) }
        let data = try await download(url, 2_000_000)
        return try JSONDecoder().decode(Response.self, from: data)
    }

    static func isItemID(_ value: String) -> Bool {
        value.range(of: #"^Q[1-9][0-9]{0,11}$"#, options: .regularExpression) != nil
    }

    private static func normalizedFileTitle(_ value: String) -> String {
        value.replacingOccurrences(of: "_", with: " ").precomposedStringWithCanonicalMapping
    }

    fileprivate static func isPhotoURL(_ url: URL) -> Bool {
        verifiedURL(url, host: "upload.wikimedia.org", pathPrefix: "/wikipedia/commons/")
            || verifiedURL(url, host: "thumb.wikimedia.org", pathPrefix: "/wikipedia/commons/thumb/")
    }

    fileprivate static func verifiedURL(_ url: URL, host: String, pathPrefix: String) -> Bool {
        url.scheme == "https" && url.host == host && url.user == nil && url.password == nil
            && url.port == nil && url.path.hasPrefix(pathPrefix)
    }

    private static func searchLanguage(for name: String, fallback: String) -> String {
        if name.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) }) { return "ja" }
        if name.unicodeScalars.contains(where: { (0xAC00...0xD7AF).contains($0.value) }) { return "ko" }
        if name.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) { return "ar" }
        if name.unicodeScalars.contains(where: { (0x3400...0x9FFF).contains($0.value) }) {
            return fallback == "ja" ? "ja" : "zh"
        }
        return "en"
    }

    private static func plainText(_ value: String?) -> String? {
        guard let value, value.count <= 8_000 else { return nil }
        let withoutTags = value
            .replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
        let entityPattern = /&(#x[0-9a-fA-F]+|#[0-9]+|amp|lt|gt|quot|apos|nbsp);/
        let entities: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
        let decoded = withoutTags.replacing(entityPattern) { match in
            let name = String(match.1)
            if let known = entities[name] { return known }
            let isHex = name.hasPrefix("#x")
            if let code = UInt32(name.dropFirst(isHex ? 2 : 1), radix: isHex ? 16 : 10),
               let scalar = Unicode.Scalar(code), !CharacterSet.controlCharacters.contains(scalar) {
                return String(scalar)
            }
            return String(match.0)
        }
        let cleaned = decoded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return cleaned.isEmpty ? nil : cleaned
    }

    struct SearchResponse: Decodable {
        struct Match: Decodable {
            struct MatchedText: Decodable {
                let text: String
            }
            let id: String
            let label: String?
            let description: String?
            let match: MatchedText?

            func matchesName(_ name: String) -> Bool {
                [label, match?.text].compactMap { $0 }.contains {
                    $0.compare(name, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
                }
            }
        }
        let search: [Match]
    }

    private struct EntityResponse: Decodable {
        struct Entity: Decodable {
            struct Claims: Decodable {
                struct Claim: Decodable {
                    struct Snak: Decodable {
                        struct DataValue: Decodable {
                            let value: String
                        }
                        let datavalue: DataValue?
                    }
                    let rank: String
                    let mainsnak: Snak
                }
                let portraits: [Claim]?
                private enum CodingKeys: String, CodingKey {
                    case portraits = "P18"
                }
            }
            let claims: Claims?
        }
        let entities: [String: Entity]
    }

    private struct FileResponse: Decodable {
        struct Query: Decodable {
            struct Page: Decodable {
                struct ImageInfo: Decodable {
                    struct Metadata: Decodable {
                        let value: String?
                    }
                    let descriptionurl: URL?
                    let thumburl: URL?
                    let url: URL?
                    let extmetadata: [String: Metadata]?

                    func attribution(artistID: String) -> WikimediaArtistArtworkAttribution? {
                        guard let page = descriptionurl,
                              verifiedURL(page, host: "commons.wikimedia.org", pathPrefix: "/wiki/File:"),
                              let author = plainText(extmetadata?["Artist"]?.value),
                              let license = plainText(extmetadata?["LicenseShortName"]?.value)
                        else { return nil }
                        let licenseURL = extmetadata?["LicenseUrl"]?.value.flatMap { URL(string: $0) }
                        let isCreativeCommons = licenseURL.map {
                            verifiedURL($0, host: "creativecommons.org", pathPrefix: "/licenses/by/")
                                || verifiedURL($0, host: "creativecommons.org", pathPrefix: "/licenses/by-sa/")
                                || verifiedURL($0, host: "creativecommons.org", pathPrefix: "/publicdomain/zero/")
                        } ?? false
                        guard isCreativeCommons || license == "Public domain" else { return nil }
                        return WikimediaArtistArtworkAttribution(
                            artistID: artistID,
                            filePage: page,
                            author: author,
                            credit: plainText(extmetadata?["Attribution"]?.value),
                            licenseName: license,
                            licenseURL: isCreativeCommons ? licenseURL : nil
                        )
                    }
                }
                let title: String
                let imageinfo: [ImageInfo]?
            }
            let pages: [Page]
        }
        let query: Query
    }
}

private nonisolated final class WikimediaRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let original = task.originalRequest?.url, let host = original.host,
              let destination = request.url else {
            completionHandler(nil)
            return
        }
        let allowed = WikimediaArtistArtworkService.isPhotoURL(original)
            ? WikimediaArtistArtworkService.isPhotoURL(destination)
            : WikimediaArtistArtworkService.verifiedURL(destination, host: host, pathPrefix: "/w/api.php")
        completionHandler(allowed ? request : nil)
    }
}

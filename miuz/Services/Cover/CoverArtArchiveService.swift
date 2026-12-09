//
//  CoverArtArchiveService.swift
//  miuz
//
//  Free, keyless Cover Art Archive lookup backed by MusicBrainz release IDs.
//

import Foundation

nonisolated enum CoverArtArchiveService {
    private static let userAgent = "miuz/1.0 (https://github.com/kains2866/Muci)"
    private static let maxImageBytes = 12_000_000

    static func frontCoverURL(releaseMBID: String, size: Int = 500) -> URL? {
        let trimmed = releaseMBID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UUID(uuidString: trimmed) != nil else { return nil }
        let suffix = size > 0 ? "front-\(size)" : "front"
        return URL(string: "https://coverartarchive.org/release/\(trimmed.lowercased())/\(suffix)")
    }

    static func releaseSearchURL(artist: String, album: String) -> URL? {
        let cleanAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAlbum.isEmpty else { return nil }
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)

        func quoted(_ value: String) -> String {
            "\"\(value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
        }

        var terms = ["release:\(quoted(cleanAlbum))"]
        if !cleanArtist.isEmpty, !LibraryNormalization.isUnknownArtist(cleanArtist) {
            terms.append("artist:\(quoted(cleanArtist))")
        }
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/")
        components?.queryItems = [
            URLQueryItem(name: "query", value: terms.joined(separator: " AND ")),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        return components?.url
    }

    struct ReleaseSearchMatch: Sendable, Equatable {
        let releaseMBID: String
        let title: String
        let artist: String?
        let score: Int
        let isCompilation: Bool
    }

    static func parseBestRelease(from data: Data) -> ReleaseSearchMatch? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let releases = root["releases"] as? [[String: Any]] else {
            return nil
        }

        let matches: [ReleaseSearchMatch] = releases.compactMap { item in
            guard let id = item["id"] as? String, UUID(uuidString: id) != nil,
                  let title = item["title"] as? String, !title.isEmpty else {
                return nil
            }
            let score = (item["score"] as? Int) ?? Int((item["score"] as? String) ?? "0") ?? 0
            guard score >= 80 else { return nil }
            let releaseGroup = item["release-group"] as? [String: Any]
            let secondary = (releaseGroup?["secondary-types"] as? [String] ?? []).map { $0.lowercased() }
            let isCompilation = secondary.contains("compilation") || secondary.contains("soundtrack")
            let credits = item["artist-credit"] as? [[String: Any]] ?? []
            let artistName = credits.compactMap { $0["name"] as? String }.joined(separator: ", ")
            return ReleaseSearchMatch(
                releaseMBID: id.lowercased(),
                title: title,
                artist: artistName.isEmpty ? nil : artistName,
                score: score,
                isCompilation: isCompilation
            )
        }

        return matches.sorted { lhs, rhs in
            if lhs.isCompilation != rhs.isCompilation { return !lhs.isCompilation }
            return lhs.score > rhs.score
        }.first
    }

    static func searchCoverCandidate(
        artist: String,
        album: String,
        session: URLSession = .shared
    ) async throws -> CoverCandidate? {
        guard let searchURL = releaseSearchURL(artist: artist, album: album) else { return nil }
        var searchRequest = URLRequest(url: searchURL)
        searchRequest.timeoutInterval = 8
        searchRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        searchRequest.setValue("application/json", forHTTPHeaderField: "Accept")

        let (searchData, searchResponse) = try await session.data(for: searchRequest)
        guard let http = searchResponse as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let match = parseBestRelease(from: searchData),
              let coverURL = frontCoverURL(releaseMBID: match.releaseMBID, size: 500) else {
            return nil
        }

        var imageRequest = URLRequest(url: coverURL)
        imageRequest.timeoutInterval = 8
        imageRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (imageData, imageResponse) = try await session.data(for: imageRequest)
        guard let imageHTTP = imageResponse as? HTTPURLResponse,
              (200..<300).contains(imageHTTP.statusCode),
              !imageData.isEmpty,
              imageData.count <= maxImageBytes else {
            return nil
        }

        let candidate = CoverCandidate(
            imageData: imageData,
            source: .coverArtArchive,
            sourceItemId: match.releaseMBID,
            confidence: min(0.92, Double(match.score) / 100.0),
            matchedArtist: match.artist,
            matchedAlbum: match.title,
            imageURL: coverURL.absoluteString
        )
        return candidate.resolution > 0 ? candidate : nil
    }
}

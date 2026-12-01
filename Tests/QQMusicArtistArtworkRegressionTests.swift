import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

@main
nonisolated struct QQMusicArtistArtworkRegressionTests {
    private static let original = "https://y.gtimg.cn/music/photo_new/T001R150x150M000002J4UUk29y8BY.jpg?sig=a%2Fb&sig=c+d"
    private static let upgraded = "https://y.gtimg.cn/music/photo_new/T001R800x800M000002J4UUk29y8BY.jpg?sig=a%2Fb&sig=c+d"
    private static let artist = "Test Singer"

    static func main() async {
        do {
            try await run()
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func run() async throws {
        let small = try image(size: 150)
        let large = try image(size: 800)
        try await withSearch(
            original, fromCache: false, metadataDelay: .seconds(8),
            responses: [upgraded: .pending, original: .delayedImage(small, 3.2)]
        ) { service in
            let coordinator = ArtistArtworkProviderCoordinator(qqMusicCoverService: service)
            do {
                let candidates = try await coordinator.searchCandidates(artist: artist, limit: 1)
                try expect(candidates.first?.imageData == small, "The stalled upgrade must leave the uncached original enough time to finish")
                try expect(ArtworkStub.requests.sorted() == [original, upgraded], "Both portrait sizes must be attempted")
            } catch let error as CoverLookupTimeoutError {
                throw TestFailure(message: "The coordinator timed out before serving the 3.2-second original: \(error.localizedDescription)")
            }
        }
        print("PASS: coordinator returns a 3.2-second original during a stalled upgrade after 8-second metadata lookup")

        try await withSearch(
            original, fromCache: false, metadataDelay: .seconds(12),
            responses: [upgraded: .pending, original: .delayedImage(small, 1.3)]
        ) { service in
            let coordinator = ArtistArtworkProviderCoordinator(qqMusicCoverService: service)
            do {
                let candidates = try await coordinator.searchCandidates(artist: artist, limit: 1)
                try expect(candidates.first?.imageData == small, "The coordinator must return the slow, uncached original")
                try expect(ArtworkStub.requests == [original], "Skip the optional upgrade when too little time remains")
            } catch let error as CoverLookupTimeoutError {
                throw TestFailure(message: "The coordinator timed out before serving the uncached original: \(error.localizedDescription)")
            }
        }
        print("PASS: coordinator returns a 1.3-second uncached original after 12-second metadata lookup")

        try await withSearch(original, cachedImage: small, responses: [upgraded: .image(large)]) { service in
            let candidate = try await service.searchArtistArtworkCandidates(artist: artist, limit: 1).first
            try expect(candidate?.width == 800 && candidate?.imageURL == upgraded, "Cached 150px URL and bytes must prefer the 800px result")
            try expect(ArtworkStub.requests == [upgraded], "Only the rewritten URL should be requested")
            let cached = try await service.searchArtistArtworkCandidates(artist: artist, limit: 1).first
            try expect(cached?.imageData == large && ArtworkStub.requests == [upgraded], "800px bytes should be cached separately")
        }
        print("PASS: upgrade from cached metadata and image")

        try await withSearch(original, fromCache: false, responses: [
            upgraded: .delayedImage(large, 0.15), original: .image(small),
        ]) { service in
            let candidate = try await service.searchArtistArtworkCandidates(artist: artist, limit: 1).first
            try expect(candidate?.imageURL == upgraded, "Prefer a valid upgrade even when the original finishes first")
            try expect(ArtworkStub.requests.sorted() == [original, upgraded], "A fresh helper URL should start both requests")
        }
        print("PASS: prefer a valid upgrade over an already available original")

        let failedUpgrades: [(String, ArtworkStub.Response)] = [
            ("HTTP failure", .failure(404)),
            ("network failure", .networkError(.networkConnectionLost)),
            ("upgrade request cancelled", .networkError(.cancelled)),
            ("invalid image", .image(Data("not an image".utf8))),
            ("truncated image", .image(Data(large.prefix(large.count / 2)))),
            ("undersized image", .image(small)),
        ]
        for (name, response) in failedUpgrades {
            try await withSearch(original, responses: [upgraded: response, original: .image(small)]) { service in
                let candidate = try await service.searchArtistArtworkCandidates(artist: artist, limit: 1).first
                try expect(candidate?.width == 150 && candidate?.imageURL == original, "\(name) must fall back to the original image")
                try expect(ArtworkStub.requests.sorted() == [original, upgraded], "\(name) must still request the original")
            }
        }
        print("PASS: fallback after HTTP and network failures, invalid and truncated images, and undersized image")

        try await withSearch(original, cachedImage: small, responses: [upgraded: .pending]) { service in
            let candidate = try await service.searchArtistArtworkCandidates(artist: artist, limit: 1).first
            try expect(candidate?.imageData == small && candidate?.imageURL == original, "A stalled upgrade must fall back to cached original bytes")
            try expect(ArtworkStub.requests == [upgraded], "The cached original should need no network request")
        }
        print("PASS: timeout falls back to cached original")

        try await withSearch(original, cachedImage: Data(small.prefix(small.count / 2)), responses: [
            upgraded: .failure(404), original: .image(small),
        ]) { service in
            let candidate = try await service.searchArtistArtworkCandidates(artist: artist, limit: 1).first
            try expect(candidate?.imageData == small, "A truncated cached fallback must be downloaded again")
            try expect(ArtworkStub.requests.sorted() == [original, upgraded], "The incomplete cache entry must be bypassed")
        }
        print("PASS: truncated fallback cache entry is replaced")

        for url in [original, upgraded] {
            try await withSearch(url, singerMid: "AnotherSinger", responses: [original: .image(small), upgraded: .image(large)]) { service in
                do {
                    _ = try await service.searchArtistArtworkCandidates(artist: artist, limit: 1)
                    throw TestFailure(message: "A QQ portrait with a mismatched singer MID was accepted")
                } catch QQMusicCoverError.noResults {
                    try expect(ArtworkStub.requests.isEmpty, "Neither size should be requested when the singer MID disagrees")
                }
            }
        }
        print("PASS: mismatched singer MID is rejected for both portrait sizes")

        for target in [
            "https://other.example.test/music/photo_new/T001R800x800M000002J4UUk29y8BY.jpg",
            "https://y.gtimg.cn/music/photo_new/T001R800x800M000AnotherSinger.jpg",
        ] {
            try await withSearch(original, responses: [
                upgraded: .redirect(target), original: .image(small), target: .image(large),
            ]) { service in
                let candidate = try await service.searchArtistArtworkCandidates(artist: artist, limit: 1).first
                try expect(candidate?.imageData == small, "An unsafe upgrade redirect must fall back to the original")
                try expect(ArtworkStub.requests.sorted() == [original, upgraded], "The redirect target must not be requested")
            }
        }
        print("PASS: upgrade redirects cannot change origin or singer")

        let unaffected = [
            "https://y.gtimg.cn.example.test/music/photo_new/T001R150x150M000artist.jpg",
            "https://y.gtimg.cn:8443/music/photo_new/T001R150x150M000artist.jpg",
            "https://y.gtimg.cn@other.example.test/music/photo_new/T001R150x150M000artist.jpg",
            "https://y.gtimg.cn/other/T001R150x150M000artist.jpg",
            "https://y.gtimg.cn/music/photo_new/T002R150x150M000artist.jpg",
            "https://y.gtimg.cn/music/photo_new/T001R150x150M000artist.jpg/extra",
            upgraded,
        ]
        for url in unaffected {
            try await withSearch(url, responses: [url: .image(small)]) { service in
                let candidate = try await service.searchArtistArtworkCandidates(artist: artist, limit: 1).first
                try expect(candidate?.imageURL == url && ArtworkStub.requests == [url], "Do not rewrite \(url)")
            }
        }
        print("PASS: host, path, suffix, and existing-size restrictions")

        try await withSearch(original, responses: [upgraded: .pending, original: .pending]) { service in
            let lookup = Task { try await service.searchArtistArtworkCandidates(artist: artist, limit: 1) }
            for _ in 0..<100 where ArtworkStub.requests.count < 2 {
                try await Task.sleep(for: .milliseconds(10))
            }
            lookup.cancel()
            do {
                _ = try await lookup.value
                throw TestFailure(message: "Expected a cancelled lookup")
            } catch is CancellationError {
                try expect(ArtworkStub.requests.sorted() == [original, upgraded], "Both downloads must be active before cancellation")
                for _ in 0..<100 where ArtworkStub.stops.count < 2 {
                    try await Task.sleep(for: .milliseconds(10))
                }
                try expect(ArtworkStub.stops.sorted() == [original, upgraded], "Caller cancellation must stop both downloads")
            }
        }
        print("PASS: caller cancellation stops both portrait downloads")
    }

    private static func withSearch(
        _ url: String,
        fromCache: Bool = true,
        metadataDelay: Duration = .zero,
        singerMid: String? = "002J4UUk29y8BY",
        cachedImage: Data? = nil,
        responses: [String: ArtworkStub.Response],
        perform: (QQMusicCoverService) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = QQMusicArtworkCandidate(
            source: "qqmusic", artistName: artist, singerMid: singerMid, imageURL: url
        )
        if fromCache {
            let metadata = root.appendingPathComponent("Metadata")
            try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
            let payload = try JSONEncoder().encode(MetadataFixture(fetchedAt: Date(), candidates: [fixture]))
            let key = "artist||\(ExternalPlaybackTextNormalizer.normalizedKey(artist))|||1"
            try payload.write(to: metadata.appendingPathComponent("\(hash(key)).json"))
        }
        if let cachedImage {
            let images = root.appendingPathComponent("Images")
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
            try cachedImage.write(to: images.appendingPathComponent("\(hash(url)).img"))
        }

        ArtworkStub.setResponses(responses)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ArtworkStub.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let helper = QQMusicHelperProcess(artistFixture: fromCache ? [] : [fixture], metadataDelay: metadataDelay)
        try await perform(QQMusicCoverService(helper: helper, session: session, cacheRootURL: root))
    }

    private static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func image(size: Int) throws -> Data {
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw TestFailure(message: "Could not allocate image fixture") }
        context.setFillColor(red: 0.5, green: 0.2, blue: 0.8, alpha: 1)
        context.fill(bounds)
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw TestFailure(message: "Could not create image fixture") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw TestFailure(message: "Could not encode image fixture")
        }
        return data as Data
    }

    private struct TestFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct MetadataFixture: Encodable {
        let fetchedAt: Date
        let candidates: [QQMusicArtworkCandidate]
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw TestFailure(message: message) }
    }
}

private nonisolated final class ArtworkStub: URLProtocol, @unchecked Sendable {
    enum Response: Sendable {
        case image(Data)
        case delayedImage(Data, TimeInterval)
        case failure(Int)
        case networkError(URLError.Code)
        case redirect(String)
        case pending
    }

    private struct State: Sendable {
        let responses: [String: Response]
        var requests: [String] = []
        var stops: [String] = []
    }

    private static let state = Mutex(State(responses: [:]))
    private let stopped = Mutex(false)
    static var requests: [String] { state.withLock { $0.requests } }
    static var stops: [String] { state.withLock { $0.stops } }

    static func setResponses(_ responses: [String: Response]) {
        state.withLock { $0 = State(responses: responses) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = Self.state.withLock {
            $0.requests.append(url.absoluteString)
            return $0.responses[url.absoluteString] ?? .failure(500)
        }
        switch response {
        case .image(let image):
            sendResponse(url: url, statusCode: 200, data: image)
        case .delayedImage(let image, let delay):
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !stopped.withLock({ $0 }) else { return }
                sendResponse(url: url, statusCode: 200, data: image)
            }
        case .failure(let failure):
            sendResponse(url: url, statusCode: failure, data: Data())
        case .networkError(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        case .redirect(let target):
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target]
            )!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
            return
        case .pending:
            return
        }
    }

    private func sendResponse(url: URL, statusCode: Int, data: Data) {
        let http = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
        if let url = request.url {
            Self.state.withLock { $0.stops.append(url.absoluteString) }
        }
    }
}

actor QQMusicHelperProcess {
    static let shared = QQMusicHelperProcess()
    private let artistFixture: [QQMusicArtworkCandidate]
    private let metadataDelay: Duration

    init(artistFixture: [QQMusicArtworkCandidate] = [], metadataDelay: Duration = .zero) {
        self.artistFixture = artistFixture
        self.metadataDelay = metadataDelay
    }

    func searchArtistArtwork(name: String, limit: Int) async throws -> [QQMusicArtworkCandidate] {
        guard !artistFixture.isEmpty else { throw URLError(.resourceUnavailable) }
        if metadataDelay > .zero { try await Task.sleep(for: metadataDelay) }
        return artistFixture
    }

    func searchTrackArtwork(title: String, artist: String, album: String, duration: Int?, limit: Int) throws -> [QQMusicArtworkCandidate] {
        throw URLError(.resourceUnavailable)
    }

    func searchAlbumArtwork(album: String, artist: String, limit: Int) throws -> [QQMusicArtworkCandidate] {
        throw URLError(.resourceUnavailable)
    }
}

nonisolated enum Log {
    enum Category { case `import`, perf, library }

    static func info(_ message: String, category: Category) {}
    static func warning(_ message: String, category: Category) {}
    static func debug(_ message: String, category: Category) {}
    static func error(_ message: String, category: Category) {}
}

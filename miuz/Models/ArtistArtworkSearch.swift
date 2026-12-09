import Foundation

nonisolated enum ArtistArtworkCandidate: Identifiable, Sendable {
    case catalog(CoverCandidate)
    case commons(WikimediaArtistPortrait)

    var id: String {
        switch self {
        case .catalog(let candidate): "catalog:\(candidate.id)"
        case .commons(let portrait): "commons:\(portrait.id)"
        }
    }

    var data: Data {
        switch self {
        case .catalog(let candidate): candidate.imageData
        case .commons(let portrait): portrait.data
        }
    }

    var width: Int {
        switch self {
        case .catalog(let candidate): candidate.width
        case .commons(let portrait): portrait.width
        }
    }

    var height: Int {
        switch self {
        case .catalog(let candidate): candidate.height
        case .commons(let portrait): portrait.height
        }
    }

    var attribution: WikimediaArtistArtworkAttribution? {
        if case .commons(let portrait) = self { return portrait.attribution }
        return nil
    }
}

nonisolated struct ArtistArtworkSelection {
    let candidate: ArtistArtworkCandidate
    let fileName: String

    init(_ candidate: ArtistArtworkCandidate) {
        self.candidate = candidate
        switch candidate {
        case .catalog: fileName = "artwork.png"
        case .commons(let portrait): fileName = "wikimedia-\(UUID().uuidString).\(portrait.fileExtension)"
        }
    }

    @MainActor
    func applying(to draft: ArtistEntry) -> ArtistEntry {
        var updated = draft
        updated.artworkFileName = fileName
        updated.artworkFileURL = nil
        updated.artworkData = candidate.data
        updated.artworkAttribution = candidate.attribution
        return updated
    }
}

nonisolated struct ArtistArtworkSearch {
    enum Source: Hashable, CaseIterable, Sendable {
        case catalog
        case commons
    }

    struct Update: Sendable {
        let source: Source
        let candidates: [ArtistArtworkCandidate]?
    }

    private var replies: [Source: Update] = [:]

    var isLoading: Bool { replies.count < Source.allCases.count }
    var failures: Set<Source> { Set(replies.values.filter { $0.candidates == nil }.map(\.source)) }
    var candidates: [ArtistArtworkCandidate] {
        Source.allCases.flatMap { replies[$0]?.candidates ?? [] }
    }
    var showsResults: Bool { !isLoading || !candidates.isEmpty || !failures.isEmpty }

    mutating func receive(_ update: Update) { replies[update.source] = update }

    @MainActor
    static func find(
        catalog: @escaping @Sendable () async throws -> [CoverCandidate],
        commons: @escaping @Sendable () async throws -> [WikimediaArtistPortrait],
        receive: (Update) -> Void
    ) async {
        await withTaskGroup(of: Update.self) { group in
            group.addTask {
                await lookup(.catalog) { try await catalog().map(ArtistArtworkCandidate.catalog) }
            }
            group.addTask {
                await lookup(.commons) { try await commons().map(ArtistArtworkCandidate.commons) }
            }
            for await update in group {
                guard !Task.isCancelled else { return }
                receive(update)
            }
        }
    }

    private static func lookup(
        _ source: Source, _ fetch: @Sendable () async throws -> [ArtistArtworkCandidate]
    ) async -> Update {
        Update(source: source, candidates: try? await fetch())
    }
}

import Foundation

nonisolated struct LibraryCompletionOptions: Equatable, Sendable {
    var fillMetadata = true
    var fillLyrics = true
    var fillMotionArtwork = true

    var hasSelection: Bool { fillMetadata || fillLyrics || fillMotionArtwork }

    var requestedParts: Set<ImportEnrichmentPart> {
        var parts = fillMetadata ? ImportEnrichmentPart.metadataParts : []
        if fillLyrics { parts.insert(.lyrics) }
        if fillMotionArtwork { parts.insert(.motionArtwork) }
        return parts
    }

    var selectedTrackParts: Set<ImportEnrichmentPart> {
        requestedParts.intersection([.cover, .trackMetadata, .lyrics])
    }
}

nonisolated struct SelectedTrackCompletionSnapshot: Identifiable, Equatable, Sendable {
    let id: UUID
    let totalCount: Int
    let completedCount: Int
    let isRunning: Bool
    let isCancelled: Bool
    private let findings: [UUID: [ImportEnrichmentPart: SelectedCompletionPartResult]]

    init(
        id: UUID, totalCount: Int, completedCount: Int = 0, isRunning: Bool = true,
        isCancelled: Bool = false, findings: [UUID: [ImportEnrichmentPart: SelectedCompletionPartResult]] = [:]
    ) {
        self.id = id
        self.totalCount = totalCount
        self.completedCount = completedCount
        self.isRunning = isRunning
        self.isCancelled = isCancelled
        self.findings = findings
    }

    var unmatched: [UUID: Set<ImportEnrichmentPart>] { parts(with: .unmatched) }
    var ambiguous: [UUID: Set<ImportEnrichmentPart>] { parts(with: .ambiguous) }
    var failed: [UUID: Set<ImportEnrichmentPart>] { parts(with: .failed) }
    var unresolvedTrackIDs: Set<UUID> { Set(unmatched.keys).union(ambiguous.keys).union(failed.keys) }

    private func parts(with result: SelectedCompletionPartResult) -> [UUID: Set<ImportEnrichmentPart>] {
        findings.compactMapValues { parts in
            let matching = Set(parts.compactMap { $0.value == result ? $0.key : nil })
            return matching.isEmpty ? nil : matching
        }
    }
}

nonisolated enum SelectedCompletionPartResult: Equatable, Sendable {
    case completed, skipped, unmatched, ambiguous, failed
}

nonisolated struct SelectedCompletionMatchCandidate {
    enum Decision: Equatable {
        case match(Int), ambiguous, unmatched
    }

    let recording: String
    let score: Double

    static func choose(_ candidates: [Self], minimumScore: Double) -> Decision {
        let sorted = candidates.indices.sorted {
            let left = candidates[$0].score
            let right = candidates[$1].score
            return left == right ? $0 < $1 : left > right
        }
        guard let bestIndex = sorted.first else { return .unmatched }
        let best = candidates[bestIndex]
        guard best.score >= minimumScore else { return .ambiguous }
        let hasCloseCompetitor = sorted.dropFirst().contains { index in
            let other = candidates[index]
            return other.recording != best.recording && other.score >= minimumScore
                && best.score - other.score <= 5
        }
        return hasCloseCompetitor ? .ambiguous : .match(bestIndex)
    }
}

nonisolated enum ImportEnrichmentPart: String, Sendable, Hashable, CaseIterable {
    case lyrics
    case cover
    case trackMetadata
    case artistMetadata
    case albumMetadata
    case artistArtwork
    case albumArtwork
    case motionArtwork

    static let metadataParts: Set<Self> = [
        .cover, .trackMetadata, .artistMetadata, .albumMetadata, .artistArtwork, .albumArtwork
    ]
    static let importParts = metadataParts.union([.lyrics])

    var label: String {
        switch self {
        case .lyrics: return "歌词"
        case .cover: return "封面"
        case .trackMetadata: return "歌曲信息"
        case .artistMetadata: return "歌手信息"
        case .albumMetadata: return "专辑信息"
        case .artistArtwork: return "歌手封面"
        case .albumArtwork: return "专辑封面"
        case .motionArtwork: return "动态封面"
        }
    }
}

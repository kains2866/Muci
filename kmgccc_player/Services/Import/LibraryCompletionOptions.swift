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

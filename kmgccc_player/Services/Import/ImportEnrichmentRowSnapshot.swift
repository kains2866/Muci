import Foundation

nonisolated enum ImportEnrichmentPartState: String, Sendable {
    case pending
    case running
    case flushPending
    case completed
    case failed
    case noResults
    case skipped

    var isOutstanding: Bool {
        self == .pending || self == .running || self == .flushPending
    }

    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .noResults, .skipped:
            return true
        case .pending, .running, .flushPending:
            return false
        }
    }

    var countsAsFailure: Bool {
        self == .failed || self == .noResults
    }
}

nonisolated struct ImportEnrichmentItemState: Sendable {
    let trackID: UUID
    var title: String
    var artist: String
    var album: String
    var includesMetadataFailures = false
    var persistsImportParts = false
    var libraryCompletionParts: Set<ImportEnrichmentPart> = []
    private var partStates: [ImportEnrichmentPart: ImportEnrichmentPartState] = [:]
    private var partAttempts: [ImportEnrichmentPart: Int] = [:]

    init(
        trackID: UUID,
        title: String,
        artist: String,
        album: String,
        partStates: [ImportEnrichmentPart: ImportEnrichmentPartState] = [:],
        partAttempts: [ImportEnrichmentPart: Int] = [:]
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.partStates = partStates
        self.partAttempts = partAttempts
    }

    func state(for part: ImportEnrichmentPart) -> ImportEnrichmentPartState {
        partStates[part] ?? .skipped
    }

    mutating func setState(_ state: ImportEnrichmentPartState, for part: ImportEnrichmentPart) {
        partStates[part] = state
    }

    func hasRecordedState(for part: ImportEnrichmentPart) -> Bool {
        partStates[part] != nil
    }

    func attempts(for part: ImportEnrichmentPart) -> Int {
        partAttempts[part] ?? 0
    }

    mutating func incrementAttempts(for part: ImportEnrichmentPart) {
        partAttempts[part, default: 0] += 1
    }

    var hasOutstandingWork: Bool {
        partStates.values.contains(where: \.isOutstanding)
    }

    var isTerminal: Bool {
        partStates.values.allSatisfy(\.isTerminal)
    }

    /// Only the two primary parts — lyrics and cover — decide whether a
    /// track counts as failed. Metadata/artist/album lookups are
    /// best-effort bonuses and never flip the row to failed.
    var hasTerminalFailure: Bool {
        !failedParts.isEmpty
    }

    var failedParts: [ImportEnrichmentPart] {
        let parts: [ImportEnrichmentPart] = includesMetadataFailures
            ? ImportEnrichmentPart.allCases : [.lyrics, .cover, .motionArtwork]
        return parts.filter { state(for: $0).countsAsFailure }
    }

    var ledgerParts: [String: String] {
        guard persistsImportParts else { return [:] }
        return Dictionary(uniqueKeysWithValues: ImportEnrichmentPart.importParts.map { part in
            (part.rawValue, state(for: part).rawValue)
        })
    }

    var flushPendingPartCount: Int {
        partStates.values.filter { $0 == .flushPending }.count
    }

    // Legacy accessors for backward compatibility in existing code
    var lyricsState: ImportEnrichmentPartState {
        get { state(for: .lyrics) }
        set { setState(newValue, for: .lyrics) }
    }
    var coverState: ImportEnrichmentPartState {
        get { state(for: .cover) }
        set { setState(newValue, for: .cover) }
    }
    var lyricAttempts: Int {
        get { attempts(for: .lyrics) }
        set { partAttempts[.lyrics] = newValue }
    }
    var coverAttempts: Int {
        get { attempts(for: .cover) }
        set { partAttempts[.cover] = newValue }
    }
}

/// Row-level status for the click-through enrichment status dialog.
nonisolated enum ImportEnrichmentRowStatus: String, Sendable {
    case waiting
    case running
    case flushPending
    case completed
    case failed

    var title: String {
        switch self {
        case .waiting: return "等待中"
        case .running: return "补全中"
        case .flushPending: return "待提交"
        case .completed: return "已完成"
        case .failed: return "失败"
        }
    }
}

/// Per-track snapshot consumed by the enrichment status dialog. Published
/// alongside `progress` so the dialog can observe live updates.
nonisolated struct ImportEnrichmentRowSnapshot: Identifiable, Sendable, Equatable {
    let id: UUID
    let title: String
    let artist: String
    let status: ImportEnrichmentRowStatus
    /// Parts currently being fetched, e.g. ["歌词", "封面"].
    let activePartLabels: [String]
    /// Labels of parts that failed or found no results, e.g. ["歌词", "封面"].
    let failedPartLabels: [String]

    init(state: ImportEnrichmentItemState) {
        let parts = ImportEnrichmentPart.allCases
        if parts.contains(where: { state.state(for: $0) == .running }) {
            status = .running
        } else if parts.contains(where: { state.state(for: $0) == .flushPending }) {
            status = .flushPending
        } else if parts.contains(where: { state.state(for: $0) == .pending }) {
            status = .waiting
        } else if state.hasTerminalFailure {
            status = .failed
        } else {
            status = .completed
        }
        id = state.trackID
        title = state.title
        artist = state.artist
        failedPartLabels = state.failedParts.map(\.label)
        activePartLabels = parts
            .filter { state.state(for: $0) == .running }
            .map(\.label)
    }
}

nonisolated struct ImportEnrichmentRowSnapshotBuilder {
    private struct Order {
        let locale: Locale
        let sourceKeys: [(id: UUID, title: String)]
        let sortedIndices: [Int]

        func matches(_ values: [ImportEnrichmentItemState], locale: Locale) -> Bool {
            self.locale == locale && sourceKeys.count == values.count
                && zip(sourceKeys, values).allSatisfy { key, state in
                    key.id == state.trackID && key.title.utf8.elementsEqual(state.title.utf8)
                }
        }
    }

    private var order: Order?

    mutating func rows(
        for values: [ImportEnrichmentItemState],
        locale: Locale = .current,
        areTitlesInIncreasingOrder: (String, String) -> Bool = {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    ) -> [ImportEnrichmentRowSnapshot] {
        guard !values.isEmpty else {
            reset()
            return []
        }
        if let order, order.matches(values, locale: locale) {
            return order.sortedIndices.map { ImportEnrichmentRowSnapshot(state: values[$0]) }
        }

        let sourceKeys = values.map { (id: $0.trackID, title: $0.title) }
        let sortedIndices = values.indices.sorted { lhs, rhs in
            areTitlesInIncreasingOrder(sourceKeys[lhs].title, sourceKeys[rhs].title)
        }
        order = Order(locale: locale, sourceKeys: sourceKeys, sortedIndices: sortedIndices)
        return sortedIndices.map { ImportEnrichmentRowSnapshot(state: values[$0]) }
    }

    mutating func reset() {
        order = nil
    }
}

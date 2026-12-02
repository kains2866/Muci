//
//  ImportEnrichmentService.swift
//  myPlayer2
//
//  kmgccc_player - Import enrichment queue coordination
//

import AVFoundation
import AppKit
import Combine
import CoreServices
import Foundation
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum ImportEnrichmentMode: Sendable {
    case immediate
    case deferred
    case skipped

    var defersEnrichment: Bool {
        self == .deferred
    }

    var skipsEnrichment: Bool {
        self == .skipped
    }
}

nonisolated enum ImportLyricsLookupOutcome: Sendable {
    case completed(String)
    case noResults
    case failed(String)
}

nonisolated enum ImportCoverLookupOutcome: Sendable {
    case completed(Data)
    case noResults
    case failed(String)
}

nonisolated private enum ImportEnrichmentPartState: String, Sendable {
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

nonisolated private struct ImportEnrichmentPartRequest: Sendable, Hashable {
    let trackID: UUID
    let part: ImportEnrichmentPart
    var selectedCompletionID: UUID? = nil
}

nonisolated private struct ImportEnrichmentItemState: Sendable {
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

nonisolated struct ImportEnrichmentProgressSnapshot: Sendable, Equatable {
    let totalEnqueued: Int
    let completedCount: Int
    let failedCount: Int
    let pendingLyricsCount: Int
    let pendingCoverCount: Int
    let pendingTrackMetadataCount: Int
    let pendingArtistMetadataCount: Int
    let pendingAlbumMetadataCount: Int
    let pendingArtistArtworkCount: Int
    let pendingAlbumArtworkCount: Int
    let pendingMotionArtworkCount: Int
    let runningCount: Int
    let flushPendingCount: Int

    var hasOutstandingWork: Bool {
        pendingLyricsCount > 0 || pendingCoverCount > 0
            || pendingTrackMetadataCount > 0 || pendingArtistMetadataCount > 0
            || pendingAlbumMetadataCount > 0 || pendingArtistArtworkCount > 0
            || pendingAlbumArtworkCount > 0 || pendingMotionArtworkCount > 0
            || runningCount > 0 || flushPendingCount > 0
    }

    /// Sidebar keeps only the overall completion counter; per-part details
    /// (lyrics/cover/metadata) live in the click-through status dialog.
    var sidebarText: String {
        "已补全 \(completedCount)/\(totalEnqueued)"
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
}

/// Terminal summary of a finished enrichment session. Drives the
/// persistent green sidebar notice shown after all background enrichment
/// completes; cleared when a new session starts or the user dismisses it.
nonisolated struct ImportEnrichmentCompletionSummary: Sendable, Equatable {
    let totalCount: Int
    let failedCount: Int
    let failedTrackIDs: [UUID]
}

nonisolated private struct PendingTrackEnrichmentPatch: Sendable {
    let trackID: UUID
    var ttmlLyricText: String?
    var artworkData: Data?
    var lyricShouldFlush: Bool
    var coverShouldFlush: Bool
    var trackMetadataShouldFlush: Bool
    var hasNewSourceMatch = false

    // Track metadata fields (filled by metadata enrichment)
    var album: String?
    var userDescription: String?
    var genreTags: [String]?
    var language: String?
    var labelOrCompany: String?
    var releaseDate: Date?
    var qqMusicSongMid: String?

    init(trackID: UUID) {
        self.trackID = trackID
        self.ttmlLyricText = nil
        self.artworkData = nil
        self.lyricShouldFlush = false
        self.coverShouldFlush = false
        self.trackMetadataShouldFlush = false
        self.album = nil
        self.userDescription = nil
        self.genreTags = nil
        self.language = nil
        self.labelOrCompany = nil
        self.releaseDate = nil
        self.qqMusicSongMid = nil
    }
}

nonisolated private struct SavedImportEnrichmentItem: Codable, Sendable {
    let query: String
    let parts: [String: String]
}

@MainActor
@Observable
final class ImportEnrichmentService {
    let albumLookups = AlbumContentLookupPool()
    private var queryTokens: [ImportEnrichmentPartRequest: String] = [:]

    private let paths: LibraryPaths?
    private var savedItems: [UUID: SavedImportEnrichmentItem] = [:]
    private var ledgerDebounceTask: Task<Void, Never>?
    private var ledgerWriteTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private var didResumeSavedWork = false
    private var ledgerIsWritable = true
    var onPersistenceFailure: (@MainActor (String) -> Void)?

    private let repository: LibraryRepositoryProtocol
    private let mutationCoordinator: LibraryMutationCoordinator?
    private let qqMusicCoverService: QQMusicCoverService
    private let artistArtworkProviderCoordinator: ArtistArtworkProviderCoordinator
    private let lyricsSearchCoordinator: LyricsSearchCoordinator
    private let amllDBService: AMLLDBService
    private let musicEnrichmentService: MusicEnrichmentService?
    private let selectedLookup: (@MainActor (ImportEnrichmentPart, SelectedTrackLookupQuery) async -> SelectedCompletionLookup)?
    private let maxConcurrent: Int
    private let maxAttemptsPerPart = 2
    /// A lookup that cannot get a background network slot within this window
    /// proceeds without one instead of leaving the item queued as "waiting".
    private static let leaseWaitTimeout: Duration = .seconds(30)
    private let flushBatchSize = 4
    private let flushDebounceNanoseconds: UInt64 = 900_000_000
    /// Borrows network slots from the App scheduler for each lookup, so idle
    /// network work steps aside while an import's enrichment runs.
    private var backgroundLender: BackgroundWorkLender = .none

    private var queue: [ImportEnrichmentPartRequest] = []
    private var queuedRequests: Set<ImportEnrichmentPartRequest> = []
    private var runningRequests: Set<ImportEnrichmentPartRequest> = []
    private var activeTasks: [ImportEnrichmentPartRequest: Task<Void, Never>] = [:]
    private var progressRefreshTask: Task<Void, Never>?
    private var trackByID: [UUID: Track] = [:]
    private struct AlbumMotionRequest {
        let albumKey: String
        let queries: [MusicEnrichmentQuery]
    }
    private var albumMotionRequests: [UUID: AlbumMotionRequest] = [:]
    private var itemStates: [UUID: ImportEnrichmentItemState] = [:]
    private var completedPartWarnings: [UUID: [String]] = [:]
    private var pendingFlushPatches: [UUID: PendingTrackEnrichmentPatch] = [:]
    private var flushTask: Task<Void, Never>?
    private var isFlushing = false
    private var entryUpdateLocks: Set<String> = []
    private var entryUpdateWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    private final class SelectedCompletionBatch {
        let id: UUID
        let totalCount: Int
        var remaining: [UUID: Set<ImportEnrichmentPart>]
        var findings: [UUID: [ImportEnrichmentPart: SelectedCompletionPartResult]] = [:]
        var completedCount = 0
        var isCancelled = false
        var isDraining = false

        init(id: UUID, remaining: [UUID: Set<ImportEnrichmentPart>]) {
            self.id = id
            self.totalCount = remaining.count
            self.remaining = remaining
        }

        var snapshot: SelectedTrackCompletionSnapshot {
            SelectedTrackCompletionSnapshot(
                id: id, totalCount: totalCount, completedCount: completedCount,
                isRunning: isCancelled ? isDraining : !remaining.isEmpty, isCancelled: isCancelled, findings: findings
            )
        }
    }

    private(set) var selectedCompletion: SelectedTrackCompletionSnapshot?
    @ObservationIgnored private var selectedCompletionBatch: SelectedCompletionBatch?
    @ObservationIgnored private var selectedCompletionPreparation: Task<Void, Never>?
    @ObservationIgnored private var selectedRunningTrackIDs: Set<UUID> = []
    @ObservationIgnored private var selectedPersistingTrackIDs: Set<UUID> = []
    @ObservationIgnored private var selectedCompletionExcludedTrackIDs: Set<UUID> = []

    // Batch-level deduplication for artist/album enrichment
    private var enqueuedArtistMetadata: Set<String> = []
    private var enqueuedAlbumMetadata: Set<String> = []
    private var enqueuedArtistArtwork: Set<String> = []
    private var enqueuedAlbumArtwork: Set<String> = []
    private(set) var progress = ImportEnrichmentProgressSnapshot(
        totalEnqueued: 0,
        completedCount: 0,
        failedCount: 0,
        pendingLyricsCount: 0,
        pendingCoverCount: 0,
        pendingTrackMetadataCount: 0,
        pendingArtistMetadataCount: 0,
        pendingAlbumMetadataCount: 0,
        pendingArtistArtworkCount: 0,
        pendingAlbumArtworkCount: 0,
        pendingMotionArtworkCount: 0,
        runningCount: 0,
        flushPendingCount: 0
    )

    private(set) var enrichmentRows: [ImportEnrichmentRowSnapshot] = []
    private(set) var completionSummary: ImportEnrichmentCompletionSummary?
    @ObservationIgnored private var completionSummaryDismissTask: Task<Void, Never>?

    func dismissCompletionSummary() {
        completionSummaryDismissTask?.cancel()
        completionSummaryDismissTask = nil
        completionSummary = nil
    }

    var hasOutstandingWork: Bool { progress.hasOutstandingWork }

    init(
        repository: LibraryRepositoryProtocol,
        mutationCoordinator: LibraryMutationCoordinator? = nil,
        maxConcurrent: Int = 2,
        qqMusicCoverService: QQMusicCoverService,
        artistArtworkProviderCoordinator: ArtistArtworkProviderCoordinator,
        lyricsSearchCoordinator: LyricsSearchCoordinator,
        amllDBService: AMLLDBService,
        musicEnrichmentService: MusicEnrichmentService? = nil,
        paths: LibraryPaths? = nil,
        selectedLookup: (@MainActor (ImportEnrichmentPart, SelectedTrackLookupQuery) async -> SelectedCompletionLookup)? = nil
    ) {
        self.paths = paths
        self.repository = repository
        self.mutationCoordinator = mutationCoordinator
        self.qqMusicCoverService = qqMusicCoverService
        self.artistArtworkProviderCoordinator = artistArtworkProviderCoordinator
        self.lyricsSearchCoordinator = lyricsSearchCoordinator
        self.amllDBService = amllDBService
        self.musicEnrichmentService = musicEnrichmentService
        self.selectedLookup = selectedLookup
        self.maxConcurrent = max(1, maxConcurrent)
        if let paths {
            let file = Self.ledgerURL(paths)
            if FileManager.default.fileExists(atPath: file.path) {
                do { savedItems = try JSONDecoder().decode([UUID: SavedImportEnrichmentItem].self, from: Data(contentsOf: file)) }
                catch {
                    let recovery = paths.recoveryRootURL.appendingPathComponent("ImportEnrichment", isDirectory: true)
                    do {
                        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
                        try FileManager.default.moveItem(at: file, to: recovery.appendingPathComponent("\(UUID().uuidString).json"))
                    } catch {
                        ledgerIsWritable = false
                        Log.error("[ImportEnrichment] cannot preserve task ledger: \(error.localizedDescription)", category: .library)
                    }
                    Log.warning("[ImportEnrichment] task ledger requires reconstruction", category: .library)
                }
            }
        }
        Log.info("[ImportEnrichment] service init", category: .import)
    }

    deinit {
        completionSummaryDismissTask?.cancel()
        Log.info("[ImportEnrichment] service deinit", category: .import)
    }

    private nonisolated static func ledgerURL(_ paths: LibraryPaths) -> URL {
        paths.rootURL.appendingPathComponent("Enrichment/ImportTasks.json")
    }

    private static func retainsImportTaskState(_ track: Track) -> Bool {
        let path = track.mediaLocator.managedLibraryRelativePath ?? track.mediaLocator.referencedFile?.lastKnownPath ?? track.originalFilePath
        return track.mediaSelection != nil || AudioFormatSupport.codecLibraryExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    func resumeSavedWork(force: Bool = false) {
        guard paths != nil, (!didResumeSavedWork || force), resumeTask == nil, !isClosed else { return }
        didResumeSavedWork = true
        resumeTask = Task { [weak self] in
            guard let self else { return }
            let tracks = await repository.fetchTracks(in: nil)
            guard !isClosed, !Task.isCancelled else { return }
            let ids = Set(tracks.map(\.id))
            savedItems = savedItems.filter { ids.contains($0.key) }
            let pending = tracks.filter { track in
                guard Self.retainsImportTaskState(track) else { return false }
                guard let saved = savedItems[track.id], saved.query == queryToken(for: track) else { return true }
                return saved.parts.values.contains { $0 != ImportEnrichmentPartState.completed.rawValue && $0 != ImportEnrichmentPartState.skipped.rawValue }
            }
            await enqueueTracks(pending, resumeOnly: true)
            captureSavedStates()
            releaseCompletedSessionIfIdle()
            resumeTask = nil
        }
    }

    private func captureSavedStates() {
        guard paths != nil, !isClosed else { return }
        for (id, state) in itemStates {
            let query: String
            if let track = trackByID[id], Self.retainsImportTaskState(track) { query = queryToken(for: track) }
            else if let existing = savedItems[id] { query = existing.query }
            else { continue }
            let parts = state.ledgerParts
            guard !parts.isEmpty else { continue }
            let previous = savedItems[id].flatMap { $0.query == query ? $0.parts : nil } ?? [:]
            savedItems[id] = SavedImportEnrichmentItem(
                query: query, parts: previous.merging(parts) { _, current in current }
            )
        }
        ledgerDebounceTask?.cancel()
        ledgerDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, !isClosed else { return }
            persistSavedStates()
        }
    }

    private func persistSavedStates() {
        guard let paths else { return }
        guard ledgerIsWritable else { onPersistenceFailure?("补全进度暂时无法保存"); return }
        let data: Data
        do { data = try JSONEncoder().encode(savedItems) }
        catch { onPersistenceFailure?(error.localizedDescription); return }
        let file = Self.ledgerURL(paths)
        let previous = ledgerWriteTask
        ledgerWriteTask = Task { [weak self] in
            await previous?.value
            do {
                try await Task.detached(priority: .utility) {
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: file, options: .atomic)
                }.value
            } catch {
                Log.error("[ImportEnrichment] task ledger write failed: \(error.localizedDescription)", category: .library)
                self?.onPersistenceFailure?("补全进度保存失败，可重试未完成的项目")
            }
        }
    }

    func bindBackgroundWork(lender: BackgroundWorkLender) {
        backgroundLender = lender
    }

    func cancelEnrichment(for trackIDs: Set<UUID>, preservingLibraryCompletion: Bool = false) async {
        guard !trackIDs.isEmpty else { return }

        var cancelledTasks = preservingLibraryCompletion ? [] : cancelSelectedCompletion(for: trackIDs)
        let retained = preservingLibraryCompletion ? Dictionary(uniqueKeysWithValues: trackIDs.compactMap { id in
            itemStates[id].map { (id, $0.libraryCompletionParts) }
        }) : [:]
        let shouldCancel: (ImportEnrichmentPartRequest) -> Bool = { request in
            request.selectedCompletionID == nil && trackIDs.contains(request.trackID)
                && !(retained[request.trackID]?.contains(request.part) ?? false)
        }
        queue.removeAll(where: shouldCancel)
        queuedRequests = queuedRequests.filter { !shouldCancel($0) }
        runningRequests = runningRequests.filter { !shouldCancel($0) }
        for (request, task) in activeTasks where shouldCancel(request) {
            task.cancel()
            cancelledTasks.append(task)
            activeTasks[request] = nil
            queryTokens[request] = nil
        }

        for trackID in trackIDs {
            savedItems[trackID] = nil
            if let parts = retained[trackID], !parts.isEmpty, var state = itemStates[trackID] {
                state.persistsImportParts = false
                for part in ImportEnrichmentPart.allCases where !parts.contains(part) {
                    state.setState(.skipped, for: part)
                }
                itemStates[trackID] = state
                if var patch = pendingFlushPatches[trackID] {
                    patch.lyricShouldFlush = patch.lyricShouldFlush && parts.contains(.lyrics)
                    patch.coverShouldFlush = patch.coverShouldFlush && parts.contains(.cover)
                    patch.trackMetadataShouldFlush = patch.trackMetadataShouldFlush && parts.contains(.trackMetadata)
                    pendingFlushPatches[trackID] = patch
                }
                continue
            }
            trackByID[trackID] = nil
            albumMotionRequests[trackID] = nil
            itemStates[trackID] = nil
            pendingFlushPatches[trackID] = nil
        }

        if queue.isEmpty, runningRequests.isEmpty, pendingFlushPatches.isEmpty {
            flushTask?.cancel()
            flushTask = nil
            isFlushing = false
            enqueuedArtistMetadata.removeAll()
            enqueuedAlbumMetadata.removeAll()
            enqueuedArtistArtwork.removeAll()
            enqueuedAlbumArtwork.removeAll()
        }

        refreshProgress()
        for task in cancelledTasks {
            await task.value
        }
        drainQueueIfPossible()
        releaseCompletedSessionIfIdle()
        Log.info(
            "[ImportEnrichment] cancelled deleted tracks count=\(trackIDs.count)",
            category: .import
        )
    }

    private func cancelSelectedCompletion(for trackIDs: Set<UUID>) -> [Task<Void, Never>] {
        if selectedCompletionPreparation != nil {
            selectedCompletionExcludedTrackIDs.formUnion(trackIDs)
        }
        if let batch = selectedCompletionBatch {
            let cancelled = queuedRequests.filter {
                $0.selectedCompletionID == batch.id && trackIDs.contains($0.trackID)
            }
            queue.removeAll { cancelled.contains($0) }
            queuedRequests.subtract(cancelled)
            for trackID in trackIDs {
                if batch.remaining.removeValue(forKey: trackID) != nil { batch.completedCount += 1 }
                batch.findings[trackID] = nil
            }
            selectedCompletion = batch.snapshot
            if selectedCompletion?.isRunning == false { selectedCompletionBatch = nil }
        }

        return activeTasks.compactMap { request, task in
            guard request.selectedCompletionID != nil, trackIDs.contains(request.trackID) else { return nil }
            task.cancel()
            return selectedPersistingTrackIDs.contains(request.trackID) ? task : nil
        }
    }

    /// Waits only for this import's queued work, including sidecar flushes.
    /// Existing UI imports and unrelated enrichment are not part of the wait.
    func waitForEnrichment(for trackIDs: Set<UUID>) async throws -> [String] {
        while trackIDs.contains(where: { trackID in
            guard let state = itemStates[trackID], state.persistsImportParts else { return false }
            return ImportEnrichmentPart.importParts.contains { state.state(for: $0).isOutstanding }
        }) {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(200))
        }
        try Task.checkCancellation()
        return trackIDs.sorted { $0.uuidString < $1.uuidString }.flatMap { id in
            guard let state = itemStates[id] else { return completedPartWarnings[id] ?? [] }
            return state.persistsImportParts ? Self.enrichmentWarnings(for: state) : []
        }
    }

    private static func enrichmentWarnings(for state: ImportEnrichmentItemState) -> [String] {
        ImportEnrichmentPart.allCases.filter(ImportEnrichmentPart.importParts.contains).compactMap { part in
            guard state.state(for: part).countsAsFailure else { return nil }
            return "\(state.trackID.uuidString): \(part.rawValue) unavailable"
        }
    }

    func enqueueLibraryCompletion(options: LibraryCompletionOptions) async {
        guard options.hasSelection, !isClosed else { return }
        let tracks = await repository.fetchTracks(in: nil)
        await enqueueTracks(tracks, resumeOnly: false, options: options)
    }

    func previewSelectedCompletion(
        trackIDs: Set<UUID>, options: LibraryCompletionOptions
    ) async -> [UUID: Set<ImportEnrichmentPart>] {
        let parts = options.selectedTrackParts
        guard !isClosed, !trackIDs.isEmpty, !parts.isEmpty else { return [:] }
        let tracks = await tracksForSelectedCompletionReview(trackIDs: trackIDs)
        var eligible: [UUID: Set<ImportEnrichmentPart>] = [:]
        for track in tracks {
            let missingParts = parts.filter { selectedCompletionNeeds($0, track: track) }
            if !missingParts.isEmpty { eligible[track.id] = missingParts }
        }
        return eligible
    }

    func tracksForSelectedCompletionReview(trackIDs: Set<UUID>) async -> [Track] {
        guard !isClosed, !trackIDs.isEmpty, !Task.isCancelled else { return [] }
        let tracks = await repository.fetchTracks(ids: Array(trackIDs))
        guard !isClosed, !Task.isCancelled else { return [] }
        return tracks.filter { trackIDs.contains($0.id) }
    }

    @discardableResult
    func startSelectedCompletion(trackIDs: Set<UUID>, options: LibraryCompletionOptions) -> UUID? {
        guard !isClosed, !trackIDs.isEmpty, !options.selectedTrackParts.isEmpty,
              selectedCompletion?.isRunning != true else { return nil }
        let id = UUID()
        selectedCompletionExcludedTrackIDs.removeAll()
        selectedCompletion = SelectedTrackCompletionSnapshot(id: id, totalCount: trackIDs.count)
        selectedCompletionPreparation = Task { [weak self] in
            guard let self else { return }
            let preview = await previewSelectedCompletion(trackIDs: trackIDs, options: options)
            guard isSelectedCompletionActive(id), !Task.isCancelled else { return }
            selectedCompletionPreparation = nil
            let eligible = preview.filter { !selectedCompletionExcludedTrackIDs.contains($0.key) }
            selectedCompletionExcludedTrackIDs.removeAll()
            let batch = SelectedCompletionBatch(id: id, remaining: eligible)
            selectedCompletionBatch = eligible.isEmpty ? nil : batch
            selectedCompletion = batch.snapshot
            for trackID in eligible.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                for part in [ImportEnrichmentPart.trackMetadata, .cover, .lyrics]
                where eligible[trackID]?.contains(part) == true {
                    let request = ImportEnrichmentPartRequest(trackID: trackID, part: part, selectedCompletionID: id)
                    queue.append(request)
                    queuedRequests.insert(request)
                }
            }
            drainQueueIfPossible()
        }
        return id
    }

    func cancelSelectedCompletion(id: UUID) {
        guard isSelectedCompletionActive(id), let snapshot = selectedCompletion else { return }
        selectedCompletionPreparation?.cancel()
        selectedCompletionPreparation = nil
        let cancelledRequests = queuedRequests.filter { $0.selectedCompletionID == id }
        queue.removeAll { cancelledRequests.contains($0) }
        queuedRequests.subtract(cancelledRequests)
        for (request, task) in activeTasks where request.selectedCompletionID == id {
            task.cancel()
        }
        if let batch = selectedCompletionBatch, batch.id == id {
            batch.isCancelled = true
            batch.isDraining = runningRequests.contains { $0.selectedCompletionID == id }
            selectedCompletion = batch.snapshot
            if !batch.isDraining { selectedCompletionBatch = nil }
        } else {
            selectedCompletion = SelectedTrackCompletionSnapshot(
                id: id, totalCount: snapshot.totalCount, isRunning: false, isCancelled: true
            )
        }
        drainQueueIfPossible()
    }

    private func isSelectedCompletionActive(_ id: UUID) -> Bool {
        !isClosed && selectedCompletion?.id == id && selectedCompletion?.isRunning == true
            && selectedCompletion?.isCancelled == false
    }

    private func isSelectedCompletionActive(_ id: UUID, for trackID: UUID) -> Bool {
        isSelectedCompletionActive(id) && selectedCompletionBatch?.remaining[trackID] != nil
    }

    private func selectedCompletionNeeds(_ part: ImportEnrichmentPart, track: Track) -> Bool {
        switch part {
        case .lyrics:
            Self.needsLyrics(track)
        case .cover:
            !track.hasArtwork && track.artworkIsUserSelected != true && !track.isMetadataFieldManual("artwork")
        case .trackMetadata:
            trackMetadataIsMissing(track, canFillAlbum: track.mediaSelection?.albumTitle?.isEmpty != false)
        default:
            false
        }
    }

    func enqueueTracks(_ tracks: [Track], resumeOnly: Bool = false) async {
        await enqueueTracks(tracks, resumeOnly: resumeOnly, options: nil)
    }

    private func enqueueTracks(
        _ tracks: [Track], resumeOnly: Bool, options: LibraryCompletionOptions?
    ) async {
        guard !isClosed else { return }
        Log.info("[ImportEnrichment] queue wake requested for \(tracks.count) tracks", category: .import)

        let artistEntriesByCanonical = ImportEnrichmentService.artistEntriesByCanonical(
            await repository.fetchArtistEntries()
        )
        guard !isClosed, !Task.isCancelled else { return }
        let albumEntriesByCanonical = ImportEnrichmentService.albumEntriesByCanonical(
            await repository.fetchAlbumEntries()
        )
        guard !isClosed, !Task.isCancelled else { return }
        dismissCompletionSummary()
        if queue.isEmpty, runningRequests.isEmpty, pendingFlushPatches.isEmpty, !isFlushing {
            resetProgressIfIdle()
        }

        let requestedParts = options?.requestedParts ?? ImportEnrichmentPart.importParts
        let motionRequests = requestedParts.contains(.motionArtwork) ? makeMotionRequests(for: tracks) : [:]
        for track in tracks {
            if options == nil { completedPartWarnings[track.id] = nil }
            let motionRequest = motionRequests[track.id]
            guard var candidate = makeInitialItemState(
                for: track,
                artistEntriesByCanonical: artistEntriesByCanonical,
                albumEntriesByCanonical: albumEntriesByCanonical,
                requestedParts: requestedParts,
                needsMotion: motionRequest != nil
            ) else {
                if options == nil, itemStates[track.id] == nil, Self.retainsImportTaskState(track) {
                    savedItems[track.id] = SavedImportEnrichmentItem(
                        query: queryToken(for: track),
                        parts: Dictionary(uniqueKeysWithValues: ImportEnrichmentPart.importParts.map {
                            ($0.rawValue, ImportEnrichmentPartState.skipped.rawValue)
                        })
                    )
                }
                continue
            }
            if options == nil, let saved = savedItems[track.id], saved.query == queryToken(for: track) {
                for part in ImportEnrichmentPart.importParts {
                    guard let raw = saved.parts[part.rawValue], let previous = ImportEnrichmentPartState(rawValue: raw) else { continue }
                    if previous == .completed || previous == .skipped || (resumeOnly && previous.countsAsFailure) {
                        candidate.setState(previous, for: part)
                    }
                }
            }
            var state = itemStates[track.id] ?? candidate
            state.title = track.title
            state.artist = track.artist
            state.album = track.album
            state.includesMetadataFailures = state.includesMetadataFailures || options != nil
            state.persistsImportParts = state.persistsImportParts || options == nil
            for part in requestedParts {
                if !state.hasRecordedState(for: part), candidate.state(for: part) != .pending {
                    state.setState(candidate.state(for: part), for: part)
                }
                if options != nil, candidate.state(for: part) == .pending {
                    state.libraryCompletionParts.insert(part)
                }
            }
            itemStates[track.id] = state
            trackByID[track.id] = track

            for part in ImportEnrichmentPart.allCases where candidate.state(for: part) == .pending {
                let request = ImportEnrichmentPartRequest(trackID: track.id, part: part)
                guard !queuedRequests.contains(request), !runningRequests.contains(request),
                      var current = itemStates[track.id] else { continue }
                let currentState = current.state(for: part)
                guard currentState != .flushPending, currentState != .completed else { continue }
                if part == .motionArtwork, let motionRequest {
                    albumMotionRequests[track.id] = motionRequest
                }
                let shouldEnqueue = reservePart(
                    part, track: track, artistEntriesByCanonical: artistEntriesByCanonical
                )
                current.setState(shouldEnqueue ? .pending : .skipped, for: part)
                itemStates[track.id] = current
                if shouldEnqueue { enqueuePart(part, for: track.id) }
            }
        }

        refreshProgress()
        drainQueueIfPossible()
        releaseCompletedSessionIfIdle()
        if options != nil, !hasOutstandingWork, completionSummary == nil {
            let summary = ImportEnrichmentCompletionSummary(totalCount: 0, failedCount: 0, failedTrackIDs: [])
            completionSummary = summary
            scheduleCompletionSummaryDismiss(for: summary)
        }
    }

    private func makeMotionRequests(for tracks: [Track]) -> [UUID: AlbumMotionRequest] {
        guard musicEnrichmentService != nil else { return [:] }
        let queuedAlbumKeys = Set(albumMotionRequests.values.map(\.albumKey))
        let albums = Dictionary(grouping: tracks) {
            MusicEnrichmentWorkSource.albumKey($0) ?? "track:\($0.id.uuidString)"
        }
        return Dictionary(uniqueKeysWithValues: albums.compactMap { key, tracks in
            guard !queuedAlbumKeys.contains(key),
                  let first = tracks.first else { return nil }
            return (first.id, AlbumMotionRequest(
                albumKey: key, queries: tracks.prefix(3).map(MusicEnrichmentWorkSource.query)
            ))
        })
    }

    private func reservePart(
        _ part: ImportEnrichmentPart, track: Track, artistEntriesByCanonical: [String: ArtistEntry]
    ) -> Bool {
        switch part {
        case .artistMetadata:
            let keys = Self.artistMetadataTargets(for: track, entriesByCanonical: artistEntriesByCanonical)
                .map(\.canonicalName)
            guard keys.contains(where: { !enqueuedArtistMetadata.contains($0) }) else { return false }
            enqueuedArtistMetadata.formUnion(keys)
        case .artistArtwork:
            let keys = Self.artistArtworkTargets(for: track, entriesByCanonical: artistEntriesByCanonical)
                .map(\.canonicalName)
            guard keys.contains(where: { !enqueuedArtistArtwork.contains($0) }) else { return false }
            enqueuedArtistArtwork.formUnion(keys)
        case .albumMetadata, .albumArtwork:
            let artist = LibraryNormalization.normalizeArtist(track.artist)
            let album = LibraryNormalization.normalizedAlbumKey(album: track.album)
            let key = "\(artist)•\(album)"
            let inserted = part == .albumMetadata
                ? enqueuedAlbumMetadata.insert(key).inserted : enqueuedAlbumArtwork.insert(key).inserted
            return inserted || track.audioProgramAlbum != nil
        default:
            break
        }
        return true
    }

    private func makeInitialItemState(
        for track: Track,
        artistEntriesByCanonical: [String: ArtistEntry],
        albumEntriesByCanonical: [String: AlbumEntry],
        requestedParts: Set<ImportEnrichmentPart>,
        needsMotion: Bool
    ) -> ImportEnrichmentItemState? {
        let needsLyrics = requestedParts.contains(.lyrics) && Self.needsLyrics(track)
        let needsCover = requestedParts.contains(.cover) && (!track.hasArtwork || track.artworkNeedsUpgrade)
        let needsTrackMetadata = requestedParts.contains(.trackMetadata) && trackMetadataIsMissing(track)
        let needsArtistMetadata = requestedParts.contains(.artistMetadata) && !Self.artistMetadataTargets(
            for: track,
            entriesByCanonical: artistEntriesByCanonical
        ).isEmpty
        let needsAlbumMetadata = requestedParts.contains(.albumMetadata) && Self.albumMetadataNeedsEnrichment(
            album: track.album,
            entriesByCanonical: albumEntriesByCanonical, canonicalKey: track.audioProgramAlbum?.key
        )
        let needsArtistArtwork = requestedParts.contains(.artistArtwork) && !Self.artistArtworkTargets(
            for: track,
            entriesByCanonical: artistEntriesByCanonical
        ).isEmpty
        let needsAlbumArtwork = requestedParts.contains(.albumArtwork) && Self.albumArtworkNeedsEnrichment(
            album: track.album,
            entriesByCanonical: albumEntriesByCanonical, canonicalKey: track.audioProgramAlbum?.key
        )
        let eligibility: [ImportEnrichmentPart: Bool] = [
            .lyrics: needsLyrics, .cover: needsCover, .trackMetadata: needsTrackMetadata,
            .artistMetadata: needsArtistMetadata, .albumMetadata: needsAlbumMetadata,
            .artistArtwork: needsArtistArtwork, .albumArtwork: needsAlbumArtwork,
            .motionArtwork: needsMotion
        ]
        guard eligibility.values.contains(true) else { return nil }
        let partStates = eligibility.filter { requestedParts.contains($0.key) }
            .mapValues { $0 ? ImportEnrichmentPartState.pending : .skipped }

        var initial = ImportEnrichmentItemState(
            trackID: track.id,
            title: track.title,
            artist: track.artist,
            album: track.album,
            partStates: partStates,
            partAttempts: [:]
        )
        initial.includesMetadataFailures = Self.retainsImportTaskState(track)
        return initial
    }

    private func trackMetadataIsMissing(_ track: Track, canFillAlbum: Bool = true) -> Bool {
        (canFillAlbum && !track.isMetadataFieldManual("album") && MetadataDetailApplicator.shouldFillMissingAlbum(track.album))
            || (!track.isMetadataFieldManual("genreTags") && track.genreTags.isEmpty)
            || (!track.isMetadataFieldManual("language") && track.language.isEmpty)
            || (!track.isMetadataFieldManual("labelOrCompany") && track.labelOrCompany.isEmpty)
            || (!track.isMetadataFieldManual("releaseDate") && track.releaseDate == nil)
    }

    private static func needsLyrics(_ track: Track) -> Bool {
        guard track.allowsAutomaticLyrics else { return false }
        return [track.ttmlLyricText, track.lyricsText, track.ttmlLyricsFileName, track.lyricsFileName]
            .allSatisfy { $0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true }
    }

    static func artistEntriesByCanonical(_ entries: [ArtistEntry]) -> [String: ArtistEntry] {
        var result: [String: ArtistEntry] = [:]
        for entry in entries where result[entry.canonicalName] == nil {
            result[entry.canonicalName] = entry
        }
        return result
    }

    static func albumEntriesByCanonical(_ entries: [AlbumEntry]) -> [String: AlbumEntry] {
        var result: [String: AlbumEntry] = [:]
        for entry in entries where result[entry.canonicalKey] == nil {
            result[entry.canonicalKey] = entry
        }
        return result
    }

    static func artistMetadataEntryNeedsEnrichment(_ entry: ArtistEntry?) -> Bool {
        guard let entry else { return true }
        return (!entry.manuallyEditedFields.contains("description") && entry.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || (!entry.manuallyEditedFields.contains("genreTags") && entry.genreTags.isEmpty)
            || (!entry.manuallyEditedFields.contains("region") && entry.region.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || (!entry.manuallyEditedFields.contains("foreignName") && entry.foreignName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    static func artistMetadataNeedsEnrichment(
        artist: String,
        entriesByCanonical: [String: ArtistEntry]
    ) -> Bool {
        let components = LibraryNormalization.artistComponents(artist)
        guard !components.isEmpty else { return false }
        return components.contains { component in
            guard !LibraryNormalization.isUnknownArtist(component.displayName) else { return false }
            return artistMetadataEntryNeedsEnrichment(entriesByCanonical[component.canonicalName])
        }
    }

    /// Credited artists of the track that still lack metadata. Entries exist per
    /// name, so a joined credit is resolved name by name.
    static func artistMetadataTargets(
        for track: Track,
        entriesByCanonical: [String: ArtistEntry]
    ) -> [(canonicalName: String, displayName: String)] {
        LibraryNormalization.artistComponents(for: track).filter { component in
            guard !LibraryNormalization.isUnknownArtist(component.displayName) else { return false }
            return artistMetadataEntryNeedsEnrichment(entriesByCanonical[component.canonicalName])
        }
    }

    static func artistArtworkNeedsEnrichment(
        artist: String,
        entriesByCanonical: [String: ArtistEntry]
    ) -> Bool {
        let canonical = LibraryNormalization.normalizeArtist(artist)
        guard canonical != LibraryNormalization.normalizeArtist(nil) else { return false }
        guard let entry = entriesByCanonical[canonical] else { return true }
        return !entry.hasArtwork
    }

    /// Credited artists of the track that still lack a cover. Entries exist per
    /// name, so a joined credit is resolved name by name.
    static func artistArtworkTargets(
        for track: Track,
        entriesByCanonical: [String: ArtistEntry]
    ) -> [(canonicalName: String, displayName: String)] {
        LibraryNormalization.artistComponents(for: track).filter { component in
            guard !LibraryNormalization.isUnknownArtist(component.displayName) else { return false }
            guard let entry = entriesByCanonical[component.canonicalName] else { return true }
            return !entry.hasArtwork
        }
    }

    static func albumMetadataNeedsEnrichment(
        album: String,
        entriesByCanonical: [String: AlbumEntry],
        canonicalKey: String? = nil
    ) -> Bool {
        guard !LibraryNormalization.isUnknownAlbum(album) else { return false }
        let canonical = canonicalKey ?? LibraryNormalization.normalizedAlbumKey(album: album)
        guard let entry = entriesByCanonical[canonical] else { return true }
        return (!entry.manuallyEditedFields.contains("description") && entry.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || (entry.year == nil && entry.releaseYear == nil && entry.releaseDate == nil
                && (!entry.manuallyEditedFields.contains("year")
                    || !entry.manuallyEditedFields.contains("releaseYear")
                    || !entry.manuallyEditedFields.contains("releaseDate")))
            || (!entry.manuallyEditedFields.contains("albumType") && entry.albumType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || (!entry.manuallyEditedFields.contains("genreTags") && entry.genreTags.isEmpty)
            || (!entry.manuallyEditedFields.contains("language") && entry.language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || (!entry.manuallyEditedFields.contains("labelOrCompany") && entry.labelOrCompany.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    static func albumArtworkNeedsEnrichment(
        album: String,
        entriesByCanonical: [String: AlbumEntry],
        canonicalKey: String? = nil
    ) -> Bool {
        guard !LibraryNormalization.isUnknownAlbum(album) else { return false }
        let canonical = canonicalKey ?? LibraryNormalization.normalizedAlbumKey(album: album)
        guard let entry = entriesByCanonical[canonical] else { return true }
        return !entry.hasArtwork
    }

    private func enqueuePart(_ part: ImportEnrichmentPart, for trackID: UUID) {
        let request = ImportEnrichmentPartRequest(trackID: trackID, part: part)
        guard queuedRequests.contains(request) == false, runningRequests.contains(request) == false
        else { return }
        guard var state = itemStates[trackID] else { return }
        let currentState = state.state(for: part)
        guard currentState == .pending else { return }

        state.setState(.pending, for: part)
        itemStates[trackID] = state
        queue.append(request)
        queuedRequests.insert(request)
        Log.info(
            "[ImportEnrichment] \(part.rawValue) enqueued \(state.title) - \(state.artist)",
            category: part == .lyrics ? .lyrics : .import
        )
    }

    private func withEntryUpdateLock<T>(_ key: String, operation: () async -> T) async -> T {
        await acquireEntryUpdateLock(key)
        let result = await operation()
        releaseEntryUpdateLock(key)
        return result
    }

    private func acquireEntryUpdateLock(_ key: String) async {
        while entryUpdateLocks.contains(key) {
            await withCheckedContinuation { continuation in
                entryUpdateWaiters[key, default: []].append(continuation)
            }
        }
        entryUpdateLocks.insert(key)
    }

    private func releaseEntryUpdateLock(_ key: String) {
        if var waiters = entryUpdateWaiters[key], !waiters.isEmpty {
            let continuation = waiters.removeFirst()
            entryUpdateWaiters[key] = waiters.isEmpty ? nil : waiters
            entryUpdateLocks.remove(key)
            continuation.resume()
        } else {
            entryUpdateLocks.remove(key)
        }
    }

    private static func artistUpdateLockKey(_ artist: String) -> String? {
        let canonical = LibraryNormalization.normalizeArtist(artist)
        guard canonical != LibraryNormalization.normalizeArtist(nil) else { return nil }
        return "artist:\(canonical)"
    }

    private static func albumUpdateLockKey(_ album: String) -> String? {
        guard !LibraryNormalization.isUnknownAlbum(album) else { return nil }
        return "album:\(LibraryNormalization.normalizedAlbumKey(album: album))"
    }

    private func applyArtistMetadataDetail(
        _ detail: ArtistMetadataDetail,
        artist: String
    ) async -> Bool {
        guard let lockKey = Self.artistUpdateLockKey(artist) else { return false }
        return await withEntryUpdateLock(lockKey) {
            await self.applyArtistMetadataDetailUnlocked(detail, artist: artist)
        }
    }

    private func applyArtistArtworkData(_ data: Data, artist: String) async -> Bool {
        guard let lockKey = Self.artistUpdateLockKey(artist) else { return false }
        return await withEntryUpdateLock(lockKey) {
            await self.applyArtistArtworkDataUnlocked(data, artist: artist)
        }
    }

    private func applyAlbumMetadataDetail(
        _ detail: AlbumMetadataDetail,
        album: String,
        artist: String,
        program: AudioProgramAlbumContext? = nil
    ) async -> Bool {
        guard let lockKey = Self.albumUpdateLockKey(album) else { return false }
        return await withEntryUpdateLock(lockKey) {
            await self.applyAlbumMetadataDetailUnlocked(detail, album: album, artist: artist, program: program)
        }
    }

    private func applyAlbumArtworkData(_ data: Data, album: String, artist: String, program: AudioProgramAlbumContext? = nil) async -> Bool {
        guard let lockKey = Self.albumUpdateLockKey(album) else { return false }
        return await withEntryUpdateLock(lockKey) {
            await self.applyAlbumArtworkDataUnlocked(data, album: album, artist: artist, program: program)
        }
    }

    private func applyArtistMetadataDetailUnlocked(
        _ detail: ArtistMetadataDetail,
        artist: String
    ) async -> Bool {
        let canonical = LibraryNormalization.normalizeArtist(artist)
        guard canonical != LibraryNormalization.normalizeArtist(nil) else { return false }
        let entry = await latestArtistEntry(canonical: canonical, displayName: artist)
        let result = MetadataDetailCoordinator.shared.applyMissingFields(detail, to: entry)
        guard result.changed else { return false }
        return await commitMetadataEntry(id: result.value.id) {
            let latest = await self.latestArtistEntry(canonical: canonical, displayName: artist, id: entry.id)
            guard latest.canonicalName == canonical else { return }
            let fresh = MetadataDetailCoordinator.shared.applyMissingFields(detail, to: latest)
            if fresh.changed {
                try await self.repository.updateArtistEntry(fresh.value)
            }
        }
    }

    private func applyArtistArtworkDataUnlocked(_ data: Data, artist: String) async -> Bool {
        let canonical = LibraryNormalization.normalizeArtist(artist)
        guard canonical != LibraryNormalization.normalizeArtist(nil) else { return false }
        let entry = await latestArtistEntry(canonical: canonical, displayName: artist)
        guard !entry.hasArtwork else { return false }
        return await commitMetadataEntry(id: entry.id) {
            var latest = await self.latestArtistEntry(canonical: canonical, displayName: artist, id: entry.id)
            guard latest.canonicalName == canonical, !latest.hasArtwork else { return }
            latest.artworkData = data
            latest.artworkFileName = "artwork.png"
            latest.artworkAttribution = nil
            latest.updatedAt = Date()
            try await self.repository.updateArtistEntry(latest)
        }
    }

    private func applyAlbumMetadataDetailUnlocked(
        _ detail: AlbumMetadataDetail,
        album: String,
        artist: String,
        program: AudioProgramAlbumContext? = nil
    ) async -> Bool {
        guard !LibraryNormalization.isUnknownAlbum(album) else { return false }
        let entry = await latestAlbumEntry(album: album, artist: artist, program: program)
        let result = MetadataDetailCoordinator.shared.applyMissingFields(detail, to: entry)
        guard result.changed else { return false }
        return await commitMetadataEntry(id: result.value.id) {
            let latest = await self.latestAlbumEntry(album: album, artist: artist, program: program)
            let fresh = MetadataDetailCoordinator.shared.applyMissingFields(detail, to: latest)
            if fresh.changed { try await self.repository.updateAlbumEntry(fresh.value) }
        }
    }

    private func applyAlbumArtworkDataUnlocked(_ data: Data, album: String, artist: String, program: AudioProgramAlbumContext? = nil) async -> Bool {
        guard !LibraryNormalization.isUnknownAlbum(album) else { return false }
        let entry = await latestAlbumEntry(album: album, artist: artist, program: program)
        return await commitMetadataEntry(id: entry.id) {
            var latest = await self.latestAlbumEntry(album: album, artist: artist, program: program)
            if latest.hasArtwork {
                guard program != nil, !latest.hasUserEditedContent else { return }
                let existing = latest.artworkData ?? latest.existingArtworkURL.flatMap { try? Data(contentsOf: $0) }
                guard ArtworkDataNormalizer.isHigherResolution(data, than: existing) else { return }
            }
            latest.artworkData = data
            latest.artworkFileName = "artwork.png"
            latest.updatedAt = Date()
            try await self.repository.updateAlbumEntry(latest)
        }
    }

    private func commitMetadataEntry(
        id: UUID,
        _ work: @escaping @MainActor () async throws -> Void
    ) async -> Bool {
        do {
            if let mutationCoordinator {
                return try await mutationCoordinator.run(
                    kind: .enrichmentCommit,
                    targetIDs: [id.uuidString]
                ) {
                    try await work()
                    return true
                }
            }
            try await work()
            return true
        } catch {
            Log.error(
                "[ImportEnrichment] metadata entry commit rejected: \(error)",
                category: .import
            )
            return false
        }
    }

    private func latestArtistEntry(canonical: String, displayName: String, id: UUID? = nil) async -> ArtistEntry {
        let entries = await repository.fetchArtistEntries()
        if let entry = entries.first(where: { $0.canonicalName == canonical || $0.id == id }) {
            return entry
        }

        let now = Date()
        return ArtistEntry(
            id: id ?? UUID(),
            canonicalName: canonical,
            displayName: LibraryNormalization.displayArtist(displayName),
            createdAt: now,
            updatedAt: now,
            trackCount: 0,
            albumCount: 0,
            totalDuration: 0,
            isOrphaned: true
        )
    }

    private func latestAlbumEntry(album: String, artist: String, program: AudioProgramAlbumContext? = nil) async -> AlbumEntry {
        let albumKey = program?.key ?? LibraryNormalization.normalizedAlbumKey(album: album)
        let entries = await repository.fetchAlbumEntries()
        if let entry = entries.first(where: { $0.canonicalKey == albumKey }) {
            return entry
        }

        let now = Date()
        return AlbumEntry(
            id: program?.id ?? UUID(),
            canonicalKey: albumKey,
            displayTitle: LibraryNormalization.displayAlbum(album),
            primaryArtistCanonicalName: LibraryNormalization.normalizeArtist(artist),
            primaryArtistDisplayName: LibraryNormalization.displayArtist(artist),
            createdAt: now,
            updatedAt: now,
            trackCount: 0,
            totalDuration: 0,
            isOrphaned: true
        )
    }

    private func scheduleProgressRefresh() {
        guard progressRefreshTask == nil, !isClosed else { return }
        progressRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            progressRefreshTask = nil
            refreshProgress()
        }
    }

    private func refreshProgress() {
        captureSavedStates()
        let values = Array(itemStates.values)
        let completedCount = values.filter(\.isTerminal).count
        let failedCount = values.filter(\.hasTerminalFailure).count
        let pendingLyricsCount = values.filter {
            $0.state(for: .lyrics) == .pending || $0.state(for: .lyrics) == .running
        }.count
        let pendingCoverCount = values.filter {
            $0.state(for: .cover) == .pending || $0.state(for: .cover) == .running
        }.count
        let pendingTrackMetadataCount = values.filter {
            $0.state(for: .trackMetadata) == .pending || $0.state(for: .trackMetadata) == .running
        }.count
        let pendingArtistMetadataCount = values.filter {
            $0.state(for: .artistMetadata) == .pending || $0.state(for: .artistMetadata) == .running
        }.count
        let pendingAlbumMetadataCount = values.filter {
            $0.state(for: .albumMetadata) == .pending || $0.state(for: .albumMetadata) == .running
        }.count
        let pendingArtistArtworkCount = values.filter {
            $0.state(for: .artistArtwork) == .pending || $0.state(for: .artistArtwork) == .running
        }.count
        let pendingAlbumArtworkCount = values.filter {
            $0.state(for: .albumArtwork) == .pending || $0.state(for: .albumArtwork) == .running
        }.count
        let pendingMotionArtworkCount = values.filter { $0.state(for: .motionArtwork).isOutstanding }.count
        let flushPendingCount = values.reduce(0) { $0 + $1.flushPendingPartCount }

        progress = ImportEnrichmentProgressSnapshot(
            totalEnqueued: values.count,
            completedCount: completedCount,
            failedCount: failedCount,
            pendingLyricsCount: pendingLyricsCount,
            pendingCoverCount: pendingCoverCount,
            pendingTrackMetadataCount: pendingTrackMetadataCount,
            pendingArtistMetadataCount: pendingArtistMetadataCount,
            pendingAlbumMetadataCount: pendingAlbumMetadataCount,
            pendingArtistArtworkCount: pendingArtistArtworkCount,
            pendingAlbumArtworkCount: pendingAlbumArtworkCount,
            pendingMotionArtworkCount: pendingMotionArtworkCount,
            runningCount: runningRequests.count,
            flushPendingCount: flushPendingCount
        )

        enrichmentRows = values.map { state in
            let parts = ImportEnrichmentPart.allCases
            let status: ImportEnrichmentRowStatus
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
            let failedPartLabels = state.failedParts.map(\.label)
            let activePartLabels = parts
                .filter { state.state(for: $0) == .running }
                .map(\.label)
            return ImportEnrichmentRowSnapshot(
                id: state.trackID,
                title: state.title,
                artist: state.artist,
                status: status,
                activePartLabels: activePartLabels,
                failedPartLabels: failedPartLabels
            )
        }
        .sorted { lhs, rhs in
            lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    private func resetProgressIfIdle() {
        flushTask?.cancel()
        flushTask = nil
        queue.removeAll()
        queuedRequests.removeAll()
        runningRequests.removeAll()
        activeTasks.values.forEach { $0.cancel() }
        activeTasks.removeAll()
        trackByID.removeAll()
        itemStates.removeAll()
        enrichmentRows = []
        pendingFlushPatches.removeAll()
        isFlushing = false
        enqueuedArtistMetadata.removeAll()
        enqueuedAlbumMetadata.removeAll()
        enqueuedArtistArtwork.removeAll()
        enqueuedAlbumArtwork.removeAll()
        progress = ImportEnrichmentProgressSnapshot(
            totalEnqueued: 0,
            completedCount: 0,
            failedCount: 0,
            pendingLyricsCount: 0,
            pendingCoverCount: 0,
            pendingTrackMetadataCount: 0,
            pendingArtistMetadataCount: 0,
            pendingAlbumMetadataCount: 0,
            pendingArtistArtworkCount: 0,
            pendingAlbumArtworkCount: 0,
            pendingMotionArtworkCount: 0,
            runningCount: 0,
            flushPendingCount: 0
        )
    }

    private func drainQueueIfPossible() {
        if queue.isEmpty == false {
            Log.debug(
                "[ImportEnrichment] queue wake | queued=\(queue.count) running=\(runningRequests.count)",
                category: .import
            )
        }
        while runningRequests.count < maxConcurrent,
              let index = queue.firstIndex(where: canStartRequest) {
            let request = queue.remove(at: index)
            queuedRequests.remove(request)

            if request.selectedCompletionID != nil {
                runningRequests.insert(request)
                selectedRunningTrackIDs.insert(request.trackID)
                startSelectedRequest(request)
                continue
            }

            guard let track = trackByID[request.trackID], var state = itemStates[request.trackID] else {
                continue
            }

            if request.part == .lyrics, !Self.needsLyrics(track) {
                state.setState(.skipped, for: .lyrics)
                itemStates[request.trackID] = state
                Log.info(
                    "[ImportEnrichment] lyrics skipped \(state.title) - \(state.artist) | already present",
                    category: .lyrics
                )
                scheduleProgressRefresh()
                continue
            }

            if request.part == .cover, track.hasArtwork, !track.artworkNeedsUpgrade {
                state.setState(.skipped, for: .cover)
                itemStates[request.trackID] = state
                Log.info(
                    "[ImportEnrichment] cover skipped \(state.title) - \(state.artist) | already present",
                    category: .import
                )
                scheduleProgressRefresh()
                continue
            }

            if request.part == .trackMetadata, !trackMetadataIsMissing(track) {
                state.setState(.skipped, for: .trackMetadata)
                itemStates[request.trackID] = state
                Log.info(
                    "[ImportEnrichment] trackMetadata skipped \(state.title) - \(state.artist) | already present",
                    category: .import
                )
                scheduleProgressRefresh()
                continue
            }

            state.incrementAttempts(for: request.part)
            itemStates[request.trackID] = state
            runningRequests.insert(request)
            scheduleProgressRefresh()
            start(request: request, track: track, state: state)
        }
        diagnoseStalledQueue(context: "drain")
    }

    private func canStartRequest(_ request: ImportEnrichmentPartRequest) -> Bool {
        guard !selectedRunningTrackIDs.contains(request.trackID) else { return false }
        guard request.selectedCompletionID != nil else { return true }
        return pendingFlushPatches[request.trackID] == nil && !runningRequests.contains {
            $0.trackID == request.trackID
        }
    }

    private func startSelectedRequest(_ request: ImportEnrichmentPartRequest) {
        activeTasks[request] = Task(priority: .utility) {
            let outcome = await self.runSelectedRequest(request)
            self.finishSelectedRequest(request, outcome: outcome)
        }
    }

    private func runSelectedRequest(_ request: ImportEnrichmentPartRequest) async -> SelectedCompletionPartResult {
        guard let id = request.selectedCompletionID, isSelectedCompletionActive(id, for: request.trackID), !Task.isCancelled,
              let track = await tracksForSelectedCompletionReview(trackIDs: [request.trackID]).first,
              isSelectedCompletionActive(id, for: request.trackID), selectedCompletionNeeds(request.part, track: track)
        else { return .skipped }

        let query = SelectedTrackLookupQuery(track: track)
        let expectedQuery = queryToken(for: track)
        do {
            let lookup = try await withSelectedCompletionNetworkLease {
                if let selectedLookup { return await selectedLookup(request.part, query) }
                switch request.part {
                case .lyrics:
                    return await SelectedTrackCompletionWorker.fetchLyrics(
                        query, coordinator: lyricsSearchCoordinator, amllDB: amllDBService
                    )
                case .cover:
                    return await SelectedTrackCompletionWorker.fetchCover(query, qqMusic: qqMusicCoverService)
                case .trackMetadata:
                    return await SelectedTrackCompletionWorker.fetchMetadata(query)
                default:
                    return .unresolved(.skipped)
                }
            }
            guard isSelectedCompletionActive(id, for: request.trackID), !Task.isCancelled else { return .skipped }
            if case .unresolved(let outcome) = lookup {
                guard let current = await tracksForSelectedCompletionReview(trackIDs: [request.trackID]).first,
                      isSelectedCompletionActive(id, for: request.trackID), selectedCompletionNeeds(request.part, track: current)
                else { return .skipped }
                return expectedQuery == queryToken(for: current) ? outcome : .ambiguous
            }
            let commit: @MainActor () async -> SelectedCompletionPartResult = {
                guard self.isSelectedCompletionActive(id, for: request.trackID),
                      let current = await self.tracksForSelectedCompletionReview(trackIDs: [request.trackID]).first,
                      self.isSelectedCompletionActive(id, for: request.trackID), self.selectedCompletionNeeds(request.part, track: current)
                else { return .skipped }
                guard expectedQuery == self.queryToken(for: current) else { return .ambiguous }
                return await self.persistSelectedLookup(lookup, track: current)
            }
            if let mutationCoordinator {
                return try await mutationCoordinator.run(
                    kind: .enrichmentCommit, targetIDs: [request.trackID.uuidString], commit
                )
            }
            return await commit()
        } catch is CancellationError {
            return .skipped
        } catch {
            Log.warning("[ImportEnrichment] selected track commit failed: \(error)", category: .import)
            return .failed
        }
    }

    private func withSelectedCompletionNetworkLease(
        _ lookup: () async -> SelectedCompletionLookup
    ) async throws -> SelectedCompletionLookup {
        let acquisition = await backgroundLender.acquireLease(
            domain: .importEnrichment, priority: .userRequested, resources: [.network],
            waitTimeout: Self.leaseWaitTimeout
        )
        defer { acquisition.lease?.release() }
        try Task.checkCancellation()
        return await lookup()
    }

    private func persistSelectedLookup(_ lookup: SelectedCompletionLookup, track: Track) async -> SelectedCompletionPartResult {
        selectedPersistingTrackIDs.insert(track.id)
        defer { selectedPersistingTrackIDs.remove(track.id) }
        let reason = "selectedTrackCompletion"
        let result: LibraryTrackPersistenceResult
        let rollback: () -> Void
        let part: ImportEnrichmentPart
        switch lookup {
        case .lyrics(let text):
            let previous = track.ttmlLyricText
            track.ttmlLyricText = text
            rollback = {
                if track.allowsAutomaticLyrics, track.ttmlLyricText == text { track.ttmlLyricText = previous }
            }
            part = .lyrics
            result = await repository.persistTrackMetaAndLyrics([track], reason: reason)
        case .artwork(let artwork):
            let previous = track.artworkData
            let wasSelected = track.artworkIsUserSelected
            track.artworkData = artwork
            track.artworkIsUserSelected = false
            rollback = {
                if track.artworkIsUserSelected == false, track.artworkData == artwork {
                    track.artworkData = previous
                    track.artworkIsUserSelected = wasSelected
                }
            }
            part = .cover
            result = await repository.persistTrackMetaAndArtwork([track], reason: reason)
        case .metadata(var detail):
            if track.mediaSelection?.albumTitle?.isEmpty == false { detail.album = nil }
            detail.description = nil
            detail.qqMusicSongMid = nil
            let previous = SelectedCompletionMetadataValues(track)
            guard MetadataDetailApplicator.applyMissingFields(detail, to: track) else { return .unmatched }
            let proposed = SelectedCompletionMetadataValues(track)
            rollback = { previous.restore(on: track, ifUnchangedFrom: proposed) }
            part = .trackMetadata
            result = await repository.persistTrackMetaOnly([track], reason: reason)
        case .unresolved(let outcome):
            return outcome
        }
        guard result.persistedTrackIDs.contains(track.id), !result.failedTrackIDs.contains(track.id) else {
            rollback()
            return .failed
        }
        return selectedCompletionNeeds(part, track: track) ? .unmatched : .completed
    }

    private func finishSelectedRequest(
        _ request: ImportEnrichmentPartRequest, outcome: SelectedCompletionPartResult
    ) {
        activeTasks[request] = nil
        runningRequests.remove(request)
        selectedRunningTrackIDs.remove(request.trackID)
        guard !isClosed else { return }

        if let batch = selectedCompletionBatch, batch.id == request.selectedCompletionID {
            var completedTrack = false
            if var remaining = batch.remaining[request.trackID] {
                if !batch.isCancelled || outcome != .skipped {
                    remaining.remove(request.part)
                    completedTrack = remaining.isEmpty
                    batch.remaining[request.trackID] = completedTrack ? nil : remaining
                    if completedTrack { batch.completedCount += 1 }
                }
                if outcome != .completed && outcome != .skipped {
                    batch.findings[request.trackID, default: [:]][request.part] = outcome
                }
            }
            let wasDraining = batch.isDraining
            if batch.isCancelled {
                batch.isDraining = runningRequests.contains { $0.selectedCompletionID == batch.id }
            }
            if completedTrack || (wasDraining && !batch.isDraining) {
                selectedCompletion = batch.snapshot
                if selectedCompletion?.isRunning == false { selectedCompletionBatch = nil }
            }
        }
        drainQueueIfPossible()
        releaseCompletedSessionIfIdle()
    }

    /// Marks a part as running only once its task reached the point of doing
    /// the lookup. While the task waits for background slots the part keeps
    /// its queued `.pending` state.
    private func markRunning(_ request: ImportEnrichmentPartRequest) {
        guard var state = itemStates[request.trackID] else { return }
        guard state.state(for: request.part) == .pending else { return }
        state.setState(.running, for: request.part)
        itemStates[request.trackID] = state
        scheduleProgressRefresh()
    }

    private func start(
        request: ImportEnrichmentPartRequest,
        track: Track,
        state: ImportEnrichmentItemState
    ) {
        let title = state.title
        let artist = state.artist
        let album = state.album
        let duration = track.duration > 0 ? track.duration : nil
        let attempt = state.attempts(for: request.part)
        let albumArtist = track.audioProgramAlbum?.artist ?? track.albumArtist ?? artist
        let albumScope = track.audioProgramLookupScope.map { "\($0)|\(attempt)" }
        queryTokens[request] = queryToken(for: track)

        let task = Task(priority: .utility) {
            let taskStart = ContinuousClock.now
            guard !Task.isCancelled else {
                self.finish(request)
                return
            }
            let acquisition = await self.backgroundLender.acquireLease(
                domain: .importEnrichment,
                priority: .userRequested,
                resources: [.network],
                waitTimeout: Self.leaseWaitTimeout
            )
            let lease = acquisition.lease
            defer { lease?.release() }
            guard !Task.isCancelled else {
                self.finish(request)
                return
            }

            switch acquisition {
            case .granted:
                Log.info(
                    "[ImportEnrichment] background lease granted | \(request.part.rawValue) \(title) - \(artist)",
                    category: .import
                )
            case .timedOut:
                Log.warning(
                    "[ImportEnrichment] background lease wait timed out | continuing \(request.part.rawValue) \(title) - \(artist) without a counted claim",
                    category: .import
                )
            case .unavailable:
                Log.debug(
                    "[ImportEnrichment] background lease unavailable | \(request.part.rawValue) \(title) - \(artist)",
                    category: .import
                )
            }
            self.markRunning(request)
            Log.info(
                "[ImportEnrichment] \(request.part.rawValue) started \(title) - \(artist) | attempt \(attempt)/\(maxAttemptsPerPart)",
                category: request.part == .lyrics ? .lyrics : .import
            )

            switch request.part {
            case .lyrics:
                let outcome = await ImportEnrichmentWorker.fetchLyrics(
                    title: title,
                    artist: artist,
                    album: album,
                    duration: duration,
                    lyricsSearchCoordinator: self.lyricsSearchCoordinator,
                    amllDBService: self.amllDBService
                )
                await self.completeLyrics(request: request, outcome: outcome)
            case .cover:
                let outcome = await ImportEnrichmentWorker.fetchCover(
                    title: title,
                    artist: albumScope == nil ? artist : albumArtist,
                    album: album,
                    duration: duration,
                    qqMusicCoverService: self.qqMusicCoverService,
                    albumPool: self.albumLookups, albumScope: albumScope
                )
                await self.completeCover(request: request, outcome: outcome)
            case .trackMetadata:
                let outcome = await MetadataEnrichmentWorker.fetchTrackMetadata(
                    title: title,
                    artist: artist,
                    album: album,
                    duration: duration
                )
                await self.completeTrackMetadata(request: request, outcome: outcome)
            case .artistMetadata:
                let entries = Self.artistEntriesByCanonical(await self.repository.fetchArtistEntries())
                var results: [ImportArtistMetadataResult] = []
                for target in Self.artistMetadataTargets(for: track, entriesByCanonical: entries) {
                    guard !Task.isCancelled else { break }
                    let outcome = await MetadataEnrichmentWorker.fetchArtistMetadata(name: target.displayName)
                    results.append(ImportArtistMetadataResult(name: target.displayName, outcome: outcome))
                }
                await self.completeArtistMetadata(request: request, results: results)
            case .albumMetadata:
                let outcome = await MetadataEnrichmentWorker.fetchAlbumMetadata(album: album, artist: albumArtist, albumPool: self.albumLookups, albumScope: albumScope)
                await self.completeAlbumMetadata(request: request, outcome: outcome)
            case .artistArtwork:
                let entries = Self.artistEntriesByCanonical(await self.repository.fetchArtistEntries())
                var results: [ImportArtistArtworkResult] = []
                for target in Self.artistArtworkTargets(for: track, entriesByCanonical: entries) {
                    guard !Task.isCancelled else { break }
                    let outcome = await MetadataEnrichmentWorker.fetchArtistArtwork(
                        artist: target.displayName,
                        artistArtworkProviderCoordinator: self.artistArtworkProviderCoordinator
                    )
                    results.append(ImportArtistArtworkResult(name: target.displayName, outcome: outcome))
                }
                await self.completeArtistArtwork(request: request, results: results)
            case .albumArtwork:
                let outcome = await MetadataEnrichmentWorker.fetchAlbumArtwork(
                    album: album,
                    artist: albumArtist,
                    qqMusicCoverService: self.qqMusicCoverService,
                    albumPool: self.albumLookups, albumScope: albumScope
                )
                await self.completeAlbumArtwork(request: request, outcome: outcome)
            case .motionArtwork:
                await self.completeMotionArtwork(request)
            }

            let elapsed = taskStart.duration(to: ContinuousClock.now)
            let elapsedMs = Double(elapsed.components.seconds) * 1000
                + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000
            Log.info(
                "[ImportEnrichment] \(request.part.rawValue) task end \(title) - \(artist) | \(String(format: "%.1f", elapsedMs))ms",
                category: request.part == .lyrics ? .lyrics : .import
            )
        }
        activeTasks[request] = task
    }

    private func completeMotionArtwork(_ request: ImportEnrichmentPartRequest) async {
        guard let work = albumMotionRequests[request.trackID], let musicEnrichmentService else {
            return
        }
        let result: ImportEnrichmentPartState
        do {
            let available = try await musicEnrichmentService.completeAlbumMotion(queries: work.queries)
            result = available ? .completed : .skipped
        } catch is CancellationError {
            result = .skipped
        } catch {
            Log.warning("[ImportEnrichment] motion artwork: \(error.localizedDescription)", category: .import)
            result = .failed
        }
        guard !isClosed, runningRequests.contains(request), var state = itemStates[request.trackID] else { return }
        state.setState(result, for: .motionArtwork)
        itemStates[request.trackID] = state
        finish(request)
    }

    private func completeLyrics(
        request: ImportEnrichmentPartRequest,
        outcome: ImportLyricsLookupOutcome
    ) async {
        guard acceptsResult(for: request) else { return }
        guard !isClosed, !Task.isCancelled else {
            finish(request)
            return
        }
        guard let track = trackByID[request.trackID], var state = itemStates[request.trackID] else {
            finish(request)
            return
        }

        var shouldRequeue = false
        switch outcome {
        case .completed(let ttml):
            if Self.needsLyrics(track) {
                bufferFlushPatch(
                    trackID: request.trackID,
                    title: state.title,
                    artist: state.artist
                ) { patch in
                    patch.ttmlLyricText = ttml
                    patch.lyricShouldFlush = true
                }
                state.setState(.flushPending, for: .lyrics)
                Log.info(
                    "[ImportEnrichment] lyrics buffered \(state.title) - \(state.artist)",
                    category: .lyrics
                )
            } else {
                state.setState(.skipped, for: .lyrics)
                Log.info(
                    "[ImportEnrichment] lyrics skipped \(state.title) - \(state.artist) | already filled before save",
                    category: .lyrics
                )
            }
        case .noResults:
            state.setState(.noResults, for: .lyrics)
            Log.warning(
                "[ImportEnrichment] lyrics no-results \(state.title) - \(state.artist)",
                category: .lyrics
            )
        case .failed(let message):
            shouldRequeue = shouldRetry(part: .lyrics, state: state)
            if shouldRequeue {
                state.setState(.pending, for: .lyrics)
                Log.warning(
                    "[ImportEnrichment] lyrics failed \(state.title) - \(state.artist) | retrying: \(message)",
                    category: .lyrics
                )
            } else {
                state.setState(.failed, for: .lyrics)
                Log.warning(
                    "[ImportEnrichment] lyrics failed \(state.title) - \(state.artist): \(message)",
                    category: .lyrics
                )
            }
        }

        itemStates[request.trackID] = state
        scheduleFlushIfNeeded(reason: "lyrics_result")
        finish(request, requeue: shouldRequeue)
    }

    private func completeCover(
        request: ImportEnrichmentPartRequest,
        outcome: ImportCoverLookupOutcome
    ) async {
        guard acceptsResult(for: request) else { return }
        guard !isClosed, !Task.isCancelled else {
            finish(request)
            return
        }
        guard let track = trackByID[request.trackID], var state = itemStates[request.trackID] else {
            finish(request)
            return
        }

        var shouldRequeue = false
        switch outcome {
        case .completed(let data):
            if let program = track.audioProgramAlbum, track.artworkIsUserSelected != true {
                let applied = await applyAlbumArtworkData(data, album: track.album, artist: program.artist, program: program)
                state.setState(applied || track.hasArtwork ? .completed : .failed, for: .cover)
                track.artworkNeedsUpgrade = false
            } else if !track.hasArtwork || track.artworkNeedsUpgrade {
                bufferFlushPatch(
                    trackID: request.trackID,
                    title: state.title,
                    artist: state.artist
                ) { patch in
                    patch.artworkData = data
                    patch.coverShouldFlush = true
                }
                state.setState(.flushPending, for: .cover)
                Log.info(
                    "[ImportEnrichment] cover buffered \(state.title) - \(state.artist)",
                    category: .import
                )
            } else {
                state.setState(.skipped, for: .cover)
                Log.info(
                    "[ImportEnrichment] cover skipped \(state.title) - \(state.artist) | already filled before save",
                    category: .import
                )
            }
        case .noResults:
            if track.hasArtwork {
                // The file's embedded cover survived import; an online
                // miss is not a failure.
                state.setState(.skipped, for: .cover)
                Log.info(
                    "[ImportEnrichment] cover no-results \(state.title) - \(state.artist) | embedded artwork present",
                    category: .import
                )
            } else {
                state.setState(.noResults, for: .cover)
                Log.warning(
                    "[ImportEnrichment] cover no-results \(state.title) - \(state.artist)",
                    category: .import
                )
            }
            track.artworkNeedsUpgrade = false
        case .failed(let message):
            shouldRequeue = shouldRetry(part: .cover, state: state)
            if shouldRequeue {
                state.setState(.pending, for: .cover)
                Log.warning(
                    "[ImportEnrichment] cover failed \(state.title) - \(state.artist) | retrying: \(message)",
                    category: .import
                )
            } else if track.hasArtwork {
                track.artworkNeedsUpgrade = false
                state.setState(.skipped, for: .cover)
                Log.info(
                    "[ImportEnrichment] cover failed \(state.title) - \(state.artist) | embedded artwork present: \(message)",
                    category: .import
                )
            } else {
                state.setState(.failed, for: .cover)
                Log.warning(
                    "[ImportEnrichment] cover failed \(state.title) - \(state.artist): \(message)",
                    category: .import
                )
            }
        }

        itemStates[request.trackID] = state
        scheduleFlushIfNeeded(reason: "cover_result")
        finish(request, requeue: shouldRequeue)
    }

    private func completeTrackMetadata(
        request: ImportEnrichmentPartRequest,
        outcome: ImportTrackMetadataOutcome
    ) async {
        guard acceptsResult(for: request) else { return }
        guard !isClosed, !Task.isCancelled else {
            finish(request)
            return
        }
        guard let _ = trackByID[request.trackID], var state = itemStates[request.trackID] else {
            finish(request)
            return
        }

        var shouldRequeue = false
        var shouldEnqueueDiscoveredAlbumMetadata = false
        var shouldEnqueueDiscoveredAlbumArtwork = false
        switch outcome {
        case .completed(let detail):
            if let freshTrack = trackByID[request.trackID] {
                let previousAlbum = state.album
                let newSourceMatch = freshTrack.recordProgramMetadataMatch(detail)
                let changed = MetadataDetailCoordinator.shared.applyMissingFields(detail, to: freshTrack)
                if changed || newSourceMatch {
                    bufferFlushPatch(
                        trackID: request.trackID,
                        title: state.title,
                        artist: state.artist
                    ) { patch in
                        patch.hasNewSourceMatch = newSourceMatch
                        patch.album = freshTrack.album
                        patch.userDescription = freshTrack.userDescription
                        patch.genreTags = freshTrack.genreTags
                        patch.language = freshTrack.language
                        patch.labelOrCompany = freshTrack.labelOrCompany
                        patch.releaseDate = freshTrack.releaseDate
                        patch.qqMusicSongMid = freshTrack.qqMusicSongMid
                        patch.trackMetadataShouldFlush = true
                    }
                    state.setState(.flushPending, for: .trackMetadata)
                    if MetadataDetailApplicator.shouldFillMissingAlbum(previousAlbum),
                       !LibraryNormalization.isUnknownAlbum(freshTrack.album) {
                        state.album = freshTrack.album
                        let albumDedupKey = "\(LibraryNormalization.normalizeArtist(state.artist))•\(LibraryNormalization.normalizedAlbumKey(album: freshTrack.album))"
                        let albumEntries = Self.albumEntriesByCanonical(await repository.fetchAlbumEntries())
                        guard acceptsResult(for: request), let latest = itemStates[request.trackID] else { return }
                        var updated = latest
                        updated.album = freshTrack.album
                        updated.setState(.flushPending, for: .trackMetadata)
                        state = updated
                        shouldEnqueueDiscoveredAlbumMetadata =
                            state.hasRecordedState(for: .albumMetadata)
                            &&
                            state.state(for: .albumMetadata) == .skipped
                            && !enqueuedAlbumMetadata.contains(albumDedupKey)
                            && Self.albumMetadataNeedsEnrichment(
                                album: freshTrack.album,
                                entriesByCanonical: albumEntries
                            )
                        shouldEnqueueDiscoveredAlbumArtwork =
                            state.hasRecordedState(for: .albumArtwork)
                            &&
                            state.state(for: .albumArtwork) == .skipped
                            && !enqueuedAlbumArtwork.contains(albumDedupKey)
                            && Self.albumArtworkNeedsEnrichment(
                                album: freshTrack.album,
                                entriesByCanonical: albumEntries
                            )
                        if shouldEnqueueDiscoveredAlbumMetadata {
                            enqueuedAlbumMetadata.insert(albumDedupKey)
                            state.setState(.pending, for: .albumMetadata)
                        }
                        if shouldEnqueueDiscoveredAlbumArtwork {
                            enqueuedAlbumArtwork.insert(albumDedupKey)
                            state.setState(.pending, for: .albumArtwork)
                        }
                    }
                    Log.info(
                        "[ImportEnrichment] trackMetadata buffered \(state.title) - \(state.artist)",
                        category: .import
                    )
                } else {
                    state.setState(.skipped, for: .trackMetadata)
                    Log.info(
                        "[ImportEnrichment] trackMetadata skipped \(state.title) - \(state.artist) | no fields to fill",
                        category: .import
                    )
                }
            } else {
                state.setState(.skipped, for: .trackMetadata)
            }
        case .noResults:
            state.setState(.noResults, for: .trackMetadata)
            Log.warning(
                "[ImportEnrichment] trackMetadata no-results \(state.title) - \(state.artist)",
                category: .import
            )
        case .failed(let message):
            shouldRequeue = shouldRetry(part: .trackMetadata, state: state)
            if shouldRequeue {
                state.setState(.pending, for: .trackMetadata)
                Log.warning(
                    "[ImportEnrichment] trackMetadata failed \(state.title) - \(state.artist) | retrying: \(message)",
                    category: .import
                )
            } else {
                state.setState(.failed, for: .trackMetadata)
                Log.warning(
                    "[ImportEnrichment] trackMetadata failed \(state.title) - \(state.artist): \(message)",
                    category: .import
                )
            }
        }

        itemStates[request.trackID] = state
        if shouldEnqueueDiscoveredAlbumMetadata {
            enqueuePart(.albumMetadata, for: request.trackID)
        }
        if shouldEnqueueDiscoveredAlbumArtwork {
            enqueuePart(.albumArtwork, for: request.trackID)
        }
        scheduleFlushIfNeeded(reason: "trackMetadata_result")
        finish(request, requeue: shouldRequeue)
    }

    private func completeArtistMetadata(
        request: ImportEnrichmentPartRequest,
        results: [ImportArtistMetadataResult]
    ) async {
        guard acceptsResult(for: request) else { return }
        guard !isClosed, !Task.isCancelled else {
            finish(request)
            return
        }
        guard let _ = trackByID[request.trackID], var state = itemStates[request.trackID] else {
            finish(request)
            return
        }

        var hasCompleted = false
        var failureMessage: String?
        for result in results {
            switch result.outcome {
            case .completed(let detail):
                hasCompleted = true
                if await applyArtistMetadataDetail(detail, artist: result.name) {
                    Log.info(
                        "[ImportEnrichment] artistMetadata applied \(result.name)",
                        category: .import
                    )
                } else {
                    Log.info(
                        "[ImportEnrichment] artistMetadata skipped \(result.name) | no fields to fill",
                        category: .import
                    )
                }
            case .noResults:
                Log.warning(
                    "[ImportEnrichment] artistMetadata no-results \(result.name)",
                    category: .import
                )
            case .failed(let message):
                failureMessage = message
            }
        }

        var shouldRequeue = false
        if results.isEmpty || hasCompleted {
            state.setState(.completed, for: .artistMetadata)
        } else if let message = failureMessage {
            shouldRequeue = shouldRetry(part: .artistMetadata, state: state)
            if shouldRequeue {
                state.setState(.pending, for: .artistMetadata)
                Log.warning(
                    "[ImportEnrichment] artistMetadata failed \(state.artist) | retrying: \(message)",
                    category: .import
                )
            } else {
                state.setState(.failed, for: .artistMetadata)
                Log.warning(
                    "[ImportEnrichment] artistMetadata failed \(state.artist): \(message)",
                    category: .import
                )
            }
        } else {
            state.setState(.noResults, for: .artistMetadata)
        }

        finishEntryPart(request, state: state.state(for: .artistMetadata), requeue: shouldRequeue)
    }

    private func completeAlbumMetadata(
        request: ImportEnrichmentPartRequest,
        outcome: ImportAlbumMetadataOutcome
    ) async {
        guard acceptsResult(for: request) else { return }
        guard !isClosed, !Task.isCancelled else {
            finish(request)
            return
        }
        guard let _ = trackByID[request.trackID], var state = itemStates[request.trackID] else {
            finish(request)
            return
        }

        var shouldRequeue = false
        switch outcome {
        case .completed(let detail):
            if await applyAlbumMetadataDetail(detail, album: state.album,
                artist: trackByID[request.trackID]?.audioProgramAlbum?.artist ?? state.artist,
                program: trackByID[request.trackID]?.audioProgramAlbum) {
                Log.info(
                    "[ImportEnrichment] albumMetadata applied \(state.album)",
                    category: .import
                )
            } else {
                Log.info(
                    "[ImportEnrichment] albumMetadata skipped \(state.album) | no fields to fill",
                    category: .import
                )
            }
            state.setState(.completed, for: .albumMetadata)
        case .noResults:
            state.setState(.noResults, for: .albumMetadata)
            Log.warning(
                "[ImportEnrichment] albumMetadata no-results \(state.album)",
                category: .import
            )
        case .failed(let message):
            shouldRequeue = shouldRetry(part: .albumMetadata, state: state)
            if shouldRequeue {
                state.setState(.pending, for: .albumMetadata)
                Log.warning(
                    "[ImportEnrichment] albumMetadata failed \(state.album) | retrying: \(message)",
                    category: .import
                )
            } else {
                state.setState(.failed, for: .albumMetadata)
                Log.warning(
                    "[ImportEnrichment] albumMetadata failed \(state.album): \(message)",
                    category: .import
                )
            }
        }

        finishEntryPart(request, state: state.state(for: .albumMetadata), requeue: shouldRequeue)
    }

    private func completeArtistArtwork(
        request: ImportEnrichmentPartRequest,
        results: [ImportArtistArtworkResult]
    ) async {
        guard acceptsResult(for: request) else { return }
        guard !isClosed, !Task.isCancelled else {
            finish(request)
            return
        }
        guard let _ = trackByID[request.trackID], var state = itemStates[request.trackID] else {
            finish(request)
            return
        }

        var hasCompleted = false
        var failureMessage: String?
        for result in results {
            switch result.outcome {
            case .completed(let data):
                hasCompleted = true
                if await applyArtistArtworkData(data, artist: result.name) {
                    Log.info(
                        "[ImportEnrichment] artistArtwork applied \(result.name)",
                        category: .import
                    )
                } else {
                    Log.info(
                        "[ImportEnrichment] artistArtwork skipped \(result.name) | already present",
                        category: .import
                    )
                }
            case .noResults:
                Log.warning(
                    "[ImportEnrichment] artistArtwork no-results \(result.name)",
                    category: .import
                )
            case .failed(let message):
                failureMessage = message
            }
        }

        var shouldRequeue = false
        if results.isEmpty || hasCompleted {
            state.setState(.completed, for: .artistArtwork)
        } else if let message = failureMessage {
            // Only transient failures retry; a miss for every name is final.
            shouldRequeue = shouldRetry(part: .artistArtwork, state: state)
            if shouldRequeue {
                state.setState(.pending, for: .artistArtwork)
                Log.warning(
                    "[ImportEnrichment] artistArtwork failed \(state.artist) | retrying: \(message)",
                    category: .import
                )
            } else {
                state.setState(.failed, for: .artistArtwork)
                Log.warning(
                    "[ImportEnrichment] artistArtwork failed \(state.artist): \(message)",
                    category: .import
                )
            }
        } else {
            state.setState(.noResults, for: .artistArtwork)
        }

        finishEntryPart(request, state: state.state(for: .artistArtwork), requeue: shouldRequeue)
    }

    private func completeAlbumArtwork(
        request: ImportEnrichmentPartRequest,
        outcome: ImportAlbumArtworkOutcome
    ) async {
        guard acceptsResult(for: request) else { return }
        guard !isClosed, !Task.isCancelled else {
            finish(request)
            return
        }
        guard let _ = trackByID[request.trackID], var state = itemStates[request.trackID] else {
            finish(request)
            return
        }

        var shouldRequeue = false
        switch outcome {
        case .completed(let data):
            if await applyAlbumArtworkData(data, album: state.album,
                artist: trackByID[request.trackID]?.audioProgramAlbum?.artist ?? state.artist,
                program: trackByID[request.trackID]?.audioProgramAlbum) {
                Log.info(
                    "[ImportEnrichment] albumArtwork applied \(state.album)",
                    category: .import
                )
            } else {
                Log.info(
                    "[ImportEnrichment] albumArtwork skipped \(state.album) | already present",
                    category: .import
                )
            }
            state.setState(.completed, for: .albumArtwork)
        case .noResults:
            state.setState(.noResults, for: .albumArtwork)
            Log.warning(
                "[ImportEnrichment] albumArtwork no-results \(state.album)",
                category: .import
            )
        case .failed(let message):
            shouldRequeue = shouldRetry(part: .albumArtwork, state: state)
            if shouldRequeue {
                state.setState(.pending, for: .albumArtwork)
                Log.warning(
                    "[ImportEnrichment] albumArtwork failed \(state.album) | retrying: \(message)",
                    category: .import
                )
            } else {
                state.setState(.failed, for: .albumArtwork)
                Log.warning(
                    "[ImportEnrichment] albumArtwork failed \(state.album): \(message)",
                    category: .import
                )
            }
        }

        finishEntryPart(request, state: state.state(for: .albumArtwork), requeue: shouldRequeue)
    }

    private func finishEntryPart(
        _ request: ImportEnrichmentPartRequest, state result: ImportEnrichmentPartState, requeue: Bool
    ) {
        guard !isClosed, !Task.isCancelled, runningRequests.contains(request),
              var current = itemStates[request.trackID] else { return }
        current.setState(result, for: request.part)
        itemStates[request.trackID] = current
        finish(request, requeue: requeue)
    }

    private func shouldRetry(part: ImportEnrichmentPart, state: ImportEnrichmentItemState) -> Bool {
        state.attempts(for: part) < maxAttemptsPerPart
    }

    private func bufferFlushPatch(
        trackID: UUID,
        title: String,
        artist: String,
        mutate: (inout PendingTrackEnrichmentPatch) -> Void
    ) {
        var patch = pendingFlushPatches[trackID] ?? PendingTrackEnrichmentPatch(trackID: trackID)
        mutate(&patch)
        pendingFlushPatches[trackID] = patch
        Log.info(
            "[ImportEnrichment] batch buffered \(title) - \(artist) | pendingTracks=\(pendingFlushPatches.count)",
            category: .import
        )
    }

    /// Resolves a part whose buffered flush became non-effective because a
    /// parallel writer (for example playback lyrics loading or legacy LRC
    /// migration in `LyricsViewModel`) already filled the value. Without
    /// this the part would stay `.flushPending` forever after its patch is
    /// dropped, leaving the session stuck with outstanding work.
    private func markSupersededFlushPart(_ part: ImportEnrichmentPart, for trackID: UUID) {
        guard var state = itemStates[trackID], state.state(for: part) == .flushPending else { return }
        state.setState(.skipped, for: part)
        itemStates[trackID] = state
        if state.isTerminal {
            trackByID[trackID] = nil
        }
    }

    /// Safety net: while patches wait for a flush, periodically verify that
    /// a flush is actually scheduled. Any scheduling hole (cancelled task,
    /// stale flag) is recovered by forcing a flush directly. Also emits
    /// diagnostics when KMGCCC_ENRICHMENT_DEBUG=1.
    private var flushWatchdogTask: Task<Void, Never>?
    private var isClosed = false

    /// Session teardown: cancel and await every enrichment worker and
    /// persistence task before the ModelContainer is released. SwiftData
    /// traps — not throws — when a dangling ModelContext is touched.
    func quiesce() async {
        captureSavedStates()
        let pendingSelectedPreparation = selectedCompletionPreparation
        pendingSelectedPreparation?.cancel()
        selectedCompletionPreparation = nil
        isClosed = true
        progressRefreshTask?.cancel()
        progressRefreshTask = nil
        resumeTask?.cancel()
        let pendingResumeTask = resumeTask
        resumeTask = nil
        ledgerDebounceTask?.cancel()
        ledgerDebounceTask = nil
        persistSavedStates()
        albumLookups.close()
        queryTokens.removeAll()
        flushTask?.cancel()
        let pendingFlushTask = flushTask
        flushTask = nil
        flushWatchdogTask?.cancel()
        let pendingWatchdogTask = flushWatchdogTask
        flushWatchdogTask = nil

        let activeTasks = Array(self.activeTasks.values)
        activeTasks.forEach { $0.cancel() }
        self.activeTasks.removeAll()
        queue.removeAll()
        queuedRequests.removeAll()
        runningRequests.removeAll()
        selectedRunningTrackIDs.removeAll()
        albumMotionRequests.removeAll()
        pendingFlushPatches.removeAll()
        isFlushing = false

        for task in activeTasks {
            await task.value
        }
        await pendingFlushTask?.value
        await pendingWatchdogTask?.value
        await pendingResumeTask?.value
        await pendingSelectedPreparation?.value
        await ledgerWriteTask?.value
    }

    /// Idempotent compatibility entry point for session teardown callers.
    func close() async {
        await quiesce()
    }

    private func armFlushWatchdogIfNeeded() {
        guard flushWatchdogTask == nil, !isClosed else { return }
        flushWatchdogTask = Task { @MainActor in
            while !Task.isCancelled, !isClosed {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled else { break }
                guard pendingFlushPatches.isEmpty == false else {
                    // Heal state/patch desync: a part still marked
                    // flushPending whose patch is already gone would pin
                    // the session in "待提交" forever. Handlers always
                    // buffer the patch and set the state atomically on the
                    // main actor, so flushPending-without-patch is always
                    // a stale residue.
                    var healed = 0
                    for (trackID, state) in itemStates {
                        var mutableState = state
                        var touched = false
                        for part in [ImportEnrichmentPart.lyrics, .cover, .trackMetadata]
                        where mutableState.state(for: part) == .flushPending {
                            mutableState.setState(.skipped, for: part)
                            touched = true
                        }
                        if touched {
                            itemStates[trackID] = mutableState
                            healed += 1
                            if mutableState.isTerminal {
                                trackByID[trackID] = nil
                            }
                        }
                    }
                    if healed > 0 {
                        enrichmentDebugLog("watchdog: healed \(healed) track(s) with stale flushPending state and no patch")
                        Log.warning(
                            "[ImportEnrichment] watchdog healed \(healed) stale flush-pending track(s)",
                            category: .import
                        )
                        refreshProgress()
                    }
                    if hasOutstandingWork == false { break }
                    continue
                }
                if isFlushing == false, flushTask == nil {
                    enrichmentDebugLog(
                        "watchdog: no flush scheduled with \(pendingFlushPatches.count) pending patch(es); forcing flush"
                    )
                    await flushBufferedUpdates(reason: "watchdog_force")
                }
                if hasOutstandingWork == false { break }
            }
            flushWatchdogTask = nil
        }
    }

    /// Direct file logging that bypasses os_log privacy redaction, for
    /// field diagnosis of stuck flush states. Enabled only when
    /// KMGCCC_ENRICHMENT_DEBUG=1 is present at process launch.
    private nonisolated func enrichmentDebugLog(_ message: String) {
        guard ProcessInfo.processInfo.environment["KMGCCC_ENRICHMENT_DEBUG"] == "1" else { return }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        let url = URL(fileURLWithPath: "/tmp/kmgccc_enrichment_debug.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: false, encoding: .utf8)
        }
    }

    private func scheduleFlushIfNeeded(reason: String) {
        guard pendingFlushPatches.isEmpty == false else { return }
        enrichmentDebugLog(
            "scheduleFlush reason=\(reason) pending=\(pendingFlushPatches.count) queue=\(queue.count) running=\(runningRequests.count) flushTask=\(flushTask != nil) isFlushing=\(isFlushing)"
        )
        armFlushWatchdogIfNeeded()

        if pendingFlushPatches.count >= flushBatchSize {
            flushTask?.cancel()
            flushTask = nil
            flushTask = Task { @MainActor in
                await flushBufferedUpdates(reason: "threshold:\(reason)")
            }
            return
        }

        if queue.isEmpty && runningRequests.isEmpty {
            flushTask?.cancel()
            flushTask = nil
            flushTask = Task { @MainActor in
                await flushBufferedUpdates(reason: "idle:\(reason)")
            }
            return
        }

        guard flushTask == nil else { return }
        flushTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: flushDebounceNanoseconds)
            await flushBufferedUpdates(reason: "debounce:\(reason)")
        }
    }

    private func flushBufferedUpdates(reason: String) async {
        guard !isClosed else { return }
        guard isFlushing == false else { return }
        guard pendingFlushPatches.isEmpty == false else { return }

        isFlushing = true
        flushTask?.cancel()
        flushTask = nil

        let patches = pendingFlushPatches
        let trackIDs = Array(patches.keys).sorted { $0.uuidString < $1.uuidString }
        Log.info(
            "[ImportEnrichment] batch flush start reason=\(reason) tracks=\(trackIDs.count)",
            category: .import
        )

        struct PendingRevert {
            let lyrics: String?
            let artworkData: Data?
            let album: String
            let userDescription: String
            let genreTags: [String]
            let language: String
            let labelOrCompany: String
            let releaseDate: Date?
            let qqMusicSongMid: String?
        }

        var touchedTracks: [Track] = []
        var revertByTrackID: [UUID: PendingRevert] = [:]
        var effectivePatches: [UUID: PendingTrackEnrichmentPatch] = [:]

        for trackID in trackIDs {
            guard let track = trackByID[trackID], let patch = patches[trackID] else {
                // The track entry was released while its patch was pending.
                // Drop the orphaned patch and resolve any flushPending parts
                // so the session can still reach a terminal state.
                if patches[trackID] != nil {
                    pendingFlushPatches.removeValue(forKey: trackID)
                    if var orphanedState = itemStates[trackID] {
                        for part in [ImportEnrichmentPart.lyrics, .cover, .trackMetadata]
                        where orphanedState.state(for: part) == .flushPending {
                            orphanedState.setState(.skipped, for: part)
                        }
                        itemStates[trackID] = orphanedState
                    }
                }
                continue
            }
            var effectivePatch = patch
            revertByTrackID[trackID] = PendingRevert(
                lyrics: track.ttmlLyricText,
                artworkData: track.artworkData,
                album: track.album,
                userDescription: track.userDescription,
                genreTags: track.genreTags,
                language: track.language,
                labelOrCompany: track.labelOrCompany,
                releaseDate: track.releaseDate,
                qqMusicSongMid: track.qqMusicSongMid
            )

            if patch.lyricShouldFlush {
                if Self.needsLyrics(track), let ttml = patch.ttmlLyricText {
                    track.ttmlLyricText = ttml
                } else {
                    effectivePatch.ttmlLyricText = nil
                    effectivePatch.lyricShouldFlush = false
                    markSupersededFlushPart(.lyrics, for: trackID)
                }
            }
            if patch.coverShouldFlush {
                let canReplace = track.artworkIsUserSelected != true && (!track.hasArtwork || track.artworkNeedsUpgrade)
                if canReplace,
                   let artworkData = patch.artworkData,
                   ArtworkDataNormalizer.isHigherResolution(
                       artworkData,
                       than: track.loadArtworkDataIfNeeded()
                   ) {
                    track.artworkData = artworkData
                    track.artworkIsUserSelected = false
                } else {
                    effectivePatch.artworkData = nil
                    effectivePatch.coverShouldFlush = false
                    markSupersededFlushPart(.cover, for: trackID)
                }
                track.artworkNeedsUpgrade = false
            }
            if patch.trackMetadataShouldFlush {
                var hasMetadataFieldToFlush = patch.hasNewSourceMatch
                if let album = patch.album, track.mediaSelection?.albumTitle?.isEmpty != false {
                    if !track.isMetadataFieldManual("album") && (track.album == album || MetadataDetailApplicator.shouldFillMissingAlbum(track.album)) {
                        track.album = album
                        hasMetadataFieldToFlush = true
                    } else {
                        effectivePatch.album = nil
                    }
                }
                if let desc = patch.userDescription {
                    if !track.isMetadataFieldManual("description") && (track.userDescription == desc || track.userDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                        track.userDescription = desc
                        hasMetadataFieldToFlush = true
                    } else {
                        effectivePatch.userDescription = nil
                    }
                }
                if let tags = patch.genreTags {
                    if !track.isMetadataFieldManual("genreTags") && (track.genreTags == tags || track.genreTags.isEmpty) {
                        track.genreTags = tags
                        hasMetadataFieldToFlush = true
                    } else {
                        effectivePatch.genreTags = nil
                    }
                }
                if let lang = patch.language {
                    if !track.isMetadataFieldManual("language") && (track.language == lang || track.language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                        track.language = lang
                        hasMetadataFieldToFlush = true
                    } else {
                        effectivePatch.language = nil
                    }
                }
                if let label = patch.labelOrCompany {
                    if !track.isMetadataFieldManual("labelOrCompany") && (track.labelOrCompany == label || track.labelOrCompany.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                        track.labelOrCompany = label
                        hasMetadataFieldToFlush = true
                    } else {
                        effectivePatch.labelOrCompany = nil
                    }
                }
                if let date = patch.releaseDate {
                    if !track.isMetadataFieldManual("releaseDate") && (track.releaseDate == date || track.releaseDate == nil) {
                        track.releaseDate = date
                        hasMetadataFieldToFlush = true
                    } else {
                        effectivePatch.releaseDate = nil
                    }
                }
                if let mid = patch.qqMusicSongMid {
                    if !track.isMetadataFieldManual("qqMusicSongMid") && (track.qqMusicSongMid == mid || (track.qqMusicSongMid?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)) {
                        track.qqMusicSongMid = mid
                        hasMetadataFieldToFlush = true
                    } else {
                        effectivePatch.qqMusicSongMid = nil
                    }
                }
                effectivePatch.trackMetadataShouldFlush = hasMetadataFieldToFlush
                if !hasMetadataFieldToFlush {
                    markSupersededFlushPart(.trackMetadata, for: trackID)
                }
            }

            let hasEffectiveFlush = effectivePatch.lyricShouldFlush
                || effectivePatch.coverShouldFlush
                || effectivePatch.trackMetadataShouldFlush

            if hasEffectiveFlush {
                touchedTracks.append(track)
                effectivePatches[trackID] = effectivePatch
            } else {
                if var state = itemStates[trackID] {
                    if patch.lyricShouldFlush, state.state(for: .lyrics) == .flushPending {
                        state.setState(.skipped, for: .lyrics)
                    }
                    if patch.coverShouldFlush, state.state(for: .cover) == .flushPending {
                        state.setState(.skipped, for: .cover)
                    }
                    if patch.trackMetadataShouldFlush, state.state(for: .trackMetadata) == .flushPending {
                        state.setState(.skipped, for: .trackMetadata)
                    }
                    itemStates[trackID] = state
                    if state.isTerminal {
                        trackByID[trackID] = nil
                    }
                }
                pendingFlushPatches.removeValue(forKey: trackID)
            }
        }

        guard !touchedTracks.isEmpty else {
            refreshProgress()
            Log.info(
                "[ImportEnrichment] batch flush complete reason=\(reason) persisted=0 failed=0",
                category: .import
            )
            isFlushing = false
            drainQueueIfPossible()
            if pendingFlushPatches.isEmpty == false {
                Log.warning(
                    "[ImportEnrichment] flush ended with \(pendingFlushPatches.count) unresolved patch(es)",
                    category: .import
                )
            }
            return
        }

        let metaOnlyTracks = touchedTracks.filter { track in
            guard let patch = effectivePatches[track.id] else { return false }
            return patch.trackMetadataShouldFlush && !patch.lyricShouldFlush && !patch.coverShouldFlush
        }
        let lyricOnlyTracks = touchedTracks.filter { track in
            guard let patch = effectivePatches[track.id] else { return false }
            return patch.lyricShouldFlush && !patch.coverShouldFlush && !patch.trackMetadataShouldFlush
        }
        let coverOnlyTracks = touchedTracks.filter { track in
            guard let patch = effectivePatches[track.id] else { return false }
            return !patch.lyricShouldFlush && patch.coverShouldFlush && !patch.trackMetadataShouldFlush
        }
        let lyricAndCoverTracks = touchedTracks.filter { track in
            guard let patch = effectivePatches[track.id] else { return false }
            return patch.lyricShouldFlush && patch.coverShouldFlush && !patch.trackMetadataShouldFlush
        }
        let metaAndLyricTracks = touchedTracks.filter { track in
            guard let patch = effectivePatches[track.id] else { return false }
            return patch.trackMetadataShouldFlush && patch.lyricShouldFlush && !patch.coverShouldFlush
        }
        let metaAndCoverTracks = touchedTracks.filter { track in
            guard let patch = effectivePatches[track.id] else { return false }
            return patch.trackMetadataShouldFlush && !patch.lyricShouldFlush && patch.coverShouldFlush
        }
        let metaLyricAndCoverTracks = touchedTracks.filter { track in
            guard let patch = effectivePatches[track.id] else { return false }
            return patch.trackMetadataShouldFlush && patch.lyricShouldFlush && patch.coverShouldFlush
        }

        let persistBatches: @MainActor () async -> (persisted: Set<UUID>, failed: Set<UUID>) = {
            var persistedTrackIDs: Set<UUID> = []
            var failedTrackIDs: Set<UUID> = []

            // close() can only interleave at these suspension points; bail out
            // before touching the repository again once the session is gone.
            if !metaOnlyTracks.isEmpty {
                let result = await self.repository.persistTrackMetaOnly(
                    metaOnlyTracks,
                    reason: "importEnrichmentMetadata"
                )
                persistedTrackIDs.formUnion(result.persistedTrackIDs)
                failedTrackIDs.formUnion(result.failedTrackIDs)
            }
            guard !self.isClosed else { return (persistedTrackIDs, failedTrackIDs) }
            if !lyricOnlyTracks.isEmpty {
                let result = await self.repository.persistTrackMetaAndLyrics(
                    lyricOnlyTracks,
                    reason: "importEnrichmentLyrics"
                )
                persistedTrackIDs.formUnion(result.persistedTrackIDs)
                failedTrackIDs.formUnion(result.failedTrackIDs)
            }
            guard !self.isClosed else { return (persistedTrackIDs, failedTrackIDs) }
            if !coverOnlyTracks.isEmpty {
                let result = await self.repository.persistTrackMetaAndArtwork(
                    coverOnlyTracks,
                    reason: "importEnrichmentArtwork"
                )
                persistedTrackIDs.formUnion(result.persistedTrackIDs)
                failedTrackIDs.formUnion(result.failedTrackIDs)
            }
            guard !self.isClosed else { return (persistedTrackIDs, failedTrackIDs) }
            if !lyricAndCoverTracks.isEmpty {
                let result = await self.repository.persistTrackMetaLyricsAndArtwork(
                    lyricAndCoverTracks,
                    reason: "importEnrichmentLyricsArtwork"
                )
                persistedTrackIDs.formUnion(result.persistedTrackIDs)
                failedTrackIDs.formUnion(result.failedTrackIDs)
            }
            guard !self.isClosed else { return (persistedTrackIDs, failedTrackIDs) }
            if !metaAndLyricTracks.isEmpty {
                let result = await self.repository.persistTrackMetaAndLyrics(
                    metaAndLyricTracks,
                    reason: "importEnrichmentMetadataLyrics"
                )
                persistedTrackIDs.formUnion(result.persistedTrackIDs)
                failedTrackIDs.formUnion(result.failedTrackIDs)
            }
            guard !self.isClosed else { return (persistedTrackIDs, failedTrackIDs) }
            if !metaAndCoverTracks.isEmpty {
                let result = await self.repository.persistTrackMetaAndArtwork(
                    metaAndCoverTracks,
                    reason: "importEnrichmentMetadataArtwork"
                )
                persistedTrackIDs.formUnion(result.persistedTrackIDs)
                failedTrackIDs.formUnion(result.failedTrackIDs)
            }
            guard !self.isClosed else { return (persistedTrackIDs, failedTrackIDs) }
            if !metaLyricAndCoverTracks.isEmpty {
                let result = await self.repository.persistTrackMetaLyricsAndArtwork(
                    metaLyricAndCoverTracks,
                    reason: "importEnrichmentMetadataLyricsArtwork"
                )
                persistedTrackIDs.formUnion(result.persistedTrackIDs)
                failedTrackIDs.formUnion(result.failedTrackIDs)
            }
            return (persistedTrackIDs, failedTrackIDs)
        }

        let commitResult: (persisted: Set<UUID>, failed: Set<UUID>)
        do {
            if let mutationCoordinator {
                commitResult = try await mutationCoordinator.run(
                    kind: .enrichmentCommit,
                    targetIDs: trackIDs.map(\.uuidString)
                ) {
                    await persistBatches()
                }
            } else {
                commitResult = await persistBatches()
            }
        } catch {
            Log.error(
                "[ImportEnrichment] batch commit rejected: \(error)",
                category: .import
            )
            commitResult = ([], Set(touchedTracks.map(\.id)))
        }
        let persistedTrackIDs = commitResult.persisted
        let failedTrackIDs = commitResult.failed
        guard !isClosed else { return }

        for trackID in persistedTrackIDs {
            guard let patch = effectivePatches[trackID], var state = itemStates[trackID] else { continue }
            if patch.lyricShouldFlush, state.state(for: .lyrics) == .flushPending {
                state.setState(.completed, for: .lyrics)
            }
            if patch.coverShouldFlush, state.state(for: .cover) == .flushPending {
                state.setState(.completed, for: .cover)
            }
            if patch.trackMetadataShouldFlush, state.state(for: .trackMetadata) == .flushPending {
                state.setState(.completed, for: .trackMetadata)
            }
            itemStates[trackID] = state
            pendingFlushPatches.removeValue(forKey: trackID)
            if state.isTerminal {
                trackByID[trackID] = nil
            }
        }

        for trackID in failedTrackIDs {
            guard let patch = effectivePatches[trackID], let revert = revertByTrackID[trackID] else { continue }
            if let track = trackByID[trackID] {
                if patch.lyricShouldFlush, track.allowsAutomaticLyrics,
                   track.ttmlLyricText == patch.ttmlLyricText {
                    track.ttmlLyricText = revert.lyrics
                }
                if patch.coverShouldFlush, track.artworkIsUserSelected != true,
                   track.artworkData == patch.artworkData {
                    track.artworkData = revert.artworkData
                }
                if !track.isMetadataFieldManual("album"), let candidate = patch.album,
                   track.album == candidate {
                    track.album = revert.album
                }
                if !track.isMetadataFieldManual("description"), let candidate = patch.userDescription,
                   track.userDescription == candidate {
                    track.userDescription = revert.userDescription
                }
                if !track.isMetadataFieldManual("genreTags"), let candidate = patch.genreTags,
                   track.genreTags == candidate {
                    track.genreTags = revert.genreTags
                }
                if !track.isMetadataFieldManual("language"), let candidate = patch.language,
                   track.language == candidate {
                    track.language = revert.language
                }
                if !track.isMetadataFieldManual("labelOrCompany"), let candidate = patch.labelOrCompany,
                   track.labelOrCompany == candidate {
                    track.labelOrCompany = revert.labelOrCompany
                }
                if !track.isMetadataFieldManual("releaseDate"), let candidate = patch.releaseDate,
                   track.releaseDate == candidate {
                    track.releaseDate = revert.releaseDate
                }
                if !track.isMetadataFieldManual("qqMusicSongMid"), let candidate = patch.qqMusicSongMid,
                   track.qqMusicSongMid == candidate {
                    track.qqMusicSongMid = revert.qqMusicSongMid
                }
            }
            if var state = itemStates[trackID] {
                if patch.lyricShouldFlush, state.state(for: .lyrics) == .flushPending {
                    state.setState(.failed, for: .lyrics)
                }
                if patch.coverShouldFlush, state.state(for: .cover) == .flushPending {
                    state.setState(.failed, for: .cover)
                }
                if patch.trackMetadataShouldFlush, state.state(for: .trackMetadata) == .flushPending {
                    state.setState(.failed, for: .trackMetadata)
                }
                itemStates[trackID] = state
                if state.isTerminal {
                    trackByID[trackID] = nil
                }
            }
            pendingFlushPatches.removeValue(forKey: trackID)
        }

        refreshProgress()
        Log.info(
            "[ImportEnrichment] batch flush complete reason=\(reason) persisted=\(persistedTrackIDs.count) failed=\(failedTrackIDs.count)",
            category: .import
        )
        if !persistedTrackIDs.isEmpty {
            Log.info(
                "[ImportEnrichment] visible refresh notified for \(persistedTrackIDs.count) persisted tracks",
                category: .import
            )
            Log.info(
                "[ImportEnrichmentReload] flush success with \(persistedTrackIDs.count) updated tracks",
                category: .import
            )
        }
        if !failedTrackIDs.isEmpty {
            Log.warning(
                "[ImportEnrichment] persistence flush failed for \(failedTrackIDs.count) tracks",
                category: .import
            )
        }

        isFlushing = false
        drainQueueIfPossible()

        if pendingFlushPatches.isEmpty == false {
            Log.warning(
                "[ImportEnrichment] flush ended with \(pendingFlushPatches.count) unresolved patch(es)",
                category: .import
            )
            for (trackID, patch) in pendingFlushPatches {
                let stateDescription = itemStates[trackID].map {
                    "lyrics=\($0.state(for: .lyrics)) cover=\($0.state(for: .cover)) meta=\($0.state(for: .trackMetadata))"
                } ?? "<no state>"
                enrichmentDebugLog(
                    "unresolved patch \(trackID.uuidString): lyricShouldFlush=\(patch.lyricShouldFlush) coverShouldFlush=\(patch.coverShouldFlush) metaShouldFlush=\(patch.trackMetadataShouldFlush) | \(stateDescription)"
                )
            }
            scheduleFlushIfNeeded(reason: "post_flush")
        } else {
            releaseCompletedSessionIfIdle()
        }
    }

    private func releaseCompletedSessionIfIdle() {
        guard queue.isEmpty, runningRequests.isEmpty, pendingFlushPatches.isEmpty, isFlushing == false
        else { return }

        guard itemStates.values.allSatisfy(\.isTerminal) else { return }
        captureSavedStates()
        trackByID.removeAll()
        queuedRequests.removeAll()
        runningRequests.removeAll()

        let finishedStates = Array(itemStates.values)
        if finishedStates.isEmpty == false {
            // Keep the most recent completion's value snapshots after releasing
            // Track references, so automation can collect provider outcomes.
            completedPartWarnings = Dictionary(uniqueKeysWithValues: finishedStates.map {
                ($0.trackID, $0.persistsImportParts ? Self.enrichmentWarnings(for: $0) : [])
            })
            let failedTrackIDs = finishedStates.filter(\.hasTerminalFailure).map(\.trackID)
            let summary = ImportEnrichmentCompletionSummary(
                totalCount: finishedStates.count,
                failedCount: failedTrackIDs.count,
                failedTrackIDs: failedTrackIDs
            )
            completionSummary = summary
            scheduleCompletionSummaryDismiss(for: summary)
        }
        itemStates.removeAll()
        enrichmentRows = []
        progress = ImportEnrichmentProgressSnapshot(
            totalEnqueued: 0,
            completedCount: 0,
            failedCount: 0,
            pendingLyricsCount: 0,
            pendingCoverCount: 0,
            pendingTrackMetadataCount: 0,
            pendingArtistMetadataCount: 0,
            pendingAlbumMetadataCount: 0,
            pendingArtistArtworkCount: 0,
            pendingAlbumArtworkCount: 0,
            pendingMotionArtworkCount: 0,
            runningCount: 0,
            flushPendingCount: 0
        )
        Log.info("[ImportEnrichment] idle session released", category: .import)
    }

    private func scheduleCompletionSummaryDismiss(for summary: ImportEnrichmentCompletionSummary) {
        completionSummaryDismissTask?.cancel()
        completionSummaryDismissTask = nil

        // If any song failed, keep the notice persistent so the user can inspect failures.
        guard summary.failedCount == 0 else { return }

        completionSummaryDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            if self?.completionSummary == summary {
                self?.completionSummary = nil
            }
        }
    }

    private func diagnoseStalledQueue(context: String) {
        if queue.isEmpty == false && runningRequests.isEmpty {
            Log.warning(
                "[ImportEnrichment] queue stalled after \(context) | queued=\(queue.count) running=0",
                category: .import
            )
        }
    }

    private func queryToken(for track: Track) -> String {
        let selection = track.mediaSelection.map { "\($0.logicalKey)|\($0.start)|\($0.length)|\($0.timeScale)" } ?? ""
        return "\(track.title)|\(track.artist)|\(track.album)|\(track.albumArtist ?? "")|\(track.duration)|\(selection)"
    }

    private func acceptsResult(for request: ImportEnrichmentPartRequest) -> Bool {
        guard !Task.isCancelled, runningRequests.contains(request) else { return false }
        guard !isClosed, let track = trackByID[request.trackID] else { finish(request); return false }
        guard queryTokens[request] == queryToken(for: track) else {
            if var state = itemStates[request.trackID] {
                state.title = track.title
                state.artist = track.artist
                state.album = track.album
                state.setState(.pending, for: request.part)
                itemStates[request.trackID] = state
                finish(request, requeue: true)
            } else {
                finish(request)
            }
            return false
        }
        return true
    }

    private func finish(_ request: ImportEnrichmentPartRequest, requeue: Bool = false) {
        guard !Task.isCancelled else { return }
        queryTokens[request] = nil

        runningRequests.remove(request)
        activeTasks[request] = nil
        if request.part == .motionArtwork, !requeue { albumMotionRequests[request.trackID] = nil }

        if requeue {
            queue.append(request)
            queuedRequests.insert(request)
        }

        Log.debug(
            "[ImportEnrichment] finish \(request.part.rawValue) | requeue=\(requeue) queued=\(queue.count) running=\(runningRequests.count)",
            category: .import
        )

        scheduleProgressRefresh()

        if let state = itemStates[request.trackID], state.isTerminal {
            trackByID[request.trackID] = nil
        }

        if queue.isEmpty && runningRequests.isEmpty {
            scheduleFlushIfNeeded(reason: "queue_idle")
            releaseCompletedSessionIfIdle()
        }
        drainQueueIfPossible()
    }
}

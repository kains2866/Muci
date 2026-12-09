import AVFoundation
import SwiftData
import XCTest
@testable import kmgccc_player

nonisolated private final class TrackingRootBookmarkResolver: kmgccc_player.BookmarkResolving, @unchecked Sendable {
    var url: URL
    var startResult = true
    private(set) var starts = 0
    private(set) var stops = 0

    init(url: URL) {
        self.url = url
    }

    func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        (url, false)
    }

    func refreshBookmark(for url: URL) throws -> Data {
        Data([1])
    }

    func startAccessing(_ url: URL) -> Bool {
        starts += 1
        return startResult
    }

    func stopAccessing(_ url: URL) {
        stops += 1
    }
}

@MainActor
final class LibraryInitialImportIntegrationTests: XCTestCase {
    func testToolbarPlaybackExcludesThePreviousPlaylistBeforeTheNewPageLoads() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let secondURL = fixture.root.appendingPathComponent("Second.wav")
        try writeWAV(to: secondURL)
        let urls = [fixture.sourceRoot, secondURL]
        let host = try makeHost(registryURL: fixture.registryURL)
        _ = try await host.createMusicLibrary(
            mode: .referenced,
            parentURL: fixture.libraryParent,
            displayName: "Toolbar playback",
            initialImportSelection: LibraryInitialImportSelection(
                urls: urls, playlistSourceEntries: LibraryImportSourceEntry.makeEntries(from: urls)
            )
        )
        let session = try XCTUnwrap(host.activeLibraryBinding.activeSession)
        let library = session.libraryViewModel
        let first = try XCTUnwrap(library.playlists.first { $0.name == fixture.sourceRoot.lastPathComponent })
        let second = try XCTUnwrap(library.playlists.first { $0.id != first.id })
        XCTAssertEqual(first.tracks.count, 1)
        XCTAssertEqual(second.tracks.count, 1)
        XCTAssertNotEqual(first.tracks.map(\.id), second.tracks.map(\.id))

        let controller = PlaylistPageController()
        controller.bindCollectionList(libraryVM: library, uiState: host.uiState)
        let firstSelection = LibrarySelection.playlist(first.id)
        library.currentSelection = firstSelection
        controller.appear(token: UUID())
        try await waitForPage(firstSelection, controller: controller)
        XCTAssertEqual(controller.toolbarQueueTracks.map(\.id), first.tracks.map(\.id))

        let secondSelection = LibrarySelection.playlist(second.id)
        library.currentSelection = secondSelection
        XCTAssertEqual(controller.page?.selection, firstSelection)
        XCTAssertTrue(controller.toolbarQueueTracks.isEmpty)
        XCTAssertNil(controller.toolbarSelectionIdentity)

        controller.handleSelectionChange(secondSelection)
        try await waitForPage(secondSelection, controller: controller)
        XCTAssertEqual(controller.toolbarQueueTracks.map(\.id), second.tracks.map(\.id))
        XCTAssertEqual(controller.toolbarSelectionIdentity, controller.page?.selectionIdentity)

        library.currentSelection = .folders
        controller.registerTrackList(selection: .folders, identity: "folder", tracks: first.tracks, isFiltering: false)
        XCTAssertEqual(controller.toolbarQueueTracks.map(\.id), first.tracks.map(\.id))
        XCTAssertEqual(controller.toolbarSelectionIdentity, "folder")
        controller.releaseForSessionTeardown()
        await session.quiesce()
        await session.close()
    }

    private func waitForPage(_ selection: LibrarySelection, controller: PlaylistPageController) async throws {
        for _ in 0..<200 {
            if controller.page?.selection == selection { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(controller.page?.selection, selection)
    }

    func testReferencedCreationInitialFolderImportPersistsSourceAndRestarts() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let host = try makeHost(registryURL: fixture.registryURL)
        let selection = LibraryInitialImportSelection(urls: [fixture.sourceRoot])

        _ = try await host.createMusicLibrary(
            mode: .referenced,
            parentURL: fixture.libraryParent,
            displayName: "Referenced",
            initialImportSelection: selection
        )

        let session = try XCTUnwrap(host.activeLibraryBinding.activeSession)
        let context = session.context
        let descriptors = try await XCTUnwrap(session.referencedSourceStore).loadAll()
        XCTAssertEqual(descriptors.count, 1)
        let descriptor = try XCTUnwrap(descriptors.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: context.paths.sourceDescriptorURL(for: descriptor.id).path))

        let tracks = await session.repository.fetchTracks(in: nil)
        XCTAssertEqual(tracks.count, 1)
        let track = try XCTUnwrap(tracks.first)
        let locator = try XCTUnwrap(track.mediaLocator.referencedFile)
        XCTAssertEqual(locator.primarySourceID, descriptor.id)
        XCTAssertEqual(locator.sourceMemberships.map(\.sourceID), [descriptor.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: context.paths.trackMetaURL(for: track.id).path))
        XCTAssertFalse(try trackPackageContainsAudio(context.paths.trackFolderURL(for: track.id)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.wavURL.path))

        await session.quiesce()
        await session.close()
        let restarted = try await LibrarySessionFactory().makeSession(for: context)
        let restartedSession = try XCTUnwrap(restarted as? LibrarySession)
        try await restartedSession.load()
        let restartedSources = try await XCTUnwrap(restartedSession.referencedSourceStore).loadAll()
        let restartedTracks = await restartedSession.repository.fetchTracks(in: nil)
        XCTAssertEqual(restartedSources.map(\.id), [descriptor.id])
        XCTAssertEqual(restartedTracks.map(\.id), [track.id])
        XCTAssertEqual(restartedTracks.first?.mediaLocator.referencedFile?.primarySourceID, descriptor.id)
        await restartedSession.quiesce()
        await restartedSession.close()
    }

    func testDeletePolicyWriteCannotFallThroughToNewlyActiveLibrary() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let host = try makeHost(registryURL: fixture.registryURL)

        _ = try await host.createMusicLibrary(
            mode: .referenced,
            parentURL: fixture.libraryParent,
            displayName: "First",
            initialImportSelection: nil
        )
        let firstContext = try XCTUnwrap(host.activeLibraryBinding.context)

        let secondLibraryParent = fixture.root.appendingPathComponent("Second Library Parent", isDirectory: true)
        try FileManager.default.createDirectory(at: secondLibraryParent, withIntermediateDirectories: true)
        _ = try await host.createMusicLibrary(
            mode: .referenced,
            parentURL: secondLibraryParent,
            displayName: "Second",
            initialImportSelection: nil
        )
        let secondContext = try XCTUnwrap(host.activeLibraryBinding.context)
        XCTAssertNotEqual(firstContext.id, secondContext.id)

        do {
            try await host.setReferencedTrackDeletePolicy(
                .recycleSource,
                libraryID: firstContext.id
            )
            XCTFail("stale settings write should be rejected")
        } catch {
            XCTAssertEqual(error as? LibraryOperationError, .sessionQuiescing)
        }

        let firstSettings = try await LibraryScopedSettingsStore(paths: firstContext.paths).load()
        let secondSettings = try await LibraryScopedSettingsStore(paths: secondContext.paths).load()
        XCTAssertEqual(firstSettings.referencedTrackDeletePolicy, .onlyLibrary)
        XCTAssertEqual(secondSettings.referencedTrackDeletePolicy, .onlyLibrary)

        if let session = host.activeLibraryBinding.activeSession {
            await session.quiesce()
            await session.close()
        }
    }

    func testSelectedSourcesCreatePlaylistsAndFolderPlaylistStaysSynchronized() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let individualURL = fixture.root.appendingPathComponent("Single.wav")
        try writeWAV(to: individualURL)

        let entries = LibraryImportSourceEntry.makeEntries(from: [fixture.sourceRoot, individualURL])
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.filter { $0.kind == .directory }.count, 1)
        XCTAssertEqual(entries.first { $0.kind == .individualFiles }?.urls, [individualURL])

        let host = try makeHost(registryURL: fixture.registryURL)
        let selection = LibraryInitialImportSelection(
            urls: [fixture.sourceRoot, individualURL],
            playlistSourceEntries: entries
        )
        _ = try await host.createMusicLibrary(
            mode: .referenced,
            parentURL: fixture.libraryParent,
            displayName: "Playlists",
            initialImportSelection: selection
        )

        let session = try XCTUnwrap(host.activeLibraryBinding.activeSession)
        var playlists = await session.repository.fetchPlaylists()
        XCTAssertEqual(playlists.count, 2)
        let folderPlaylist = try XCTUnwrap(playlists.first { $0.name == fixture.sourceRoot.lastPathComponent })
        let individualPlaylist = try XCTUnwrap(playlists.first { $0.id != folderPlaylist.id })
        XCTAssertEqual(folderPlaylist.tracks.count, 1)
        XCTAssertEqual(individualPlaylist.tracks.count, 1)

        let descriptors = try await XCTUnwrap(session.referencedSourceStore).loadAll()
        let folderDescriptor = try XCTUnwrap(descriptors.first { $0.mode == .directory })
        XCTAssertEqual(folderDescriptor.playlistID, folderPlaylist.id)
        XCTAssertEqual(folderDescriptor.playlistManagedTrackIDs?.count, 1)

        let addedURL = fixture.sourceRoot.appendingPathComponent("Added.wav")
        try writeWAV(to: addedURL)
        _ = try await session.refreshReferencedSources()
        playlists = await session.repository.fetchPlaylists()
        XCTAssertEqual(playlists.first { $0.id == folderPlaylist.id }?.tracks.count, 2)

        try FileManager.default.removeItem(at: fixture.wavURL)
        _ = try await session.refreshReferencedSources()
        playlists = await session.repository.fetchPlaylists()
        // A missing referenced file is retained in its source playlist as a
        // missing Track. Only an explicit Source removal drops the source
        // contribution; a transient file disappearance must not erase the
        // user's Playlist membership.
        XCTAssertEqual(playlists.first { $0.id == folderPlaylist.id }?.tracks.count, 2)
        let tracksAfterMissing = await session.repository.fetchTracks(in: nil)
        XCTAssertEqual(tracksAfterMissing.filter { $0.availability == .missing }.count, 1)
        XCTAssertEqual(playlists.first { $0.id == individualPlaylist.id }?.tracks.count, 1)

        await session.quiesce()
        await session.close()
    }

    func testEmptyAndUnsupportedFoldersRegisterSourceAndReturnWarningResult() async throws {
        for unsupportedOnly in [false, true] {
            let fixture = try makeFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            try FileManager.default.removeItem(at: fixture.wavURL)
            if unsupportedOnly {
                try Data("text".utf8).write(to: fixture.sourceRoot.appendingPathComponent("Unsupported.txt"))
            }
            let host = try makeHost(registryURL: fixture.registryURL)
            let result = try await host.createMusicLibrary(
                mode: .referenced,
                parentURL: fixture.libraryParent,
                displayName: "Empty",
                initialImportSelection: LibraryInitialImportSelection(urls: [fixture.sourceRoot])
            )
            guard case .created(_, let initial?) = result else { return XCTFail("Expected created result") }
            XCTAssertEqual(initial.imported, 0)
            XCTAssertEqual(initial.sourceIDs.count, 1)
            XCTAssertTrue(initial.isPartial)
            XCTAssertFalse(initial.failures.isEmpty)
            if let session = host.activeLibraryBinding.activeSession {
                await session.quiesce()
                await session.close()
            }
        }
    }

    func testStandaloneCorruptAudioThrowsTypedFailureAndKeepsCreatedLibrary() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let corrupt = fixture.root.appendingPathComponent("Corrupt.wav")
        try Data("not audio".utf8).write(to: corrupt)
        let host = try makeHost(registryURL: fixture.registryURL)

        do {
            _ = try await host.createMusicLibrary(
                mode: .referenced,
                parentURL: fixture.libraryParent,
                displayName: "Corrupt",
                initialImportSelection: LibraryInitialImportSelection(urls: [corrupt])
            )
            XCTFail("Expected typed initial import failure")
        } catch LibraryInitialImportError.initialImportFailed(let result) {
            XCTAssertEqual(result.imported, 0)
            XCTAssertTrue(result.sourceIDs.isEmpty)
            XCTAssertFalse(result.failures.isEmpty)
            XCTAssertNotNil(host.activeLibraryBinding.context)
        }
        if let session = host.activeLibraryBinding.activeSession {
            await session.quiesce()
            await session.close()
        }
    }

    func testFailedInitialImportCanRetryInsideCreatedLibrary() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let corrupt = fixture.root.appendingPathComponent("Retry.wav")
        try Data("not audio".utf8).write(to: corrupt)
        let host = try makeHost(registryURL: fixture.registryURL)
        let selection = LibraryInitialImportSelection(urls: [corrupt])

        do {
            _ = try await host.createMusicLibrary(
                mode: .referenced,
                parentURL: fixture.libraryParent,
                displayName: "Retry",
                initialImportSelection: selection
            )
            XCTFail("Expected typed initial import failure")
        } catch LibraryInitialImportError.initialImportFailed {
            try writeWAV(to: corrupt)
            let result = try await host.importMusicSelection(selection)
            XCTAssertEqual(result.imported, 1)
            XCTAssertTrue(result.failures.isEmpty)
            let tracks = await host.activeLibraryBinding.activeSession?.repository.fetchTracks(in: nil)
            XCTAssertEqual(tracks?.count, 1)
        }

        selection.release()
        if let session = host.activeLibraryBinding.activeSession {
            await session.quiesce()
            await session.close()
        }
    }

    func testPartialInitialImportReturnsWarningAndPreservesSuccessfulTrack() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try Data("not audio".utf8).write(to: fixture.sourceRoot.appendingPathComponent("Corrupt.wav"))
        let host = try makeHost(registryURL: fixture.registryURL)
        let result = try await host.createMusicLibrary(
            mode: .referenced,
            parentURL: fixture.libraryParent,
            displayName: "Partial",
            initialImportSelection: LibraryInitialImportSelection(urls: [fixture.sourceRoot])
        )
        guard case .created(_, let initial?) = result else { return XCTFail("Expected created result") }
        XCTAssertEqual(initial.imported, 1)
        XCTAssertTrue(initial.isPartial)
        XCTAssertFalse(initial.failures.isEmpty)
        let importedTrackCount = await host.activeLibraryBinding.activeSession?.repository.fetchTracks(in: nil).count
        XCTAssertEqual(importedTrackCount, 1)
        if let session = host.activeLibraryBinding.activeSession {
            await session.quiesce()
            await session.close()
        }
    }

    func testExistingLibraryResultDoesNotImportSelectionOrActivateSilently() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let host = try makeHost(registryURL: fixture.registryURL)
        let first = try await host.createMusicLibrary(
            mode: .referenced,
            parentURL: fixture.libraryParent,
            displayName: "First",
            initialImportSelection: nil
        )
        guard case .created(let firstContext, _) = first else { return XCTFail("Expected first library") }
        let result = try await host.createMusicLibrary(
            mode: .managed,
            parentURL: firstContext.rootURL,
            displayName: "Second",
            initialImportSelection: LibraryInitialImportSelection(urls: [fixture.sourceRoot])
        )
        guard case .existingLibraryModeMismatch(let context, requestedMode: .managed) = result else {
            return XCTFail("Expected mode mismatch")
        }
        XCTAssertEqual(context.id, firstContext.id)
        XCTAssertEqual(host.activeLibraryBinding.context?.id, firstContext.id)
        XCTAssertEqual(context.mode, .referenced)
        let existingTracks = await host.activeLibraryBinding.activeSession?.repository.fetchTracks(in: nil)
        XCTAssertTrue(existingTracks?.isEmpty ?? false)
        if let session = host.activeLibraryBinding.activeSession {
            await session.quiesce()
            await session.close()
        }
    }

    func testArtistAndAlbumPageImportsPreserveEmbeddedTags() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let host = try makeHost(registryURL: fixture.registryURL)
        _ = try await host.createMusicLibrary(
            mode: .managed, parentURL: fixture.libraryParent,
            displayName: "Import Tags", initialImportSelection: nil
        )
        let session = try XCTUnwrap(host.activeLibraryBinding.activeSession)
        let model = session.libraryViewModel

        // Exercise persisted file tags without scheduling online enrichment.
        await session.importEnrichmentService.quiesce()

        // MPEG-1 Layer III, 128 kbps at 44.1 kHz, with silent granules.
        let frame = Data([0xff, 0xfb, 0x90, 0x00]) + Data(repeating: 0, count: 413)
        var audio = Data()
        for _ in 0..<32 { audio.append(frame) }

        let createdPlaylist = await model.createPlaylist(name: "Import Destination")
        let playlist = try XCTUnwrap(createdPlaylist)
        let selections: [LibrarySelection] = [
            .artist("unrelated artist"), .album("unrelated album"), .playlist(playlist.id)
        ]
        for (index, selection) in selections.enumerated() {
            let title = "Collaboration \(index)"
            let url = fixture.sourceRoot.appendingPathComponent("\(title).mp3")
            try audio.write(to: url)
            _ = try MP3EmbeddedTagService.patch(at: url, fields: [
                "title": title, "artist": "Artist A & Artist B",
                "album": "Original Album", "albumArtist": "Artist A"
            ])
            model.currentSelection = selection
            await model.importDroppedURLsToCurrentContext([url], contentMode: .library)
            let tracks = await session.repository.fetchTracks(in: nil)
            let imported = try XCTUnwrap(tracks.first { $0.title == title })
            XCTAssertEqual(imported.artist, "Artist A & Artist B")
            XCTAssertEqual(imported.artistCredits.map(\.displayName), ["Artist A & Artist B"])
            XCTAssertEqual(imported.albumArtist, "Artist A")
            XCTAssertEqual(imported.album, "Original Album")
            XCTAssertTrue(imported.userMetadataOverride?.protectedFields.isEmpty ?? true)
            let members = await session.repository.fetchTracks(in: playlist)
            XCTAssertEqual(members.map(\.id), selection == .playlist(playlist.id) ? [imported.id] : [])
        }
        await session.quiesce()
        await session.close()
    }

    func testManagedCreationInitialFolderImportStillCopiesAudio() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let host = try makeHost(registryURL: fixture.registryURL)
        let selection = LibraryInitialImportSelection(urls: [fixture.sourceRoot])

        _ = try await host.createMusicLibrary(
            mode: .managed,
            parentURL: fixture.libraryParent,
            displayName: "Managed",
            initialImportSelection: selection
        )

        let session = try XCTUnwrap(host.activeLibraryBinding.activeSession)
        let tracks = await session.repository.fetchTracks(in: nil)
        let track = try XCTUnwrap(tracks.first)
        XCTAssertEqual(track.mediaLocator.storageKind, .managed)
        XCTAssertTrue(try trackPackageContainsAudio(session.context.paths.trackFolderURL(for: track.id)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.wavURL.path))
        XCTAssertNil(session.referencedSourceStore)
        await session.quiesce()
        await session.close()
    }

    func testShuffleLibraryDeletionPreservesTheRestOfTheSourceQueue() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let host = try makeHost(registryURL: fixture.registryURL)
        _ = try await host.createMusicLibrary(
            mode: .managed,
            parentURL: fixture.libraryParent,
            displayName: "Shuffle deletion",
            initialImportSelection: nil
        )
        let session = try XCTUnwrap(host.activeLibraryBinding.activeSession)
        let player = session.playerViewModel
        let tracks = (1...13).map { Track(title: "Track \($0)") }
        player.playTracks(tracks, startPolicy: .forceShuffleTemporary)
        let generatedIDs = player.currentQueueTracks.map(\.id)
        XCTAssertEqual(generatedIDs.count, 11)
        let scheduledID = try XCTUnwrap(generatedIDs.dropFirst().first)
        let unscheduledID = try XCTUnwrap(tracks.first { !generatedIDs.contains($0.id) }?.id)
        let deletedIDs = Set([scheduledID, unscheduledID])

        session.libraryViewModel.onTracksDeleted?(deletedIDs)

        XCTAssertEqual(player.currentTrack?.id, tracks.first?.id)
        XCTAssertEqual(player.queueSourceTracks.map(\.id), tracks.map(\.id).filter { !deletedIDs.contains($0) })
        XCTAssertTrue(deletedIDs.isDisjoint(with: player.currentQueueTracks.map(\.id)))
        await session.quiesce()
        await session.close()
    }

    func testOnlyLibraryDeletionKeepsReferencedAudio() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let host = try makeHost(registryURL: fixture.registryURL)
        _ = try await host.createMusicLibrary(
            mode: .referenced,
            parentURL: fixture.libraryParent,
            displayName: "Delete",
            initialImportSelection: LibraryInitialImportSelection(urls: [fixture.sourceRoot])
        )
        let session = try XCTUnwrap(host.activeLibraryBinding.activeSession)
        try await LibraryScopedSettingsStore(paths: session.context.paths).setReferencedTrackDeletePolicy(.onlyLibrary)
        let beforeDeletion = await session.repository.fetchTracks(in: nil)
        let track = try XCTUnwrap(beforeDeletion.first)

        await session.libraryViewModel.deleteTrack(track)

        let remaining = await session.repository.fetchTracks(in: nil)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.wavURL.path))
        XCTAssertTrue(remaining.isEmpty)
        let removedFingerprint = try XCTUnwrap(track.mediaLocator.referencedFile?.fingerprint)
        let isIgnoredAfterDeletion = try await IgnoredReferencedItemsStore(paths: session.context.paths)
            .contains(removedFingerprint)
        XCTAssertTrue(isIgnoredAfterDeletion)

        let reimported = await session.fileImportService.importInitialSelection(
            LibraryInitialImportSelection(urls: [fixture.wavURL])
        )
        XCTAssertEqual(reimported.imported, 1)
        let isIgnoredAfterReimport = try await IgnoredReferencedItemsStore(paths: session.context.paths)
            .contains(removedFingerprint)
        let tracksAfterReimport = await session.repository.fetchTracks(in: nil)
        XCTAssertFalse(isIgnoredAfterReimport)
        XCTAssertEqual(tracksAfterReimport.count, 1)
        await session.quiesce()
        await session.close()
    }

    func testRecycleFailureKeepsReferencedTrackAuthority() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let host = try makeHost(registryURL: fixture.registryURL)
        _ = try await host.createMusicLibrary(
            mode: .referenced,
            parentURL: fixture.libraryParent,
            displayName: "Delete Failure",
            initialImportSelection: LibraryInitialImportSelection(urls: [fixture.sourceRoot])
        )
        let session = try XCTUnwrap(host.activeLibraryBinding.activeSession)
        try await LibraryScopedSettingsStore(paths: session.context.paths).setReferencedTrackDeletePolicy(.recycleSource)
        let deletion = ReferencedTrackDeletionService(
            context: session.context,
            sourceScope: try XCTUnwrap(session.referencedSourceScope),
            recycler: FailingTrackRecycler()
        )
        session.libraryViewModel.prepareTracksForDeletion = { tracks in
            await deletion.prepareForAuthorityDeletion(tracks)
        }
        let beforeDeletion = await session.repository.fetchTracks(in: nil)
        let track = try XCTUnwrap(beforeDeletion.first)

        await session.libraryViewModel.deleteTrack(track)

        let retained = await session.repository.fetchTracks(in: nil).first { $0.id == track.id }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.wavURL.path))
        XCTAssertNotNil(retained)
        XCTAssertTrue(FileManager.default.fileExists(atPath: session.context.paths.trackMetaURL(for: track.id).path))
        let fingerprint = try XCTUnwrap(track.mediaLocator.referencedFile?.fingerprint)
        let isIgnoredAfterFailure = try await IgnoredReferencedItemsStore(paths: session.context.paths)
            .contains(fingerprint)
        XCTAssertFalse(isIgnoredAfterFailure)
        await session.quiesce()
        await session.close()
    }

    func testBatchRecycleFailureDeletesOnlySuccessfullyRecycledAuthority() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let retainedURL = fixture.sourceRoot.appendingPathComponent("Retained.wav")
        try writeWAV(to: retainedURL)
        let host = try makeHost(registryURL: fixture.registryURL)
        _ = try await host.createMusicLibrary(
            mode: .referenced,
            parentURL: fixture.libraryParent,
            displayName: "Batch Delete",
            initialImportSelection: LibraryInitialImportSelection(urls: [fixture.sourceRoot])
        )
        let session = try XCTUnwrap(host.activeLibraryBinding.activeSession)
        try await LibraryScopedSettingsStore(paths: session.context.paths).setReferencedTrackDeletePolicy(.recycleSource)
        let deletion = ReferencedTrackDeletionService(
            context: session.context,
            sourceScope: try XCTUnwrap(session.referencedSourceScope),
            recycler: SelectiveTrackRecycler(failingName: retainedURL.lastPathComponent)
        )
        session.libraryViewModel.prepareTracksForDeletion = { tracks in
            await deletion.prepareForAuthorityDeletion(tracks)
        }
        var reportedFailures: [TrackAuthorityDeletionFailure] = []
        session.libraryViewModel.onTrackDeletionPreparationFailures = {
            reportedFailures = $0
        }
        let tracks = await session.repository.fetchTracks(in: nil)
        XCTAssertEqual(tracks.count, 2)
        let retainedTrack = try XCTUnwrap(tracks.first {
            $0.mediaLocator.referencedFile?.sourceMemberships.contains {
                $0.relativePath == retainedURL.lastPathComponent
            } == true
        })
        let recycledTrack = try XCTUnwrap(tracks.first { $0.id != retainedTrack.id })
        let recycledRelativePath = try XCTUnwrap(
            recycledTrack.mediaLocator.referencedFile?.sourceMemberships.first?.relativePath
        )
        let recycledURL = fixture.sourceRoot.appendingPathComponent(recycledRelativePath)

        let originalOwner = try XCTUnwrap(session.libraryViewModel.runOwnedLibraryMutation)
        var ownerIsHeld = false
        session.libraryViewModel.runOwnedLibraryMutation = { work in
            ownerIsHeld = true
            defer { ownerIsHeld = false }
            try await originalOwner(work)
        }
        let cancellationProbe = DeletionCancellationProbe(base: session.fileImportService) {
            // A worker may need this same owner to finish its durable commit.
            // Fail immediately on a lock-order regression instead of hanging XCTest.
            XCTAssertFalse(ownerIsHeld)
            return !ownerIsHeld
        }
        session.libraryViewModel.setImportService(cancellationProbe)
        await session.libraryViewModel.deleteTracks(tracks)
        XCTAssertEqual(cancellationProbe.cancelledIDs, Set(tracks.map(\.id)))

        let remaining = await session.repository.fetchTracks(in: nil)
        XCTAssertEqual(remaining.map(\.id), [retainedTrack.id])
        XCTAssertEqual(reportedFailures.map(\.trackID), [retainedTrack.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: retainedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: recycledURL.path))
        await session.quiesce()
        await session.close()
    }

    func testSessionRetainsRootScopeUntilClose() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let host = try makeHost(registryURL: fixture.registryURL)
        _ = try await host.createMusicLibrary(
            mode: .managed,
            parentURL: fixture.libraryParent,
            displayName: "Root Scope",
            initialImportSelection: nil
        )
        let original = try XCTUnwrap(host.activeLibraryBinding.activeSession)
        let context = original.context
        await original.quiesce()
        await original.close()
        _ = host.activeLibraryBinding.releaseActiveSession()

        let resolver = TrackingRootBookmarkResolver(url: context.rootURL)
        let rebuilt = try await LibrarySessionFactory(
            libraryRootBookmarkResolver: resolver,
            requiresSecurityScope: true
        ).makeSession(for: context)
        XCTAssertEqual(resolver.starts, 1)
        XCTAssertEqual(resolver.stops, 0)

        await rebuilt.close()
        XCTAssertEqual(resolver.stops, 1)
    }

    func testEmptyDevelopmentSettingsMigratesToDefaultsAndRewritesAtomically() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = kmgccc_player.LibraryPaths(rootURL: root)
        try FileManager.default.createDirectory(at: paths.settingsRootURL, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: paths.librarySettingsURL)

        let loaded = try await LibraryScopedSettingsStore(paths: paths).load()
        XCTAssertEqual(loaded, LibraryScopedSettings())
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: paths.librarySettingsURL)) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, LibraryScopedSettings.schemaVersion)
        XCTAssertEqual(object["referencedTrackDeletePolicy"] as? String, ReferencedTrackDeletePolicy.onlyLibrary.rawValue)
    }

    func testFreshProductionCreationWritesCompleteSettingsJSON() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        let manifest = kmgccc_player.MusicLibraryManifest(displayName: "Fresh", mode: .referenced)
        let fileOperator = ProductionLibraryLifecycleFileOperator()

        try await fileOperator.createStagedLibrary(at: staging, manifest: manifest)

        let paths = kmgccc_player.LibraryPaths(rootURL: staging)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: paths.librarySettingsURL)) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, LibraryScopedSettings.schemaVersion)
        XCTAssertEqual(object["referencedTrackDeletePolicy"] as? String, ReferencedTrackDeletePolicy.onlyLibrary.rawValue)
        let loaded = try await LibraryScopedSettingsStore(paths: paths).load()
        XCTAssertEqual(loaded, LibraryScopedSettings())
    }

    func testPlaybackMemoryRestoresTemporaryShuffleWithinItsPlaylist() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writeWAV(to: fixture.wavURL, frameCount: 88_200)
        for index in 1...12 {
            try writeWAV(
                to: fixture.sourceRoot.appendingPathComponent("Playlist track \(index).wav"),
                frameCount: AVAudioFrameCount(88_200 + index * 100)
            )
        }
        let otherURL = fixture.root.appendingPathComponent("Outside playlist.wav")
        try writeWAV(to: otherURL)
        let urls = [fixture.sourceRoot, otherURL]
        let host = try makeHost(registryURL: fixture.registryURL)
        _ = try await host.createMusicLibrary(
            mode: .referenced,
            parentURL: fixture.libraryParent,
            displayName: "Shuffle memory",
            initialImportSelection: LibraryInitialImportSelection(
                urls: urls, playlistSourceEntries: LibraryImportSourceEntry.makeEntries(from: urls)
            )
        )
        let originalSession = try XCTUnwrap(host.activeLibraryBinding.activeSession)
        let originalContext = originalSession.context
        defer { PlaybackMemoryStore.clear(libraryID: originalContext.id) }
        let playlist = try XCTUnwrap(originalSession.libraryViewModel.playlists.first {
            $0.name == fixture.sourceRoot.lastPathComponent
        })
        let playlistIDs = playlist.tracks.map(\.id)
        XCTAssertEqual(playlistIDs.count, 13)
        XCTAssertEqual(originalSession.libraryViewModel.allTracks.count, 14)

        let secondParent = fixture.root.appendingPathComponent("Other Library", isDirectory: true)
        try FileManager.default.createDirectory(at: secondParent, withIntermediateDirectories: true)
        _ = try await host.createMusicLibrary(
            mode: .managed, parentURL: secondParent, displayName: "Other", initialImportSelection: nil
        )
        let otherContext = try XCTUnwrap(host.activeLibraryBinding.context)
        try await host.switchLibrary(to: originalContext)
        let player = try XCTUnwrap(host.playerVM)
        let coordinator = try XCTUnwrap(host.playbackCoordinator)
        let tracks = try XCTUnwrap(host.libraryVM).allTracks.filter { playlistIDs.contains($0.id) }
        let orderedSourceIDs = tracks.map(\.id)
        let previousMode = AppSettings.shared.playbackOrderMode
        let previousSource = coordinator.activeSource
        defer { AppSettings.shared.setPlaybackOrderMode(previousMode, announceChange: false) }
        coordinator.setActiveSource(.local)
        coordinator.setPlaybackOrderMode(.sequence, announceChange: false)
        coordinator.playRandomTracks(tracks, libraryQueueSource: .librarySelection("playlist-\(playlist.id)"))
        let startingTrackID = try XCTUnwrap(player.currentTrack?.id)
        XCTAssertEqual(player.currentPlaybackOrderMode, .shuffle)
        XCTAssertEqual(player.currentQueueTracks.count, 11)
        let savedTime = 0.5
        player.seek(to: savedTime)

        try await host.switchLibrary(to: otherContext)
        let memory = try XCTUnwrap(PlaybackMemoryStore.loadValid(libraryID: originalContext.id))
        XCTAssertEqual(memory.currentTime, savedTime, accuracy: 0.001)
        XCTAssertEqual(memory.queueTrackIDs, orderedSourceIDs)
        XCTAssertEqual(memory.playbackOrderMode, PlaybackOrderMode.shuffle.rawValue)
        try await host.switchLibrary(to: originalContext)

        let restored = try XCTUnwrap(host.playerVM)
        let restoredCoordinator = try XCTUnwrap(host.playbackCoordinator)
        XCTAssertFalse(restored.isPlaying)
        XCTAssertEqual(restored.currentTrack?.id, startingTrackID)
        XCTAssertEqual(restored.currentPlaybackOrderMode, .shuffle)
        XCTAssertEqual(AppSettings.shared.playbackOrderMode, .sequence)
        XCTAssertEqual(restored.currentTime, savedTime, accuracy: 0.001)
        for _ in 0..<200 {
            if restored.isReadyForSeek { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(restored.isReadyForSeek)
        XCTAssertFalse(restored.isPlaying)
        XCTAssertEqual(restored.currentTime, savedTime, accuracy: 0.001)

        let sourceIDs = Set(orderedSourceIDs)
        var playedIDs: [UUID] = []
        for _ in 0..<12 {
            restoredCoordinator.next()
            let currentID = try XCTUnwrap(restored.currentTrack?.id)
            XCTAssertTrue(sourceIDs.contains(currentID))
            playedIDs.append(currentID)
        }
        restoredCoordinator.previous()
        XCTAssertEqual(restored.currentTrack?.id, playedIDs.dropLast().last)
        restoredCoordinator.next()
        XCTAssertEqual(restored.currentTrack?.id, playedIDs.last)
        XCTAssertGreaterThan(restored.currentQueueTracks.count, 11)
        XCTAssertTrue(Set(restored.currentQueueTracks.map(\.id)).isSubset(of: sourceIDs))
        restoredCoordinator.setPlaybackOrderMode(.sequence, source: .local)
        XCTAssertEqual(restored.currentPlaybackOrderMode, .sequence)
        XCTAssertEqual(restored.currentQueueTracks.map(\.id), orderedSourceIDs)
        XCTAssertEqual(restored.currentTrack?.id, playedIDs.last)
        restoredCoordinator.setActiveSource(previousSource)
        let restoredSession = try XCTUnwrap(host.activeLibraryBinding.activeSession)
        await restoredSession.quiesce()
        await restoredSession.close()
    }

    private struct Fixture {
        let root: URL
        let sourceRoot: URL
        let libraryParent: URL
        let registryURL: URL
        let wavURL: URL
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sourceRoot = root.appendingPathComponent("Source", isDirectory: true)
        let libraryParent = root.appendingPathComponent("Library Parent", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryParent, withIntermediateDirectories: true)
        let wavURL = sourceRoot.appendingPathComponent("Initial.wav")
        try writeWAV(to: wavURL)
        return Fixture(
            root: root,
            sourceRoot: sourceRoot,
            libraryParent: libraryParent,
            registryURL: root.appendingPathComponent("Registry.json"),
            wavURL: wavURL
        )
    }

    private func makeHost(registryURL: URL) throws -> AppSessionHost {
        let schema = Schema([TrackIndexEntry.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let host = AppSessionHost(
            modelContainer: container,
            initialLibraryContext: nil,
            registryStore: try kmgccc_player.MusicLibraryRegistryStore(fileURL: registryURL),
            sessionFactory: LibrarySessionFactory()
        )
        // Session-bound source scans borrow slots from the App scheduler.
        // These fixtures bypass setupDependencies(), which starts it in the App.
        host.backgroundWorkScheduler.start()
        return host
    }

    private func trackPackageContainsAudio(_ packageURL: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: packageURL.path) else { return false }
        return try FileManager.default.contentsOfDirectory(at: packageURL, includingPropertiesForKeys: nil)
            .contains { $0.lastPathComponent.hasPrefix("audio.") }
    }

    private func writeWAV(to url: URL, frameCount: AVAudioFrameCount = 4_410) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let format = try XCTUnwrap(
            AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)
        )
        let audioFile = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try XCTUnwrap(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)
        )
        buffer.frameLength = frameCount
        try audioFile.write(from: buffer)
    }

    private struct FailingTrackRecycler: LibraryRecycling {
        struct Failure: Error {}
        func recycle(_ url: URL) async throws { throw Failure() }
    }

    @MainActor
    private final class DeletionCancellationProbe: FileImportServiceProtocol {
        let base: any FileImportServiceProtocol
        let onCancel: () -> Bool
        private(set) var cancelledIDs: Set<UUID> = []

        init(base: any FileImportServiceProtocol, onCancel: @escaping () -> Bool) {
            self.base = base
            self.onCancel = onCancel
        }

        func pickImportURLs(triggeredAt: Date) async -> [URL]? {
            await base.pickImportURLs(triggeredAt: triggeredAt)
        }

        func importSelectedURLs(_ urls: [URL], context: LibraryImportContext) async -> LibraryImportResult {
            await base.importSelectedURLs(urls, context: context)
        }

        func importSelectedURLs(_ urls: [URL], to playlist: Playlist,
                                metadataOverride: ImportMetadataOverride?) async -> Int {
            await base.importSelectedURLs(urls, to: playlist, metadataOverride: metadataOverride)
        }

        func cancelEnrichment(for trackIDs: Set<UUID>) async {
            guard onCancel() else { return }
            cancelledIDs.formUnion(trackIDs)
            await base.cancelEnrichment(for: trackIDs)
        }

        func organizeAlbumTrackOrder(albumKey: String, catalogAlbumID: String?) async -> AlbumOrderingOutcome {
            await base.organizeAlbumTrackOrder(albumKey: albumKey, catalogAlbumID: catalogAlbumID)
        }

        func searchCatalogAlbums(title: String, artist: String) async throws -> [CatalogAlbumCandidate] {
            try await base.searchCatalogAlbums(title: title, artist: artist)
        }
    }

    private struct SelectiveTrackRecycler: LibraryRecycling {
        struct Failure: Error {}
        let failingName: String

        func recycle(_ url: URL) async throws {
            guard url.lastPathComponent != failingName else { throw Failure() }
            try FileManager.default.removeItem(at: url)
        }
    }
}

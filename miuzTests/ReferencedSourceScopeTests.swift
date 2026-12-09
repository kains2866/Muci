import Foundation
@testable import miuz
import XCTest

private final class SourceBookmarkResolverSpy: miuz.BookmarkResolving, @unchecked Sendable {
    let url: URL
    var stale = false
    var startResult = true
    private(set) var starts = 0
    private(set) var stops = 0

    init(url: URL) { self.url = url }
    func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        if String(decoding: data, as: UTF8.self) == "offline" { throw CocoaError(.fileNoSuchFile) }
        return (url, stale)
    }
    func refreshBookmark(for _: URL) throws -> Data { Data("refreshed".utf8) }
    func startAccessing(_: URL) -> Bool { starts += 1; return startResult }
    func stopAccessing(_: URL) { stops += 1 }
}

@MainActor
final class ReferencedSourceScopeTests: XCTestCase {
    func testStaleBookmarkPersistsAndCloseStopsExactlyOnce() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try makePaths(root)
        let source = miuz.ReferencedSourceDescriptor(
            rootBookmarkData: Data("old".utf8), lastKnownPath: "/old",
            displayName: "Source", status: .stale
        )
        let store = miuz.ReferencedSourceStore(paths: paths)
        try await store.save(source)
        let resolver = SourceBookmarkResolverSpy(url: root)
        resolver.stale = true
        let scope = miuz.ReferencedSourceScope()

        let issues = await scope.start(
            descriptors: [source],
            store: store,
            bookmarkResolver: resolver,
            requiresSecurityScope: true
        )
        XCTAssertTrue(issues.isEmpty)
        XCTAssertEqual(resolver.starts, 1)
        XCTAssertEqual(resolver.stops, 0)
        XCTAssertNotNil(scope.authorizedRoots[source.id])
        let refreshed = try await store.load(id: source.id)
        XCTAssertEqual(refreshed.rootBookmarkData, Data("refreshed".utf8))
        XCTAssertEqual(refreshed.lastKnownPath, root.path)

        scope.close()
        scope.close()
        XCTAssertEqual(resolver.stops, 1)
        XCTAssertTrue(scope.authorizedRoots.isEmpty)
    }

    func testOneOfflineSourceDoesNotPreventOtherSourceOrScope() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try makePaths(root)
        let good = miuz.ReferencedSourceDescriptor(
            rootBookmarkData: Data("good".utf8), lastKnownPath: root.path, displayName: "Good"
        )
        let offline = miuz.ReferencedSourceDescriptor(
            rootBookmarkData: Data("offline".utf8), lastKnownPath: "/Volumes/Missing", displayName: "Offline"
        )
        let store = miuz.ReferencedSourceStore(paths: paths)
        try await store.save(good)
        try await store.save(offline)
        let resolver = SourceBookmarkResolverSpy(url: root)
        let scope = miuz.ReferencedSourceScope()

        let issues = await scope.start(
            descriptors: [good, offline],
            store: store,
            bookmarkResolver: resolver,
            requiresSecurityScope: true
        )
        XCTAssertTrue(issues.contains(miuz.ReferencedSourceScopeIssue.offline(offline.id)))
        XCTAssertNotNil(scope.authorizedRoots[good.id])
        XCTAssertNil(scope.authorizedRoots[offline.id])
        let offlineStatus = try await store.load(id: offline.id).status
        let goodStatus = try await store.load(id: good.id).status
        XCTAssertEqual(offlineStatus, miuz.ReferencedSourceStatus.offline)
        XCTAssertEqual(goodStatus, miuz.ReferencedSourceStatus.available)
        scope.close()
        XCTAssertEqual(resolver.stops, 1)
    }

    func testSessionFactoryStillBuildsWithOneOfflineSource() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = miuz.MusicLibraryManifest(displayName: "Referenced", mode: .referenced)
        try manifest.write(to: miuz.LibraryPaths(rootURL: root).manifestURL)
        let actualPaths = miuz.LibraryPaths(rootURL: root)
        try actualPaths.createRequiredDirectories()
        let store = miuz.ReferencedSourceStore(paths: actualPaths)
        let good = miuz.ReferencedSourceDescriptor(
            rootBookmarkData: Data("good".utf8), lastKnownPath: root.path, displayName: "Good"
        )
        let offline = miuz.ReferencedSourceDescriptor(
            rootBookmarkData: Data("offline".utf8), lastKnownPath: "/Volumes/Missing", displayName: "Offline"
        )
        try await store.save(good)
        try await store.save(offline)
        let context = miuz.LibraryContext(
            manifest: manifest, rootURL: root, rootBookmarkData: Data("root".utf8), generation: 1
        )
        let session = try await miuz.LibrarySessionFactory(
            sourceBookmarkResolver: SourceBookmarkResolverSpy(url: root)
        ).makeSession(for: context)
        let concrete = try XCTUnwrap(session as? miuz.LibrarySession)
        XCTAssertNotNil(concrete.referencedSourceScope?.authorizedRoots[good.id])
        XCTAssertNil(concrete.referencedSourceScope?.authorizedRoots[offline.id])
        let offlineStatus = try await store.load(id: offline.id).status
        XCTAssertEqual(offlineStatus, miuz.ReferencedSourceStatus.offline)
        await concrete.close()
    }

    func testFalseStartReadableAllowedOnlyOutsideSandboxPolicy() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try makePaths(root)
        let source = miuz.ReferencedSourceDescriptor(
            rootBookmarkData: Data("bookmark".utf8), lastKnownPath: root.path, displayName: "Source"
        )
        let store = miuz.ReferencedSourceStore(paths: paths)
        try await store.save(source)
        let resolver = SourceBookmarkResolverSpy(url: root)
        resolver.startResult = false

        let nonSandboxScope = miuz.ReferencedSourceScope()
        let nonSandboxIssues = await nonSandboxScope.start(
            descriptors: [source], store: store, bookmarkResolver: resolver,
            requiresSecurityScope: false
        )
        XCTAssertTrue(nonSandboxIssues.isEmpty)
        nonSandboxScope.close()
        XCTAssertEqual(resolver.stops, 0)

        let sandboxScope = miuz.ReferencedSourceScope()
        let sandboxIssues = await sandboxScope.start(
            descriptors: [source], store: store, bookmarkResolver: resolver,
            requiresSecurityScope: true
        )
        XCTAssertTrue(sandboxIssues.contains(miuz.ReferencedSourceScopeIssue.permissionDenied(source.id)))
        XCTAssertTrue(sandboxScope.authorizedRoots.isEmpty)
    }

    /// An unsandboxed build reads referenced roots directly. Starting a scope
    /// per source anyway pins one path chain of file descriptors per file for
    /// the whole session, which exhausts the process descriptor budget once a
    /// library holds a few dozen referenced files.
    func testUnsandboxedSourcesStartNoSecurityScope() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try makePaths(root)
        let sources = (0..<8).map { index in
            miuz.ReferencedSourceDescriptor(
                rootBookmarkData: Data("bookmark-\(index)".utf8),
                lastKnownPath: root.appendingPathComponent("track-\(index).m4a").path,
                displayName: "track-\(index).m4a"
            )
        }
        let store = miuz.ReferencedSourceStore(paths: paths)
        for source in sources { try await store.save(source) }
        let resolver = SourceBookmarkResolverSpy(url: root)
        let scope = miuz.ReferencedSourceScope()

        let issues = await scope.start(
            descriptors: sources,
            store: store,
            bookmarkResolver: resolver,
            requiresSecurityScope: false
        )

        XCTAssertTrue(issues.isEmpty)
        XCTAssertEqual(sources.filter { scope.authorizedRoots[$0.id] != nil }.count, sources.count)
        XCTAssertEqual(resolver.starts, 0)
        scope.close()
        XCTAssertEqual(resolver.stops, 0)
    }

    func testRegularBookmarkSourceIsAvailableOutsideSandboxPolicy() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try makePaths(root)
        let bookmark = try root.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let source = miuz.ReferencedSourceDescriptor(
            rootBookmarkData: bookmark,
            lastKnownPath: root.path,
            displayName: "Regular bookmark",
            status: .offline
        )
        let store = miuz.ReferencedSourceStore(paths: paths)
        try await store.save(source)
        let scope = miuz.ReferencedSourceScope()

        let issues = await scope.start(
            descriptors: [source],
            store: store,
            bookmarkResolver: miuz.SystemBookmarkResolver(),
            requiresSecurityScope: false
        )

        XCTAssertTrue(issues.isEmpty)
        XCTAssertEqual(scope.authorizedRoots[source.id]?.url.standardizedFileURL, root.standardizedFileURL)
        let sourceStatus = try await store.load(id: source.id).status
        XCTAssertEqual(sourceStatus, miuz.ReferencedSourceStatus.available)
        scope.close()
    }

    func testTrustedAutomationRootCoversDescendantsAndReleasesOnce() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let child = root.appendingPathComponent("Albums", isDirectory: true)
        let file = child.appendingPathComponent("track.m4a")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try Data().write(to: file)
        let sibling = root.deletingLastPathComponent().appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)

        let resolver = SourceBookmarkResolverSpy(url: root)
        let scope = miuz.ReferencedSourceScope()
        let configuration = try scope.configureTrustedAutomationRoot(
            bookmarkData: Data("trusted".utf8),
            bookmarkResolver: resolver,
            requiresSecurityScope: true
        )

        XCTAssertEqual(configuration.url.standardizedFileURL, root.standardizedFileURL)
        XCTAssertTrue(scope.isTrustedAutomationPath(root))
        XCTAssertTrue(scope.isTrustedAutomationPath(child))
        XCTAssertTrue(scope.isTrustedAutomationPath(file))
        XCTAssertFalse(scope.isTrustedAutomationPath(sibling))

        scope.close()
        scope.close()
        XCTAssertEqual(resolver.starts, 1)
        XCTAssertEqual(resolver.stops, 1)
        XCTAssertFalse(scope.isTrustedAutomationPath(child))
    }

    func testAuthorizedDirectorySourceCoversDescendantsButNotRootOrSibling() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let child = root.appendingPathComponent("Albums", isDirectory: true)
        let file = child.appendingPathComponent("track.m4a")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try Data().write(to: file)
        let sibling = root.deletingLastPathComponent().appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)

        let sourceID = UUID()
        let scope = ReferencedSourceScope()
        scope.rootsProvider.set(
            miuz.AuthorizedSourceRoot(url: root, scopeOwner: miuz.SecurityScopedResourceLease.none),
            for: sourceID
        )

        XCTAssertNil(scope.authorizedDirectorySourceID(containing: root))
        XCTAssertEqual(scope.authorizedDirectorySourceID(containing: child), sourceID)
        XCTAssertEqual(scope.authorizedDirectorySourceID(containing: file), sourceID)
        XCTAssertNil(scope.authorizedDirectorySourceID(containing: sibling))
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makePaths(_ root: URL) throws -> miuz.LibraryPaths {
        let paths = miuz.LibraryPaths(rootURL: root.appendingPathComponent("Library", isDirectory: true))
        try paths.createRequiredDirectories()
        return paths
    }
}

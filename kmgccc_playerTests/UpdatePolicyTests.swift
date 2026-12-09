import CryptoKit
import Foundation
@testable import kmgccc_player
import XCTest

@MainActor
final class UpdatePreferencesTests: XCTestCase {
    private let productionSigningKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
    private let testSigningKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()

    func testMigrationDefaultsAutomaticUpdatesToEnabled() {
        withDefaults { defaults in
            UpdatePreferences.migrateIfNeeded(defaults: defaults)

            XCTAssertTrue(
                UpdatePreferences.automaticUpdatesEnabled(defaults: defaults)
            )
            XCTAssertTrue(defaults.bool(forKey: UpdatePreferences.migrationCompletedKey))
        }
    }

    func testMigrationPreservesLegacyOptOut() {
        withDefaults { defaults in
            defaults.set(false, forKey: UpdatePreferences.legacyLaunchCheckKey)

            UpdatePreferences.migrateIfNeeded(defaults: defaults)

            XCTAssertFalse(
                UpdatePreferences.automaticUpdatesEnabled(defaults: defaults)
            )
        }
    }

    func testReadyMetadataExpiresAfterFortyEightHours() {
        let readyAt = Date(timeIntervalSince1970: 1_000)
        let metadata = UpdateReadyMetadata(
            version: "3.0",
            build: "12",
            readyAt: readyAt
        )

        XCTAssertFalse(
            metadata.isExpired(
                at: readyAt.addingTimeInterval(UpdateReadyMetadata.lifetime - 1)
            )
        )
        XCTAssertTrue(
            metadata.isExpired(
                at: readyAt.addingTimeInterval(UpdateReadyMetadata.lifetime)
            )
        )
    }

    func testHigherBuildClearsSuppressionButSameBuildDoesNot() {
        XCTAssertTrue(
            UpdateBuildPolicy.isSuppressed(
                candidateBuild: "12",
                suppressedBuild: "12"
            )
        )
        XCTAssertTrue(
            UpdateBuildPolicy.shouldClearSuppression(
                candidateBuild: "13",
                suppressedBuild: "12"
            )
        )
        XCTAssertFalse(
            UpdateBuildPolicy.shouldClearSuppression(
                candidateBuild: "11",
                suppressedBuild: "12"
            )
        )
    }

    func testInstalledBuildReconcilesReadyMetadata() {
        let metadata = UpdateReadyMetadata(
            version: "2.2.1",
            build: "12",
            readyAt: Date()
        )

        XCTAssertTrue(
            UpdateBuildPolicy.isAlreadyInstalled(metadata: metadata, installedBuild: "12")
        )
        XCTAssertTrue(
            UpdateBuildPolicy.isAlreadyInstalled(metadata: metadata, installedBuild: "13")
        )
        XCTAssertFalse(
            UpdateBuildPolicy.isAlreadyInstalled(metadata: metadata, installedBuild: "11")
        )
    }

    func testReleaseNotesStoreRoundTripsAndRefreshesDownloadedNotes() {
        withDefaults { defaults in
            UpdateReleaseNotesStore.save(
                version: "2.3.0",
                build: "13",
                notes: ["初始说明"],
                defaults: defaults
            )

            XCTAssertEqual(
                UpdateReleaseNotesStore.notice(forBuild: "13", defaults: defaults)?.notes,
                ["初始说明"]
            )
            XCTAssertNil(
                UpdateReleaseNotesStore.notice(forBuild: "12", defaults: defaults)
            )

            UpdateReleaseNotesStore.updateNotes(
                ["下载完成后可重启更新", "补充稳定性修复"],
                forBuild: "13",
                defaults: defaults
            )

            XCTAssertEqual(
                UpdateReleaseNotesStore.notice(forBuild: "13", defaults: defaults)?.notes,
                ["下载完成后可重启更新", "补充稳定性修复"]
            )
        }
    }

    func testReleaseNotesParserRemovesMarkupAndBulletPrefixes() {
        XCTAssertEqual(
            UpdateReleaseNotesParser.parse("# 2.3.0\n- 第一项\n* 第二项\n<div>第三项</div>"),
            ["第一项", "第二项", "第三项"]
        )
    }

    func testReleaseNotesRejectMultilineWebDocument() {
        let page = "<!DOCTYPE html>\n<html\nlang=\"en\"\ndata-color-mode=\"auto\"\n>\n<script>{\"imports\":{}}</script></html>"
        XCTAssertTrue(UpdateReleaseNotesParser.containsHTMLDocument(page))
        XCTAssertEqual(UpdateReleaseNotesParser.parse(page), [])
    }

    func testCachedWebDocumentDoesNotAppearInUpdateNotice() {
        withDefaults { defaults in
            UpdateReleaseNotesStore.save(version: "2.3.2", build: "13", notes: ["<html", "lang=\"en\"", "data-color-mode=\"auto\""], defaults: defaults)
            XCTAssertEqual(UpdateReleaseNotesStore.notice(forBuild: "13", defaults: defaults)?.notes, ["包含改进和修复。"])
        }
    }

    func testOmittedChannelResolvesAsProduction() throws {
        let environment = try UpdateEnvironment.resolve(info: productionEnvironmentInfo())

        XCTAssertEqual(environment.releaseChannel, .production)
        XCTAssertEqual(environment.allowedSparkleChannels, [])
        XCTAssertEqual(
            environment.primaryFeedURL.absoluteString,
            "https://github.com/kains2866/Muci/releases/latest/download/appcast.xml"
        )
    }

    func testCompleteTestEnvironmentUsesOnlyDedicatedValues() throws {
        var info = productionEnvironmentInfo()
        info[UpdateEnvironment.releaseChannelKey] = "test"
        info[UpdateEnvironment.testPrimaryFeedURLKey] =
            "https://github.com/kains2866/Muci/releases/download/test/appcast.xml"
        info[UpdateEnvironment.testFallbackFeedURLKey] =
            "https://github.com/kains2866/Muci/releases/download/test/fallback-appcast.xml"
        info[UpdateEnvironment.testPublicKeyKey] = testSigningKey
        info[UpdateEnvironment.primaryFeedURLKey] =
            info[UpdateEnvironment.testPrimaryFeedURLKey]
        info[UpdateEnvironment.fallbackFeedURLKey] =
            info[UpdateEnvironment.testFallbackFeedURLKey]
        info[UpdateEnvironment.publicKeyKey] = info[UpdateEnvironment.testPublicKeyKey]
        info[UpdateEnvironment.bundleIdentifierKey] = "com.kains.miuz.test"
        info[UpdateEnvironment.displayNameKey] = "kmgccc_player Test"

        let environment = try UpdateEnvironment.resolve(info: info)

        XCTAssertEqual(environment.releaseChannel, .test)
        XCTAssertEqual(environment.allowedSparkleChannels, ["test"])
        XCTAssertEqual(environment.publicKey, testSigningKey)
        XCTAssertTrue(environment.primaryFeedURL.path.contains("/test/"))
        XCTAssertEqual(environment.fallbackFeedURL?.path.contains("/test/"), true)
    }

    func testTestEnvironmentFailsClosedWithoutDedicatedKey() {
        var info = productionEnvironmentInfo()
        info[UpdateEnvironment.releaseChannelKey] = "test"
        info[UpdateEnvironment.testPrimaryFeedURLKey] =
            "https://github.com/kains2866/Muci/releases/download/test/appcast.xml"
        info[UpdateEnvironment.testFallbackFeedURLKey] =
            "https://github.com/kains2866/Muci/releases/download/test/fallback-appcast.xml"

        XCTAssertThrowsError(try UpdateEnvironment.resolve(info: info)) { error in
            XCTAssertEqual(
                error as? UpdateEnvironmentError,
                .missingValue(UpdateEnvironment.testPublicKeyKey)
            )
        }
    }

    func testTestEnvironmentRejectsProductionSparkleExpansion() {
        var info = productionEnvironmentInfo()
        info[UpdateEnvironment.releaseChannelKey] = "test"
        info[UpdateEnvironment.testPrimaryFeedURLKey] =
            "https://github.com/kains2866/Muci/releases/download/test/appcast.xml"
        info[UpdateEnvironment.testFallbackFeedURLKey] =
            "https://github.com/kains2866/Muci/releases/download/test/fallback-appcast.xml"
        info[UpdateEnvironment.testPublicKeyKey] = testSigningKey

        XCTAssertThrowsError(try UpdateEnvironment.resolve(info: info))
    }

    func testTestEnvironmentRejectsProductionKeyReuse() {
        var info = productionEnvironmentInfo()
        info[UpdateEnvironment.releaseChannelKey] = "test"
        info[UpdateEnvironment.testPrimaryFeedURLKey] =
            "https://github.com/kains2866/Muci/releases/download/test/appcast.xml"
        info[UpdateEnvironment.testFallbackFeedURLKey] =
            "https://github.com/kains2866/Muci/releases/download/test/fallback-appcast.xml"
        info[UpdateEnvironment.testPublicKeyKey] = productionSigningKey
        info[UpdateEnvironment.primaryFeedURLKey] =
            info[UpdateEnvironment.testPrimaryFeedURLKey]
        info[UpdateEnvironment.fallbackFeedURLKey] =
            info[UpdateEnvironment.testFallbackFeedURLKey]
        info[UpdateEnvironment.publicKeyKey] = info[UpdateEnvironment.testPublicKeyKey]
        info[UpdateEnvironment.bundleIdentifierKey] = "com.kains.miuz.test"
        info[UpdateEnvironment.displayNameKey] = "kmgccc_player Test"

        XCTAssertThrowsError(try UpdateEnvironment.resolve(info: info)) { error in
            XCTAssertEqual(error as? UpdateEnvironmentError, .productionKeyReuse)
        }
    }

    func testFallbackPolicyAllowsFeedAndNetworkFailures() {
        XCTAssertTrue(
            UpdateFallbackPolicy.shouldUseFallback(
                for: NSError(domain: "SUSparkleErrorDomain", code: 1000)
            )
        )
        XCTAssertTrue(
            UpdateFallbackPolicy.shouldUseFallback(
                for: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
            )
        )
        XCTAssertTrue(
            UpdateFallbackPolicy.shouldUseFallback(
                for: NSError(domain: "SUSparkleErrorDomain", code: 2001)
            )
        )
    }

    func testNoUpdateErrorIsRecognizedAsNormalTerminalOutcome() {
        XCTAssertTrue(
            UpdateFallbackPolicy.isNoUpdateFound(
                NSError(domain: "SUSparkleErrorDomain", code: 1001)
            )
        )
        XCTAssertFalse(
            UpdateFallbackPolicy.isNoUpdateFound(
                NSError(domain: "SUSparkleErrorDomain", code: 1000)
            )
        )
    }

    func testFallbackRecoveryIsBounded() {
        XCTAssertFalse(
            UpdateCheckRecoveryPolicy.hasExhaustedFallbackRetries(
                UpdateCheckRecoveryPolicy.maximumFallbackRetryAttempts - 1
            )
        )
        XCTAssertTrue(
            UpdateCheckRecoveryPolicy.hasExhaustedFallbackRetries(
                UpdateCheckRecoveryPolicy.maximumFallbackRetryAttempts
            )
        )
    }

    func testFallbackPolicyRejectsCancellationAuthenticationAndInstallFailures() {
        XCTAssertFalse(
            UpdateFallbackPolicy.shouldUseFallback(
                for: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
            )
        )
        XCTAssertFalse(
            UpdateFallbackPolicy.shouldUseFallback(
                for: NSError(domain: "SUSparkleErrorDomain", code: 4001)
            )
        )
        XCTAssertFalse(
            UpdateFallbackPolicy.shouldUseFallback(
                for: NSError(domain: "SUSparkleErrorDomain", code: 4007)
            )
        )
        XCTAssertFalse(
            UpdateFallbackPolicy.shouldUseFallback(
                for: NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)
            )
        )
    }

    private func productionEnvironmentInfo() -> [String: Any] {
        [
            UpdateEnvironment.primaryFeedURLKey: "https://github.com/kains2866/Muci/releases/latest/download/appcast.xml",
            UpdateEnvironment.fallbackFeedURLKey: "https://github.com/kains2866/Muci/releases/download/feed/appcast.xml",
            UpdateEnvironment.productionPublicKeyKey: productionSigningKey,
            UpdateEnvironment.publicKeyKey: productionSigningKey,
        ]
    }

    private func withDefaults(_ body: (UserDefaults) -> Void) {
        let suiteName = "UpdatePreferencesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        body(defaults)
    }
}

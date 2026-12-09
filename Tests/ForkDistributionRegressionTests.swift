import CryptoKit
import Foundation

@main
struct ForkDistributionRegressionTests {
    static func main() {
        let primaryKey = UpdateEnvironment.primaryFeedURLKey
        let fallbackKey = UpdateEnvironment.fallbackFeedURLKey
        let publicKey = UpdateEnvironment.publicKeyKey
        let forkFeed = "https://github.com/kains2866/Muci/releases/latest/download/appcast.xml"
        let fallbackFeed = "https://github.com/kains2866/Muci/releases/download/feed/appcast.xml"
        let signingKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let configured = [primaryKey: forkFeed, fallbackKey: fallbackFeed, publicKey: signingKey]
        var failures = 0

        func expect(_ condition: Bool, _ message: String) {
            guard !condition else { return }
            failures += 1
            print("FAIL: \(message)")
        }

        func resolve(_ info: [String: String]) -> UpdateEnvironment? {
            try? UpdateEnvironment.resolve(info: info)
        }

        expect(resolve(configured)?.primaryFeedURL.absoluteString == forkFeed, "Accept a configured fork feed")
        expect(resolve([primaryKey: forkFeed, publicKey: signingKey]) != nil, "Allow a single fork feed")
        expect(resolve([publicKey: signingKey]) == nil, "Require a configured feed")
        expect(resolve([primaryKey: forkFeed]) == nil, "Require a signing key")
        expect(resolve([primaryKey: forkFeed, publicKey: "not-an-ed25519-key"]) == nil, "Reject malformed signing keys")
        expect(resolve([primaryKey: forkFeed, publicKey: Data([0]).base64EncodedString()]) == nil, "Reject a decoded key with the wrong length")

        let testFeed = "https://github.com/kains2866/Muci/releases/download/test/appcast.xml"
        var testConfiguration = [
            UpdateEnvironment.releaseChannelKey: "test",
            UpdateEnvironment.testPrimaryFeedURLKey: testFeed,
            UpdateEnvironment.testPublicKeyKey: signingKey,
            UpdateEnvironment.bundleIdentifierKey: "com.kains.miuz.test",
            UpdateEnvironment.displayNameKey: "Muci Test",
            primaryKey: testFeed,
            publicKey: signingKey,
        ]
        expect(resolve(testConfiguration)?.releaseChannel == .test, "Allow a signed test feed before production is configured")
        testConfiguration[UpdateEnvironment.productionPublicKeyKey] = ""
        expect(resolve(testConfiguration)?.publicKey == signingKey, "Allow an empty production key in a test build")
        testConfiguration[UpdateEnvironment.productionPublicKeyKey] = signingKey
        expect(resolve(testConfiguration) == nil, "Reject reuse when a production signing key exists")

        expect(ForkProjectLinks.issues.absoluteString == "https://github.com/kains2866/Muci/issues", "Feedback opens the forum without diagnostic parameters")
        expect(ForkProjectLinks.releases.absoluteString == "https://github.com/kains2866/Muci/releases", "Manual updates can open fork Releases")
        let forkPackage = URL(string: "https://github.com/kains2866/Muci/releases/download/v2.5.1/Muci.dmg")
        let forkDelta = URL(string: "https://github.com/kains2866/Muci/releases/download/v2.5.1/Muci.delta")
        let upstreamPackage = URL(string: "https://github.com/kmgcc/Muci/releases/download/v2.5.1/Muci.dmg")
        expect(ForkProjectLinks.isFullUpdateAsset(forkPackage, isDelta: false), "Accept a full fork update package")
        expect(!ForkProjectLinks.isFullUpdateAsset(forkDelta, isDelta: true), "Reject a selected fork delta with an unchecked full fallback")
        expect(!ForkProjectLinks.isFullUpdateAsset(upstreamPackage, isDelta: false), "Reject a full upstream update package")
        expect(!ForkProjectLinks.isFullUpdateAsset(nil, isDelta: false), "Require an update package")
        for foreignFeed in [
            "https://player.kmgccc.cn/api/v1/updates/muci/appcast.xml",
            "https://kmgcc.github.io/Muci/appcast.xml",
            "https://github.com/kmgcc/Muci/releases/latest/download/appcast.xml",
            "https://github.com/kains2866/Muci/../Other/releases/latest/download/appcast.xml",
            "\(forkFeed)?redirect=elsewhere",
            "https://github.com:444/kains2866/Muci/releases/latest/download/appcast.xml",
        ] {
            var primary = configured
            primary[primaryKey] = foreignFeed
            expect(resolve(primary) == nil, "Reject foreign or malformed primary feed \(foreignFeed)")

            var fallback = configured
            fallback[fallbackKey] = foreignFeed
            expect(resolve(fallback) == nil, "Reject foreign or malformed fallback \(foreignFeed)")
        }

        let suite = "ForkDistributionRegressionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        expect(!CrashReportPreferences.automaticUploadEnabled(defaults: defaults), "A fresh install cannot upload crashes")
        defaults.set(true, forKey: CrashReportPreferences.automaticUploadKey)
        expect(!CrashReportPreferences.automaticUploadEnabled(defaults: defaults), "An existing opt-in cannot upload crashes")
        expect(defaults.bool(forKey: CrashReportPreferences.automaticUploadKey), "The stored opt-in is preserved")

        guard failures == 0 else { exit(EXIT_FAILURE) }
        print("Fork distribution regression checks passed")
    }
}

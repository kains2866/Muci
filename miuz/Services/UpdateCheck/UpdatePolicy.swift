//
//  UpdatePolicy.swift
//  myPlayer2
//

import Foundation

nonisolated enum ForkProjectLinks {
    static let repository = URL(string: "https://github.com/kains2866/Muci")!
    static let issues = repository.appendingPathComponent("issues")
    static let releases = repository.appendingPathComponent("releases")

    static func isFullUpdateAsset(_ url: URL?, isDelta: Bool) -> Bool {
        !isDelta && url.map(isReleaseAsset) == true
    }

    static func isReleaseAsset(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host?.lowercased() == repository.host,
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil else { return false }

        let path = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        let releasePath = releases.path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == releasePath.count + 3, path.starts(with: releasePath),
              path.suffix(3).allSatisfy({
                  $0 != "." && $0 != ".." && $0.range(of: #"^[a-zA-Z0-9._+-]+$"#, options: .regularExpression) != nil
              }) else { return false }
        return path[releasePath.count] == "download"
            || (path[releasePath.count] == "latest" && path[releasePath.count + 1] == "download")
    }
}

enum UpdateReleaseChannel: String, Equatable {
    case production
    case test
}

enum UpdateEnvironmentError: Error, Equatable {
    case unsupportedChannel(String)
    case missingValue(String)
    case invalidURL(String)
    case invalidPublicKey(String)
    case invalidTestBundleIdentifier
    case invalidTestDisplayName
    case productionKeyReuse
}

struct UpdateEnvironment: Equatable {
    static let releaseChannelKey = "MIUZUpdateReleaseChannel"
    static let primaryFeedURLKey = "MIUZUpdatePrimaryFeedURL"
    static let fallbackFeedURLKey = "MIUZUpdateFallbackFeedURL"
    static let testPrimaryFeedURLKey = "MIUZTestUpdatePrimaryFeedURL"
    static let testFallbackFeedURLKey = "MIUZTestUpdateFallbackFeedURL"
    static let testPublicKeyKey = "MIUZTestUpdatePublicEDKey"
    static let productionPublicKeyKey = "MIUZProductionUpdatePublicEDKey"
    static let publicKeyKey = "SUPublicEDKey"
    static let bundleIdentifierKey = "CFBundleIdentifier"
    static let displayNameKey = "CFBundleDisplayName"

    let releaseChannel: UpdateReleaseChannel
    let primaryFeedURL: URL
    let fallbackFeedURL: URL?
    let publicKey: String

    var allowedSparkleChannels: Set<String> {
        releaseChannel == .test ? ["test"] : []
    }

    static func resolve(info: [String: Any]) throws -> UpdateEnvironment {
        let rawChannel = trimmedString(info[releaseChannelKey])
        let releaseChannel: UpdateReleaseChannel
        if let rawChannel, !rawChannel.isEmpty {
            guard let parsed = UpdateReleaseChannel(rawValue: rawChannel.lowercased()) else {
                throw UpdateEnvironmentError.unsupportedChannel(rawChannel)
            }
            releaseChannel = parsed
        } else {
            releaseChannel = .production
        }

        let primaryKey = releaseChannel == .test
            ? testPrimaryFeedURLKey
            : primaryFeedURLKey
        let fallbackKey = releaseChannel == .test
            ? testFallbackFeedURLKey
            : fallbackFeedURLKey
        let primaryFeedURL = try requiredFeedURL(primaryKey, info: info)
        let fallbackFeedURL = try optionalFeedURL(fallbackKey, info: info)
        guard primaryFeedURL != fallbackFeedURL else {
            throw UpdateEnvironmentError.invalidURL(fallbackKey)
        }

        let publicKey = try requiredPublicKey(
            releaseChannel == .test ? testPublicKeyKey : publicKeyKey,
            info: info
        )
        if releaseChannel == .test {
            guard try requiredFeedURL(primaryFeedURLKey, info: info) == primaryFeedURL,
                  try optionalFeedURL(fallbackFeedURLKey, info: info) == fallbackFeedURL,
                  try requiredPublicKey(publicKeyKey, info: info) == publicKey else {
                throw UpdateEnvironmentError.missingValue(testPublicKeyKey)
            }
            guard primaryFeedURL.path.contains("/releases/download/test/"),
                  fallbackFeedURL?.path.contains("/releases/download/test/") != false else {
                throw UpdateEnvironmentError.invalidURL(fallbackKey)
            }
            guard try requiredString(bundleIdentifierKey, info: info).hasSuffix(".test") else {
                throw UpdateEnvironmentError.invalidTestBundleIdentifier
            }
            guard try requiredString(displayNameKey, info: info).hasSuffix(" Test") else {
                throw UpdateEnvironmentError.invalidTestDisplayName
            }
            if let productionKey = trimmedString(info[productionPublicKeyKey]), !productionKey.isEmpty,
               try requiredPublicKey(productionPublicKeyKey, info: info) == publicKey {
                throw UpdateEnvironmentError.productionKeyReuse
            }
        }

        return UpdateEnvironment(
            releaseChannel: releaseChannel,
            primaryFeedURL: primaryFeedURL,
            fallbackFeedURL: fallbackFeedURL,
            publicKey: publicKey.base64EncodedString()
        )
    }

    private static func optionalFeedURL(_ key: String, info: [String: Any]) throws -> URL? {
        guard let value = trimmedString(info[key]), !value.isEmpty else { return nil }
        return try requiredFeedURL(key, info: info)
    }

    private static func requiredFeedURL(
        _ key: String,
        info: [String: Any]
    ) throws -> URL {
        let value = try requiredString(key, info: info)
        guard let url = URL(string: value), ForkProjectLinks.isReleaseAsset(url),
              url.pathExtension.lowercased() == "xml" else {
            throw UpdateEnvironmentError.invalidURL(key)
        }
        return url
    }

    private static func requiredPublicKey(_ key: String, info: [String: Any]) throws -> Data {
        let value = try requiredString(key, info: info)
        guard let data = Data(base64Encoded: value), data.count == 32 else {
            throw UpdateEnvironmentError.invalidPublicKey(key)
        }
        return data
    }

    private static func requiredString(
        _ key: String,
        info: [String: Any]
    ) throws -> String {
        guard let value = trimmedString(info[key]), !value.isEmpty,
              !value.contains("$(") else {
            throw UpdateEnvironmentError.missingValue(key)
        }
        return value
    }

    private static func trimmedString(_ value: Any?) -> String? {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum UpdateFallbackPolicy {
    static func isNoUpdateFound(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == "SUSparkleErrorDomain" && nsError.code == 1001
    }

    static func shouldUseFallback(for error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return nsError.code != NSURLErrorCancelled
                && nsError.code != NSURLErrorUserAuthenticationRequired
                && nsError.code != NSURLErrorUserCancelledAuthentication
        }

        guard nsError.domain == "SUSparkleErrorDomain" else { return false }
        return [1000, 1002, 1004, 2001].contains(nsError.code)
    }
}

enum UpdateCheckRecoveryPolicy {
    static let checkTimeout: TimeInterval = 60
    static let fallbackRetryInterval: TimeInterval = 0.25
    static let maximumFallbackRetryAttempts = 20

    static func hasExhaustedFallbackRetries(_ attempts: Int) -> Bool {
        attempts >= maximumFallbackRetryAttempts
    }
}

enum UpdatePreferences {
    static let automaticUpdatesEnabledKey = "automaticUpdatesEnabled"
    static let migrationCompletedKey = "automaticUpdatesPreferenceMigrated"
    static let legacyLaunchCheckKey = "checkForUpdatesOnLaunch"
    static let suppressedBuildKey = "updateSuppressedBuild"
    static let readyMetadataKey = "updateReadyMetadata"

    static func migrateIfNeeded(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: migrationCompletedKey) else { return }

        let automaticUpdatesEnabled: Bool
        if defaults.object(forKey: legacyLaunchCheckKey) != nil {
            automaticUpdatesEnabled = defaults.bool(forKey: legacyLaunchCheckKey)
        } else {
            automaticUpdatesEnabled = true
        }

        defaults.set(automaticUpdatesEnabled, forKey: automaticUpdatesEnabledKey)
        defaults.set(true, forKey: migrationCompletedKey)
    }

    static func automaticUpdatesEnabled(defaults: UserDefaults = .standard) -> Bool {
        migrateIfNeeded(defaults: defaults)
        return defaults.bool(forKey: automaticUpdatesEnabledKey)
    }

    static func setAutomaticUpdatesEnabled(
        _ enabled: Bool,
        defaults: UserDefaults = .standard
    ) {
        defaults.set(enabled, forKey: automaticUpdatesEnabledKey)
        defaults.set(true, forKey: migrationCompletedKey)
    }

    static func suppressedBuild(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: suppressedBuildKey)
    }

    static func setSuppressedBuild(_ build: String?, defaults: UserDefaults = .standard) {
        if let build {
            defaults.set(build, forKey: suppressedBuildKey)
        } else {
            defaults.removeObject(forKey: suppressedBuildKey)
        }
    }

    static func readyMetadata(defaults: UserDefaults = .standard) -> UpdateReadyMetadata? {
        guard let data = defaults.data(forKey: readyMetadataKey) else { return nil }
        return try? JSONDecoder().decode(UpdateReadyMetadata.self, from: data)
    }

    static func setReadyMetadata(
        _ metadata: UpdateReadyMetadata?,
        defaults: UserDefaults = .standard
    ) {
        guard let metadata, let data = try? JSONEncoder().encode(metadata) else {
            defaults.removeObject(forKey: readyMetadataKey)
            return
        }
        defaults.set(data, forKey: readyMetadataKey)
    }
}

struct UpdateReadyMetadata: Codable, Equatable {
    static let lifetime: TimeInterval = 48 * 60 * 60

    let version: String
    let build: String
    let readyAt: Date

    var expiresAt: Date {
        readyAt.addingTimeInterval(Self.lifetime)
    }

    func isExpired(at date: Date) -> Bool {
        date >= expiresAt
    }
}

struct UpdateReleaseNotesNotice: Codable, Equatable, Identifiable, Sendable {
    let version: String
    let build: String
    let notes: [String]

    var id: String { build }
}

private struct UpdateReleaseNotesMetadata: Codable, Equatable {
    let version: String
    let build: String
    var notes: [String]
    let preparedAt: Date
}

enum UpdateReleaseNotesStore {
    private static let metadataKey = "updateReleaseNotesMetadata"
    private static let presentedBuildKey = "updateReleaseNotesPresentedBuild"

    static func save(
        version: String,
        build: String,
        notes: [String],
        defaults: UserDefaults = .standard
    ) {
        let metadata = UpdateReleaseNotesMetadata(
            version: version,
            build: build,
            notes: notes,
            preparedAt: Date()
        )
        guard let data = try? JSONEncoder().encode(metadata) else { return }
        defaults.set(data, forKey: metadataKey)
    }

    static func updateNotes(
        _ notes: [String],
        forBuild build: String,
        defaults: UserDefaults = .standard
    ) {
        guard let data = defaults.data(forKey: metadataKey),
              var metadata = try? JSONDecoder().decode(
                  UpdateReleaseNotesMetadata.self,
                  from: data
              ),
              metadata.build == build else {
            return
        }
        metadata.notes = notes
        guard let updatedData = try? JSONEncoder().encode(metadata) else { return }
        defaults.set(updatedData, forKey: metadataKey)
    }

    static func notice(
        forBuild build: String,
        defaults: UserDefaults = .standard
    ) -> UpdateReleaseNotesNotice? {
        guard let data = defaults.data(forKey: metadataKey),
              let metadata = try? JSONDecoder().decode(
                  UpdateReleaseNotesMetadata.self,
                  from: data
              ),
              metadata.build == build else {
            return nil
        }
        return makeNotice(from: metadata)
    }

    static func noticeForCurrentBuild(
        bundle: Bundle = .main,
        defaults: UserDefaults = .standard
    ) -> UpdateReleaseNotesNotice? {
        guard let installedBuild = bundle.object(
            forInfoDictionaryKey: kCFBundleVersionKey as String
        ) as? String,
        !installedBuild.isEmpty,
        let data = defaults.data(forKey: metadataKey),
        let metadata = try? JSONDecoder().decode(
            UpdateReleaseNotesMetadata.self,
            from: data
        ),
        metadata.build == installedBuild,
        defaults.string(forKey: presentedBuildKey) != installedBuild else {
            return nil
        }
        return makeNotice(from: metadata)
    }

    static func markPresented(
        bundle: Bundle = .main,
        defaults: UserDefaults = .standard
    ) {
        guard let installedBuild = bundle.object(
            forInfoDictionaryKey: kCFBundleVersionKey as String
        ) as? String,
        !installedBuild.isEmpty else {
            return
        }
        defaults.set(installedBuild, forKey: presentedBuildKey)
    }

    private static func makeNotice(
        from metadata: UpdateReleaseNotesMetadata
    ) -> UpdateReleaseNotesNotice {
        let notes = UpdateReleaseNotesParser.containsHTMLDocument(
            metadata.notes.joined(separator: "\n")
        ) ? [] : metadata.notes
        return UpdateReleaseNotesNotice(
            version: metadata.version,
            build: metadata.build,
            notes: notes.isEmpty ? ["包含改进和修复。"] : notes
        )
    }
}

enum UpdateReleaseNotesParser {
    static func containsHTMLDocument(_ text: String) -> Bool {
        text.range(
            of: "<(?:!doctype|html|head|script)\\b",
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    static func parse(_ text: String, limit: Int = 8) -> [String] {
        guard limit > 0, !containsHTMLDocument(text) else { return [] }
        let plainText = text.replacingOccurrences(
            of: "<[^>]+>", with: "", options: .regularExpression
        )
        return Array<String>(
            plainText
                .components(separatedBy: .newlines)
                .map { line in
                    line
                        .replacingOccurrences(
                            of: "\\*\\*(.*?)\\*\\*|__(.*?)__",
                            with: "$1$2",
                            options: .regularExpression
                        )
                        .replacingOccurrences(of: "&amp;", with: "&")
                        .replacingOccurrences(of: "&lt;", with: "<")
                        .replacingOccurrences(of: "&gt;", with: ">")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .trimmingCharacters(
                            in: CharacterSet(charactersIn: "-*•")
                        )
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
                .prefix(limit)
        )
        .map { String($0) }
    }
}

enum UpdateBuildPolicy {
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        if let left = Int(lhs), let right = Int(rhs) {
            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
            return .orderedSame
        }
        return lhs.compare(rhs, options: .numeric)
    }

    static func isSuppressed(candidateBuild: String, suppressedBuild: String?) -> Bool {
        guard let suppressedBuild else { return false }
        return compare(candidateBuild, suppressedBuild) != .orderedDescending
    }

    static func shouldClearSuppression(candidateBuild: String, suppressedBuild: String?) -> Bool {
        guard let suppressedBuild else { return false }
        return compare(candidateBuild, suppressedBuild) == .orderedDescending
    }

    static func isAlreadyInstalled(metadata: UpdateReadyMetadata, installedBuild: String?) -> Bool {
        guard let installedBuild, !installedBuild.isEmpty else { return false }
        return compare(metadata.build, installedBuild) != .orderedDescending
    }
}

//
//  AboutSettingsView.swift
//  myPlayer2
//
//  kmgccc_player - About Settings View
//

import AppKit
import MotionKit
import SwiftUI

/// About page with app info, support, and acknowledgements.
struct AboutSettingsView: View {
    @EnvironmentObject private var themeStore: ThemeStore
    @Environment(\.settingsAppForegroundColors) private var appColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.motionTokens) private var motionTokens
    @Environment(\.motionPolicy) private var configuredMotionPolicy
    @State private var page: AboutSettingsPage = .main

    var body: some View {
        Group {
            switch page {
            case .main:
                mainAboutPage
            case .userAgreement:
                legalDocumentPage(
                    fileName: "policy"
                )
            case .privacyPolicy:
                legalDocumentPage(
                    fileName: "privacy"
                )
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var mainAboutPage: some View {
        VStack(alignment: .center, spacing: 10) {
            Spacer(minLength: 40)

            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(Constants.appName)
                    .font(.title.bold())
                Text(
                    String(
                        format: NSLocalizedString("settings.about.version", comment: ""),
                        Constants.appVersion)
                )
                .settingsDescriptionStyle()
            }

            Text("settings.about.description")
                .font(.system(size: SettingsStyleTokens.rowFontSize))
                .multilineTextAlignment(.center)
                .settingsDescriptionStyle()
                .frame(maxWidth: 360)

            Text(NSLocalizedString("settings.about.quote", comment: ""))
                .font(.system(size: SettingsStyleTokens.rowFontSize, weight: .regular))
                .fontWeight(.ultraLight)
                .multilineTextAlignment(.center)
                .settingsDescriptionStyle()
                .frame(maxWidth: 320)
                .padding(.top, 12)

            Spacer()

            Divider()
                .padding(.vertical, 32)

            HStack(spacing: 10) {
                Button(UpdateCoordinator.shared.isUpdateFeedConfigured ? "update.check" : "update.fork_releases") {
                    UpdateCoordinator.shared.checkManually()
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(AppPanelButtonStyle())

                Link("menu.submit_feedback", destination: ForkProjectLinks.issues)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(AppPanelButtonStyle())
            }
            .padding(.bottom, 34)

            complianceSection

            Spacer()
        }
    }

    private var complianceSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(NSLocalizedString("settings.about.compliance", comment: ""))
                .settingsSectionTitleStyle()

            Text("settings.about.compliance_desc")
                .settingsDescriptionStyle()

            VStack(alignment: .leading, spacing: 16) {
                complianceItem(
                    name: "applemusic-like-lyrics",
                    url: "https://github.com/amll-dev/applemusic-like-lyrics",
                    license: "AGPL-3.0"
                )
                complianceItem(
                    name: "MelismaKit",
                    url: "https://github.com/kmgcc/melismakit",
                    license: "AGPL-3.0"
                )
                complianceItem(
                    name: "apple-like-waves",
                    url: "https://github.com/kmgcc/apple-like-waves",
                    license: "MIT"
                )
                complianceItem(
                    name: "LDDC",
                    url: "https://github.com/chenmozhijin/LDDC",
                    license: "GPL-3.0"
                )
                complianceItem(
                    name: "QQMusicApi",
                    url: "https://github.com/L-1124/QQMusicApi",
                    license: "GPL-3.0"
                )
                complianceItem(
                    name: "MediaRemoteAdapter",
                    url: "https://github.com/ungive/mediaremote-adapter",
                    license: "BSD-3-Clause"
                )
                complianceItem(
                    name: "sacad",
                    url: "https://github.com/desbma/sacad",
                    license: "MPL-2.0"
                )
                complianceItem(name: "FFmpeg 8.1.3", url: "https://ffmpeg.org", license: "LGPL-2.1-or-later")
                complianceItem(name: "WavPack 5.8.1", url: "https://www.wavpack.com", license: "BSD-3-Clause")
                complianceItem(name: "DSD Nexus", url: "https://github.com/wichers/dsd-nexus", license: "LGPL-2.1-or-later")
                complianceItem(
                    name: "ncmdump",
                    url: "https://github.com/taurusxin/ncmdump",
                    license: "MIT"
                )
                complianceItem(
                    name: "WhatsNewKit",
                    url: "https://github.com/SvenTiigi/WhatsNewKit",
                    license: "MIT"
                )
                complianceItem(
                    name: "PLCrashReporter",
                    url: "https://github.com/microsoft/plcrashreporter",
                    license: "MIT"
                )
                complianceItem(
                    name: "Sparkle",
                    url: "https://github.com/sparkle-project/Sparkle",
                    license: "MIT"
                )
            }

            VStack(alignment: .leading, spacing: 12) {
                Text(NSLocalizedString("settings.about.inspiration", comment: ""))
                    .settingsRowLabelStyle()

                Text("settings.about.inspiration_desc")
                    .settingsDescriptionStyle()

                VStack(alignment: .leading, spacing: 16) {
                    inspirationItem(
                        name: "Folia",
                        url: "https://github.com/chthollyphile/folia-major",
                        badge: NSLocalizedString("settings.about.inspiration.design", comment: "")
                    )
                }
            }
            .padding(.top, 6)

            VStack(alignment: .leading, spacing: 6) {
                Text("settings.about.source_code")
                    .settingsRowLabelStyle()
                Text("settings.about.source_code_desc")
                    .settingsDescriptionStyle()
                Link(ForkProjectLinks.repository.absoluteString, destination: ForkProjectLinks.repository)
                    .font(.system(size: SettingsStyleTokens.descriptionFontSize))
                Link("settings.about.upstream_author", destination: URL(string: "https://github.com/kmgcc")!)
                    .font(.system(size: SettingsStyleTokens.descriptionFontSize))
                Link(
                    "settings.about.upstream_source",
                    destination: URL(string: "https://github.com/kmgcc/Muci")!
                )
                .font(.system(size: SettingsStyleTokens.descriptionFontSize))
            }
            .padding(.top, 10)

            Text("settings.about.license")
                .settingsDescriptionStyle()

          

            legalDocumentsSection

            Text("settings.about.copyright")
                .font(.caption2)
                .settingsDescriptionStyle()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var legalDocumentsSection: some View {
        HStack(spacing: 10) {
            Button("用户协议") {
                showPage(.userAgreement)
            }
            .buttonStyle(.bordered)
            .clipShape(Capsule())

            Button("隐私政策") {
                showPage(.privacyPolicy)
            }
            .buttonStyle(.bordered)
            .clipShape(Capsule())
        }
        .padding(.top, 2)
    }

    private func legalDocumentPage(fileName: String) -> some View {
        let content = loadDocumentContent(fileName: fileName)

        return VStack(alignment: .leading, spacing: 18) {
            Button {
                showPage(.main)
            } label: {
                Label("返回关于", systemImage: "chevron.left")
            }
            .buttonStyle(.bordered)
            .clipShape(Capsule())
            .controlSize(.small)

            MarkdownRendererView(text: content)
                .textSelection(.enabled)

            Spacer(minLength: 40)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func loadDocumentContent(fileName: String) -> String {
        let candidateURLs = [
            Bundle.main.url(
                forResource: fileName,
                withExtension: "md",
                subdirectory: "LegalDocuments"
            ),
            Bundle.main.url(
                forResource: fileName,
                withExtension: "md",
                subdirectory: "Docs"
            ),
            Bundle.main.url(forResource: fileName, withExtension: "md")
        ].compactMap { $0 }

        guard !candidateURLs.isEmpty else {
            return "文档加载失败"
        }

        for url in candidateURLs {
            if let content = try? String(contentsOf: url, encoding: .utf8) {
                return content
            }
        }

        return "文档读取失败"
    }

    private func showPage(_ nextPage: AboutSettingsPage) {
        let policy = configuredMotionPolicy.resolving(
            accessibilityReduceMotion: reduceMotion
        )
        withAnimation(policy.animation(for: motionTokens[.navigation])) {
            page = nextPage
        }
    }

    private func complianceItem(name: String, url: String, license: String?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .settingsRowLabelStyle()
                Link(url, destination: URL(string: url)!)
                    .font(.system(size: SettingsStyleTokens.descriptionFontSize))
            }
            Spacer()
            if let license = license {
                HStack(spacing: 4) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 10))
                    Text(license)
                        .font(.system(size: 10, weight: .medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(licenseColor(for: license).opacity(0.15))
                )
                .foregroundStyle(licenseColor(for: license))
            }
        }
    }

    private func inspirationItem(name: String, url: String, badge: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .settingsRowLabelStyle()
                Link(url, destination: URL(string: url)!)
                    .font(.system(size: SettingsStyleTokens.descriptionFontSize))
            }
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10))
                Text(badge)
                    .font(.system(size: 10, weight: .medium))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(themeStore.accentColor.opacity(0.15))
            )
            .foregroundStyle(themeStore.accentColor)
        }
    }

    private func licenseColor(for license: String) -> Color {
        switch license {
        case "MIT": return .green
        case "GPL-3.0", "GPL-3.0-or-later", "AGPL-3.0": return .blue
        case "MPL-2.0": return .purple
        case "Apache-2.0": return .teal
        case "BSD", "BSD-3-Clause": return .cyan
        default: return appColors?.secondary ?? .secondary
        }
    }

}

// MARK: - About Easter Egg Support Types

private enum AboutSettingsPage {
    case main
    case userAgreement
    case privacyPolicy
}

// MARK: - Markdown Renderer View

struct MarkdownRendererView: View {
    let text: String
    @EnvironmentObject private var themeStore: ThemeStore

    private var primaryColor: Color {
        themeStore.appForegroundPalette.primaryColor
    }

    private var secondaryColor: Color {
        themeStore.appForegroundPalette.secondaryColor
    }

    var body: some View {
        let lines = text.components(separatedBy: .newlines)
        
        VStack(alignment: .leading, spacing: 10) {
            ForEach(0..<lines.count, id: \.self) { index in
                let line = lines[index].trimmingCharacters(in: .whitespaces)
                if !line.isEmpty {
                    renderLine(line)
                }
            }
        }
    }

    @ViewBuilder
    private func renderLine(_ line: String) -> some View {
        if line.hasPrefix("# ") {
            let cleanText = String(line.dropFirst(2))
            Text(attributedString(for: cleanText))
                .font(.title.bold())
                .foregroundStyle(primaryColor)
                .padding(.top, 20)
                .padding(.bottom, 6)
        } else if line.hasPrefix("## ") {
            let cleanText = String(line.dropFirst(3))
            Text(attributedString(for: cleanText))
                .font(.title3.bold())
                .foregroundStyle(primaryColor)
                .padding(.top, 16)
                .padding(.bottom, 4)
        } else if line.hasPrefix("### ") {
            let cleanText = String(line.dropFirst(4))
            Text(attributedString(for: cleanText))
                .font(.headline.bold())
                .foregroundStyle(primaryColor)
                .padding(.top, 12)
                .padding(.bottom, 2)
        } else if let match = line.range(of: "^\\d+\\.\\s+", options: .regularExpression) {
            let cleanText = String(line[match.upperBound...])
            let prefix = String(line[..<match.upperBound])
            HStack(alignment: .top, spacing: 4) {
                Text(prefix)
                    .font(.body)
                    .foregroundStyle(secondaryColor)
                Text(attributedString(for: cleanText))
                    .font(.body)
                    .foregroundStyle(primaryColor)
            }
            .padding(.leading, 12)
        } else if line.hasPrefix("- ") {
            let cleanText = String(line.dropFirst(2))
            HStack(alignment: .top, spacing: 6) {
                Text("•")
                    .font(.body)
                    .foregroundStyle(secondaryColor)
                Text(attributedString(for: cleanText))
                    .font(.body)
                    .foregroundStyle(primaryColor)
            }
            .padding(.leading, 12)
        } else if line.hasPrefix("* ") {
            let cleanText = String(line.dropFirst(2))
            HStack(alignment: .top, spacing: 6) {
                Text("•")
                    .font(.body)
                    .foregroundStyle(secondaryColor)
                Text(attributedString(for: cleanText))
                    .font(.body)
                    .foregroundStyle(primaryColor)
            }
            .padding(.leading, 12)
        } else {
            Text(attributedString(for: line))
                .font(.body)
                .foregroundStyle(primaryColor)
                .lineSpacing(4)
        }
    }

    private func attributedString(for string: String) -> AttributedString {
        let processedString = replaceBareURLsWithMarkdownLinks(in: string)
        do {
            var options = AttributedString.MarkdownParsingOptions()
            options.interpretedSyntax = .inlineOnlyPreservingWhitespace
            return try AttributedString(markdown: processedString, options: options)
        } catch {
            return AttributedString(string)
        }
    }

    private func replaceBareURLsWithMarkdownLinks(in string: String) -> String {
        // Find URLs starting with http:// or https://
        let pattern = "(https?://[a-zA-Z0-9\\.\\-_~/\\?&;=\\+%#\\(\\)]+)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return string }
        let nsString = string as NSString
        let matches = regex.matches(in: string, range: NSRange(location: 0, length: nsString.length))
        
        var result = string
        for match in matches.reversed() {
            let urlRange = match.range
            let url = nsString.substring(with: urlRange)
            let markdownLink = "[\(url)](\(url))"
            if let range = Range(urlRange, in: result) {
                result.replaceSubrange(range, with: markdownLink)
            }
        }
        
        // Handle email: apoptosise@outlook.com -> [apoptosise@outlook.com](mailto:apoptosise@outlook.com)
        let emailPattern = "([a-zA-Z0-9\\.\\-_]+@[a-zA-Z0-9\\.\\-_]+\\.[a-zA-Z]{2,})"
        if let emailRegex = try? NSRegularExpression(pattern: emailPattern) {
            let emailNsString = result as NSString
            let emailMatches = emailRegex.matches(in: result, range: NSRange(location: 0, length: emailNsString.length))
            for match in emailMatches.reversed() {
                let emailRange = match.range
                let email = emailNsString.substring(with: emailRange)
                let markdownEmail = "[\(email)](mailto:\(email))"
                if let range = Range(emailRange, in: result) {
                    result.replaceSubrange(range, with: markdownEmail)
                }
            }
        }
        
        return result
    }
}

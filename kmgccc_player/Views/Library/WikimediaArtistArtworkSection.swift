import SwiftUI

struct WikimediaArtistArtworkSection: View {
    let isSearching: Bool
    let message: String?
    let portraits: [WikimediaArtistPortrait]
    let selectedID: String?
    let attribution: WikimediaArtistArtworkAttribution?
    let search: () -> Void
    let select: (WikimediaArtistPortrait) -> Void

    var body: some View {
        SettingsSection("Wikimedia Commons") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button(
                        String(localized: "artist_artwork.wikimedia.search", defaultValue: "Find Wikimedia Portraits"),
                        action: search
                    )
                    .buttonStyle(AppPanelButtonStyle())
                    .disabled(isSearching)
                    if isSearching {
                        ProgressView().controlSize(.small)
                    }
                }
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(portraits) { portrait in
                    HStack(spacing: 8) {
                        Button {
                            select(portrait)
                        } label: {
                            HStack(spacing: 8) {
                                if let image = NSImage(data: portrait.data) {
                                    Image(nsImage: image)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 44, height: 44)
                                }
                                VStack(alignment: .leading) {
                                    Text(portrait.artistName)
                                    Text("\(portrait.width) × \(portrait.height)")
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                    if let description = portrait.artistDescription {
                                        Text(description)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 8)
                                if selectedID == portrait.id {
                                    Image(systemName: "checkmark")
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .buttonStyle(AppPanelButtonStyle())
                        .accessibilityAddTraits(selectedID == portrait.id ? .isSelected : [])
                        Link(destination: portrait.attribution.filePage) {
                            Image(systemName: "arrow.up.right.square")
                        }
                        .accessibilityLabel(String(localized: "artist_artwork.wikimedia.file", defaultValue: "Commons file page"))
                    }
                }
                if let attribution {
                    WikimediaArtworkCredit(attribution: attribution)
                }
            }
        }
    }

}

struct WikimediaArtworkCredit: View {
    let attribution: WikimediaArtistArtworkAttribution

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(attribution.author)
            if let credit = attribution.credit, credit != attribution.author {
                Text(credit)
            }
            if attribution.filePage.scheme == "https", attribution.filePage.host == "commons.wikimedia.org" {
                Link(
                    String(localized: "artist_artwork.wikimedia.file", defaultValue: "Commons file page"),
                    destination: attribution.filePage
                )
            }
            if let licenseURL = attribution.licenseURL,
               licenseURL.scheme == "https", licenseURL.host == "creativecommons.org" {
                Link(attribution.licenseName, destination: licenseURL)
            } else {
                Text(attribution.licenseName)
            }
        }
        .font(.caption)
    }
}

import SwiftUI

struct ArtistArtworkCandidateChooser: View {
    let results: ArtistArtworkSearch?
    let selectedID: String?
    let currentAttribution: WikimediaArtistArtworkAttribution?
    let select: (ArtistArtworkCandidate) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let currentAttribution {
                WikimediaArtworkCredit(attribution: currentAttribution)
            }
            if let results {
                if results.failures.contains(.catalog) {
                    Text(String(localized: "artist_artwork.match.catalog_failed", defaultValue: "Catalog artwork search failed."))
                        .settingsDescriptionStyle()
                }
                if results.failures.contains(.commons) {
                    Text(String(localized: "artist_artwork.match.commons_failed", defaultValue: "Wikimedia Commons artwork search failed."))
                        .settingsDescriptionStyle()
                }
                if !results.isLoading, results.candidates.isEmpty {
                    Text(String(localized: "artist_artwork.match.empty", defaultValue: "No usable portraits found."))
                        .settingsDescriptionStyle()
                }
                ForEach(results.candidates) { candidate in
                    Divider()
                    candidateRow(candidate)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func candidateRow(_ candidate: ArtistArtworkCandidate) -> some View {
        let identity = identity(for: candidate)
        let isSelected = selectedID == candidate.id
        return VStack(alignment: .leading, spacing: 5) {
            Button {
                select(candidate)
            } label: {
                HStack(spacing: 10) {
                    Group {
                        if let image = NSImage(data: candidate.data) {
                            Image(nsImage: image).resizable().scaledToFit()
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 52, height: 52)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(identity.name ?? identity.source)
                            .fontWeight(.semibold)
                        HStack(spacing: 8) {
                            if identity.name != nil { Text(identity.source) }
                            if candidate.width > 0, candidate.height > 0 {
                                Text("\(candidate.width) × \(candidate.height)").monospacedDigit()
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if let note = identity.note {
                            Text(note).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            if let attribution = candidate.attribution {
                WikimediaArtworkCredit(attribution: attribution)
                    .padding(.leading, 62)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func identity(for candidate: ArtistArtworkCandidate) -> (source: String, name: String?, note: String?) {
        switch candidate {
        case .catalog(let cover):
            let source = switch cover.source {
            case .appleMusic: "Apple Music"
            case .sacad: "SACAD"
            case .netease: "NetEase"
            case .qqmusic: String(localized: "artist_metadata.match.qqmusic", defaultValue: "QQ Music")
            }
            return (source, cover.matchedArtist, nil)
        case .commons(let portrait):
            return ("Wikimedia Commons", portrait.artistName, portrait.artistDescription)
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

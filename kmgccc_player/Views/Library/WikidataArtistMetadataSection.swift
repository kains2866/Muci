import SwiftUI

struct WikidataArtistMetadataSection: View {
    let isSearching: Bool
    let message: String?
    let candidates: [WikidataArtistMetadataCandidate]
    let selectedID: String?
    let canSearch: Bool
    let original: ArtistEntry
    let draft: ArtistEntry
    let search: () -> Void
    let select: (WikidataArtistMetadataCandidate) -> Void

    var body: some View {
        SettingsSection("Wikidata") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button(
                        String(localized: "artist_metadata.wikidata.search", defaultValue: "Find Missing Details"),
                        action: search
                    )
                    .buttonStyle(AppPanelButtonStyle())
                    .disabled(isSearching || !canSearch)
                    if isSearching {
                        ProgressView().controlSize(.small)
                    }
                }
                if !canSearch {
                    Text(String(localized: "artist_metadata.wikidata.save_name", defaultValue: "Save the artist’s new name before searching Wikidata."))
                        .settingsDescriptionStyle()
                } else if let message {
                    Text(message).settingsDescriptionStyle()
                } else if !candidates.isEmpty {
                    Text(String(localized: "artist_metadata.wikidata.confirm", defaultValue: "Choose the correct artist. Saving fills only fields that are still missing."))
                        .settingsDescriptionStyle()
                }
                ForEach(candidates) { candidate in
                    let fields = candidate.fields.missing(in: original).missing(in: draft)
                    HStack(alignment: .top, spacing: 8) {
                        Button {
                            select(candidate)
                        } label: {
                            candidateLabel(candidate, fields: fields)
                        }
                        .buttonStyle(AppPanelButtonStyle())
                        .disabled(fields.isEmpty || !canSearch)
                        .accessibilityAddTraits(selectedID == candidate.id ? .isSelected : [])
                        if let url = candidate.sourceURL {
                            Link(candidate.id, destination: url)
                        }
                    }
                }
            }
        }
    }

    private func candidateLabel(_ candidate: WikidataArtistMetadataCandidate, fields: WikidataArtistFields) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(candidate.name)
                if let description = candidate.description {
                    Text(description).foregroundStyle(.secondary)
                }
                if let foreignName = fields.foreignName {
                    LabeledContent {
                        Text(foreignName)
                    } label: {
                        Text(String(localized: "artist_metadata.wikidata.name", defaultValue: "Alternate-language name"))
                    }
                }
                if !fields.genres.isEmpty {
                    LabeledContent {
                        Text(fields.genres.joined(separator: ", "))
                    } label: {
                        Text(String(localized: "artist_metadata.wikidata.genres", defaultValue: "Genres"))
                    }
                }
                if let region = fields.region {
                    LabeledContent {
                        Text(region)
                    } label: {
                        Text(String(localized: "artist_metadata.wikidata.region", defaultValue: "Region"))
                    }
                }
                if fields.isEmpty {
                    Text(String(localized: "artist_metadata.wikidata.no_missing", defaultValue: "No missing fields to fill from this result."))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            Spacer(minLength: 4)
            if selectedID == candidate.id, !fields.isEmpty {
                Image(systemName: "checkmark")
                    .accessibilityHidden(true)
            }
        }
    }
}

import SwiftUI

struct ArtistMetadataMatchingSection: View {
    let results: ArtistMetadataMatchSearch?
    let selectedIDs: [ArtistMetadataMatchSource: String]
    let canSearch: Bool
    let original: ArtistEntry
    let draft: ArtistEntry
    let search: () -> Void
    let select: (ArtistMetadataMatchCandidate) -> Void

    var body: some View {
        SettingsSection("在线匹配") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button(
                        String(localized: "artist_metadata.match.search", defaultValue: "Find Missing Details"),
                        action: search
                    )
                    .buttonStyle(AppPanelButtonStyle())
                    .disabled(results?.isLoading == true || !canSearch)
                    if results?.isLoading == true {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(Text("正在检索艺人资料"))
                    }
                }
                if !canSearch {
                    Text(String(localized: "artist_metadata.match.save_name", defaultValue: "Save the artist’s new name before searching."))
                        .settingsDescriptionStyle()
                } else if let results {
                    ForEach(ArtistMetadataMatchSource.allCases, id: \.self) { source in
                        if let status = providerStatus(source, in: results) {
                            Text(status).settingsDescriptionStyle()
                        }
                    }
                    if results.candidates.contains(where: hasMissingFields) {
                        Text(String(localized: "artist_metadata.match.confirm", defaultValue: "Confirm one match per provider. Wikidata takes precedence for alternate name, genres, and region. QQ Music fills gaps and can add a biography and Singer MID."))
                            .settingsDescriptionStyle()
                    }
                    ForEach(results.candidates) { candidate in
                        Divider()
                        candidateRow(candidate)
                    }
                }
            }
        }
    }

    private func hasMissingFields(_ candidate: ArtistMetadataMatchCandidate) -> Bool {
        !candidate.missing(in: original, draft).isEmpty
    }

    private func providerStatus(_ source: ArtistMetadataMatchSource, in results: ArtistMetadataMatchSearch) -> String? {
        guard let outcome = results.outcomes[source] else { return nil }
        let name = sourceName(source)
        switch outcome {
        case .failed:
            return String(localized: "artist_metadata.match.failed", defaultValue: "\(name) search failed.")
        case .results(let candidates):
            guard !candidates.contains(where: hasMissingFields) else { return nil }
            return String(localized: "artist_metadata.match.empty", defaultValue: "\(name) found no details to fill.")
        }
    }

    private func candidateRow(_ candidate: ArtistMetadataMatchCandidate) -> some View {
        let proposal = candidate.missing(in: original, draft)
        let isSelected = selectedIDs[candidate.source] == candidate.id
        let preferred = candidate.source == .qqMusic && isSelected
            ? results?.selection(ids: selectedIDs).wikidata?.missing(in: original, draft).fields : nil
        return VStack(alignment: .leading, spacing: 5) {
            Button {
                select(candidate)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true)
                    Text(candidate.name)
                        .fontWeight(.semibold)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasMissingFields(candidate) && !isSelected)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            VStack(alignment: .leading, spacing: 4) {
                let source = "\(sourceName(candidate.source)) · \(candidate.sourceID)"
                if let url = candidate.sourceURL {
                    Link(source, destination: url)
                } else {
                    Text(source).foregroundStyle(.secondary)
                }
                if let note = candidate.identityNote {
                    Text(note).foregroundStyle(.secondary)
                }
                if proposal.isEmpty {
                    Text(String(localized: "artist_metadata.match.no_missing", defaultValue: "No missing fields to fill from this match."))
                        .foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                        if let foreignName = proposal.fields.foreignName {
                            fieldRow(String(localized: "artist_metadata.match.name", defaultValue: "Alternate name"),
                                     value: foreignName, preferred: preferred?.foreignName)
                        }
                        if !proposal.fields.genres.isEmpty {
                            let preferredGenres = preferred?.genres.joined(separator: ", ")
                            fieldRow(String(localized: "artist_metadata.match.genres", defaultValue: "Genres"),
                                     value: proposal.fields.genres.joined(separator: ", "),
                                     preferred: preferredGenres?.isEmpty == false ? preferredGenres : nil)
                        }
                        if let region = proposal.fields.region {
                            fieldRow(String(localized: "artist_metadata.match.region", defaultValue: "Region"),
                                     value: region, preferred: preferred?.region)
                        }
                        if let singerMID = proposal.singerMID {
                            fieldRow("Singer MID", value: singerMID)
                        }
                    }
                    if let biography = proposal.biography {
                        DisclosureGroup {
                            Text(biography)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        } label: {
                            Text(String(localized: "artist_metadata.match.biography", defaultValue: "Biography"))
                        }
                    }
                }
            }
            .font(.caption)
            .padding(.leading, 22)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func fieldRow(_ label: String, value: String, preferred: String? = nil) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
                .frame(width: 102, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                if let preferred, preferred != value {
                    Text(String(localized: "artist_metadata.match.conflict", defaultValue: "Uses Wikidata: \(preferred)"))
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func sourceName(_ source: ArtistMetadataMatchSource) -> String {
        switch source {
        case .qqMusic: return String(localized: "artist_metadata.match.qqmusic", defaultValue: "QQ Music")
        case .wikidata: return "Wikidata"
        }
    }
}

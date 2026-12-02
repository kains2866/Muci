import Foundation

@main
struct LibraryCompletionSelectionRegressionTests {
    static func main() {
        precondition(LibraryCompletionOptions().requestedParts == Set(ImportEnrichmentPart.allCases))
        precondition(LibraryCompletionOptions(
            fillMetadata: true, fillLyrics: false, fillMotionArtwork: false
        ).requestedParts == [.cover, .trackMetadata, .artistMetadata, .albumMetadata, .artistArtwork, .albumArtwork])
        precondition(LibraryCompletionOptions(
            fillMetadata: false, fillLyrics: true, fillMotionArtwork: false
        ).requestedParts == [.lyrics])
        precondition(LibraryCompletionOptions(
            fillMetadata: false, fillLyrics: false, fillMotionArtwork: true
        ).requestedParts == [.motionArtwork])
        precondition(!LibraryCompletionOptions(
            fillMetadata: false, fillLyrics: false, fillMotionArtwork: false
        ).hasSelection)
        precondition(!ImportEnrichmentPart.importParts.contains(.motionArtwork))
        selectedCompletionOnlyOffersTrackFields()
        competingRecordingsRequireReview()
        mixedBatchReportsOnlyAttemptedUnresolvedParts()
        print("Library completion selection regression passed")
    }

    private static func selectedCompletionOnlyOffersTrackFields() {
        precondition(LibraryCompletionOptions().selectedTrackParts == [.cover, .lyrics, .trackMetadata])
        let motionOnly = LibraryCompletionOptions(fillMetadata: false, fillLyrics: false, fillMotionArtwork: true)
        precondition(motionOnly.selectedTrackParts.isEmpty)
    }

    private static func competingRecordingsRequireReview() {
        let first = SelectedCompletionMatchCandidate(recording: "studio", score: 92)
        let duplicate = SelectedCompletionMatchCandidate(recording: "studio", score: 91)
        let different = SelectedCompletionMatchCandidate(recording: "compilation", score: 90)
        let uncertain = SelectedCompletionMatchCandidate(recording: "live", score: 71)
        precondition(SelectedCompletionMatchCandidate.choose([first, duplicate], minimumScore: 75) == .match(0))
        precondition(SelectedCompletionMatchCandidate.choose([first, different], minimumScore: 75) == .ambiguous)
        precondition(SelectedCompletionMatchCandidate.choose([uncertain], minimumScore: 75) == .ambiguous)
        precondition(SelectedCompletionMatchCandidate.choose([], minimumScore: 75) == .unmatched)
        precondition(SelectedCompletionMatchCandidate.choose([uncertain, first], minimumScore: 75) == .match(1))
    }

    private static func mixedBatchReportsOnlyAttemptedUnresolvedParts() {
        let tracks = (0..<1_000).map { _ in UUID() }
        let findings: [UUID: [ImportEnrichmentPart: SelectedCompletionPartResult]] = [
            tracks[2]: [.lyrics: .completed, .cover: .unmatched],
            tracks[4]: [.trackMetadata: .ambiguous, .lyrics: .failed],
            tracks[6]: [.cover: .skipped]
        ]
        let snapshot = SelectedTrackCompletionSnapshot(
            id: UUID(), totalCount: tracks.count, completedCount: 3, isRunning: false, isCancelled: true,
            findings: findings
        )
        precondition(snapshot.totalCount == 1_000)
        precondition(snapshot.completedCount == 3)
        precondition(snapshot.isCancelled)
        precondition(snapshot.unmatched == [tracks[2]: [.cover]])
        precondition(snapshot.ambiguous == [tracks[4]: [.trackMetadata]])
        precondition(snapshot.failed == [tracks[4]: [.lyrics]])
        precondition(snapshot.unresolvedTrackIDs == [tracks[2], tracks[4]])
    }
}

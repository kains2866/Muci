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
        print("Library completion selection regression passed")
    }
}

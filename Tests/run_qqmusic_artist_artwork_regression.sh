#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output="$(mktemp -d "${TMPDIR:-/tmp}/qqmusic-artist-tests.XXXXXX")"
trap 'find "$output" -depth -delete' EXIT
cd "$root"

awk '/^nonisolated struct QQMusicArtworkCandidate/{copy=1; print "import Foundation"} copy{print} copy && /^}/{exit}' \
  miuz/Services/QQMusic/QQMusicHelperProcess.swift > "$output/QQMusicArtworkCandidate.swift"
awk '/^nonisolated enum CacheManager/{exit} {print}' \
  miuz/Services/Storage/CacheManager.swift > "$output/DiskCacheRetention.swift"
awk '/^\/\/ Logging shim/{exit} /^(struct |final class )/{$0="nonisolated " $0} {print}' \
  Tests/LibraryNormalizationRegressionTests.swift > "$output/LibraryNormalizationFixtures.swift"

xcrun swiftc -swift-version 6 -default-isolation MainActor -parse-as-library \
  "$output/QQMusicArtworkCandidate.swift" "$output/DiskCacheRetention.swift" \
  "$output/LibraryNormalizationFixtures.swift" \
  miuz/Services/Cover/{QQMusicCoverService,CoverServiceModels}.swift \
  miuz/Services/AMLLDB/AMLLDBTitleNormalizer.swift \
  miuz/Services/ExternalPlayback/ExternalPlaybackTextNormalizer.swift \
  miuz/Services/Search/ManualMusicSearch.swift \
  miuz/Services/Library/{LibraryNormalization,LibraryTextNormalization}.swift \
  miuz/Models/TrackCredit.swift \
  miuz/Utilities/ArtworkDataNormalizer.swift \
  Tests/QQMusicArtistArtworkRegressionTests.swift \
  -o "$output/qqmusic-artist-tests"

"$output/qqmusic-artist-tests"

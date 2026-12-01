#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output="$(mktemp -d "${TMPDIR:-/tmp}/qqmusic-artist-tests.XXXXXX")"
trap 'find "$output" -depth -delete' EXIT
cd "$root"

awk '/^nonisolated struct QQMusicArtworkCandidate/{copy=1; print "import Foundation"} copy{print} copy && /^}/{exit}' \
  kmgccc_player/Services/QQMusic/QQMusicHelperProcess.swift > "$output/QQMusicArtworkCandidate.swift"
awk '/^nonisolated enum CacheManager/{exit} {print}' \
  kmgccc_player/Services/Storage/CacheManager.swift > "$output/DiskCacheRetention.swift"
awk '/^\/\/ Logging shim/{exit} /^(struct |final class )/{$0="nonisolated " $0} {print}' \
  Tests/LibraryNormalizationRegressionTests.swift > "$output/LibraryNormalizationFixtures.swift"

xcrun swiftc -swift-version 6 -default-isolation MainActor -parse-as-library \
  "$output/QQMusicArtworkCandidate.swift" "$output/DiskCacheRetention.swift" \
  "$output/LibraryNormalizationFixtures.swift" \
  kmgccc_player/Services/Cover/{QQMusicCoverService,CoverServiceModels}.swift \
  kmgccc_player/Services/AMLLDB/AMLLDBTitleNormalizer.swift \
  kmgccc_player/Services/ExternalPlayback/ExternalPlaybackTextNormalizer.swift \
  kmgccc_player/Services/Search/ManualMusicSearch.swift \
  kmgccc_player/Services/Library/{LibraryNormalization,LibraryTextNormalization}.swift \
  kmgccc_player/Models/TrackCredit.swift \
  kmgccc_player/Utilities/ArtworkDataNormalizer.swift \
  Tests/QQMusicArtistArtworkRegressionTests.swift \
  -o "$output/qqmusic-artist-tests"

"$output/qqmusic-artist-tests"

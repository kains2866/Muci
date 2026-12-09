#!/usr/bin/env bash
# Standalone regression runner for LibraryNormalization.
#
# The regression file lives outside the xcodebuild scheme on purpose: it
# compiles the normalization sources directly so grouping rules stay honest
# without dragging SwiftData/AppKit in. Keep the source list in sync with the
# real dependencies of LibraryNormalization.swift.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT="${TMPDIR:-/tmp}/library_normalization_regression"

xcrun swiftc -parse-as-library \
  "$ROOT/miuz/Services/Library/LibraryTextNormalization.swift" \
  "$ROOT/miuz/Models/TrackCredit.swift" \
  "$ROOT/miuz/Services/Library/LibraryNormalization.swift" \
  "$ROOT/Tests/LibraryNormalizationRegressionTests.swift" \
  -o "$OUTPUT"

"$OUTPUT"

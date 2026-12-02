#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROBE_OUTPUT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/main-sidebar-regression.XXXXXX")"
trap 'rm -rf "$PROBE_OUTPUT_DIR"' EXIT

xcrun swiftc -swift-version 6 -parse-as-library -default-isolation MainActor \
  "$ROOT/kmgccc_player/Utilities/AudioFormatSupport.swift" \
  "$ROOT/kmgccc_player/Utilities/Constants.swift" \
  "$ROOT/kmgccc_player/AppKit/AppKitMainToolbarPresentation.swift" \
  "$ROOT/kmgccc_player/ViewModels/HomeWindowLayoutState.swift" \
  "$ROOT/Tests/MainSidebarTransitionRegressionTests.swift" \
  -o "$PROBE_OUTPUT_DIR/main-sidebar-regression"
"$PROBE_OUTPUT_DIR/main-sidebar-regression"

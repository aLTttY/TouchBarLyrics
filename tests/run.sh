#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tbl-tests.XXXXXX")"
trap 'rm -rf "$TEST_DIR"' EXIT
clang -fobjc-arc -O1 -g -Wall -Wextra -Werror -mmacosx-version-min=13.0 \
    -framework AppKit -framework CoreGraphics -framework QuartzCore -lsqlite3 -Isrc \
    tests/Tests.m src/TBDiagnostics.m src/TBLRCParser.m src/TBTrackMatcher.m src/TBPlaybackState.m \
    src/TBLyrics.m src/TBTouchBarController.m src/TBPrivate.m src/TBMediaRemote.m \
    -o "$TEST_DIR/tests"
TB_DISABLE_FILE_LOG=1 "$TEST_DIR/tests"

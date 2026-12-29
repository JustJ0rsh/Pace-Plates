#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/watch-store.XXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun swiftc -module-cache-path "$work/modules" SharedWatch/*.swift \
    PacePlatesWatch/WatchWorkoutStore.swift scripts/watch_store_tests.swift -o "$work/tests"
"$work/tests"

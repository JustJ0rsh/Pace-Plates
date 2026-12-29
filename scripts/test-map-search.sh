#!/bin/bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
test_directory="$(mktemp -d "${TMPDIR:-/tmp}/map-search.XXXXXX")"
trap 'rm -rf "$test_directory"' EXIT

swiftc -parse-as-library \
  "$repository_root/WorkingOut/Services/MapSearchService.swift" \
  "$repository_root/scripts/map_search_test_main.swift" \
  -o "$test_directory/map-search-tests"

"$test_directory/map-search-tests"

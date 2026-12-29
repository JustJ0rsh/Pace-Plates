#!/bin/bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
test_directory="$(mktemp -d "${TMPDIR:-/tmp}/elevation-profile.XXXXXX")"
trap 'rm -rf "$test_directory"' EXIT

swiftc -O -parse-as-library \
  "$repository_root/WorkingOut/Models/RunCoordinate.swift" \
  "$repository_root/WorkingOut/Services/RouteRenderPreparation.swift" \
  "$repository_root/scripts/elevation_profile_test_main.swift" \
  -o "$test_directory/elevation-profile-tests"

"$test_directory/elevation-profile-tests"

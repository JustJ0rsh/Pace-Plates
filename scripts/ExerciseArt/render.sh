#!/bin/bash
# Render all bundled demonstrations or a list of movement keys into an output directory.
set -euo pipefail

if [[ $# -lt 1 ]]; then
    echo "Usage: $0 OUTPUT_DIRECTORY [MOVEMENT_KEY ...]" >&2
    exit 2
fi
output=$1
shift
source_dir=$(cd "$(dirname "$0")" && pwd)
prefix=${WEBP_PREFIX:-$(brew --prefix webp)}
build=$(mktemp -d "${TMPDIR:-/tmp}/exercise-art.XXXXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun clang++ -O3 -std=c++20 -Wall -Wextra -I"$prefix/include" "$source_dir/Render.cpp" \
    -L"$prefix/lib" -lwebpmux -lwebp -o "$build/render"

mkdir "$build/art"
if [[ $# -eq 0 ]]; then
    "$build/render" | xargs -P "${JOBS:-4}" -n 1 "$build/render" "$build/art"
else
    "$build/render" "$build/art" "$@"
fi
mkdir -p "$output"
install -m 644 "$build"/art/*.webp "$output/"

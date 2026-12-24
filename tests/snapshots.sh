#!/bin/bash
# Draws the app's windows to PNG files and prints its menu, to check the layout
# without installing. Starts no watcher and changes no setting.
#   ./tests/snapshots.sh <folder>
set -eu
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:?usage: snapshots.sh <folder>}"; mkdir -p "$OUT"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
swiftc -D SNAPSHOT -swift-version 5 -parse-as-library -framework AppKit -o "$T/snap" "$DIR"/app/*.swift
"$T/snap" "$OUT"

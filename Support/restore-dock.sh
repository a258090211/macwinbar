#!/bin/bash
# Use the same backup format and conditional restore as WindowBar.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
swiftc -parse-as-library Sources/WindowBar/DockMode.swift Support/RestoreDock.swift -o "$tmp/restore-dock"
"$tmp/restore-dock" "$@"

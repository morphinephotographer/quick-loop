#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
/usr/bin/xcrun swiftc Sources/MenuBarIcon.swift Sources/Navigation.swift Sources/Rating.swift Sources/ShotInfo.swift Sources/Deletion.swift Sources/Viewer.swift Tests/main.swift -o "$tmp/test"
"$tmp/test"

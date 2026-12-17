#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -swift-version 6 Sources/{Navigation,Rating,ShotInfo,Deletion,Viewer}.swift Tests/Viewer/main.swift -o "$tmp/QuickLoopViewerTests"
"$tmp/QuickLoopViewerTests"

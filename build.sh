#!/bin/bash
# Builds Quick Loop.app (universal arm64 + x86_64, macOS 13+), runs the tests,
# signs and verifies it, then packages a DMG and a ZIP of the compiled app in
# ~/Downloads. Nothing is overwritten: existing archives get a numeric suffix,
# and a failed build never replaces a previous dist/Quick Loop.app.
#
# Signing: uses a stable certificate from your keychain when one exists
# (Developer ID Application, else Apple Development), so macOS keeps the
# Accessibility / Automation permissions across rebuilds. An ad-hoc signature
# changes with every build and makes macOS forget them.
#   SIGN_IDENTITY="<name or SHA-1>" bash build.sh   # pick a certificate
#   SIGN_IDENTITY=- bash build.sh                   # force ad-hoc
# Packaging can be skipped with NO_PACKAGE=1; OUT_DIR=<folder> puts the DMG and ZIP there.
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -s)" != Darwin ]]; then echo 'Build requires macOS.' >&2; exit 1; fi
if ! xcode-select -p >/dev/null 2>&1; then echo 'Run xcode-select --install first.' >&2; exit 1; fi

find_identity() {
  local ids kind hash
  ids="$(/usr/bin/security find-identity -v -p codesigning 2>/dev/null || true)"
  for kind in "Developer ID Application" "Apple Development"; do
    hash="$(printf '%s\n' "$ids" | /usr/bin/awk -v k="\"$kind" 'index($0, k) {print $2; exit}')"
    if [[ -n "$hash" ]]; then printf '%s' "$hash"; return; fi
  done
  printf '%s' -
}
identity="${SIGN_IDENTITY:-$(find_identity)}"
min_macos="13.0"
/usr/bin/plutil -lint Info.plist
bash test.sh

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
mkdir -p dist
stage="$(mktemp -d "$PWD/dist/.build.XXXXXX")"
cleanup() {
  if [[ -n "${mounted:-}" ]]; then /usr/bin/hdiutil detach -quiet "$mounted" || true; fi
  rm -rf "$stage"
}
trap cleanup EXIT
app="$stage/Quick Loop.app"
final="$PWD/dist/Quick Loop.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/AppIcon.icns Resources/MenuBarIcon-16.png Resources/MenuBarIcon-32.png "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
cp Info.plist "$app/Contents/Info.plist"
printf 'APPL????' > "$app/Contents/PkgInfo"

slices=()
for arch in arm64 x86_64; do
  /usr/bin/xcrun --sdk macosx swiftc -swift-version 6 -O -target "$arch-apple-macos$min_macos" \
    -Xlinker -dead_strip \
    -framework AppKit -framework ApplicationServices -framework CoreGraphics -framework CoreServices -framework ServiceManagement -framework ImageIO -framework QuartzCore -framework CoreImage \
    Sources/MenuBarIcon.swift Sources/Navigation.swift Sources/Rating.swift Sources/ShotInfo.swift Sources/Deletion.swift Sources/Viewer.swift Sources/main.swift -o "$stage/QuickLookHelper-$arch"
  /usr/bin/strip -x "$stage/QuickLookHelper-$arch"
  slices+=("$stage/QuickLookHelper-$arch")
done
/usr/bin/lipo -create "${slices[@]}" -output "$app/Contents/MacOS/QuickLookHelper"
[[ "$(/usr/bin/lipo -archs "$app/Contents/MacOS/QuickLookHelper")" == "x86_64 arm64" ]] || { echo "Unexpected architectures" >&2; exit 1; }

/usr/bin/codesign --force --sign "$identity" --identifier local.quicklook.helper "$app"
/usr/bin/codesign --verify --strict --deep "$app"
if [[ "$identity" == - ]]; then
  echo 'Warning: ad-hoc signature; macOS will ask for permissions again after every rebuild.' >&2
else
  printf 'Signed with: %s\n' "$(/usr/bin/codesign -dvv "$app" 2>&1 | /usr/bin/sed -n 's/^Authority=//p' | /usr/bin/head -1)"
fi

# A failed compilation or signing never replaces a previous usable build.
if [[ -e "$final" ]]; then mv "$final" "$stage/previous.app"; fi
if ! mv "$app" "$final"; then
  if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$final"; fi
  exit 1
fi
printf 'Built: %s\n' "$final"
[[ "${NO_PACKAGE:-0}" == 1 ]] && exit 0

downloads="${OUT_DIR:-$HOME/Downloads}"
mkdir -p "$downloads"
unique() { # unique <base> <ext>
  local path="$downloads/$1.$2" n=2
  while [[ -e "$path" ]]; do path="$downloads/$1-$n.$2"; n=$((n+1)); done
  printf '%s' "$path"
}

# ZIP of the compiled app (not the sources), verified after extraction.
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$final" "$stage/app.zip"
/usr/bin/unzip -tq "$stage/app.zip"
mkdir -p "$stage/verify-zip"
/usr/bin/ditto -x -k "$stage/app.zip" "$stage/verify-zip"
/usr/bin/codesign --verify --strict --deep "$stage/verify-zip/Quick Loop.app"

# DMG with the app and an Applications shortcut, verified after mounting.
mkdir -p "$stage/dmg"
/usr/bin/ditto "$final" "$stage/dmg/Quick Loop.app"
ln -s /Applications "$stage/dmg/Applications"
cp LICENSE "$stage/dmg/LICENSE.txt"
/usr/bin/hdiutil create -quiet -volname "Quick Loop $version" -srcfolder "$stage/dmg" \
  -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$stage/app.dmg"
/usr/bin/hdiutil verify -quiet "$stage/app.dmg"
mounted="$stage/mnt"
mkdir -p "$mounted"
/usr/bin/hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mounted" "$stage/app.dmg"
/usr/bin/codesign --verify --strict --deep "$mounted/Quick Loop.app"
/usr/bin/cmp "$mounted/Quick Loop.app/Contents/MacOS/QuickLookHelper" "$final/Contents/MacOS/QuickLookHelper"
/usr/bin/hdiutil detach -quiet "$mounted"; mounted=""

zip_out="$(unique "QuickLoop-$version-app" zip)"
dmg_out="$(unique "QuickLoop-$version" dmg)"
mv -n "$stage/app.zip" "$zip_out"
mv -n "$stage/app.dmg" "$dmg_out"
printf 'ZIP: %s\nDMG: %s\n' "$zip_out" "$dmg_out"

#!/bin/zsh
set -eu
cd "${0:A:h}/.."
export CLANG_MODULE_CACHE_PATH="${TMPDIR:-/tmp}/research-desk-clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="${TMPDIR:-/tmp}/research-desk-swift-cache"
swift build -c release --disable-sandbox
app="/Applications/Research Desk.app"
# Assemble outside Launch Services' app directories before updating the single installed app.
stage=$(mktemp -d "${TMPDIR:-/tmp}/research-desk-release.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources"
cp .build/release/ResearchDesk "$stage/Contents/MacOS/ResearchDesk"
cp -R .build/release/ResearchDesk_ResearchDesk.bundle "$stage/Contents/Resources/"
cp "$app/Contents/Resources/ResearchDesk.icns" "$stage/Contents/Resources/ResearchDesk.icns"
cp "$app/Contents/Info.plist" "$stage/Contents/Info.plist"
codesign --force --sign - "$stage"
codesign --verify "$stage"
ditto "$stage" "$app"
# Seal the installed bundle too: ditto can retain resources from older releases.
codesign --force --sign - "$app"
codesign --verify "$app"
# Remove obsolete packaged copies; workspace data and preferences are retained.
rm -rf "dist/Research Desk.app" "dist/ResearchDeskDebug.app"
printf '%s\n' 'Updated: /Applications/Research Desk.app (release build). Reopen the app to use it.'

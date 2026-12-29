#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IPA="A"$'\xE2\x88\x95'"Part.ipa"
WORK="$HOME/Library/Caches/apart-ios"
PROJECT="$WORK/APart"
TOOLS="$WORK/tools"
LOG="$WORK/build.log"
XCODEGEN="2.49.1"
XCODEGEN_SHA="85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b"

pause() { if [ -t 0 ]; then printf '\nPress Return to close. '; read -r _ || true; fi; }
fail() { printf '\nERROR: %s\n' "$1" >&2; pause; exit 1; }
failed() { tail -n 30 "$LOG" >&2; fail "$1 The full log: $LOG"; }

[ "$(uname)" = "Darwin" ] || fail "This script runs on macOS. On Windows use build_ipa.bat."

version() { defaults read "$1/Contents/version" CFBundleShortVersionString 2>/dev/null || echo 0; }
suitable() { local V; V="$(version "$1")"; V="${V%%.*}"; [ "${V:-0}" -ge 26 ] 2>/dev/null; }

XCODE="$(xcode-select -p 2>/dev/null || true)"
XCODE="${XCODE%/Contents/Developer}"
if ! suitable "$XCODE"; then
    XCODE=""
    while IFS= read -r APP; do
        if suitable "$APP"; then XCODE="$APP"; fi
    done < <({ ls -d /Applications/Xcode*.app 2>/dev/null; mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" 2>/dev/null; } | sort -u || true)
fi
[ -n "$XCODE" ] || fail "Xcode 26 or later was not found. Install it from the App Store: the Command Line Tools alone cannot build iPhone apps."
export DEVELOPER_DIR="$XCODE/Contents/Developer"
echo "Xcode $(version "$XCODE"): $XCODE"

if ! xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
    [ -t 0 ] || fail "Open Xcode once, accept the license and wait for its components to be installed, then run this file again."
    open "$XCODE"
    printf 'Accept the license in Xcode, wait for its components to be installed and press Return here. '
    read -r _
fi

mkdir -p "$PROJECT" "$TOOLS"
: > "$LOG"
rsync -rt --delete --exclude /ThirdParty --exclude /build --exclude /APart.xcodeproj --exclude /Info.plist \
    --exclude .DS_Store --exclude '._*' "$HERE/APart/" "$PROJECT/" >>"$LOG" 2>&1 || failed "The project was not copied."

export PATH="$TOOLS/python/bin:$TOOLS/xcodegen/bin:$PATH:/opt/homebrew/bin:/usr/local/bin"
if ! xcodegen --version >/dev/null 2>&1; then
    echo "Downloading XcodeGen $XCODEGEN..."
    curl -fsSL --retry 3 -o "$TOOLS/xcodegen.zip" "https://github.com/yonaskolb/XcodeGen/releases/download/$XCODEGEN/xcodegen.zip" >>"$LOG" 2>&1 || failed "XcodeGen was not downloaded."
    echo "$XCODEGEN_SHA  $TOOLS/xcodegen.zip" | shasum -a 256 -c - >>"$LOG" 2>&1 || failed "The downloaded XcodeGen is damaged."
    ditto -x -k "$TOOLS/xcodegen.zip" "$TOOLS" >>"$LOG" 2>&1 || failed "XcodeGen was not unpacked."
fi

if ! meson --version >/dev/null 2>&1 || ! ninja --version >/dev/null 2>&1; then
    echo "Downloading Meson and Ninja..."
    xcrun python3 -m venv "$TOOLS/python" >>"$LOG" 2>&1 || failed "The Python environment was not created."
    "$TOOLS/python/bin/python3" -m pip install --quiet --disable-pip-version-check meson ninja >>"$LOG" 2>&1 || failed "Meson and Ninja were not installed."
    hash -r
fi

echo "Building dav1d..."
(cd "$PROJECT" && bash scripts/build_dav1d.sh iphoneos) >>"$LOG" 2>&1 || failed "dav1d was not built."

echo "Building A/Part, this takes a few minutes..."
(cd "$PROJECT" && xcodegen generate) >>"$LOG" 2>&1 || failed "The Xcode project was not generated."

build() {
    (cd "$PROJECT" && xcodebuild -project APart.xcodeproj -scheme APart -configuration Release -sdk iphoneos \
        -destination 'generic/platform=iOS' -derivedDataPath "$WORK/DerivedData" \
        CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build) >"$WORK/xcodebuild.log" 2>&1
}
broken() {
    grep -E '(error|fatal error):' "$WORK/xcodebuild.log" | sort -u | head -n 30 >&2 || true
    fail "The app was not built. The full log: $WORK/xcodebuild.log"
}
APP="$WORK/DerivedData/Build/Products/Release-iphoneos/APart.app"
rm -rf "$APP"
if ! build; then
    grep -qE 'iOS [0-9.]+ is not installed|No simulator runtime' "$WORK/xcodebuild.log" || broken
    [ -t 0 ] || fail "Xcode has no iOS platform. Install it: xcodebuild -downloadPlatform iOS"
    printf 'Xcode has no iOS platform. Download it from Apple now? It takes several gigabytes. [y/N] '
    read -r ANSWER
    case "$ANSWER" in [yY]*) ;; *) fail "The iOS platform can also be installed in Xcode: Settings > Components." ;; esac
    xcodebuild -downloadPlatform iOS || fail "The iOS platform was not downloaded. Install it in Xcode: Settings > Components."
    build || broken
fi
[ -x "$APP/APart" ] || broken

rm -rf "$WORK/Payload" "$WORK/$IPA"
mkdir "$WORK/Payload"
ditto "$APP" "$WORK/Payload/APart.app"
ditto -c -k --norsrc --keepParent "$WORK/Payload" "$WORK/$IPA" || fail "The IPA was not packed."
cp -f "$WORK/$IPA" "$HERE/$IPA" || fail "The IPA could not be saved to $HERE."
echo "Done: $HERE/$IPA"
echo "The IPA is not signed: install it with Sideloadly or a similar tool."
pause

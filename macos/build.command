#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TITLE="A"$'\xE2\x88\x95'"Part"
NAME="$TITLE.app"
DMG="$TITLE.dmg"
ID="com.apart.mac"
MIN="12.3"

pause() { if [ -t 0 ] && [ "${1:-}" != "--no-install" ]; then printf '\nPress Return to close. '; read -r _ || true; fi; }
fail() { printf '\nERROR: %s\n' "$1" >&2; pause; exit 1; }

[ "$(uname)" = "Darwin" ] || fail "This script runs on macOS."
if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "Apple's Command Line Tools are required. Confirm the installation in the window that opens."
    xcode-select --install >/dev/null 2>&1 || true
    [ -t 0 ] || fail "Install the Command Line Tools and run this file again."
    until xcode-select -p >/dev/null 2>&1 && xcrun --find swiftc >/dev/null 2>&1; do sleep 5; done
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/apart.XXXXXX")"
trap 'if [ -d "$WORK/volume" ]; then hdiutil detach "$WORK/volume" -force >/dev/null 2>&1 || true; fi; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/src" "$WORK/$NAME/Contents/MacOS" "$WORK/$NAME/Contents/Resources"
cp "$HERE"/src/*.swift "$WORK/src/"
SDK="$(xcrun --sdk macosx --show-sdk-path)"

echo "Building A/Part ($(xcrun swiftc --version 2>/dev/null | head -n 1))..."
PIDS=()
for ARCH in arm64 x86_64; do
    xcrun swiftc -O -whole-module-optimization -swift-version 5 -suppress-warnings -module-name APart \
        -sdk "$SDK" -target "$ARCH-apple-macos$MIN" -o "$WORK/APart-$ARCH" "$WORK"/src/*.swift >"$WORK/$ARCH.log" 2>&1 &
    PIDS+=($!)
done
for P in "${PIDS[@]}"; do wait "$P" || true; done
for ARCH in arm64 x86_64; do
    if [ ! -x "$WORK/APart-$ARCH" ]; then cat "$WORK/$ARCH.log" >&2; fail "The $ARCH part was not compiled."; fi
done
BINARY="$WORK/$NAME/Contents/MacOS/APart"
xcrun lipo -create "$WORK/APart-arm64" "$WORK/APart-x86_64" -output "$BINARY"
xcrun lipo "$BINARY" -verify_arch arm64 x86_64 || fail "The program does not contain both architectures."
echo "Architectures: $(xcrun lipo -archs "$BINARY")"

cp "$HERE/Info.plist" "$WORK/$NAME/Contents/Info.plist"
cp -R "$HERE/Resources/." "$WORK/$NAME/Contents/Resources/"
find "$WORK/$NAME" \( -name '.DS_Store' -o -name '._*' \) -delete
xattr -cr "$WORK/$NAME"
codesign --force --sign - --identifier "$ID" "$WORK/$NAME" 2>/dev/null || fail "The program was not signed."
codesign --verify --strict "$WORK/$NAME" || fail "The signature is not valid."

mkdir "$WORK/dmg"
ditto "$WORK/$NAME" "$WORK/dmg/$NAME"
ln -s /Applications "$WORK/dmg/Applications"
cp "$HERE/dmg/background.tiff" "$WORK/dmg/.background.tiff"
cp "$HERE/dmg/VolumeIcon.icns" "$WORK/dmg/.VolumeIcon.icns"
cp "$HERE/dmg/DS_Store" "$WORK/dmg/.DS_Store"

image() {
    for TRY in 1 2 3 4 5; do
        if hdiutil "$@" >"$WORK/dmg.log" 2>&1; then return 0; fi
        sleep 2
    done
    cat "$WORK/dmg.log" >&2
    return 1
}

decorate() {
    local V="$WORK/volume" PICTURE="$WORK/volume/.background.tiff" DATE PICTURE_DATE PICTURE_ID
    DATE="$(stat -f %B "$V")" && PICTURE_DATE="$(stat -f %B "$PICTURE")" && PICTURE_ID="$(stat -f %i "$PICTURE")" || return 1
    perl -e '
        my $file = shift;
        open(my $h, "+<:raw", $file) or die "$file: $!\n";
        my $d = do { local $/; <$h> };
        for my $mark (0x7A5A1D01, 0x7A5A1D02, 0x7A5A1D03) {
            my ($old, $new) = (pack("N", $mark), pack("N", shift));
            $d =~ s/\Q$old\E/$new/g or die "no marker in $file\n";
        }
        seek($h, 0, 0); print $h $d; close($h) or die "$file: $!\n";
    ' "$V/.DS_Store" "$((DATE + 2082844800))" "$((PICTURE_DATE + 2082844800))" "$PICTURE_ID" || return 1
    xattr -wx com.apple.FinderInfo "0000000000000000040000000000000000000000000000000000000000000000" "$V" || return 1
    rm -rf "$V/.Trashes" "$V/.fseventsd"
}

image create -volname "$TITLE" -srcfolder "$WORK/dmg" -fs HFS+ -format UDRW -ov "$WORK/draft.dmg" || fail "The disk image was not created."
mkdir "$WORK/volume"
image attach "$WORK/draft.dmg" -readwrite -nobrowse -noautoopen -mountpoint "$WORK/volume" || fail "The disk image was not opened."
decorate || echo "The window of the disk image may look plain; the program inside is fine."
sync
image detach "$WORK/volume" || hdiutil detach "$WORK/volume" -force >/dev/null 2>&1 || fail "The disk image was not closed."
rmdir "$WORK/volume" 2>/dev/null || true
image convert "$WORK/draft.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$WORK/$DMG" || fail "The disk image was not saved."
cp -f "$WORK/$DMG" "$HERE/$DMG" || fail "The disk image could not be saved to $HERE. If it is open, eject it and try again."
rm -f "$HERE/APart.dmg"
echo "Done: $HERE/$DMG"

if [ "${1:-}" = "--no-install" ] || [ ! -t 0 ]; then exit 0; fi

printf '\nInstall to /Applications and start? [Y/n] '
read -r ANSWER
case "$ANSWER" in [nN]*) exit 0 ;; esac
pkill -x APart 2>/dev/null && sleep 1 || true
OLD="/Applications/APart.app"
if [ -d "/Applications/$NAME" ] || [ -d "$OLD" ]; then for S in ScreenCapture Accessibility AppleEvents; do tccutil reset "$S" "$ID" >/dev/null 2>&1 || true; done; fi
rm -rf "/Applications/$NAME" "$OLD" && ditto "$WORK/$NAME" "/Applications/$NAME" || fail "The program could not be copied to /Applications."
open "/Applications/$NAME"
echo "A/Part is running: its icon is at the right of the menu bar."
pause

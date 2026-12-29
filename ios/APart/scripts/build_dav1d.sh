#!/bin/bash
set -euo pipefail

SDK="${1:?iphoneos или iphonesimulator}"
VERSION="1.5.5"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/ThirdParty/dav1d/$SDK"

if [ -f "$OUT/lib/libdav1d.a" ] && [ -f "$OUT/.version" ] && [ "$(cat "$OUT/.version")" = "$VERSION" ]; then
  echo "dav1d $VERSION для $SDK уже собран"
  exit 0
fi

command -v meson >/dev/null || brew install meson
command -v ninja >/dev/null || brew install ninja

WORK="$(mktemp -d)"
git clone --quiet --depth 1 --branch "$VERSION" https://github.com/videolan/dav1d.git "$WORK/src"

SDKPATH="$(xcrun --sdk "$SDK" --show-sdk-path)"
CC="$(xcrun --sdk "$SDK" -f clang)"
AR="$(xcrun --sdk "$SDK" -f ar)"
STRIP="$(xcrun --sdk "$SDK" -f strip)"
if [ "$SDK" = "iphoneos" ]; then TARGET="arm64-apple-ios17.0"; else TARGET="arm64-apple-ios17.0-simulator"; fi

cat > "$WORK/cross.txt" <<EOF
[binaries]
c = ['$CC']
ar = '$AR'
strip = '$STRIP'

[built-in options]
c_args = ['-target', '$TARGET', '-isysroot', '$SDKPATH']
c_link_args = ['-target', '$TARGET', '-isysroot', '$SDKPATH']

[host_machine]
system = 'darwin'
subsystem = '$( [ "$SDK" = "iphoneos" ] && echo ios || echo ios-simulator )'
kernel = 'xnu'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
EOF

meson setup "$WORK/build" "$WORK/src" --cross-file "$WORK/cross.txt" \
  --buildtype release --default-library static --prefix "$OUT" \
  -Denable_tools=false -Denable_tests=false -Denable_examples=false -Dlogging=false
ninja -C "$WORK/build" install
echo "$VERSION" > "$OUT/.version"
rm -rf "$WORK"
echo "dav1d $VERSION для $SDK собран: $OUT"

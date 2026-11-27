#!/bin/sh
# basstap installer.
#
#   curl -fsSL https://raw.githubusercontent.com/w0rse/basstap/main/install.sh | sh
#
# Downloads basstap's source (two files), builds it on your Mac, puts the binary in ~/.local/bin
# and starts it. Nothing is installed system-wide and nothing needs sudo.
#
#   BASSTAP_DIR=/some/folder   install there instead of ~/.local/bin
#   BASSTAP_NO_RUN=1           build and install, but don't start it

set -eu

SRC="${BASSTAP_SRC:-https://raw.githubusercontent.com/w0rse/basstap/main}"
DEST="${BASSTAP_DIR:-$HOME/.local/bin}"

say() { printf '  %s\n' "$*"; }
fail() { printf '\n  basstap: %s\n\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || fail "this only runs on macOS."

# The audio tap needs macOS 14.2.
version=$(sw_vers -productVersion)
major=${version%%.*}
case "$version" in *.*) rest=${version#*.}; minor=${rest%%.*} ;; *) minor=0 ;; esac
if [ "$major" -lt 14 ] || { [ "$major" -eq 14 ] && [ "$minor" -lt 2 ]; }; then
    fail "needs macOS 14.2 or later (this Mac has $version)."
fi

if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
    fail "needs Xcode or the Command Line Tools. Install them with:  xcode-select --install"
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

say "downloading the source"
curl -fsSL "$SRC/basstap.swift" -o "$tmp/basstap.swift" || fail "couldn't download basstap.swift."
curl -fsSL "$SRC/Info.plist" -o "$tmp/Info.plist" || fail "couldn't download Info.plist."

say "building (under a minute)"
if ! (
    cd "$tmp" &&
    swiftc -O -swift-version 5 basstap.swift -o basstap \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist &&
    codesign -f -s - --identifier local.basstap basstap
) >"$tmp/build.log" 2>&1; then
    cat "$tmp/build.log" >&2
    fail "the build failed. The compiler's output is above."
fi

mkdir -p "$DEST"
cp "$tmp/basstap" "$DEST/basstap"
rm -rf "$tmp"
trap - EXIT

say "installed: $DEST/basstap"
say "run it again any time with:  $DEST/basstap    (options: $DEST/basstap --help)"

if [ -n "${BASSTAP_NO_RUN:-}" ]; then exit 0; fi

say ""
say "starting. macOS will ask whether basstap may record system audio: choose Allow."
say "then play something bass-heavy and rest your fingers on the trackpad."
say ""
exec "$DEST/basstap"

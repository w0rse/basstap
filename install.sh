#!/bin/sh
# basstap installer.
#
#   curl -fsSL https://raw.githubusercontent.com/w0rse/basstap/main/install.sh | sh
#
# Downloads the latest release (a signed, notarized binary for Apple Silicon and Intel Macs), puts it
# in ~/.local/bin and starts it. Nothing is installed system-wide and nothing needs sudo.
#
#   BASSTAP_DIR=/some/folder    install there instead of ~/.local/bin
#   BASSTAP_NO_RUN=1            install, but don't start it
#   BASSTAP_FROM_SOURCE=1       build it on this Mac instead of downloading the binary
#                               (needs Xcode or the Command Line Tools)

set -eu

ZIP="${BASSTAP_ZIP:-https://github.com/w0rse/basstap/releases/latest/download/basstap.zip}"
SRC="${BASSTAP_SRC:-https://raw.githubusercontent.com/w0rse/basstap/main}"
DEST="${BASSTAP_DIR:-$HOME/.local/bin}"
TEAM="NMQRQPF665"   # the Developer ID team the release binary is signed by
ID="io.github.w0rse.basstap"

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

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# The release binary, checked against the signature it should carry.
download() {
    say "downloading basstap"
    curl -fsSL "$ZIP" -o "$tmp/basstap.zip" || return 1
    ditto -x -k "$tmp/basstap.zip" "$tmp/unzipped" || return 1
    [ -f "$tmp/unzipped/basstap" ] || return 1
    codesign --verify --strict "$tmp/unzipped/basstap" 2>/dev/null || { say "the download's signature doesn't check out"; return 1; }
    codesign -dv "$tmp/unzipped/basstap" 2>&1 | grep -q "^TeamIdentifier=$TEAM\$" || { say "the download isn't signed by basstap's developer"; return 1; }
    cp "$tmp/unzipped/basstap" "$tmp/basstap"
}

# Built here from the two source files.
build() {
    if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
        fail "building needs Xcode or the Command Line Tools. Install them with:  xcode-select --install"
    fi
    say "downloading the source"
    curl -fsSL "$SRC/basstap.swift" -o "$tmp/basstap.swift" || fail "couldn't download basstap.swift."
    curl -fsSL "$SRC/Info.plist" -o "$tmp/Info.plist" || fail "couldn't download Info.plist."
    say "building (under a minute)"
    if ! (
        cd "$tmp" &&
        swiftc -O -swift-version 5 basstap.swift -o basstap \
            -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist &&
        codesign -f -s - --identifier "$ID" basstap
    ) >"$tmp/build.log" 2>&1; then
        cat "$tmp/build.log" >&2
        fail "the build failed. The compiler's output is above."
    fi
}

if [ -n "${BASSTAP_FROM_SOURCE:-}" ]; then
    build
elif ! download; then
    say "couldn't get the release binary; building from source instead"
    build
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

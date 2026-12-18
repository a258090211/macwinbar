#!/bin/bash
# Build locally. Publishing to GitHub is a separate, explicit step.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${CODE_SIGN_IDENTITY:?Set CODE_SIGN_IDENTITY to your macOS signing identity}"
info=Support/Info.plist
read_key() { plutil -extract "$1" raw -o - "$info"; }
version="$(read_key CFBundleShortVersionString)"
account="$(read_key CFBundleIdentifier)"
repo=https://github.com/a258090211/macwinbar
feed="$repo/releases/latest/download/appcast.xml"
actual_feed="$(read_key SUFeedURL)"
if [[ "$version" == *-alpha* || "$version" == *-beta* || "$version" == *-rc* ]]; then
    if [[ "$actual_feed" = "$feed" && "${ALLOW_PRERELEASE:-0}" != "1" ]]; then
        echo "Refusing to package prerelease $version against the stable appcast feed. Set ALLOW_PRERELEASE=1 or use a beta SUFeedURL." >&2
        exit 1
    fi
else
    test "$actual_feed" = "$feed"
fi
notes="Releases/$version.md"
test -s "$notes"
output="$PWD/build/releases/v$version"
mkdir -p "$PWD/build/releases"
stage="$(mktemp -d "$PWD/build/releases/.staging.XXXXXX")"
trap 'rm -r -- "$stage"' EXIT
WINDOWBAR_OUTPUT_DIR="$stage" ./build.sh
app="$stage/WindowBar.app"
tools=(.build/artifacts/*/Sparkle/bin)
test "${#tools[@]}" = 1
if [[ "$("$tools/generate_keys" --account "$account" -p)" != "$(read_key SUPublicEDKey)" ]]; then
    echo 'The Keychain signing key does not match SUPublicEDKey.' >&2
    exit 1
fi
name="WindowBar-$version-arm64"
files="$stage/files"
mkdir "$files"
ditto -c -k --keepParent --norsrc --noextattr "$app" "$files/$name.zip"
cp "$notes" "$files/$name.md"
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 --embed-release-notes \
    --download-url-prefix "$repo/releases/download/v$version/" --link "$repo/releases/tag/v$version" "$files"
mv "$files/$name.md" "$stage/notes.md"
xml="$files/appcast.xml"
"$tools/sign_update" --verify --account "$account" "$xml"
value() { xmllint --xpath "string($1)" "$xml"; }
sig="$(value '//enclosure/@*[local-name()="edSignature"]')"
test -n "$sig"
"$tools/sign_update" --verify --account "$account" "$files/$name.zip" "$sig"
test "$(value '//channel/*[local-name()="bundleIdentifier"]')" = "$account"
test "$(value '//item/*[local-name()="version"]')" = "$(read_key CFBundleVersion)"
test "$(value '//item/*[local-name()="shortVersionString"]')" = "$version"
test "$(value '//item/*[local-name()="hardwareRequirements"]')" = arm64
test "$(value '//enclosure/@url')" = "$repo/releases/download/v$version/$name.zip"
test "$(value '//enclosure/@length')" = "$(stat -f %z "$files/$name.zip")"
ditto -x -k "$files/$name.zip" "$stage/extracted"
codesign --verify --deep --strict "$stage/extracted/WindowBar.app"
(cd "$files" && shasum -a 256 "$name.zip" appcast.xml > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
if [[ -e "$output" ]]; then mv "$output" "$stage/previous"; fi
mv "$files" "$output"
echo "$output"

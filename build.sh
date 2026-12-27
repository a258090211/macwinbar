#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --arch arm64
bin="$(swift build -c release --arch arm64 --show-bin-path)"
out="${WINDOWBAR_OUTPUT_DIR:-$PWD/build}"
mkdir -p "$out"
tmp="$(mktemp -d "$out/package.XXXXXX")"
trap 'rm -r -- "$tmp"' EXIT
app="$tmp/WindowBar.app"
exe="$app/Contents/MacOS/WindowBar"
fw="$app/Contents/Frameworks/Sparkle.framework"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp Support/Info.plist "$app/Contents/Info.plist"
cp "$bin/WindowBar" "$exe"
swift Support/Icon.swift "$tmp/WindowBar.iconset"
iconutil -c icns "$tmp/WindowBar.iconset" -o "$app/Contents/Resources/WindowBar.icns"

# Ship only the Apple Silicon slices, including the updater's helper processes.
ditto --arch arm64 --norsrc --noextattr "$bin/Sparkle.framework" "$fw"
licenses=(.build/artifacts/*/Sparkle/LICENSE)
test "${#licenses[@]}" = 1
cp "${licenses[0]}" "$app/Contents/Resources/Sparkle-LICENSE.txt"
# SwiftPM links loose executables. Packaged apps must resolve the bundled framework.
rpaths=(-add_rpath "@executable_path/../Frameworks")
while IFS= read -r path; do
    case "$path" in
        /usr/lib/swift) ;;
        *) rpaths+=(-delete_rpath "$path") ;;
    esac
done < <(otool -l "$exe" | awk '/cmd LC_RPATH/ { getline; getline; sub(/^ *path /,""); sub(/ \(offset [0-9]+\)$/,""); print }')
install_name_tool "${rpaths[@]}" "$exe"

if [[ -n "${CODE_SIGN_IDENTITY:-}" ]]; then
    identity="$CODE_SIGN_IDENTITY"
elif security find-identity -v -p codesigning 2>/dev/null | grep -q '"wm-dev"'; then
    identity="wm-dev"
else
    identity="-"
fi
sign=(codesign --force --sign "$identity")
if [[ "$identity" == "Developer ID Application:"* ]]; then
    sign+=(--options runtime --timestamp)
else
    sign+=(--timestamp=none)
fi
base="$fw/Versions/Current"
for item in "$base"/XPCServices/*.xpc "$base/Updater.app" "$base/Autoupdate" "$fw" "$app"; do
    "${sign[@]}" "$item"
done
codesign --verify --deep --strict "$app"
while IFS= read -r -d '' file; do
    file -b "$file" | grep -q 'Mach-O' || continue
    if [[ "$(lipo -archs "$file")" != arm64 ]]; then
        echo "Expected arm64 only in $file" >&2
        exit 1
    fi
done < <(find "$app" -type f -perm +111 -print0)
if [[ -e "$out/WindowBar.app" ]]; then
    mv "$out/WindowBar.app" "$tmp/old.app"
fi
mv "$app" "$out/WindowBar.app"
echo "$out/WindowBar.app"

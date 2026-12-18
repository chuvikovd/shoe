#!/bin/bash
#
# Builds a styled, Retina-ready drag-and-drop Shoe.dmg from a built Shoe.app.
#
# Usage: make-dmg.sh <Shoe.app> <output.dmg> [volume-name]
#
# Keep Shoe-<version>.zip alongside the DMG for Sparkle appcast updates.

set -euo pipefail

fail() {
    echo "make-dmg.sh: $*" >&2
    exit 1
}

[[ $# -ge 2 && $# -le 3 ]] || fail "usage: $0 <Shoe.app> <output.dmg> [volume-name]"

app=$1
out=$2
vol=${3:-Shoe}
app_name=$(basename "$app")
here=$(cd "$(dirname "$0")" && pwd)

[[ -d $app ]] || fail "$app: not a directory"
command -v rsvg-convert >/dev/null || fail "rsvg-convert not found (brew install librsvg)"
command -v tiffutil >/dev/null || fail "tiffutil not found"
command -v hdiutil >/dev/null || fail "hdiutil not found"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/shoe-dmg.XXXXXX")
mount_dir=""
dev=""
cleanup() {
    if [[ -n $dev ]]; then
        hdiutil detach "$dev" -quiet 2>/dev/null || hdiutil detach "$dev" -force -quiet 2>/dev/null || true
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT

mkdir -p "$(dirname "$out")"
rm -f "$out"

bg=$tmp/background.tiff
python3 "$here/make-background.py" "$bg"

# Prefer dmgbuild (deterministic .DS_Store without Finder AppleEvents).
if command -v dmgbuild >/dev/null; then
    dmgbuild -s "$here/dmgbuild-settings.py" -D "app=$app" -D "background=$bg" "$vol" "$out"
    exit 0
elif command -v uvx >/dev/null; then
    uvx --from dmgbuild dmgbuild -s "$here/dmgbuild-settings.py" \
        -D "app=$app" -D "background=$bg" "$vol" "$out"
    exit 0
fi

stage=$tmp/stage
mkdir -p "$stage/.background"
ditto "$app" "$stage/$app_name"
ln -s /Applications "$stage/Applications"
cp "$bg" "$stage/.background/background.tiff"

if [[ -f $app/Contents/Resources/shoe.icns ]]; then
    cp "$app/Contents/Resources/shoe.icns" "$stage/.VolumeIcon.icns"
fi

# Size with headroom for HFS+ metadata, .DS_Store, and Retina background
size_kb=$(du -sk "$stage" | awk '{print $1}')
size_mb=$(( (size_kb + 1023) / 1024 + 24 ))

rw=$tmp/rw.dmg
hdiutil create -srcfolder "$stage" -volname "$vol" -fs HFS+ \
    -fsargs "-c c=64,a=16,e=16" -format UDRW -size "${size_mb}m" "$rw" -quiet

attach_out=$(hdiutil attach -readwrite -noverify -noautoopen "$rw")
dev=$(echo "$attach_out" | awk '/Apple_HFS/ {print $1; exit}')
mount_dir=$(echo "$attach_out" | sed -n 's/.*Apple_HFS[[:space:]]*//p' | head -n 1)
[[ -n $dev && -n $mount_dir ]] || fail "failed to attach $rw"

if command -v SetFile >/dev/null && [[ -f $mount_dir/.VolumeIcon.icns ]]; then
    SetFile -a C "$mount_dir" || true
fi

# Configure Finder window layout (icon view, Retina backdrop, symmetric wells).
# Talks directly to Finder's scripting dictionary (never posts global keystrokes).
# Bounded by a 15s timeout so headless/ungranted sessions never hang.
vol_name=$(basename "$mount_dir")
layout_script=$tmp/layout.applescript
cat >"$layout_script" <<EOF
with timeout of 12 seconds
    tell application "Finder"
        tell disk "$vol_name"
            open
            set current view of container window to icon view
            set toolbar visible of container window to false
            set statusbar visible of container window to false
            set the bounds of container window to {180, 140, 820, 540}
            set opts to the icon view options of container window
            set arrangement of opts to not arranged
            set icon size of opts to 104
            set text size of opts to 12
            set background picture of opts to file ".background:background.tiff"
            set position of item "$app_name" of container window to {186, 152}
            set position of item "Applications" of container window to {454, 152}
            close
            open
            update without registering applications
            delay 1
            close
        end tell
    end tell
end timeout
EOF
if [[ ${SHOE_DMG_NO_FINDER:-0} == 1 ]]; then
    echo "make-dmg.sh: Finder layout skipped (SHOE_DMG_NO_FINDER=1)" >&2
elif err=$(perl -e 'alarm 20; exec @ARGV' osascript "$layout_script" 2>&1); then
    :
else
    echo "make-dmg.sh: warning: Finder layout failed: ${err:-timeout}" >&2
fi

chmod -Rf go-w "$mount_dir" 2>/dev/null || true
sync
hdiutil detach "$dev" -quiet
dev=""

mkdir -p "$(dirname "$out")"
rm -f "$out"
hdiutil convert "$rw" -format UDZO -imagekey zlib-level=9 -o "$out" -quiet

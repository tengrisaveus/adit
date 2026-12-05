#!/bin/sh
# Builds the disk image: Adit.app and a link to Applications on a plain
# background with an arrow between them (assets/dmg, made by
# tools/dmg_background.swift). Finder lays the window out once, while the
# image is still writable; the layout is kept in the image's .DS_Store.
# Usage: tools/make_dmg.sh build/Adit.app dist/Adit.dmg
set -eu
app=$1
out=$2
work=build/dmg
rw=build/dmg-rw.dmg

# Finder finds the window by the volume's name, so no other "Adit" may be mounted.
for volume in /Volumes/Adit /Volumes/Adit\ [0-9]*; do
    [ -d "$volume" ] && hdiutil detach "$volume" -quiet -force
done

rm -rf "$work" "$rw" "$out"
mkdir -p "$work/.background" "$(dirname "$out")"
cp -R "$app" "$work/"
ln -s /Applications "$work/Applications"
tiffutil -cathidpicheck assets/dmg/background.png assets/dmg/background@2x.png \
    -out "$work/.background/background.tiff" >/dev/null

hdiutil create -volname Adit -fs HFS+ -srcfolder "$work" -format UDRW -ov "$rw" >/dev/null
mount=$(hdiutil attach -readwrite -noverify -noautoopen "$rw" | awk -F'\t' '/\/Volumes\//{print $NF}')

# Window: 640 × 400 inside, at the background's size. Icons by their centres.
osascript <<EOF
tell application "Finder"
    tell disk "Adit"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 840, 520}
        set options to the icon view options of container window
        set arrangement of options to not arranged
        set icon size of options to 128
        set text size of options to 12
        set background picture of options to file ".background:background.tiff"
        set position of item "Adit.app" of container window to {192, 152}
        set position of item "Applications" of container window to {448, 152}
        close
        open
        update without registering applications
        delay 1
        close
    end tell
end tell
EOF

chmod -Rf go-w "$mount" 2>/dev/null || true
sync
hdiutil detach "$mount" -quiet
hdiutil convert "$rw" -format UDZO -imagekey zlib-level=9 -o "$out" >/dev/null
rm -rf "$rw" "$work"

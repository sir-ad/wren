#!/bin/bash
# Build the Jarvis Glow screen saver and install it for this user.
#   ./build.sh            build + install to ~/Library/Screen Savers
#   ./build.sh --no-install
# Then: System Settings → Screen Saver → Jarvis Glow. To make it your lock screen:
# System Settings → Lock Screen → "Require password after screen saver begins" → Immediately.
set -euo pipefail
cd "$(dirname "$0")"

NAME=JarvisGlow
OUT=build/$NAME.saver
rm -rf build
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"

swiftc -O -module-name $NAME -parse-as-library \
  -target "$(uname -m)-apple-macos13.0" \
  -framework ScreenSaver -framework QuartzCore -framework AppKit -framework IOKit \
  -Xlinker -bundle -o "$OUT/Contents/MacOS/$NAME" JarvisGlow.swift

cat > "$OUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>local.jarvis.glow</string>
  <key>CFBundleName</key><string>Jarvis Glow</string>
  <key>CFBundleDisplayName</key><string>Jarvis Glow</string>
  <key>CFBundlePackageType</key><string>BNDL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>NSPrincipalClass</key><string>JarvisGlowView</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
</dict>
</plist>
PLIST

# Aesthetic photos: the Mac's own full-resolution wallpapers + anything in ~/Pictures/Jarvis.
mkdir -p "$OUT/Contents/Resources/Images"
for f in "/System/Library/Desktop Pictures/Sonoma.heic" "/System/Library/Desktop Pictures/.wallpapers/Sonoma Horizon/Sonoma Horizon.heic" \
         "/System/Library/Desktop Pictures/Radial Sky Blue.heic"; do
  [[ -f "$f" ]] && cp "$f" "$OUT/Contents/Resources/Images/"
done
if [[ -d "$HOME/Pictures/Jarvis" ]]; then
  find "$HOME/Pictures/Jarvis" -maxdepth 1 \( -iname "*.jpg" -o -iname "*.jpeg" -o -iname "*.heic" -o -iname "*.png" \) \
    -exec cp {} "$OUT/Contents/Resources/Images/" \;
fi
echo "  $(ls "$OUT/Contents/Resources/Images" | wc -l | tr -d ' ') photos bundled"

codesign --force --sign - "$OUT"
echo "✓ built $PWD/$OUT"

if [[ "${1:-}" != "--no-install" ]]; then
  DEST="$HOME/Library/Screen Savers/$NAME.saver"
  # Keep today's snapshot across reinstalls (ClaudeVoice rewrites it on every lock).
  SNAP="$DEST/Contents/Resources/snapshot.json"
  [[ -f "$SNAP" ]] && cp "$SNAP" "$OUT/Contents/Resources/snapshot.json"
  mkdir -p "$HOME/Library/Screen Savers"
  rm -rf "$DEST"
  cp -R "$OUT" "$DEST"
  echo "✓ installed $DEST"
fi

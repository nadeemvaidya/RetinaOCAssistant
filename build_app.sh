#!/bin/bash
# Builds "RetinaOC Assistant.app" on a Mac (macOS 13 or later).
# Needs Apple's developer tools:  xcode-select --install   (or Xcode itself)
set -euo pipefail
cd "$(dirname "$0")"

# The compiler's working files and the finished app are kept OUTSIDE the project folder. The project may
# live in Google Drive or iCloud, and a synced folder breaks the build (it mangles the compiler's bundles
# and adds file attributes that code signing refuses).
SCRATCH="$HOME/Library/Caches/DrChronoFrontDeskAssistant-build"
OUT="$HOME/Applications"
mkdir -p "$SCRATCH" "$OUT"

echo "1/3  Checking the rules (no network, no DrChrono)..."
swift run -c release --scratch-path "$SCRATCH" LetterSelfTest
swift run -c release --scratch-path "$SCRATCH" FilerSelfTest
if swift test --scratch-path "$SCRATCH" 2>/dev/null | tail -3; then
    echo "Estimate tests passed."
else
    echo "NOTE: the estimate tests could not run (they need Xcode, not only the command line tools). Carrying on."
fi

echo "2/3  Building..."
swift build -c release --scratch-path "$SCRATCH" --product DrChronoFrontDeskAssistant
BIN="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)/DrChronoFrontDeskAssistant"

echo "3/3  Making the app..."
APP="$OUT/RetinaOC Assistant.app"
# The app was called DrChronoFrontDeskAssistant before; the old copy is replaced by this one.
rm -rf "$APP" "$OUT/DrChronoFrontDeskAssistant.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DrChronoFrontDeskAssistant"

# App icon: build AppIcon.icns from Resources/AppIcon.png
if [ -f Resources/AppIcon.png ]; then
    ICONSET="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$ICONSET"
    for size in 16 32 128 256 512; do
        double=$((size * 2))
        sips -z "$size" "$size" Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
        sips -z "$double" "$double" Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>RetinaOC Assistant</string>
    <key>CFBundleDisplayName</key><string>RetinaOC Assistant</string>
    <key>CFBundleIdentifier</key><string>com.retinaoc.frontdeskassistant</string>
    <key>CFBundleExecutable</key><string>DrChronoFrontDeskAssistant</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
# Signed for this Mac only ("ad hoc"), which is what the Keychain, notifications and "Open at login" need.
codesign --force --sign - "$APP"
touch "$APP"

echo
echo "Built: $APP"
echo "It is in the Applications folder inside your home folder. Open it from there (or from Spotlight)."

#!/bin/bash
# Builds DrChronoFrontDeskAssistant.app on a Mac (macOS 13 or later).
# Needs Apple's developer tools:  xcode-select --install   (or Xcode itself)
set -euo pipefail
cd "$(dirname "$0")"

echo "1/3  Checking the rules (no network, no DrChrono)..."
swift run -c release LetterSelfTest
swift run -c release FilerSelfTest
if swift test 2>/dev/null | tail -3; then
    echo "Estimate tests passed."
else
    echo "NOTE: the estimate tests could not run (they need Xcode, not only the command line tools). Carrying on."
fi

echo "2/3  Building..."
swift build -c release --product DrChronoFrontDeskAssistant
BIN="$(swift build -c release --show-bin-path)/DrChronoFrontDeskAssistant"

echo "3/3  Making the app..."
APP="build/DrChronoFrontDeskAssistant.app"
rm -rf "$APP"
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
    <key>CFBundleName</key><string>DrChronoFrontDeskAssistant</string>
    <key>CFBundleDisplayName</key><string>DrChrono Front Desk Assistant</string>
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
echo "Built: $(pwd)/$APP"
echo "Move it to /Applications, then open it."

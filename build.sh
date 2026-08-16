#!/bin/bash
# Builds TokenBar.app. Command Line Tools are enough — no Xcode required.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/build/TokenBar.app"
BIN="$APP/Contents/MacOS/TokenBar"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>              <string>TokenBar</string>
    <key>CFBundleDisplayName</key>       <string>Token Claude Code Bar</string>
    <key>CFBundleIdentifier</key>        <string>com.dabz.tokenbar</string>
    <key>CFBundleExecutable</key>        <string>TokenBar</string>
    <key>CFBundlePackageType</key>       <string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key>           <string>1</string>
    <key>LSMinimumSystemVersion</key>    <string>11.0</string>
    <key>LSUIElement</key>               <true/>
    <key>NSSupportsAutomaticTermination</key><false/>
</dict>
</plist>
PLIST

echo "compiling…"
swiftc -O -swift-version 5 \
    -import-objc-header "$ROOT/Sources/Private.h" \
    -framework AppKit \
    -o "$BIN" \
    "$ROOT"/Sources/*.swift

codesign --force --sign - "$APP"
echo "built $APP"

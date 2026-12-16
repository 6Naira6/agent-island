#!/bin/zsh
# Builds "Agent Island.app" next to this script.
#   ./build.sh            build only
#   ./build.sh install    build, then replace /Applications/Agent Island.app and launch it
set -e
cd "$(dirname "$0")"
APP="Agent Island.app"

[[ -f Icon/AppIcon.icns ]] || swift Icon/make_icon.swift Icon

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -parse-as-library Sources/*.swift -o "$APP/Contents/MacOS/AgentIsland" \
  -target arm64-apple-macos13.0 -lsqlite3
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# The bundle id stays local.claude-island so settings and mic/speech
# permissions carry over from the app's earlier name.
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Agent Island</string>
  <key>CFBundleDisplayName</key><string>Agent Island</string>
  <key>CFBundleIdentifier</key><string>local.claude-island</string>
  <key>CFBundleExecutable</key><string>AgentIsland</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Agent Island records your voice to send it to the chat shown in the island.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Agent Island turns your voice into text for the chat shown in the island.</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $PWD/$APP"

if [[ "$1" == "install" ]]; then
  pkill -x AgentIsland 2>/dev/null || true
  pkill -x ClaudeIsland 2>/dev/null || true
  rm -rf "/Applications/Agent Island.app"
  cp -R "$APP" /Applications/
  open "/Applications/Agent Island.app"
  echo "Installed /Applications/Agent Island.app"
fi

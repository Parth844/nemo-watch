#!/bin/zsh
# Builds NemoBridge.app into ~/Applications and (re)starts it as a login item via launchd.
set -e
cd "$(dirname "$0")"
APP="$HOME/Applications/NemoBridge.app"
mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.parth.nemobridge</string>
  <key>CFBundleName</key><string>NemoBridge</string>
  <key>CFBundleExecutable</key><string>NemoBridge</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key><string>NemoBridge sends code from Ollama to Nemo on your Apple Watch over Bluetooth.</string>
</dict></plist>
PLIST
swiftc -O -swift-version 5 main.swift -o "$APP/Contents/MacOS/NemoBridge"
codesign --force -s - "$APP"

AGENT="$HOME/Library/LaunchAgents/com.parth.nemobridge.plist"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.parth.nemobridge</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/NemoBridge</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>/tmp/nemobridge.log</string>
  <key>StandardErrorPath</key><string>/tmp/nemobridge.log</string>
</dict></plist>
PLIST
launchctl bootout gui/$(id -u) "$AGENT" 2>/dev/null || true
launchctl bootstrap gui/$(id -u) "$AGENT"
echo "NemoBridge installed and running. Log: /tmp/nemobridge.log"

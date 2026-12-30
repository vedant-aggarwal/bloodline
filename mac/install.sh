#!/bin/bash
# Puts build/Bloodline.app in ~/Applications and starts it at login.
cd "$(dirname "$0")/.." || exit 1
D=~/Applications/Bloodline.app P=~/Library/LaunchAgents/dev.bloodline.app.plist
mkdir -p ~/Applications ~/Library/LaunchAgents; rm -rf "$D"; cp -R build/Bloodline.app "$D" || exit 1
cat > "$P" <<X
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Label</key><string>dev.bloodline.app</string><key>ProgramArguments</key><array><string>$D/Contents/MacOS/Bloodline</string></array>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/><key>ProcessType</key><string>Interactive</string><key>StandardOutPath</key><string>$HOME/Library/Logs/Bloodline.log</string><key>StandardErrorPath</key><string>$HOME/Library/Logs/Bloodline.log</string></dict></plist>
X
launchctl bootout "gui/$(id -u)/dev.bloodline.app" 2>/dev/null; sleep 1; launchctl bootstrap "gui/$(id -u)" "$P" && echo "Running. Allow Bloodline in System Settings, Privacy & Security, Accessibility."

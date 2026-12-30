#!/bin/bash
# Builds build/Bloodline.app. SIGN picks the certificate (default: ad hoc), BUNDLE_ID the app's id.
cd "$(dirname "$0")/.." || exit 1
export PATH="$HOME/.blood/bin:$PATH"; mkdir -p build
(cd core && blood build core --emit staticlib --emit-header ../build/core.h -o ../build/libcore.a) || exit 1
A=build/Bloodline.app; mkdir -p $A/Contents/MacOS
cat > $A/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>${BUNDLE_ID:-dev.bloodline.app}</string><key>CFBundleName</key><string>Bloodline</string>
<key>CFBundleExecutable</key><string>Bloodline</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>0.1.1</string><key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>15.0</string><key>NSAudioCaptureUsageDescription</key><string>Bloodline plays this Mac's sound on your PC when you choose that.</string></dict></plist>
P
swiftc -O -wmo -swift-version 5 -import-objc-header build/core.h mac/main.swift mac/edge.swift mac/sound.swift mac/panel.swift build/libcore.a -o $A/Contents/MacOS/Bloodline || exit 1
[ -n "$COMPILE_ONLY" ] || codesign --force --sign "${SIGN:--}" $A; echo "build exit $?"

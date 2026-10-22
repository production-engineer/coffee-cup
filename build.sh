#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
app=build/CoffeeCup.app
rm -rf build && mkdir -p $app/Contents/MacOS
swiftc -O -o $app/Contents/MacOS/CoffeeCup CoffeeCup.swift
cat > $app/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.erik.coffeecup</string>
<key>CFBundleName</key><string>CoffeeCup</string>
<key>CFBundleExecutable</key><string>CoffeeCup</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - $app
echo "built $app"

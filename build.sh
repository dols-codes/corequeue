#!/bin/sh
# Builds "CoreQueue.app" into ./build. Needs only Apple's command line tools.
# --universal: for Apple silicon and Intel, instead of only for this Mac.
set -eu
cd "$(dirname "$0")"
app="build/CoreQueue.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
# icon.svg is the source; icon.icns is made from it, so a build needs no other tools.
cp icon.icns "$app/Resources/CoreQueue.icns"
# Top-level code has to be in a file called main.swift when there are more.
cp QueueBar.swift build/main.swift
version=$(sed -n "s/^my \$version = '\(.*\)';$/\1/p" corequeue)
archs=$(uname -m)
[ "${1:-}" != --universal ] || archs="arm64 x86_64"
for arch in $archs; do
  # Without a target it would only open on the macOS version it was built on.
  swiftc -O -swift-version 5 -target "$arch-apple-macos14.0" build/main.swift SettingsWindow.swift JobsPanel.swift -o "build/QueueBar-$arch"
done
lipo -create build/QueueBar-* -output "$app/MacOS/CoreQueue"
rm -f build/QueueBar-*
cat >"$app/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.dols.corequeue</string>
<key>CFBundleName</key><string>CoreQueue</string>
<key>CFBundleExecutable</key><string>CoreQueue</string>
<key>CFBundleIconFile</key><string>CoreQueue</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign -s - -f "build/CoreQueue.app" 2>/dev/null
echo "Built $(pwd)/build/CoreQueue.app"

#!/bin/sh
set -e
cd "$(dirname "$0")"
APP=build/Glance.app
rm -rf "$APP" build/Glance.zip
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/"
VERSION="${GITHUB_REF_NAME:-$(git describe --tags --abbrev=0 2>/dev/null || echo v0.0.0)}"
VERSION="${VERSION#v}"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/"
swiftc -O -target arm64-apple-macos14.2 main.swift -o build/Glance-arm64 & arm=$!
swiftc -O -target x86_64-apple-macos14.2 main.swift -o build/Glance-x86_64 & intel=$!
wait $arm
wait $intel
lipo -create build/Glance-arm64 build/Glance-x86_64 -output "$APP/Contents/MacOS/Glance"
rm build/Glance-arm64 build/Glance-x86_64
codesign --force --sign - "$APP"
ditto -c -k --keepParent "$APP" build/Glance.zip
echo "Built $PWD/$APP and build/Glance.zip"

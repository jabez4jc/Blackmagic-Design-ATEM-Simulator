#!/bin/bash
# Builds "ATEM Simulator.app" (universal: Apple Silicon and Intel) and a zip of it in dist/.
#
#     Scripts/make-app.sh [version]        version defaults to 1.4.2
#
# The app is signed ad hoc, not with an Apple Developer ID, so it isn't notarized: macOS asks users to confirm the
# first launch (see "Download" in the Readme). Needs only the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."
version="${1:-1.4.2}"
app="dist/ATEM Simulator.app"

# One build for each architecture, joined with lipo: SwiftPM's --arch with two architectures needs Xcode's xcbuild.
for arch in arm64 x86_64; do
	swift build -c release --triple "$arch-apple-macosx" --product AtemSimulator
done
bin() { swift build -c release --triple "$1-apple-macosx" --product AtemSimulator --show-bin-path; }

rm -rf dist
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create "$(bin arm64)/AtemSimulator" "$(bin x86_64)/AtemSimulator" -output "$app/Contents/MacOS/AtemSimulator"
# The switcher recordings (the same for both). SwitcherModel looks for them in Contents/Resources.
cp -R "$(bin arm64)/AtemSimulator_Simulation.bundle" "$app/Contents/Resources/"
cp Scripts/AppIcon.icns "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>AtemSimulator</string>
	<key>CFBundleIdentifier</key><string>AtemSimulator</string>
	<key>CFBundleName</key><string>ATEM Simulator</string>
	<key>CFBundleDisplayName</key><string>ATEM Simulator</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$version</string>
	<key>CFBundleVersion</key><string>$version</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
	<key>NSPrincipalClass</key><string>NSApplication</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
	<key>NSCameraUsageDescription</key><string>Inputs can show a camera on this Mac in the multiview window and still captures.</string>
	<key>NSLocalNetworkUsageDescription</key><string>The simulator answers ATEM Software Control and other controllers on your network, and advertises itself over Bonjour.</string>
	<key>NSBonjourServices</key><array><string>_blackmagic._tcp</string></array>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
# Without extended attributes: unzip would turn them into files that break the signature.
ditto -c -k --norsrc --noextattr --keepParent "$app" "dist/ATEM-Simulator-$version.zip"
lipo -archs "$app/Contents/MacOS/AtemSimulator"
echo "dist/ATEM-Simulator-$version.zip"

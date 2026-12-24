#!/bin/bash
# Builds "LOFY This.app" (unsigned except for an ad-hoc signature, which Apple Silicon requires) into dist/.
# Uses its own build folder (.build-ui) so it never touches the CLI build used by the benchmark.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
swift build --scratch-path .build-ui -c release --product LofyApp
APP="dist/LOFY This.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build-ui/release/LofyApp "$APP/Contents/MacOS/LofyApp"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>LOFY This</string>
<key>CFBundleDisplayName</key><string>LOFY This</string>
<key>CFBundleIdentifier</key><string>io.github.gabyu.lofy-this</string>
<key>CFBundleExecutable</key><string>LofyApp</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSApplicationCategoryType</key><string>public.app-category.video</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "built: $ROOT/$APP"

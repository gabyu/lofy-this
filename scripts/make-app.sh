#!/bin/bash
# Builds "LOFY This.app" (unsigned except for an ad-hoc signature, which Apple Silicon requires) into dist/.
# Uses its own build folder (.build-ui) so it never touches the CLI build used by the benchmark.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
swift build --scratch-path .build-ui -c release --product LofyApp
APP="dist/LOFY This.app"
# VERSION holds the version on line 1 and the build number (must grow at every release) on line 2.
VERSION="$(sed -n 1p VERSION)"; BUILD="$(sed -n 2p VERSION)"
# Updates: where the app looks, and the public half of the signing key (the private half stays in the Keychain).
FEED_URL="https://github.com/gabyu/lofy-this/releases/latest/download/appcast.xml"
PUBLIC_KEY="riBhWBLo1zTarOFWv6z2UuJZaYXl5Mge+QheQ0XeiH0="
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build-ui/release/LofyApp "$APP/Contents/MacOS/LofyApp"
strip -S -x "$APP/Contents/MacOS/LofyApp"      # no debug symbols, so no build paths in the shipped binary
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/LofyApp"
mkdir -p "$APP/Contents/Frameworks"
ditto .build-ui/release/Sparkle.framework "$APP/Contents/Frameworks/Sparkle.framework"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp .build-ui/checkouts/Sparkle/LICENSE "$APP/Contents/Resources/Sparkle-LICENSE.txt"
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
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>SUFeedURL</key><string>$FEED_URL</string>
<key>SUPublicEDKey</key><string>$PUBLIC_KEY</string>
<key>SUEnableAutomaticChecks</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSApplicationCategoryType</key><string>public.app-category.video</string>
</dict></plist>
PLIST
# Ad-hoc signature, innermost code first.
SP="$APP/Contents/Frameworks/Sparkle.framework"
for item in "$SP/Versions/B/XPCServices/Installer.xpc" "$SP/Versions/B/XPCServices/Downloader.xpc" \
            "$SP/Versions/B/Autoupdate" "$SP/Versions/B/Updater.app" "$SP"; do
  codesign --force --sign - --preserve-metadata=entitlements "$item"
done
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
echo "built: $ROOT/$APP"

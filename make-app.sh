#!/bin/bash
# Builds "app/build/Release.noindex/VPN Auto Login.app": a menu bar app (shield icon) that runs
# the bundled vpn-auto-login.sh --watch as a child process. Self-contained:
# the script and lib/ are copied into Contents/Resources, so the app can be
# moved or shipped in the installer (see make-pkg.sh). Menu: status, Open Log,
# Restart Watcher, Quit. macOS asks for Accessibility / Automation permissions
# once, under the name "VPN Auto Login". The app registers itself to open at login.
# The build stays inside the project, never in an Applications folder: the only
# copy on the Mac is the one the .pkg installs into /Applications. The .noindex
# folder keeps Spotlight from listing the build as another copy of the app.
set -eu
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD="$DIR/app/build"
APP="$BUILD/Release.noindex/VPN Auto Login.app"
VERSION="$(cat "$DIR/VERSION")"
# the id keeps its first name: macOS ties the permissions, Open at Login and the
# settings to it, so a new one would make every user grant everything again
ID="com.nshmilovitz.fortiautologin"

mkdir -p "$BUILD"
echo "compiling…"
swiftc -O -swift-version 5 -parse-as-library -framework AppKit -o "$BUILD/VPNAutoLogin" "$DIR"/app/*.swift

# stop the build copy (and its watcher) if it was started for a test; the
# installed app in /Applications keeps running
pkill -f "$APP/Contents/MacOS/VPNAutoLogin" 2>/dev/null || true
pkill -f "^/bin/bash $APP/Contents/Resources/vpn-auto-login\.sh --watch$" 2>/dev/null || true
sleep 1

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD/VPNAutoLogin" "$APP/Contents/MacOS/VPNAutoLogin"
# self-contained: the watcher script and its helpers travel inside the bundle
cp "$DIR/vpn-auto-login.sh" "$APP/Contents/Resources/"
cp -R "$DIR/lib" "$APP/Contents/Resources/lib"
chmod +x "$APP/Contents/Resources/vpn-auto-login.sh" "$APP/Contents/Resources/lib/"*.sh
# Finder icon: reuse FortiClient's own icon when present
ICON_KEY=""
FC_ICON="/Applications/FortiClient.app/Contents/Resources/electron.icns"
if [[ -f "$FC_ICON" ]]; then
    cp "$FC_ICON" "$APP/Contents/Resources/AppIcon.icns"
    ICON_KEY="<key>CFBundleIconFile</key><string>AppIcon</string>"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>VPN Auto Login</string>
  <key>CFBundleDisplayName</key><string>VPN Auto Login</string>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleExecutable</key><string>VPNAutoLogin</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>© $(date +%Y) Nachum Shmilovitz</string>
  $ICON_KEY
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null
# Sign with a real identity when one exists: macOS ties Accessibility/Automation
# grants to the code signature, and an ad-hoc signature changes on every build,
# which silently invalidates the grants. Falls back to ad-hoc.
IDS="$(security find-identity -v -p codesigning 2>/dev/null)"
SIGN_ID="$(printf '%s' "$IDS" | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"')"
[[ -z "$SIGN_ID" ]] && SIGN_ID="$(printf '%s' "$IDS" | grep -o '"Apple Development: [^"]*"' | head -1 | tr -d '"')"
# Hardened runtime: no DYLD_INSERT_LIBRARIES or unsigned libraries in this
# process, which holds Accessibility and Automation grants (macOS ties them to
# this signature, so an injected library would get them too). Also what
# notarization requires, with the secure timestamp.
if [[ -n "$SIGN_ID" ]]; then
    codesign --force --sign "$SIGN_ID" --identifier "$ID" --options runtime \
        --entitlements "$DIR/app/VPNAutoLogin.entitlements" --timestamp "$APP" >/dev/null
else
    codesign --force --sign - --identifier "$ID" --timestamp=none "$APP" >/dev/null
fi
echo "signed as: ${SIGN_ID:-ad-hoc}"
echo "built $APP (scripts bundled inside)"
echo "install: ./make-pkg.sh, then open the .pkg in dist/"
echo "test without installing: quit the installed app first, then open \"$APP\""

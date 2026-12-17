#!/bin/zsh
# Compile AIQuotaEdge et produit build/AIQuotaEdge.app (Command Line Tools suffisent).
# Usage : ./build-app.sh            -> build/AIQuotaEdge.app
#         ./build-app.sh install    -> copie aussi dans /Applications
#         ./build-app.sh zip        -> build/AIQuotaEdge.zip pour une release, et son SHA-256
set -euo pipefail
cd "$(dirname "$0")"

APP=build/AIQuotaEdge.app
mkdir -p build
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 Sources/AIQuotaEdge/*.swift -o build/AIQuotaEdge

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Icône : Resources/AppIcon.icns, regénérée par « AIQuotaEdge --icon <dossier> » puis iconutil.
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp build/AIQuotaEdge "$APP/Contents/MacOS/AIQuotaEdge"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>AIQuotaEdge</string>
  <key>CFBundleDisplayName</key><string>AI Quota Edge</string>
  <key>CFBundleIdentifier</key><string>local.quotaedge</string>
  <key>CFBundleExecutable</key><string>AIQuotaEdge</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >/dev/null
echo "OK : $APP"

if [[ "${1:-}" == "zip" ]]; then
  # Archive de release sans attributs étendus ni fichiers AppleDouble (._*), avec son empreinte.
  rm -f build/AIQuotaEdge.zip
  ditto -c -k --norsrc --noextattr --keepParent "$APP" build/AIQuotaEdge.zip
  shasum -a 256 build/AIQuotaEdge.zip
fi

if [[ "${1:-}" == "install" ]]; then
  rm -rf /Applications/AIQuotaEdge.app
  cp -R "$APP" /Applications/
  echo "Installé : /Applications/AIQuotaEdge.app"
fi

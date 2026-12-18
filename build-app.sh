#!/bin/zsh
# Compile AIQuotaEdge et produit build/AIQuotaEdge.app (Command Line Tools suffisent).
# Version : fichier VERSION (ex. 1.1), tag de release v<VERSION>.
# Usage : ./build-app.sh            -> build/AIQuotaEdge.app
#         ./build-app.sh install    -> copie aussi dans /Applications
#         ./build-app.sh zip        -> build/AIQuotaEdge.zip pour une release, et son SHA-256
set -euo pipefail
cd "$(dirname "$0")"

APP=build/AIQuotaEdge.app
VERSION=$(tr -d '[:space:]' < VERSION)
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
mkdir -p build
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 Sources/AIQuotaEdge/*.swift -o build/AIQuotaEdge

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Icône : Resources/AppIcon.icns, regénérée par « AIQuotaEdge --icon <dossier> » puis iconutil.
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Grille de prix livrée avec l'app (remplacée par la liste publiée si celle-ci est plus récente).
cp Resources/prices.json "$APP/Contents/Resources/prices.json"
cp Resources/herdr.png "$APP/Contents/Resources/herdr.png"
cp -R Resources/pause-huile "$APP/Contents/Resources/pause-huile"
cp build/AIQuotaEdge "$APP/Contents/MacOS/AIQuotaEdge"
cat > "$APP/Contents/Info.plist" <<PLIST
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
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Pour afficher l'onglet exact d'une session ouverte dans Terminal ou iTerm2.</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >/dev/null
echo "OK : $APP ($VERSION, build $BUILD)"

if [[ "${1:-}" == "zip" ]]; then
  # Archive de release sans attributs étendus ni fichiers AppleDouble (._*), et son empreinte :
  # la mise à jour intégrée refuse un zip sans AIQuotaEdge.zip.sha256 correspondant dans la release.
  rm -f build/AIQuotaEdge.zip build/AIQuotaEdge.zip.sha256
  ditto -c -k --norsrc --noextattr --keepParent "$APP" build/AIQuotaEdge.zip
  (cd build && shasum -a 256 AIQuotaEdge.zip > AIQuotaEdge.zip.sha256)
  cat build/AIQuotaEdge.zip.sha256
  echo "Release : gh release create v$VERSION build/AIQuotaEdge.zip build/AIQuotaEdge.zip.sha256"
fi

if [[ "${1:-}" == "install" ]]; then
  rm -rf /Applications/AIQuotaEdge.app
  cp -R "$APP" /Applications/
  echo "Installé : /Applications/AIQuotaEdge.app"
fi

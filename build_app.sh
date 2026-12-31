#!/bin/bash
# Tartane — construit Tartane.app (AppKit natif) avec les seuls Command Line Tools.
#   bash build_app.sh            → build/Tartane.app
#   bash build_app.sh --install  → copie aussi dans ~/Applications
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD="$HERE/build"
APP="$BUILD/Tartane.app"
VERSION="0.1.0"

echo "▸ compilation release (arm64 + x86_64)"
# Deux compilations puis lipo : pour viser macOS 12, Swift lie une bibliothèque
# de compatibilité (libswiftCompatibility56) que les Command Line Tools récents
# ne livrent plus qu'en arm64. La part Intel s'en passe : Tartane n'utilise ni
# async/await ni la concurrence Swift, que cette bibliothèque rétro-porte surtout.
ARMFLAGS=(--arch arm64 --scratch-path "$HERE/.build/arm64")
ARM="$(swift build -c release --package-path "$HERE" "${ARMFLAGS[@]}" --show-bin-path)/Tartane"
X86FLAGS=(--arch x86_64 --scratch-path "$HERE/.build/x86_64" -Xswiftc -runtime-compatibility-version -Xswiftc none)
# Chacune a son dossier : elles tournent en même temps.
swift build -c release --package-path "$HERE" "${ARMFLAGS[@]}" --product Tartane & ARMPID=$!
swift build -c release --package-path "$HERE" "${X86FLAGS[@]}" --product Tartane
wait $ARMPID
X86="$(swift build -c release --package-path "$HERE" "${X86FLAGS[@]}" --show-bin-path)/Tartane"
BIN="$BUILD/Tartane-universel"
mkdir -p "$BUILD"
lipo -create "$ARM" "$X86" -output "$BIN"

echo "▸ bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Licences"
UP="$HERE/Sources/CTartane/upstream"
cp "$HERE/LICENSE" "$UP/LICENSING.md" "$UP/CREDITS.md" "$UP/ORIGINE.txt" "$UP/LICENSES/"* "$APP/Contents/Resources/Licences/"
cp "$BIN" "$APP/Contents/MacOS/Tartane"

echo "▸ icône"
ICONSET="$BUILD/AppIcon.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
swiftc -O "$HERE/scripts/make_icon.swift" -o "$BUILD/make_icon" 2>/dev/null
"$BUILD/make_icon" "$BUILD/icon_1024.png" >/dev/null
for s in 16 32 128 256 512; do
    sips -z $s $s "$BUILD/icon_1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z $d $d "$BUILD/icon_1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Tartane</string>
    <key>CFBundleDisplayName</key><string>Tartane</string>
    <key>CFBundleExecutable</key><string>Tartane</string>
    <key>CFBundleIdentifier</key><string>com.robotariis.tartane</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>12.3</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleDevelopmentRegion</key><string>fr</string>
    <key>NSHumanReadableCopyright</key><string>GPL v3. Firmware Felucca : Leo Kuroshita, Hügelton Instruments. Portage Mac : Robōtariis.</string>
</dict>
</plist>
PLIST

echo "▸ signature ad-hoc"
codesign --force --deep --sign - "$APP" >/dev/null

if [[ "${1:-}" == "--install" ]]; then
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/Tartane.app"
    cp -R "$APP" "$HOME/Applications/"
    echo "✓ installé : ~/Applications/Tartane.app"
fi
echo "✓ $APP"

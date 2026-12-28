#!/bin/zsh
# Builds "Kyomei.app" (Kyōmei) with its desktop widget into ./build.
#
#   scripts/build-app.sh            build only
#   scripts/build-app.sh --install  build and copy to /Applications
#
# Environment (all optional):
#   KYOMEI_VERSION     marketing version; defaults to the VERSION file
#   KYOMEI_BUILD       CFBundleVersion build number; defaults to 1
#   KYOMEI_ARCHS       "arm64 x86_64" (default, universal) or a single arch
#   CODESIGN_IDENTITY  e.g. "Developer ID Application: Name (TEAMID)"; ad hoc when unset
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

APP_NAME="Kyomei"
DISPLAY_NAME="Kyōmei"
BUNDLE_ID="dev.kakushin.kyomei"
WIDGET_ID="$BUNDLE_ID.widget"
LEGACY_BUNDLE_ID="dev.local.soundcore-macos"
VERSION="${KYOMEI_VERSION:-$(tr -d '[:space:]' < VERSION)}"
BUILD_NUMBER="${KYOMEI_BUILD:-1}"
ARCHS=(${=KYOMEI_ARCHS:-arm64 x86_64})
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
BUILD_DIR="$ROOT/build"
APP="$BUILD_DIR/$APP_NAME.app"
APPEX="$APP/Contents/PlugIns/KyomeiWidget.appex"

if [[ ! "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  echo "✗ Version '$VERSION' is not MAJOR.MINOR.PATCH" >&2
  exit 1
fi

echo "▸ Compiling $DISPLAY_NAME $VERSION ($BUILD_NUMBER) for ${ARCHS[*]}…"
APP_BINARIES=()
WIDGET_BINARIES=()
for arch in $ARCHS; do
  lto=llvm-thin
  # Intel ThinLTO fails to assemble Swift metadata subtraction relocations.
  if [[ "$arch" == x86_64 ]]; then lto=llvm-full; fi
  # Emit bitcode at the .o paths SwiftPM gives the linker.
  RELEASE_FLAGS=(-c release --arch "$arch" -Xswiftc -cross-module-optimization
    -Xswiftc -Xfrontend -Xswiftc -emit-bc -Xswiftc -Xfrontend -Xswiftc "-lto=$lto"
    -Xlinker -dead_strip)
  APP_SCRATCH="$BUILD_DIR/swift-app-$arch"
  WIDGET_SCRATCH="$BUILD_DIR/swift-widget-$arch"

  swift build $RELEASE_FLAGS --scratch-path "$APP_SCRATCH" -Xlinker -exported_symbol -Xlinker _main --product SoundcoreMac
  swift build $RELEASE_FLAGS --scratch-path "$WIDGET_SCRATCH" -Xswiftc -Osize --product SoundcoreWidget
  APP_BINARIES+=("$(swift build $RELEASE_FLAGS --scratch-path "$APP_SCRATCH" --show-bin-path)/SoundcoreMac")
  WIDGET_BINARIES+=("$(swift build $RELEASE_FLAGS --scratch-path "$WIDGET_SCRATCH" --show-bin-path)/SoundcoreWidget")
done

echo "▸ Assembling $APP_NAME.app…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APPEX/Contents/MacOS"
if (( ${#ARCHS} == 1 )); then
  cp "$APP_BINARIES[1]" "$APP/Contents/MacOS/$APP_NAME"
  cp "$WIDGET_BINARIES[1]" "$APPEX/Contents/MacOS/KyomeiWidget"
else
  lipo -create "${APP_BINARIES[@]}" -output "$APP/Contents/MacOS/$APP_NAME"
  lipo -create "${WIDGET_BINARIES[@]}" -output "$APPEX/Contents/MacOS/KyomeiWidget"
fi

# Expose each target's languages directly to macOS before signing either bundle.
mkdir -p "$APPEX/Contents/Resources"
cp -R Sources/SoundcoreMac/Resources/*.lproj "$APP/Contents/Resources/"
cp -R Sources/SoundcoreWidget/Resources/*.lproj "$APPEX/Contents/Resources/"

ICONSET="$BUILD_DIR/AppIcon.iconset"
if [[ ! -f "$BUILD_DIR/AppIcon.icns" || scripts/make-icon.swift -nt "$BUILD_DIR/AppIcon.icns" || "$ROOT/scripts/build-app.sh" -nt "$BUILD_DIR/AppIcon.icns" ]]; then
  echo "▸ Rendering icon…"
  rm -rf "$ICONSET" && mkdir -p "$ICONSET"
  swift scripts/make-icon.swift "$BUILD_DIR/icon-1024.png"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$BUILD_DIR/icon-1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) "$BUILD_DIR/icon-1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  if command -v python3 >/dev/null && python3 -c 'import zlib' 2>/dev/null; then
    python3 - "$ICONSET" <<'PYTHON'
import struct
import sys
import zlib
from pathlib import Path

for path in Path(sys.argv[1]).glob("*.png"):
    png = path.read_bytes()
    signature = png[:8]
    offset = 8
    chunks = []
    image_data = bytearray()
    while offset < len(png):
        length, kind = struct.unpack_from(">I4s", png, offset)
        end = offset + length + 12
        if kind == b"IDAT":
            if not image_data:
                chunks.append(None)
            image_data.extend(png[offset + 8:end - 4])
        else:
            chunks.append(png[offset:end])
        offset = end

    data = zlib.compress(zlib.decompress(image_data), level=9)
    idat = b"IDAT" + data
    replacement = struct.pack(">I", len(data)) + idat + struct.pack(">I", zlib.crc32(idat))
    optimized = signature + b"".join(replacement if chunk is None else chunk for chunk in chunks)
    if len(optimized) < len(png):
        path.write_bytes(optimized)
PYTHON
  fi
  iconutil -c icns "$ICONSET" -o "$BUILD_DIR/AppIcon.icns"
fi
cp "$BUILD_DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>$BUNDLE_ID</string>
      <key>CFBundleURLSchemes</key><array><string>kyomei</string><string>soundcore-mac</string></array>
    </dict>
  </array>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Kyōmei by Kakushin. Open source. Not affiliated with Anker or Soundcore.</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSBluetoothAlwaysUsageDescription</key>
  <string>Kyōmei connects to your headphones over Bluetooth to read battery levels and change noise cancelling, equalizer and other settings.</string>
</dict>
</plist>
PLIST

cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>
  <key>CFBundleExecutable</key><string>KyomeiWidget</string>
  <key>CFBundleIdentifier</key><string>$WIDGET_ID</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>KyomeiWidget</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
  </dict>
</dict>
</plist>
PLIST

# Widget extensions must be sandboxed; this one may only read the snapshot the app writes.
ENTITLEMENTS="$BUILD_DIR/KyomeiWidget.entitlements"
cat > "$ENTITLEMENTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.temporary-exception.files.home-relative-path.read-only</key>
  <array><string>/Library/Application Support/Kyomei/</string></array>
</dict>
</plist>
PLIST

echo "▸ Generating dSYMs and stripping binaries…"
mkdir -p "$BUILD_DIR/dSYMs"
dsymutil "$APP/Contents/MacOS/$APP_NAME" -o "$BUILD_DIR/dSYMs/$APP_NAME.app.dSYM"
dsymutil "$APPEX/Contents/MacOS/KyomeiWidget" -o "$BUILD_DIR/dSYMs/KyomeiWidget.appex.dSYM"
strip "$APP/Contents/MacOS/$APP_NAME"
strip -x "$APPEX/Contents/MacOS/KyomeiWidget"

# Inside-out: the extension first (with its entitlements), then the app. No --deep, which
# would re-sign the extension without its sandbox entitlements.
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "▸ Signing (ad hoc; not for distribution through Gatekeeper)…"
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign - "$APPEX"
  codesign --force --options runtime --sign - "$APP"
else
  echo "▸ Signing with $SIGN_IDENTITY…"
  codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$APPEX"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --strict --verbose=1 "$APP"

if [[ "${1:-}" == "--install" ]]; then
  echo "▸ Installing to /Applications…"
  pkill -x "$APP_NAME" 2>/dev/null || true
  # Remove the pre-rebrand build, but only if it really is ours.
  LEGACY="/Applications/Soundcore.app"
  if [[ -d "$LEGACY" ]] && [[ "$(defaults read "$LEGACY/Contents/Info" CFBundleIdentifier 2>/dev/null)" == "$LEGACY_BUNDLE_ID" ]]; then
    pkill -x Soundcore 2>/dev/null || true
    rm -rf "$LEGACY"
    echo "  removed pre-rebrand $LEGACY"
  fi
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" /Applications/
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/$APP_NAME.app" || true
  echo "✓ Installed /Applications/$APP_NAME.app"
else
  echo "✓ Built $APP"
fi

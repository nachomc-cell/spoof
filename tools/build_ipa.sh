#!/usr/bin/env bash
# Compila la app SIN FIRMAR y genera un .ipa listo para que SideStore lo firme.
# Reproduce los pasos del CI de upstream (.github/workflows/build_ipa.yml):
# configuración Debug con -Onone, sin identidad de firma.
#
# Uso:  tools/build_ipa.sh
# Salida: build/<NombreApp>.ipa

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SCHEME="StikDebug"
BUILD_DIR="$ROOT/build"
ARCHIVE="$BUILD_DIR/$SCHEME.xcarchive"
LOG="$BUILD_DIR/xcodebuild.log"

mkdir -p "$BUILD_DIR"
rm -rf "$ARCHIVE" "$BUILD_DIR/Payload"

echo "==> Xcode: $(xcodebuild -version | head -1)"
echo "==> Compilando (registro completo en $LOG)…"

if ! xcodebuild clean archive \
    -project StikDebug.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -archivePath "$ARCHIVE" \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO \
    SWIFT_OPTIMIZATION_LEVEL="-Onone" \
    IPHONEOS_DEPLOYMENT_TARGET=17.4 \
    > "$LOG" 2>&1; then
  echo "!! La compilación ha fallado. Últimas líneas con error:"
  grep -E "error:|\*\* ARCHIVE FAILED" "$LOG" | tail -20 || tail -30 "$LOG"
  exit 1
fi

APP_PATH="$(find "$ARCHIVE/Products/Applications" -maxdepth 1 -name '*.app' | head -1)"
if [[ -z "$APP_PATH" ]]; then
  echo "!! No se encontró el .app dentro del archivo."
  exit 1
fi
APP_NAME="$(basename "$APP_PATH" .app)"
INFO="$APP_PATH/Info.plist"

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO")"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO")"
BUILD_NUM="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO")"

mkdir -p "$BUILD_DIR/Payload"
cp -R "$APP_PATH" "$BUILD_DIR/Payload/"
IPA="$BUILD_DIR/$APP_NAME.ipa"
rm -f "$IPA"
(cd "$BUILD_DIR" && /usr/bin/zip -qry "$IPA" Payload)
rm -rf "$BUILD_DIR/Payload"

echo "==> Listo: $IPA"
echo "    Bundle ID: $BUNDLE_ID"
echo "    Versión:   $VERSION ($BUILD_NUM)"
echo "    Tamaño:    $(du -h "$IPA" | cut -f1)"

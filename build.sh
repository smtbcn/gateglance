#!/bin/bash
# GateGlance'ı release olarak derler ve dist/GateGlance.app paketini kurar.
# İmza kimliği: GATEGLANCE_SIGN_ID ortam değişkeni ya da depoya girmeyen .signing.local dosyası
# (tek satır, sertifikanın SHA-1 özeti). İkisi de yoksa ad-hoc imzalanır.
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="GateGlance"
BUNDLE_ID="com.smtbcn.gateglance"
VERSION="0.1.0"
DIST="dist"
APP="$DIST/$APP_NAME.app"
SIGN_TIMEOUT=60

echo "Derleniyor (release)..."
swift build -c release
BIN="$(swift build -c release --show-bin-path)/$APP_NAME"

echo "Paket hazırlanıyor: $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>tr</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>tr</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>MIT Lisansı</string>
</dict>
</plist>
PLIST

# İmza kimliğini düz metin olarak okur (dosya kaynak kod gibi çalıştırılmaz).
SIGN_ID="${GATEGLANCE_SIGN_ID:-}"
if [ -z "$SIGN_ID" ] && [ -f .signing.local ]; then
    SIGN_ID="$(head -n 1 .signing.local | tr -d '[:space:]')"
fi
if [ -n "$SIGN_ID" ] && ! [[ "$SIGN_ID" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    echo "Uyarı: imza kimliği 40 haneli SHA-1 özeti değil, ad-hoc imzalanacak."
    SIGN_ID=""
fi

# codesign Anahtarlık izni için bekleyebilir; süre dolarsa süreç sonlandırılır.
sign_with_timeout() {
    codesign --force --options runtime --timestamp=none --sign "$1" "$APP" &
    local pid=$! waited=0
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$waited" -ge "$SIGN_TIMEOUT" ]; then
            kill "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
            return 124
        fi
        sleep 1
        waited=$((waited + 1))
    done
    wait "$pid"
}

SIGNED_WITH="ad-hoc"
if [ -n "$SIGN_ID" ]; then
    echo "İmzalanıyor (en çok ${SIGN_TIMEOUT} sn)..."
    if sign_with_timeout "$SIGN_ID"; then
        SIGNED_WITH="kimlikli"
    else
        echo "Uyarı: kimlikle imzalanamadı (süre doldu ya da hata), ad-hoc imzaya dönülüyor."
    fi
fi
if [ "$SIGNED_WITH" = "ad-hoc" ]; then
    echo "Ad-hoc imzalanıyor..."
    codesign --force --options runtime --sign - "$APP"
fi
codesign --verify --strict "$APP"

echo "Tamam: $APP ($SIGNED_WITH imza)"

#!/bin/bash
# GateGlance'ı release olarak derler ve dist/GateGlance.app paketini kurar.
# İmza kimliği: GATEGLANCE_SIGN_ID ortam değişkeni ya da depoya girmeyen .signing.local dosyası
# (tek satır, sertifikanın SHA-1 özeti). İkisi de yoksa ad-hoc imzalanır.
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="GateGlance"
BUNDLE_ID="com.smtbcn.gateglance"
VERSION="0.1.0"
# Artan derleme numarası (CFBundleVersion); her sürümde artırılır. Yardımcı bağlanan uygulamayı imza özetine (cdhash)
# sabitler; numara yalnız yeni sürüm kaydedilirken eskiye dönüşü engellemek için karşılaştırılır.
BUILD=4
HELPER_NAME="gateglance-helper"
HELPER_ID="com.smtbcn.gateglance.helper"
GGSSH_NAME="gg-ssh"
GGSSH_ID="com.smtbcn.gateglance.gg-ssh"
DIST="dist"
APP="$DIST/$APP_NAME.app"
SIGN_TIMEOUT=60

echo "Derleniyor (release)..."
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
BIN="$BIN_DIR/$APP_NAME"
HELPER_BIN="$BIN_DIR/$HELPER_NAME"
GGSSH_BIN="$BIN_DIR/$GGSSH_NAME"

echo "Paket hazırlanıyor: $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/HelperTools"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
cp "$HELPER_BIN" "$APP/Contents/Library/HelperTools/$HELPER_NAME"
cp "$GGSSH_BIN" "$APP/Contents/MacOS/$GGSSH_NAME"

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
    <string>$BUILD</string>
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

# Uygulama simgesi: Resources/AppIcon.icns varsa pakete girer ve Info.plist'e yazılır; yoksa sessizce atlanır
# (sistemin varsayılan simgesi kullanılır). Simge, pencere açıkken Dock'ta ve Cmd+Tab'da görünür.
if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi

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
# Kullanım: sign_with_timeout <kimlik> <hedef> [ek codesign argümanları...]
sign_with_timeout() {
    local identity="$1" target="$2"
    shift 2
    codesign --force --options runtime --timestamp=none "$@" --sign "$identity" "$target" &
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

# gg-ssh'in imza özetlerini (her mimari için cdhash) Info.plist'e yazar. Uygulama, şifreyi yalnız bu özetle imzalı
# gg-ssh'e verir; özet listesi uygulama imzasıyla mühürlenir. gg-ssh her yeniden imzalandığında yeniden çağrılmalı.
write_ggssh_hashes() {
    local plist="$APP/Contents/Info.plist" index=0 arch hash
    /usr/libexec/PlistBuddy -c "Delete :GGSSHCDHashes" "$plist" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :GGSSHCDHashes array" "$plist"
    for arch in $(lipo -archs "$GGSSH_PATH"); do
        hash="$(codesign --display -vvv --architecture "$arch" "$GGSSH_PATH" 2>&1 | sed -n 's/^CDHash=//p')"
        if ! [[ "$hash" =~ ^[0-9a-f]{40}$ ]]; then
            echo "Hata: gg-ssh imza özeti okunamadı ($arch)."
            return 1
        fi
        /usr/libexec/PlistBuddy -c "Add :GGSSHCDHashes:$index string $hash" "$plist"
        index=$((index + 1))
    done
}

# Sıra: yardımcı ve gg-ssh (kimlikleri sabit), gg-ssh özetleri Info.plist'e, en son uygulama. Uygulama imzası
# içindeki yardımcıyı, gg-ssh'i ve Info.plist'i mühürler.
HELPER_PATH="$APP/Contents/Library/HelperTools/$HELPER_NAME"
GGSSH_PATH="$APP/Contents/MacOS/$GGSSH_NAME"
SIGNED_WITH="ad-hoc"
if [ -n "$SIGN_ID" ]; then
    echo "İmzalanıyor: yardımcı, gg-ssh, sonra uygulama (her biri en çok ${SIGN_TIMEOUT} sn)..."
    if sign_with_timeout "$SIGN_ID" "$HELPER_PATH" --identifier "$HELPER_ID" \
        && sign_with_timeout "$SIGN_ID" "$GGSSH_PATH" --identifier "$GGSSH_ID" \
        && write_ggssh_hashes \
        && sign_with_timeout "$SIGN_ID" "$APP"; then
        SIGNED_WITH="kimlikli"
    else
        echo "Uyarı: kimlikle imzalanamadı (süre doldu ya da hata), ad-hoc imzaya dönülüyor."
    fi
fi
if [ "$SIGNED_WITH" = "ad-hoc" ]; then
    echo "Ad-hoc imzalanıyor: yardımcı, gg-ssh, sonra uygulama..."
    codesign --force --options runtime --identifier "$HELPER_ID" --sign - "$HELPER_PATH"
    codesign --force --options runtime --identifier "$GGSSH_ID" --sign - "$GGSSH_PATH"
    write_ggssh_hashes
    codesign --force --options runtime --sign - "$APP"
fi
codesign --verify --strict "$HELPER_PATH"
codesign --verify --strict "$GGSSH_PATH"
codesign --verify --deep --strict "$APP"

# Son denetim: Info.plist'teki özet, paketteki imzalı gg-ssh'in özetiyle aynı olmalı.
for arch in $(lipo -archs "$GGSSH_PATH"); do
    actual="$(codesign --display -vvv --architecture "$arch" "$GGSSH_PATH" 2>&1 | sed -n 's/^CDHash=//p')"
    if ! /usr/libexec/PlistBuddy -c "Print :GGSSHCDHashes" "$APP/Contents/Info.plist" | grep -qx "[[:space:]]*$actual"; then
        echo "Hata: Info.plist'teki gg-ssh özeti imzayla uyuşmuyor ($arch)."
        exit 1
    fi
done

echo "Tamam: $APP (derleme $BUILD, $SIGNED_WITH imza)"

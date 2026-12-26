#!/bin/bash
# yardimci-kur.sh ve yardimci-kaldir.sh için sudo'suz uçtan uca test. Her şey geçici bir klasörde, `--deneme-koku`
# ile çalışır: gerçek /Library, /Applications, launchd ve authorizationdb'ye dokunulmaz. Gerçek VPN'e dokunulmaz;
# test yalnız kendi başlattığı süreçleri sonlandırır.
#
#   ./Tests/scripts/kurulum-testi.sh
#
# Gerekenler: dist/GateGlance.app (./build.sh ile; GG_TEST_APP ile başka yol verilebilir), clang, swiftc.
# Tek bölüm denemek için: GG_TEST_ONLY=<işlev adı sonu> (örn. GG_TEST_ONLY=geri_alma).
set -uo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C

HERE="$(cd "$(dirname "$0")" && pwd -P)"
REPO="$(cd "$HERE/../.." && pwd -P)"
KUR="$REPO/scripts/yardimci-kur.sh"
KALDIR="$REPO/scripts/yardimci-kaldir.sh"
APP_REAL="${GG_TEST_APP:-$REPO/dist/GateGlance.app}"
SRC="$REPO/Sources"

LABEL="com.smtbcn.gateglance.helper"
REG="com.smtbcn.gateglance.helper.tanit"
RIGHT="com.smtbcn.gateglance.hassas"
TOOL_L="/Library/PrivilegedHelperTools/GateGlance"
SUPPORT_L="/Library/Application Support/GateGlance"

T="$(/usr/bin/mktemp -d /private/tmp/gg-kurulum-testi.XXXXXX)"
T="$(cd "$T" && pwd -P)"
PASS=0
FAIL=0
CHILDREN=""
OUT=""
RC=0

cleanup() {
    local pid
    for pid in $CHILDREN; do kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; done
    /bin/rm -rf "$T"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  HATA  %s\n' "$1"; [ -z "${2:-}" ] || printf '        %s\n' "$2"; }
check() { # <ad> <komut...>
    local name="$1"; shift
    if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi
}
eq() { # <ad> <beklenen> <gerçek>
    if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "beklenen '$2', gelen '$3'"; fi
}
has() { # <ad> <metin> <aranan>
    case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "'$3' bulunamadı; çıktı sonu: $(printf '%s' "$2" | tail -n 3 | cut -c1-200 | tr '\n' '|')" ;; esac
}
hasnt() {
    case "$2" in *"$3"*) bad "$1" "'$3' bulundu" ;; *) ok "$1" ;; esac
}
mode_of() { /usr/bin/stat -f '%Lp' "$1"; }

section() { printf '\n== %s\n' "$1"; }

# --- Ön koşullar --------------------------------------------------------------------------------------------------
[ -d "$APP_REAL" ] || { echo "Uygulama yok: $APP_REAL (önce ./build.sh çalıştırın ya da GG_TEST_APP verin)"; exit 2; }
for tool in clang swiftc codesign plutil otool ditto; do command -v "$tool" >/dev/null || { echo "Gerekli araç yok: $tool"; exit 2; }; done

# Gerçek sistemin başlangıç durumu: test bitince aynı olmalı.
real_state() {
    {
        for p in "/Library/LaunchDaemons/$LABEL.plist" "$TOOL_L" "$SUPPORT_L" "/Applications/GateGlance.app"; do
            if [ -e "$p" ] || [ -L "$p" ]; then echo "var $p"; else echo "yok $p"; fi
        done
        if /usr/bin/security authorizationdb read "$RIGHT" >/dev/null 2>&1; then echo "hak var"; else echo "hak yok"; fi
    }
}
REAL_BEFORE="$(real_state)"

# --- Fikstürler ---------------------------------------------------------------------------------------------------
build_fake_brew() { # <dizin> <sürüm>
    local b="$1" ver="$2" w="$T/derleme-$2"
    /bin/mkdir -p "$w" "$b/Cellar/openssl@3/3.9/lib" "$b/Cellar/openfortivpn/$ver/bin" "$b/opt" "$b/bin" "$b/etc/ca-certificates"
    ln -s "../Cellar/openssl@3/3.9" "$b/opt/openssl@3"
    ln -s "../Cellar/openfortivpn/$ver" "$b/opt/openfortivpn"
    printf 'int fake_crypto_version(void){return 3;}\n' >"$w/crypto.c"
    printf 'int fake_crypto_version(void);\nint fake_ssl_version(void){return fake_crypto_version()+1;}\n' >"$w/ssl.c"
    cat >"$w/forti.c" <<'CSON'
#include <stdio.h>
#include <string.h>
#include <unistd.h>
int fake_ssl_version(void);
int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "--version") == 0) { printf("%s\n", VER); return fake_ssl_version() > 0 ? 0 : 1; }
    fake_ssl_version();
    sleep(120);
    return 0;
}
CSON
    local lib="$b/opt/openssl@3/lib"
    clang -dynamiclib -o "$b/Cellar/openssl@3/3.9/lib/libcrypto.3.dylib" "$w/crypto.c" -install_name "$lib/libcrypto.3.dylib" -headerpad_max_install_names \
        && clang -dynamiclib -o "$b/Cellar/openssl@3/3.9/lib/libssl.3.dylib" "$w/ssl.c" "$b/Cellar/openssl@3/3.9/lib/libcrypto.3.dylib" -install_name "$lib/libssl.3.dylib" -headerpad_max_install_names \
        && install_name_tool -change "$lib/libcrypto.3.dylib" "$b/Cellar/openssl@3/3.9/lib/libcrypto.3.dylib" "$b/Cellar/openssl@3/3.9/lib/libssl.3.dylib" 2>/dev/null \
        && codesign --force --sign - "$b/Cellar/openssl@3/3.9/lib/libssl.3.dylib" >/dev/null 2>&1 \
        && clang -o "$b/Cellar/openfortivpn/$ver/bin/openfortivpn" "$w/forti.c" -DVER="\"$ver\"" "$lib/libssl.3.dylib" "$lib/libcrypto.3.dylib" -headerpad_max_install_names \
        || { echo "Sahte brew derlenemedi"; exit 2; }
    ln -s "../Cellar/openfortivpn/$ver/bin/openfortivpn" "$b/bin/openfortivpn"
    # CA paketi (sistem kökleri okunamazsa yedek); en az 20 sertifika gerekir.
    /usr/bin/security find-certificate -a -p /System/Library/Keychains/SystemRootCertificates.keychain >"$b/etc/ca-certificates/cert.pem" 2>/dev/null
}

build_apps() {
    # Gerçek dist kopyası (imza olduğu gibi), yüksek ve düşük derlemeli ad-hoc türevler, bozuk imzalı kopya.
    APP="$T/uygulama/GateGlance.app"
    /bin/mkdir -p "$T/uygulama"
    ditto "$APP_REAL" "$APP"
    BUILD_REAL="$(plutil -extract CFBundleVersion raw -o - "$APP/Contents/Info.plist")"
    local v
    for v in $((BUILD_REAL + 1)) $((BUILD_REAL + 5)) 1; do
        local d="$T/uygulama-$v/GateGlance.app"
        /bin/mkdir -p "$T/uygulama-$v"
        ditto "$APP_REAL" "$d"
        plutil -replace CFBundleVersion -string "$v" "$d/Contents/Info.plist"
        codesign --force --options runtime --identifier com.smtbcn.gateglance.helper --sign - "$d/Contents/Library/HelperTools/gateglance-helper" >/dev/null 2>&1
        codesign --force --options runtime --sign - "$d" >/dev/null 2>&1
    done
    APP_NEW="$T/uygulama-$((BUILD_REAL + 1))/GateGlance.app"
    APP_NEWER="$T/uygulama-$((BUILD_REAL + 5))/GateGlance.app"
    APP_OLD="$T/uygulama-1/GateGlance.app"
    APP_BROKEN="$T/bozuk/GateGlance.app"
    /bin/mkdir -p "$T/bozuk"
    ditto "$APP_REAL" "$APP_BROKEN"
    printf 'x' >>"$APP_BROKEN/Contents/MacOS/GateGlance"
}

build_decoders() {
    # Gerçek Swift tanımlarından (ClientPolicyRecord, ProcessIdentity, PidRecord) çözücü derler.
    local d="$T/cozucu"
    /bin/mkdir -p "$d"
    {
        echo 'import Foundation'
        for spec in "ClientPolicy.swift:ClientPolicyRecord" "ProcessInspection.swift:ProcessIdentity" "TunnelController.swift:PidRecord"; do
            /usr/bin/awk -v name="${spec#*:}" '
                $0 ~ "^(public )?struct " name "[: ]" { on = 1 }
                on { print }
                on && /^}/ { exit }' "$SRC/GateGlanceHelperCore/${spec%%:*}"
        done
        cat <<'SWSON'
let args = CommandLine.arguments
switch args[1] {
case "client":
    let data = try! Data(contentsOf: URL(fileURLWithPath: args[2]))
    let record = try JSONDecoder().decode(ClientPolicyRecord.self, from: data)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let again = try encoder.encode(record)
    print("uid=\(record.uid)")
    print("build=\(record.build)")
    print("requirement=\(record.requirement)")
    print("roundtrip=\(again == data ? "ayni" : "farkli")")
case "pid":
    let record = PidRecord(identity: ProcessIdentity(pid: Int32(args[3])!, startSeconds: -1, startMicroseconds: -1, path: args[4]), profileID: UUID())
    try JSONEncoder().encode(record).write(to: URL(fileURLWithPath: args[2]))
default:
    exit(2)
}
SWSON
    } >"$d/main.swift"
    swiftc -O -o "$d/cozucu" "$d/main.swift" 2>"$d/derleme.log" || { echo "Çözücü derlenemedi:"; cat "$d/derleme.log"; exit 2; }
    DECODER="$d/cozucu"
}

# Gerçek yardımcı kodundan kopya almadan, yalnız imzalı fikstür süreçleri.
build_sleeper() {
    printf '#include <unistd.h>\nint main(void){sleep(120);return 0;}\n' >"$T/sleeper.c"
    clang -o "$T/sleeper" "$T/sleeper.c" || { echo "sleeper derlenemedi"; exit 2; }
}

# --- Çalıştırma yardımcıları --------------------------------------------------------------------------------------
new_root() { # <ad> -> iskelet sahte kök
    local r="$T/kok-$1"
    /bin/mkdir -p "$r/Applications" "$r/Library/LaunchDaemons" "$r/Library/PrivilegedHelperTools" "$r/Library/Application Support"
    printf '%s' "$r"
}

install() { # <kök> <uygulama> [ek bayraklar...]
    local r="$1" app="$2"
    shift 2
    OUT="$("$KUR" --deneme-koku "$r" --brew-dizini "$BREW" --uygulama "$app" --evet "$@" 2>&1 </dev/null)"
    RC=$?
    if [ -n "${GG_TEST_VERBOSE:-}" ] && [ "$RC" -ne 0 ]; then printf '%s\n' "$OUT" | sed 's/^/      | /'; fi
}

uninstall() { # <kök> [bayraklar...]
    local r="$1"
    shift
    OUT="$("$KALDIR" --deneme-koku "$r" --evet "$@" 2>&1 </dev/null)"
    RC=$?
}

snap() { # <kök>: modlar + içerik özetleri
    (cd "$1" && /usr/bin/find . -name '.gateglance-kur.*' -prune -o -print | LC_ALL=C /usr/bin/sort | while IFS= read -r f; do
        if [ -L "$f" ]; then echo "L $f -> $(readlink "$f")"
        elif [ -d "$f" ]; then echo "D $(mode_of "$f") $f"
        else echo "F $(mode_of "$f") $(/usr/bin/shasum -a 256 <"$f" | cut -c1-16) $f"; fi
    done)
}

start_tunnel() { # <ikili> -> pid (testin kendi çocuğu)
    "$1" -c /nonexistent >/dev/null 2>&1 &
    local pid=$!
    CHILDREN="$CHILDREN $pid"
    printf '%s' "$pid"
}

stop_child() {
    kill "$1" 2>/dev/null
    wait "$1" 2>/dev/null
}

alive() { kill -0 "$1" 2>/dev/null; }

# =====================================================================================================================
t_betik_sozdizimi() {
    section "Sözdizimi"
    for f in "$KUR" "$KALDIR" "$HERE/kurulum-testi.sh"; do
        check "bash -n $(basename "$f")" /bin/bash -n "$f"
    done
    if command -v shellcheck >/dev/null; then
        for f in "$KUR" "$KALDIR" "$HERE/kurulum-testi.sh"; do check "shellcheck $(basename "$f")" shellcheck -S warning "$f"; done
    else
        echo "  (shellcheck kurulu değil, atlandı)"
    fi
    OUT="$("$KUR" --brew-dizini /x 2>&1)"; RC=$?
    eq "--brew-dizini deneme kipi dışında reddedilir (çıkış kodu)" 2 "$RC"
    OUT="$("$KUR" --deneme-hata arac 2>&1)"; RC=$?
    eq "--deneme-hata deneme kipi dışında reddedilir" 2 "$RC"
    if [ "$(/usr/bin/id -u)" -ne 0 ]; then
        OUT="$("$KUR" --uygulama "$APP" --evet 2>&1 </dev/null)"; RC=$?
        eq "root olmadan üretim kipi reddedilir" 1 "$RC"
        has "sudo yönlendirmesi" "$OUT" "sudo ile çalıştırılmalı"
        OUT="$("$KALDIR" --evet 2>&1 </dev/null)"; RC=$?
        eq "kaldırma da root olmadan reddedilir" 1 "$RC"
    fi
    has "betik root'ta deneme kipini reddeder" "$(cat "$KUR")" '--deneme-koku root olarak çalıştırılamaz'
    has "kaldırma betiği root'ta deneme kipini reddeder" "$(cat "$KALDIR")" '--deneme-koku root olarak çalıştırılamaz'
}

t_sabitler() {
    section "Sabitler kodla uyumlu"
    local proto="$SRC/GateGlanceCore/Helper/HelperProtocol.swift" paths="$SRC/GateGlanceHelperCore/HelperPaths.swift"
    local kur kaldir
    kur="$(cat "$KUR")"; kaldir="$(cat "$KALDIR")"
    eq "ana hizmet adı" "$LABEL" "$(sed -n 's/.*static let main = "\(.*\)"/\1/p' "$proto")"
    eq "tanıtma hizmeti adı" "$REG" "$(sed -n 's/.*static let registration = "\(.*\)"/\1/p' "$proto")"
    eq "hak adı" "$RIGHT" "$(sed -n 's/.*static let sensitiveRight = "\(.*\)"/\1/p' "$proto")"
    eq "araç klasörü" "$TOOL_L" "$(sed -n 's/.*static let toolDirectory = "\(.*\)"/\1/p' "$proto")"
    eq "uygulama kimliği" "com.smtbcn.gateglance" "$(sed -n 's/.*static let appIdentifier = "\(.*\)"/\1/p' "$proto")"
    eq "yardımcı kimliği" "com.smtbcn.gateglance.helper" "$(sed -n 's/.*static let helperIdentifier = "\(.*\)"/\1/p' "$proto")"
    has "plist yolu biçimi" "$(cat "$proto")" 'launchDaemonPlist = "/Library/LaunchDaemons/\(HelperServiceNames.main).plist"'
    has "destek klasörü" "$(cat "$paths")" "$SUPPORT_L"
    for name in client.json tunnel.log tunnel.pid vault.bin vault.key; do has "HelperPaths dosya adı $name" "$(cat "$paths")" "\"$name\""; done
    has "HelperPaths run klasörü" "$(cat "$paths")" 'appendingPathComponent("run"'
    has "HelperPaths openfortivpn" "$(cat "$paths")" 'appendingPathComponent("openfortivpn")'
    has "HelperPaths ossl-modules" "$(cat "$paths")" 'appendingPathComponent("ossl-modules")'
    has "HelperPaths cert.pem" "$(cat "$paths")" 'appendingPathComponent("cert.pem")'
    has "helperBinary adı" "$(cat "$proto")" 'toolDirectory + "/gateglance-helper"'
    for v in "$LABEL" "$REG" "$RIGHT" "com.smtbcn.gateglance"; do
        has "kur sabiti $v" "$kur" "\"$v\""
    done
    has "kur araç klasörü" "$kur" "TOOL_DIR_L=\"$TOOL_L\""
    has "kur destek klasörü" "$kur" "SUPPORT_DIR_L=\"$SUPPORT_L\""
    has "kaldır araç klasörü" "$kaldir" "TOOL_DIR_L=\"$TOOL_L\""
    has "kaldır destek klasörü" "$kaldir" "SUPPORT_DIR_L=\"$SUPPORT_L\""
    has "kaldır hak adı" "$kaldir" "RIGHT=\"$RIGHT\""
    # Kaynakta kullanılan imza şartı biçimi
    has "şart biçimi: ekip" "$(cat "$SRC/GateGlanceCore/Helper/SigningRequirement.swift")" 'certificate leaf[subject.OU] = '
    has "şart biçimi: cdhash" "$(cat "$SRC/GateGlanceCore/Helper/SigningRequirement.swift")" 'cdhash H\"'
}

check_installed_tree() { # <kök> <ad öneki>
    local r="$1" n="$2" tool="$1$TOOL_L" support="$1$SUPPORT_L"
    local files
    files="$(cd "$tool" && /usr/bin/find . -mindepth 1 | LC_ALL=C /usr/bin/sort | tr '\n' ' ')"
    eq "$n araç klasörü içeriği" "./cert.pem ./gateglance-helper ./libcrypto.3.dylib ./libssl.3.dylib ./openfortivpn ./ossl-modules " "$files"
    eq "$n araç klasörü izni" 755 "$(mode_of "$tool")"
    eq "$n openfortivpn izni" 755 "$(mode_of "$tool/openfortivpn")"
    eq "$n gateglance-helper izni" 755 "$(mode_of "$tool/gateglance-helper")"
    eq "$n dylib izni" 755 "$(mode_of "$tool/libssl.3.dylib")"
    eq "$n cert.pem izni" 644 "$(mode_of "$tool/cert.pem")"
    eq "$n ossl-modules izni" 755 "$(mode_of "$tool/ossl-modules")"
    eq "$n ossl-modules boş" "" "$(ls -A "$tool/ossl-modules")"
    check "$n cert.pem en az 20 sertifika" test "$(grep -c 'BEGIN CERTIFICATE' "$tool/cert.pem")" -ge 20
    local leaked=0 f
    for f in "$tool/openfortivpn" "$tool"/*.dylib; do
        if otool -L "$f" | sed 1d | awk '{print $1}' | grep -Eq '^/(opt|usr/local|Users|private)|Cellar'; then leaked=1; fi
        if otool -l "$f" | grep -q LC_RPATH; then leaked=1; fi
    done
    eq "$n kopyada Homebrew yolu kalmadı (otool)" 0 "$leaked"
    check "$n dylib kimlikleri @loader_path" bash -c "otool -D '$tool/libssl.3.dylib' | tail -n 1 | grep -q '^@loader_path/libssl.3.dylib$'"
    eq "$n openfortivpn --version (temiz ortam)" "$FORTI_VER" "$(env -i PATH=/usr/bin:/bin OPENSSL_CONF=/dev/null "$tool/openfortivpn" --version 2>&1)"
    check "$n ikililer imzalı" bash -c "codesign --verify --strict '$tool/openfortivpn' && codesign --verify --strict '$tool/libssl.3.dylib' && codesign --verify --strict '$tool/libcrypto.3.dylib'"
    eq "$n yardımcı imzası uygulamadakiyle aynı (cdhash)" \
        "$(codesign -d --verbose=4 "$r/Applications/GateGlance.app/Contents/Library/HelperTools/gateglance-helper" 2>&1 | sed -n 's/^CDHash=//p')" \
        "$(codesign -d --verbose=4 "$tool/gateglance-helper" 2>&1 | sed -n 's/^CDHash=//p')"
    eq "$n destek klasörü izni" 700 "$(mode_of "$support")"
    eq "$n client.json izni" 600 "$(mode_of "$support/client.json")"
    eq "$n destek klasöründe yalnız client.json (kasa dosyası yaratılmadı)" "client.json" "$(ls -A "$support" | grep -v '^vault\.' | tr '\n' ' ' | sed 's/ $//')"
    check "$n uygulama imzası" codesign --verify --deep --strict "$r/Applications/GateGlance.app"
    eq "$n plist izni" 644 "$(mode_of "$r$(printf '/Library/LaunchDaemons/%s.plist' "$LABEL")")"
    eq "$n artık hazırlık klasörü yok" "" "$(ls -A "$r" | grep '^\.gateglance-kur' || true)"
}

check_client_json() { # <kök> <uygulama kaynağı> <ad öneki>
    local r="$1" app="$r/Applications/GateGlance.app" n="$3" out team cdhash build
    out="$("$DECODER" client "$r$SUPPORT_L/client.json" 2>&1)"
    has "$n client.json ClientPolicyRecord ile çözülür" "$out" "uid="
    has "$n client.json yeniden kodlanınca bayt bayt aynı" "$out" "roundtrip=ayni"
    eq "$n uid" "uid=$(/usr/bin/id -u)" "$(printf '%s\n' "$out" | grep '^uid=')"
    build="$(plutil -extract CFBundleVersion raw -o - "$app/Contents/Info.plist")"
    eq "$n build" "build=$build" "$(printf '%s\n' "$out" | grep '^build=')"
    cdhash="$(codesign -d --verbose=4 "$app" 2>&1 | sed -n 's/^CDHash=//p')"
    team="$(codesign -d --verbose=4 "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    local expected
    if [ "$team" = "not set" ]; then
        expected="requirement=identifier \"com.smtbcn.gateglance\" and cdhash H\"$cdhash\""
    else
        expected="requirement=identifier \"com.smtbcn.gateglance\" and anchor apple generic and certificate leaf[subject.OU] = \"$team\" and cdhash H\"$cdhash\""
    fi
    eq "$n şart metni (kurulan kopyanın cdhash'i)" "$expected" "$(printf '%s\n' "$out" | grep '^requirement=')"
    local req="${expected#requirement=}"
    check "$n kurulan uygulama şartı sağlıyor" codesign --verify --strict -R="$req" "$app"
    check "$n şart başka cdhash'i reddeder" bash -c "! codesign --verify --strict -R='identifier \"com.smtbcn.gateglance\" and cdhash H\"0000000000000000000000000000000000000000\"' '$app'"
}

check_plist_and_right() { # <kök> <ad öneki>
    local r="$1" n="$2" plist="$1/Library/LaunchDaemons/$LABEL.plist" json right="$1/.deneme-authdb/$RIGHT.plist"
    check "$n plist plutil -lint" plutil -lint "$plist"
    json="$(plutil -convert json -o - "$plist")"
    has "$n Label" "$json" "\"Label\":\"$LABEL\""
    eq "$n ProgramArguments[0]" "$TOOL_L/gateglance-helper" "$(plutil -extract ProgramArguments.0 raw -o - "$plist")"
    eq "$n ProgramArguments tek öğe" 1 "$(plutil -extract ProgramArguments raw -o - "$plist")"
    has "$n MachServices ana" "$json" "\"$LABEL\":true"
    has "$n MachServices tanıtma" "$json" "\"$REG\":true"
    has "$n AbandonProcessGroup" "$json" '"AbandonProcessGroup":true'
    has "$n RunAtLoad" "$json" '"RunAtLoad":true'
    has "$n KeepAlive yalnız anormal çıkışta" "$json" '"KeepAlive":{"SuccessfulExit":false}'
    hasnt "$n günlük yolu tanımlı değil" "$json" "StandardOutPath"
    hasnt "$n günlük yolu tanımlı değil (err)" "$json" "StandardErrorPath"
    hasnt "$n ortam değişkeni yok" "$json" "EnvironmentVariables"
    check "$n hak plist plutil -lint" plutil -lint "$right"
    eq "$n hak class" user "$(plutil -extract class raw -o - "$right")"
    eq "$n hak group" admin "$(plutil -extract group raw -o - "$right")"
    eq "$n hak shared" false "$(plutil -extract shared raw -o - "$right")"
    eq "$n hak timeout" 0 "$(plutil -extract timeout raw -o - "$right")"
    eq "$n hak allow-root" false "$(plutil -extract allow-root raw -o - "$right")"
    eq "$n hak authenticate-user" true "$(plutil -extract authenticate-user raw -o - "$right")"
    eq "$n hak session-owner" false "$(plutil -extract session-owner raw -o - "$right")"
}

t_temiz_kurulum() {
    section "Temiz kurulum"
    local r
    r="$(new_root temiz)"
    install "$r" "$APP"
    eq "çıkış kodu" 0 "$RC"
    has "özet: openfortivpn SHA-256" "$OUT" "SHA-256"
    has "özet: sürüm" "$OUT" "openfortivpn $FORTI_VER"
    has "özet: CA paketi" "$OUT" "CA paketi"
    has "özet: kasaya dokunulmaz notu" "$OUT" "VPN açılmaz"
    has "launchctl bootstrap yazdırıldı (yol)" "$OUT" "[deneme] launchctl bootstrap system $r/Library/LaunchDaemons/$LABEL.plist"
    has "authorizationdb write yazdırıldı" "$OUT" "[deneme] security authorizationdb write $RIGHT"
    has "chown yazdırıldı" "$OUT" "[deneme] chown"
    hasnt "bootout yok (ilk kurulum)" "$OUT" "launchctl bootout"
    check_installed_tree "$r" "temiz:"
    check_client_json "$r" "$APP" "temiz:"
    check_plist_and_right "$r" "temiz:"
    eq "VPN açılmadı: kurulum sonrası süreç yok" "" "$(ps -axo pid=,command= | grep "$r" | grep -v grep || true)"
}

t_guncelleme() {
    section "Güncelleme (yeniden çalıştırma)"
    local r before_vault_sha
    r="$(new_root guncelleme)"
    install "$r" "$APP"
    eq "ilk kurulum" 0 "$RC"
    # Kasa dosyaları kurulum/güncellemede dokunulmaz.
    printf 'kasa-ornegi' >"$r$SUPPORT_L/vault.bin"; printf 'anahtar-ornegi' >"$r$SUPPORT_L/vault.key"
    chmod 600 "$r$SUPPORT_L/vault.bin" "$r$SUPPORT_L/vault.key"
    before_vault_sha="$(cat "$r$SUPPORT_L/vault.bin" "$r$SUPPORT_L/vault.key" | /usr/bin/shasum -a 256)"
    install "$r" "$APP_NEW"
    eq "güncelleme çıkış kodu" 0 "$RC"
    has "mevcut servis durdurulur" "$OUT" "[deneme] launchctl bootout system/$LABEL"
    has "yeniden başlatılır" "$OUT" "[deneme] launchctl bootstrap system"
    has "güncelleme bildirimi" "$OUT" "Yardımcı güncellendi"
    eq "kasa dosyaları değişmedi" "$before_vault_sha" "$(cat "$r$SUPPORT_L/vault.bin" "$r$SUPPORT_L/vault.key" | /usr/bin/shasum -a 256)"
    eq "kasa izinleri" "600 600" "$(mode_of "$r$SUPPORT_L/vault.bin") $(mode_of "$r$SUPPORT_L/vault.key")"
    eq "yeni derleme kayıtlı" "build=$((BUILD_REAL + 1))" "$("$DECODER" client "$r$SUPPORT_L/client.json" | grep '^build=')"
    check_client_json "$r" "$APP_NEW" "güncelleme:"
    check_plist_and_right "$r" "güncelleme:"
    # Ad-hoc kurulumda ekip kısmı yok.
    has "ad-hoc şart ekip içermez" "$("$DECODER" client "$r$SUPPORT_L/client.json" | grep '^requirement=')" 'requirement=identifier "com.smtbcn.gateglance" and cdhash H"'
    # Aynı sürümü yeniden kurmak da çalışır.
    install "$r" "$APP_NEW"
    eq "aynı sürümü yeniden kurma" 0 "$RC"
    eq "yeniden kurulumda kasa değişmedi" "$before_vault_sha" "$(cat "$r$SUPPORT_L/vault.bin" "$r$SUPPORT_L/vault.key" | /usr/bin/shasum -a 256)"
}

t_eski_surum() {
    section "Eski sürüm"
    local r before
    r="$(new_root eski)"
    install "$r" "$APP_NEWER"
    eq "yeni sürüm kuruldu" 0 "$RC"
    before="$(snap "$r")"
    install "$r" "$APP_OLD"
    eq "düşük derleme reddedilir" 1 "$RC"
    has "ileti: düşük derleme" "$OUT" "düşük"
    eq "reddedilince hiçbir şey değişmedi" "$before" "$(snap "$r")"
    install "$r" "$APP_OLD" --eski-surume-izin
    eq "--eski-surume-izin ile kurulur" 0 "$RC"
    eq "düşük derleme kaydedildi" "build=1" "$("$DECODER" client "$r$SUPPORT_L/client.json" | grep '^build=')"

    # Eski openfortivpn
    local old_brew="$T/brew-eski" r2 empty_before
    build_fake_brew "$old_brew" "1.23.0"
    r2="$(new_root eskiforti)"
    empty_before="$(snap "$r2")"
    OUT="$("$KUR" --deneme-koku "$r2" --brew-dizini "$old_brew" --uygulama "$APP" --evet 2>&1 </dev/null)"; RC=$?
    eq "openfortivpn 1.23.0 reddedilir" 1 "$RC"
    has "ileti: en az 1.24.0" "$OUT" "en az 1.24.0"
    eq "hiçbir şey kurulmadı" "$empty_before" "$(snap "$r2")"
}

t_eksik_forti() {
    section "Eksik openfortivpn"
    local r before
    r="$(new_root eksikforti)"
    before="$(snap "$r")"
    /bin/mkdir -p "$T/bos-brew/bin"
    OUT="$("$KUR" --deneme-koku "$r" --brew-dizini "$T/bos-brew" --uygulama "$APP" --evet 2>&1 </dev/null)"; RC=$?
    eq "çıkış kodu" 1 "$RC"
    has "anlaşılır ileti" "$OUT" "brew install openfortivpn"
    eq "hiçbir şey değişmedi" "$before" "$(snap "$r")"
}

t_bozuk_imza() {
    section "Bozuk imza"
    local r before
    r="$(new_root bozuk)"
    before="$(snap "$r")"
    install "$r" "$APP_BROKEN"
    eq "çıkış kodu" 1 "$RC"
    has "ileti" "$OUT" "imzası"
    eq "hiçbir şey değişmedi" "$before" "$(snap "$r")"
    # Kaynak kurulum sırasında değişmez (kopya üzerinde doğrulanır): kaynak yazılabilir kalır, kopya root'a ait olurdu.
    # Pakette sembolik bağ
    local sym="$T/sembol/GateGlance.app"
    /bin/mkdir -p "$T/sembol"
    ditto "$APP" "$sym"
    ln -s /etc/hosts "$sym/Contents/Resources/bag"
    install "$r" "$sym"
    eq "paket içi sembolik bağ reddedilir" 1 "$RC"
    eq "ve hiçbir şey değişmedi" "$before" "$(snap "$r")"
    # Yanlış kimlik: farklı kimlikle imzalanmış ad-hoc paket
    local wrong="$T/yanlis/GateGlance.app"
    /bin/mkdir -p "$T/yanlis"
    ditto "$APP" "$wrong"
    plutil -replace CFBundleIdentifier -string com.example.baska "$wrong/Contents/Info.plist"
    codesign --force --options runtime --identifier com.smtbcn.gateglance.helper --sign - "$wrong/Contents/Library/HelperTools/gateglance-helper" >/dev/null 2>&1
    codesign --force --options runtime --identifier com.example.baska --sign - "$wrong" >/dev/null 2>&1
    install "$r" "$wrong"
    eq "yanlış uygulama kimliği reddedilir" 1 "$RC"
    has "ileti: kimlik" "$OUT" "kimliği beklenen değil"
    eq "yanlış kimlikte değişiklik yok" "$before" "$(snap "$r")"
}

t_sembolik_bag() {
    section "Sembolik bağ tuzağı"
    local r decoy before
    # Uygulama hedefi sembolik bağ
    r="$(new_root sembol1)"
    decoy="$T/tuzak1"; /bin/mkdir -p "$decoy"; printf 'dokunma' >"$decoy/sentinel"
    ln -s "$decoy" "$r/Applications/GateGlance.app"
    before="$(snap "$r")"
    install "$r" "$APP"
    eq "uygulama hedefi sembolik bağ: reddedilir" 1 "$RC"
    has "ileti" "$OUT" "sembolik bağ"
    eq "tuzak klasörü değişmedi" "dokunma" "$(ls -A "$decoy" | tr '\n' ' ' | sed 's/ $//' | sed 's/^sentinel$/dokunma/')"
    eq "kök değişmedi" "$before" "$(snap "$r")"
    # Araç klasörü sembolik bağ
    r="$(new_root sembol2)"
    decoy="$T/tuzak2"; /bin/mkdir -p "$decoy"
    ln -s "$decoy" "$r$TOOL_L"
    before="$(snap "$r")"
    install "$r" "$APP"
    eq "araç klasörü sembolik bağ: reddedilir" 1 "$RC"
    eq "tuzak boş kaldı" "" "$(ls -A "$decoy")"
    eq "kök değişmedi (2)" "$before" "$(snap "$r")"
    # Destek klasörü bileşeni sembolik bağ ("Library/Application Support" bir bağ)
    r="$(new_root sembol3)"
    decoy="$T/tuzak3"; /bin/mkdir -p "$decoy"
    rmdir "$r/Library/Application Support"
    ln -s "$decoy" "$r/Library/Application Support"
    before="$(snap "$r")"
    install "$r" "$APP"
    eq "destek klasörü üst bileşeni sembolik bağ: reddedilir" 1 "$RC"
    eq "tuzak boş kaldı (3)" "" "$(ls -A "$decoy")"
    eq "kök değişmedi (3)" "$before" "$(snap "$r")"
    # client.json sembolik bağ (destek klasörü gerçek)
    r="$(new_root sembol4)"
    decoy="$T/tuzak4"; /bin/mkdir -p "$decoy"; printf 'dokunma' >"$decoy/hedef"
    /bin/mkdir -p "$r$SUPPORT_L"; chmod 700 "$r$SUPPORT_L"
    ln -s "$decoy/hedef" "$r$SUPPORT_L/client.json"
    before="$(snap "$r")"
    install "$r" "$APP"
    eq "client.json sembolik bağ: reddedilir" 1 "$RC"
    eq "bağın hedefi değişmedi" "dokunma" "$(cat "$decoy/hedef")"
    eq "kök değişmedi (4)" "$before" "$(snap "$r")"
    # plist sembolik bağ
    r="$(new_root sembol5)"
    decoy="$T/tuzak5"; printf 'dokunma' >"$decoy"
    ln -s "$decoy" "$r/Library/LaunchDaemons/$LABEL.plist"
    before="$(snap "$r")"
    install "$r" "$APP"
    eq "plist sembolik bağ: reddedilir" 1 "$RC"
    eq "plist hedefi değişmedi" "dokunma" "$(cat "$decoy")"
    eq "kök değişmedi (5)" "$before" "$(snap "$r")"
    # Kaynak uygulama sembolik bağ
    r="$(new_root sembol6)"
    ln -s "$APP" "$T/uygulama-bag.app"
    before="$(snap "$r")"
    install "$r" "$T/uygulama-bag.app"
    eq "kaynak uygulama sembolik bağ: reddedilir" 1 "$RC"
    eq "kök değişmedi (6)" "$before" "$(snap "$r")"
}

t_geri_alma() {
    section "Yarıda hata ve geri alma"
    local steps="arac uygulama client plist hak servis hak-uyusmaz:shared hak-uyusmaz:timeout hak-uyusmaz:class hak-uyusmaz:group hak-uyusmaz:allow-root"
    local step r before
    # Güncelleme sırasında hata: önceki kurulum aynen geri gelir.
    r="$(new_root geri1)"
    install "$r" "$APP"
    printf 'kasa' >"$r$SUPPORT_L/vault.bin"; chmod 600 "$r$SUPPORT_L/vault.bin"
    before="$(snap "$r")"
    for step in $steps; do
        install "$r" "$APP_NEW" --deneme-hata "$step"
        eq "güncelleme, hata=$step: çıkış kodu" 1 "$RC"
        has "güncelleme, hata=$step: geri alma bildirimi" "$OUT" "Önceki hâle dönüldü"
        eq "güncelleme, hata=$step: önceki hâl birebir" "$before" "$(snap "$r")"
    done
    has "hak uyuşmazlığı iletisi" "$OUT" "uyuşmuyor"
    # İlk kurulum sırasında hata: iskelet dışında hiçbir şey kalmaz.
    for step in arac uygulama client hak servis hak-uyusmaz:shared hak-uyusmaz:timeout; do
        r="$(new_root "geri2-${step//[:-]/_}")"
        before="$(snap "$r")"
        install "$r" "$APP" --deneme-hata "$step"
        eq "ilk kurulum, hata=$step: çıkış kodu" 1 "$RC"
        eq "ilk kurulum, hata=$step: iskelet dışında iz yok" "$before" "$(snap "$r")"
    done
    # Hazırlık klasörü temizlenir.
    eq "hazırlık klasörü kalmadı" "" "$(ls -A "$r" | grep '^\.gateglance-kur' || true)"
    # Geri alma sırasında kasa dosyası da korunur (ilk kurulumda kasa yoksa yaratılmaz).
    eq "kasa yaratılmadı" "" "$(ls -A "$r$SUPPORT_L" 2>/dev/null || true)"
}

t_hak_tanimi() {
    section "Hak tanımı"
    local r right
    r="$(new_root hak)"
    install "$r" "$APP"
    right="$r/.deneme-authdb/$RIGHT.plist"
    has "kur çıktısında hak yazılıyor" "$OUT" "Onay hakkı yazılıyor"
    eq "class" user "$(plutil -extract class raw -o - "$right")"
    eq "group" admin "$(plutil -extract group raw -o - "$right")"
    eq "shared" false "$(plutil -extract shared raw -o - "$right")"
    eq "timeout" 0 "$(plutil -extract timeout raw -o - "$right")"
    eq "allow-root" false "$(plutil -extract allow-root raw -o - "$right")"
    eq "tries makul" 5 "$(plutil -extract tries raw -o - "$right")"
    # Betiğin tanımı gerçek sistemdeki benzer hakla (salt okuma) aynı anahtar adlarını kullanır.
    local model="$T/model.plist" k
    if /usr/bin/security authorizationdb read authenticate-admin-nonshared >"$model" 2>/dev/null; then
        for k in class group shared timeout allow-root authenticate-user session-owner tries; do
            check "anahtar adı sistemde var: $k" plutil -extract "$k" raw -o - "$model"
        done
    else
        echo "  (sistem hakkı okunamadı, anahtar adı karşılaştırması atlandı)"
    fi
}

t_acik_tunel() {
    section "Açık tünel"
    local r pid before tool
    r="$(new_root tunel)"
    install "$r" "$APP"
    eq "ilk kurulum" 0 "$RC"
    tool="$r$TOOL_L/openfortivpn"
    pid="$(start_tunnel "$tool")"
    sleep 0.5
    alive "$pid" || bad "sahte tünel başlamadı"
    "$DECODER" pid "$r$SUPPORT_L/tunnel.pid" "$pid" "$tool"
    chmod 600 "$r$SUPPORT_L/tunnel.pid"
    before="$(snap "$r")"
    install "$r" "$APP_NEW"
    eq "tünel açıkken güncelleme reddedilir" 1 "$RC"
    has "ileti: VPN'i kapatın" "$OUT" "VPN'i kapatın"
    eq "reddedilince hiçbir şey değişmedi" "$before" "$(snap "$r")"
    alive "$pid" && ok "tünel süreci yaşıyor" || bad "tünel süreci öldü"
    uninstall "$r"
    eq "tünel açıkken kaldırma reddedilir" 1 "$RC"
    has "kaldırma iletisi" "$OUT" "VPN'i kapatın"
    eq "kaldırma da hiçbir şey silmedi" "$before" "$(snap "$r")"
    install "$r" "$APP_NEW" --acik-tunelle-guncelle
    eq "--acik-tunelle-guncelle ile güncellenir" 0 "$RC"
    has "uyarı verilir" "$OUT" "tünel açıkken güncelleniyor"
    alive "$pid" && ok "güncelleme sonrası tünel süreci yaşıyor" || bad "güncelleme tüneli öldürdü"
    stop_child "$pid"

    # Eski pid dosyası (süreç yok) engel değildir.
    "$DECODER" pid "$r$SUPPORT_L/tunnel.pid" 99999 "$tool"
    chmod 600 "$r$SUPPORT_L/tunnel.pid"
    install "$r" "$APP_NEWER"
    eq "ölü pid kaydı engel değil" 0 "$RC"

    # pid dosyası başka bir (bizim olmayan) canlı sürece işaret ediyorsa engel değildir.
    "$T/sleeper" & local other=$!
    CHILDREN="$CHILDREN $other"
    "$DECODER" pid "$r$SUPPORT_L/tunnel.pid" "$other" "$tool"
    chmod 600 "$r$SUPPORT_L/tunnel.pid"
    install "$r" "$APP_NEWER"
    eq "başka sürece işaret eden kayıt engel değil (pid yeniden kullanımı)" 0 "$RC"
    alive "$other" && ok "ilgisiz süreç dokunulmadan yaşıyor" || bad "ilgisiz süreç öldü"
    stop_child "$other"

    # pid dosyası yok ama bizim ikilimiz canlı: yine engel.
    pid="$(start_tunnel "$r$TOOL_L/openfortivpn")"
    sleep 0.5
    rm -f "$r$SUPPORT_L/tunnel.pid"
    before="$(snap "$r")"
    install "$r" "$APP_NEWER" --eski-surume-izin
    eq "pid dosyası olmasa da kendi ikilimiz canlıysa durur" 1 "$RC"
    eq "ve değişiklik yok" "$before" "$(snap "$r")"
    stop_child "$pid"

    # Dışarıdan açılmış VPN: yalnız bilgi.
    /bin/mkdir -p "$T/dis"
    cp "$T/sleeper" "$T/dis/openfortivpn"
    "$T/dis/openfortivpn" & local ext=$!
    CHILDREN="$CHILDREN $ext"
    sleep 0.5
    install "$r" "$APP_NEWER"
    eq "dışarıdan açık VPN varken kurulum sürer" 0 "$RC"
    has "dışarıdan açık bilgisi" "$OUT" "GateGlance dışında açılmış openfortivpn"
    has "dış sürecin pid'i yazılır" "$OUT" "pid $ext"
    alive "$ext" && ok "dış süreç dokunulmadan yaşıyor" || bad "dış süreç öldü"
    uninstall "$r" --uygulamayi-sil
    eq "dışarıdan açık VPN varken kaldırma sürer" 0 "$RC"
    has "kaldırma da bilgi verir" "$OUT" "GateGlance dışında açılmış openfortivpn"
    alive "$ext" && ok "dış süreç kaldırmadan sonra da yaşıyor" || bad "dış süreç kaldırmada öldü"
    stop_child "$ext"
}

t_kaldirma() {
    section "Kaldırma"
    local r vault_sha
    r="$(new_root kaldir)"
    install "$r" "$APP"
    printf 'kasa-ornegi' >"$r$SUPPORT_L/vault.bin"; printf 'anahtar-ornegi' >"$r$SUPPORT_L/vault.key"
    chmod 600 "$r$SUPPORT_L/vault.bin" "$r$SUPPORT_L/vault.key"
    printf 'gunluk' >"$r$SUPPORT_L/tunnel.log"; chmod 600 "$r$SUPPORT_L/tunnel.log"
    /bin/mkdir -p "$r$SUPPORT_L/run"; chmod 700 "$r$SUPPORT_L/run"; printf 'ayar' >"$r$SUPPORT_L/run/x.conf"
    vault_sha="$(cat "$r$SUPPORT_L/vault.bin" "$r$SUPPORT_L/vault.key" | /usr/bin/shasum -a 256)"

    # Uygulama sorusu: bayrak ve terminal yoksa uygulama korunur.
    uninstall "$r"
    eq "çıkış kodu" 0 "$RC"
    has "servis durduruldu" "$OUT" "[deneme] launchctl bootout system/$LABEL"
    has "hak silindi" "$OUT" "[deneme] security authorizationdb delete $RIGHT"
    has "uygulama korundu" "$OUT" "Uygulama korundu"
    check "uygulama durur (sorulmadan silinmez)" test -d "$r/Applications/GateGlance.app"
    check "plist silindi" test ! -e "$r/Library/LaunchDaemons/$LABEL.plist"
    check "araç klasörü silindi" test ! -e "$r$TOOL_L"
    check "client.json silindi" test ! -e "$r$SUPPORT_L/client.json"
    check "tunnel.log silindi" test ! -e "$r$SUPPORT_L/tunnel.log"
    check "run klasörü silindi" test ! -e "$r$SUPPORT_L/run"
    check "hak silindi (dosya)" test ! -e "$r/.deneme-authdb/$RIGHT.plist"
    eq "kasa kaldı" "vault.bin vault.key" "$(ls -A "$r$SUPPORT_L" | tr '\n' ' ' | sed 's/ $//')"
    eq "kasa içeriği aynı" "$vault_sha" "$(cat "$r$SUPPORT_L/vault.bin" "$r$SUPPORT_L/vault.key" | /usr/bin/shasum -a 256)"
    eq "destek klasörü izni 700" 700 "$(mode_of "$r$SUPPORT_L")"

    uninstall "$r" --uygulamayi-sil
    eq "ikinci çalıştırma (idempotent) çıkış kodu" 0 "$RC"
    check "uygulama --uygulamayi-sil ile silindi" test ! -e "$r/Applications/GateGlance.app"
    eq "kasa hâlâ yerinde" "$vault_sha" "$(cat "$r$SUPPORT_L/vault.bin" "$r$SUPPORT_L/vault.key" | /usr/bin/shasum -a 256)"
    eq "kasa dışında dosya yok" "./Library/Application Support/GateGlance/vault.bin ./Library/Application Support/GateGlance/vault.key" \
        "$(cd "$r" && /usr/bin/find . \( -type f -o -type l \) | LC_ALL=C /usr/bin/sort | tr '\n' ' ' | sed 's/ $//')"

    # Yeniden kurulum aynı kasayı bulur.
    install "$r" "$APP"
    eq "kasa varken yeniden kurulum" 0 "$RC"
    eq "yeniden kurulumda kasa aynı" "$vault_sha" "$(cat "$r$SUPPORT_L/vault.bin" "$r$SUPPORT_L/vault.key" | /usr/bin/shasum -a 256)"

    # --kasayi-sil
    printf 'gunluk' >"$r$SUPPORT_L/tunnel.log"
    uninstall "$r" --kasayi-sil --uygulamayi-sil
    eq "--kasayi-sil çıkış kodu" 0 "$RC"
    check "destek klasörü tümüyle silindi" test ! -e "$r$SUPPORT_L"
    eq "iskelet dışında iz yok" "$(snap "$(new_root bos)")" "$(snap "$r")"
    has "kasa silindi bildirimi" "$OUT" "Yardımcı ve kasa kaldırıldı"

    # Yanlış paket silinmez.
    local r2
    r2="$(new_root yanlispaket)"
    /bin/mkdir -p "$r2/Applications/GateGlance.app/Contents"
    plutil -create xml1 "$r2/Applications/GateGlance.app/Contents/Info.plist"
    plutil -insert CFBundleIdentifier -string com.example.baska "$r2/Applications/GateGlance.app/Contents/Info.plist"
    uninstall "$r2" --uygulamayi-sil
    eq "başka kimlikli paket silinmez (çıkış kodu 1)" 1 "$RC"
    check "paket yerinde" test -d "$r2/Applications/GateGlance.app"

    # Sembolik bağ tuzağı: uygulama bağı silinmez, hedef korunur.
    local r3 decoy
    r3="$(new_root bagkaldir)"; decoy="$T/tuzak-kaldir"; /bin/mkdir -p "$decoy"; printf 'dokunma' >"$decoy/sentinel"
    ln -s "$decoy" "$r3/Applications/GateGlance.app"
    uninstall "$r3" --uygulamayi-sil
    eq "kaldırmada sembolik bağ reddedilir" 1 "$RC"
    eq "hedef korunur" "dokunma" "$(cat "$decoy/sentinel")"
}

t_bosluklu_yol() {
    section "Boşluklu ve Türkçe karakterli yol"
    local base="$T/boşluklu yol ğüş" r app brew
    /bin/mkdir -p "$base"
    r="$base/kök dizin"
    /bin/mkdir -p "$r/Applications" "$r/Library/LaunchDaemons" "$r/Library/PrivilegedHelperTools" "$r/Library/Application Support"
    app="$base/uygulama klasörü/GateGlance.app"
    /bin/mkdir -p "$base/uygulama klasörü"
    ditto "$APP" "$app"
    brew="$base/brew ağacı"
    build_fake_brew "$brew" "$FORTI_VER"
    OUT="$("$KUR" --deneme-koku "$r" --brew-dizini "$brew" --uygulama "$app" --evet 2>&1 </dev/null)"; RC=$?
    eq "kurulum çıkış kodu" 0 "$RC"
    check_installed_tree "$r" "boşluklu:"
    check_client_json "$r" "$app" "boşluklu:"
    check_plist_and_right "$r" "boşluklu:"
    local pid
    pid="$(start_tunnel "$r$TOOL_L/openfortivpn")"
    sleep 0.5
    "$DECODER" pid "$r$SUPPORT_L/tunnel.pid" "$pid" "$r$TOOL_L/openfortivpn"
    chmod 600 "$r$SUPPORT_L/tunnel.pid"
    OUT="$("$KUR" --deneme-koku "$r" --brew-dizini "$brew" --uygulama "$app" --evet 2>&1 </dev/null)"; RC=$?
    eq "boşluklu yolda açık tünel algılanır" 1 "$RC"
    stop_child "$pid"
    rm -f "$r$SUPPORT_L/tunnel.pid"
    OUT="$("$KALDIR" --deneme-koku "$r" --evet --uygulamayi-sil --kasayi-sil 2>&1 </dev/null)"; RC=$?
    eq "kaldırma çıkış kodu" 0 "$RC"
    eq "boşluklu kökte iz yok" "" "$(cd "$r" && /usr/bin/find . -type f -o -type l | head -n 3)"
}

t_etkilesim() {
    section "Onay ve terminal"
    local r before
    r="$(new_root etkilesim)"
    before="$(snap "$r")"
    OUT="$("$KUR" --deneme-koku "$r" --brew-dizini "$BREW" --uygulama "$APP" 2>&1 </dev/null)"; RC=$?
    eq "terminal yokken --evet'siz kurulum reddedilir" 1 "$RC"
    has "ileti" "$OUT" "etkileşimli terminal"
    eq "hiçbir şey değişmedi" "$before" "$(snap "$r")"
    has "kullanıcıya özet gösterildi" "$OUT" "Yapılacaklar"
}

t_gercek_sistem() {
    section "Gerçek sisteme yazılmadı"
    eq "gerçek yollar ve hak başlangıçtakiyle aynı" "$REAL_BEFORE" "$(real_state)"
}

# --- Çalıştır -----------------------------------------------------------------------------------------------------
echo "Fikstürler hazırlanıyor (sahte brew, uygulama türevleri, çözücü)..."
BREW="$T/brew"
FORTI_VER="1.24.2"
build_fake_brew "$BREW" "$FORTI_VER"
build_apps
build_decoders
build_sleeper

T0=$(date +%s)
if [ -n "${GG_TEST_ONLY:-}" ]; then
    "t_$GG_TEST_ONLY"
else
    for fn in t_betik_sozdizimi t_sabitler t_temiz_kurulum t_guncelleme t_eski_surum t_eksik_forti t_bozuk_imza t_sembolik_bag \
        t_geri_alma t_hak_tanimi t_acik_tunel t_kaldirma t_bosluklu_yol t_etkilesim t_gercek_sistem; do
        "$fn"
    done
fi
printf '\nSüre: %s sn. Geçen: %s, başarısız: %s\n' "$(( $(date +%s) - T0 ))" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]

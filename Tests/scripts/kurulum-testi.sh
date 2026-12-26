#!/bin/bash
# yardimci-kur.sh ve yardimci-kaldir.sh için sudo'suz uçtan uca test. Her şey geçici bir klasörde, `--deneme-koku`
# ile çalışır: gerçek /Library, /Applications, launchd ve authorizationdb'ye dokunulmaz. Gerçek VPN'e dokunulmaz;
# test yalnız kendi başlattığı süreçleri sonlandırır.
#
#   ./Tests/scripts/kurulum-testi.sh
#
# Gerekenler: dist/GateGlance.app (./build.sh ile; GG_TEST_APP ile başka yol verilebilir), clang, swiftc, expect.
# Yalnız bazı bölümler için: GG_TEST_ONLY="<işlev adı sonu> ..." (örn. GG_TEST_ONLY="geri_alma kaldirma").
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
for tool in clang swiftc codesign plutil otool ditto expect; do command -v "$tool" >/dev/null || { echo "Gerekli araç yok: $tool"; exit 2; }; done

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
build_fake_brew() { # <dizin> <sürüm> [iz dosyası: her çalıştırmada uid, argüman, ortam ve klasör izni yazılır]
    local b="$1" ver="$2" trace="${3:-}" w="$T/derleme-$2"
    local trace_flag=()
    [ -z "$trace" ] || trace_flag=(-DTRACE="\"$trace\"")
    /bin/mkdir -p "$w" "$b/Cellar/openssl@3/3.9/lib" "$b/Cellar/openfortivpn/$ver/bin" "$b/opt" "$b/bin" "$b/etc/ca-certificates"
    ln -s "../Cellar/openssl@3/3.9" "$b/opt/openssl@3"
    ln -s "../Cellar/openfortivpn/$ver" "$b/opt/openfortivpn"
    printf 'int fake_crypto_version(void){return 3;}\n' >"$w/crypto.c"
    printf 'int fake_crypto_version(void);\nint fake_ssl_version(void){return fake_crypto_version()+1;}\n' >"$w/ssl.c"
    cat >"$w/forti.c" <<'CSON'
#include <libgen.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
extern char **environ;
int fake_ssl_version(void);
int main(int argc, char **argv) {
#ifdef TRACE
    FILE *f = fopen(TRACE, "a");
    if (f) {
        struct stat a, d; char dir[4096]; int n = 0;
        strncpy(dir, argv[0], sizeof dir - 1); dir[sizeof dir - 1] = 0;
        for (char **e = environ; *e; e++) n++;
        int sa = stat(argv[0], &a), sd = stat(dirname(dir), &d);
        fprintf(f, "uid=%d euid=%d argc=%d arg=%s ortam=%d kip=%o klasor_kip=%o yol=%s\n", (int)getuid(), (int)geteuid(), argc,
                argc > 1 ? argv[1] : "-", n, sa == 0 ? (unsigned)(a.st_mode & 07777) : 0, sd == 0 ? (unsigned)(d.st_mode & 07777) : 0, argv[0]);
        fclose(f);
    }
#endif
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
        && clang -o "$b/Cellar/openfortivpn/$ver/bin/openfortivpn" "$w/forti.c" -DVER="\"$ver\"" ${trace_flag[@]+"${trace_flag[@]}"} "$lib/libssl.3.dylib" "$lib/libcrypto.3.dylib" -headerpad_max_install_names \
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
    HELPER_BIN="$APP/Contents/Library/HelperTools/gateglance-helper"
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
    # Çocuğu hemen çıkar, ebeveyn beklemez: çocuk zombi kalır (ps'te var, lsof yolunu okuyamaz). Çocuğun pid'ini yazar.
    printf '#include <stdio.h>\n#include <unistd.h>\nint main(void){pid_t c=fork();if(c==0)_exit(0);printf("%%d\\n",(int)c);fflush(stdout);sleep(120);return 0;}\n' >"$T/zombi.c"
    clang -o "$T/zombi" "$T/zombi.c" || { echo "zombi derlenemedi"; exit 2; }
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

# Onay sorusunu sahte terminalde (expect) verilen yanıtla geçer: betik etkileşimli terminal ister.
answer_tty() { # <yanıt> komut...
    local answer="$1"
    shift
    OUT="$(/usr/bin/expect -f "$T/yanit.exp" "$answer" "$@" 2>&1 </dev/null)"
    RC=$?
}

line_of() { # <metin> <aranan>: ilk geçtiği satır numarası (yoksa 0)
    local n
    n="$(printf '%s\n' "$1" | grep -nF -- "$2" | head -n 1 | cut -d: -f1)"
    printf '%s' "${n:-0}"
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
wait_gone() { local n=0; while alive "$1" && [ "$n" -lt 40 ]; do sleep 0.05; n=$((n + 1)); done; }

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
    OUT="$("$KUR" --deneme-servis-ciktisi /x 2>&1)"; RC=$?
    eq "--deneme-servis-ciktisi deneme kipi dışında reddedilir" 2 "$RC"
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
    has "HelperPaths certs" "$(cat "$paths")" 'appendingPathComponent("certs")'
    has "openfortivpn ortamında SSL_CERT_DIR" "$(cat "$SRC/GateGlanceHelperCore/ProcessSpawner.swift")" '"SSL_CERT_DIR": paths.certDir'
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
    # Yardımcının hak denetimi çıkış kodları betiğin beklediğiyle aynı
    local check="$SRC/GateGlanceHelperCore/RightCheck.swift"
    has "RightCheck: tanım yok = 3" "$(cat "$check")" "case missing = 3"
    has "RightCheck: uygun değil = 4" "$(cat "$check")" "case unacceptable = 4"
    has "kur: 3 tanım yok" "$kur" '3) die "Kurulan yardımcı onay hakkını bulamadı'
    has "kur: 4 uygun değil" "$kur" '4) die "Onay hakkı kurulan yardımcının kuralından geçmedi'
}

check_installed_tree() { # <kök> <ad öneki>
    local r="$1" n="$2" tool="$1$TOOL_L" support="$1$SUPPORT_L"
    local files
    files="$(cd "$tool" && /usr/bin/find . -mindepth 1 | LC_ALL=C /usr/bin/sort | tr '\n' ' ')"
    eq "$n araç klasörü içeriği" "./cert.pem ./certs ./gateglance-helper ./libcrypto.3.dylib ./libssl.3.dylib ./openfortivpn ./ossl-modules " "$files"
    eq "$n araç klasörü izni" 755 "$(mode_of "$tool")"
    eq "$n openfortivpn izni" 755 "$(mode_of "$tool/openfortivpn")"
    eq "$n gateglance-helper izni" 755 "$(mode_of "$tool/gateglance-helper")"
    eq "$n dylib izni" 755 "$(mode_of "$tool/libssl.3.dylib")"
    eq "$n cert.pem izni" 644 "$(mode_of "$tool/cert.pem")"
    eq "$n ossl-modules izni" 755 "$(mode_of "$tool/ossl-modules")"
    eq "$n ossl-modules boş" "" "$(ls -A "$tool/ossl-modules")"
    eq "$n certs izni" 755 "$(mode_of "$tool/certs")"
    eq "$n certs boş" "" "$(ls -A "$tool/certs")"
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
    eq "$n artık sürüm denetimi klasörü yok" "" "$(ls -A "$r" | grep '^\.gateglance-surum' || true)"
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
    has "hak kurulan yardımcıya denetletildi" "$OUT" "Onay hakkı kurulan yardımcının kuralından geçti"
    has "sürüm kullanıcı olarak okundu" "$OUT" "openfortivpn $FORTI_VER (kullanıcı $(/usr/bin/id -u) olarak çalıştırılarak okundu)"
    has "sahte çıktı yokken servis denetimi atlandığı yazılır" "$OUT" "servis kararlılık denetimi: sahte çıktı verilmedi, atlandı"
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
    has "ileti: hiçbir şey değiştirilmedi" "$OUT" "Hiçbir şey değiştirilmedi"
    has "eski sürüm onaydan sonra yakalanır (özet önce gösterildi)" "$OUT" "Yapılacaklar"
    has "özet yoldan okunan sürümü gösterir" "$OUT" "openfortivpn 1.23.0 (Homebrew yolundan; çalıştırılmadı)"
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
    local steps="arac uygulama client plist hak servis hak-uyusmaz:shared hak-uyusmaz:timeout hak-uyusmaz:class hak-uyusmaz:mechanisms hak-uyusmaz:group hak-uyusmaz:allow-root"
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
    for step in arac uygulama client hak servis hak-uyusmaz:shared hak-uyusmaz:timeout hak-uyusmaz:mechanisms; do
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
    has "ileti nedenini söyler" "$OUT" "yeni yardımcı"
    hasnt "ileti atlatma seçeneği önermez" "$OUT" "--acik-tunelle-guncelle"
    eq "reddedilince hiçbir şey değişmedi" "$before" "$(snap "$r")"
    alive "$pid" && ok "tünel süreci yaşıyor" || bad "tünel süreci öldü"
    uninstall "$r"
    eq "tünel açıkken kaldırma reddedilir" 1 "$RC"
    has "kaldırma iletisi" "$OUT" "VPN'i kapatın"
    eq "kaldırma da hiçbir şey silmedi" "$before" "$(snap "$r")"
    # Eski atlatma seçeneği kaldırıldı: tünel açıkken güncelleme hiçbir yoldan yapılmaz.
    install "$r" "$APP_NEW" --acik-tunelle-guncelle
    eq "--acik-tunelle-guncelle artık bilinmeyen seçenek" 2 "$RC"
    has "bilinmeyen seçenek iletisi" "$OUT" "Bilinmeyen seçenek: --acik-tunelle-guncelle"
    eq "seçenekle de hiçbir şey değişmedi" "$before" "$(snap "$r")"
    alive "$pid" && ok "tünel süreci yine yaşıyor" || bad "tünel süreci öldü"
    hasnt "yardımda seçenek yok" "$("$KUR" --yardim 2>&1)" "acik-tunel"
    stop_child "$pid"
    rm -f "$r$SUPPORT_L/tunnel.pid"

    # Onay beklenirken tünel açılırsa: servis durdurulmadan hemen önce yeniden bakılır, kurulum geri alınır.
    before="$(snap "$r")"
    rm -f "$T/yaris.pid"
    OUT="$(/usr/bin/expect -f "$T/tunel-yanit.exp" "$tool" "$T/yaris.pid" "$KUR" --deneme-koku "$r" --brew-dizini "$BREW" --uygulama "$APP_NEW" 2>&1 </dev/null)"
    RC=$?
    local raced=""
    [ -f "$T/yaris.pid" ] && raced="$(tr -cd '0-9' <"$T/yaris.pid")"
    if [ -n "$raced" ]; then CHILDREN="$CHILDREN $raced"; ok "onay sırasında tünel açıldı (pid $raced)"; else bad "onay sırasında tünel açılamadı" "$OUT"; fi
    eq "onay sırasında açılan tünelde güncelleme durur" 1 "$RC"
    has "ileti: onay beklenirken açıldı" "$OUT" "Onay beklenirken"
    has "ileti: VPN'i kapatın (yarış)" "$OUT" "VPN'i kapatın"
    hasnt "servis durdurulmadı" "$OUT" "launchctl bootout"
    eq "yarışta hiçbir şey değişmedi" "$before" "$(snap "$r")"
    if [ -n "$raced" ]; then
        alive "$raced" && ok "yarıştaki tünel süreci yaşıyor" || bad "yarıştaki tünel süreci öldü"
        kill "$raced" 2>/dev/null
    fi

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

t_kaldirma_tunel() {
    section "Kaldırmada tünel denetimi (onay ve durdurma sırasında)"
    local r tool before raced hook
    r="$(new_root kaldirtunel)"
    install "$r" "$APP"
    eq "kurulum" 0 "$RC"
    tool="$r$TOOL_L/openfortivpn"

    # Onay beklenirken tünel açılırsa: servis durdurulmadan hemen önce yeniden bakılır, hiçbir şey silinmez.
    before="$(snap "$r")"
    rm -f "$T/kaldir-yaris.pid"
    OUT="$(/usr/bin/expect -f "$T/tunel-yanit.exp" "$tool" "$T/kaldir-yaris.pid" "$KALDIR" --deneme-koku "$r" --uygulamayi-koru 2>&1 </dev/null)"
    RC=$?
    raced=""
    [ -f "$T/kaldir-yaris.pid" ] && raced="$(tr -cd '0-9' <"$T/kaldir-yaris.pid")"
    if [ -n "$raced" ]; then CHILDREN="$CHILDREN $raced"; ok "onay sırasında tünel açıldı (pid $raced)"; else bad "onay sırasında tünel açılamadı" "$OUT"; fi
    eq "onay sırasında açılan tünelde kaldırma durur" 1 "$RC"
    has "ileti: onay beklenirken açıldı" "$OUT" "Onay beklenirken"
    has "ileti: VPN'i kapatın (onay yarışı)" "$OUT" "VPN'i kapatın"
    hasnt "servis durdurulmadı" "$OUT" "launchctl bootout"
    eq "onay yarışında hiçbir şey silinmedi" "$before" "$(snap "$r")"
    if [ -n "$raced" ]; then
        alive "$raced" && ok "onay yarışındaki tünel yaşıyor" || bad "onay yarışındaki tünel öldü"
        kill "$raced" 2>/dev/null
        wait_gone "$raced"
    fi

    # Servis durdurulurken tünel açılırsa (kanca bootout'tan sonra açar): servis geri başlatılır, hiçbir şey silinmez.
    # Ayrı kök: önceki bölüm başarısız olup silmiş olsa da bu bölüm kendi başına sınanır.
    r="$(new_root kaldirdurdur)"
    install "$r" "$APP"
    eq "kurulum (durdurma yarışı)" 0 "$RC"
    tool="$r$TOOL_L/openfortivpn"
    hook="$T/durdurma-kancasi.sh"
    printf '#!/bin/sh\n"%s" -c /nonexistent >/dev/null 2>&1 </dev/null &\necho $! >"%s"\nsleep 0.3\n' "$tool" "$T/durdurma.pid" >"$hook"
    chmod 700 "$hook"
    rm -f "$T/durdurma.pid"
    before="$(snap "$r")"
    uninstall "$r" --uygulamayi-koru --deneme-durdurmada "$hook"
    raced=""
    [ -f "$T/durdurma.pid" ] && raced="$(tr -cd '0-9' <"$T/durdurma.pid")"
    if [ -n "$raced" ]; then CHILDREN="$CHILDREN $raced"; ok "durdurma sırasında tünel açıldı (pid $raced)"; else bad "durdurma sırasında tünel açılamadı" "$OUT"; fi
    eq "durdurma sırasında açılan tünelde kaldırma durur" 1 "$RC"
    has "ileti: durdurulurken açıktı" "$OUT" "Servis durdurulurken"
    has "servis geri başlatıldı" "$OUT" "[deneme] launchctl bootstrap system $r/Library/LaunchDaemons/$LABEL.plist"
    hasnt "dosya silinmedi (çıktı)" "$OUT" "silindi:"
    eq "durdurma yarışında hiçbir şey silinmedi" "$before" "$(snap "$r")"
    if [ -n "$raced" ]; then
        alive "$raced" && ok "durdurma yarışındaki tünel yaşıyor" || bad "durdurma yarışındaki tünel öldü"
        kill "$raced" 2>/dev/null
        wait_gone "$raced"
    fi

    # Kanca yalnız deneme kipinde: sudo'suz gerçek çalıştırmada seçenek reddedilir (önce seçenek denetlenir).
    OUT="$("$KALDIR" --deneme-durdurmada "$hook" 2>&1 </dev/null)"; RC=$?
    eq "--deneme-durdurmada denemesiz reddedilir" 2 "$RC"

    # Tünel kapanınca kaldırma sürer.
    uninstall "$r" --uygulamayi-sil
    eq "tünel kapanınca kaldırma sürer" 0 "$RC"
}

t_okunamayan_kayit() {
    section "Kayıttaki süreç yaşıyor ama yolu okunamıyor"
    local r zparent zpid before n=0
    r="$(new_root okunamaz)"
    install "$r" "$APP"
    eq "kurulum" 0 "$RC"
    "$T/zombi" >"$T/zombi.pid" 2>/dev/null &
    zparent=$!
    CHILDREN="$CHILDREN $zparent"
    while [ ! -s "$T/zombi.pid" ] && [ "$n" -lt 50 ]; do sleep 0.05; n=$((n + 1)); done
    zpid="$(tr -cd '0-9' <"$T/zombi.pid")"
    if [ -n "$zpid" ] && /bin/ps -p "$zpid" -o pid= >/dev/null 2>&1; then ok "kayıttaki süreç var (zombi, pid $zpid)"; else bad "zombi süreç hazırlanamadı"; fi
    "$DECODER" pid "$r$SUPPORT_L/tunnel.pid" "$zpid" "$r$TOOL_L/openfortivpn"
    chmod 600 "$r$SUPPORT_L/tunnel.pid"
    before="$(snap "$r")"
    install "$r" "$APP_NEW"
    eq "yolu okunamayan kayıtlı süreçte güncelleme durur" 1 "$RC"
    has "güncelleme iletisi nedeni söyler" "$OUT" "yolu okunamadı"
    eq "güncelleme reddedilince değişiklik yok" "$before" "$(snap "$r")"
    uninstall "$r" --uygulamayi-koru
    eq "yolu okunamayan kayıtlı süreçte kaldırma durur" 1 "$RC"
    has "kaldırma iletisi nedeni söyler" "$OUT" "yolu okunamadı"
    eq "kaldırma reddedilince değişiklik yok" "$before" "$(snap "$r")"
    stop_child "$zparent"
    # Süreç gidince kayıt engel değil.
    uninstall "$r" --uygulamayi-sil
    eq "süreç gidince kaldırma sürer" 0 "$RC"
}

t_hak_denetimi() {
    section "Yardımcının hak denetimi (--hak-denetle)"
    local r r2 right d="$T/hak-denetim" before rc
    r="$(new_root hakdenetim)"
    install "$r" "$APP"
    eq "kurulum" 0 "$RC"
    right="$r/.deneme-authdb/$RIGHT.plist"
    /bin/mkdir -p "$d/bos"
    "$HELPER_BIN" --hak-denetle-dosya "$right"; rc=$?
    eq "betiğin yazdığı tanım yardımcının kuralından geçer" 0 "$rc"

    # security authorizationdb write sonrası authd'nin ekleyeceği alanlarla
    cp "$right" "$d/security.plist"
    plutil -insert identifier -string com.apple.security "$d/security.plist"
    plutil -insert requirement -string 'identifier "com.apple.security" and anchor apple' "$d/security.plist"
    plutil -insert created -float 791103793.08 "$d/security.plist"
    plutil -insert modified -float 791103793.08 "$d/security.plist"
    plutil -insert version -integer 0 "$d/security.plist"
    "$HELPER_BIN" --hak-denetle-dosya "$d/security.plist"; rc=$?
    eq "authd'nin yazar alanlarıyla tanım geçer" 0 "$rc"

    # Betiğin beş alanlık kuralından geçen ama yardımcının reddettiği tanımlar
    cp "$right" "$d/mekanizma.plist"
    plutil -insert mechanisms -json '["builtin:authenticate"]' "$d/mekanizma.plist"
    eq "mekanizmalı tanım betiğin alanlarında aynı" "user admin false 0 false" \
        "$(for k in class group shared timeout allow-root; do plutil -extract "$k" raw -o - "$d/mekanizma.plist"; done | tr '\n' ' ' | sed 's/ $//')"
    "$HELPER_BIN" --hak-denetle-dosya "$d/mekanizma.plist"; rc=$?
    eq "fazladan mechanisms: uygun değil (4)" 4 "$rc"
    cp "$d/security.plist" "$d/veri.plist"
    plutil -replace requirement -data "+t4MAA==" "$d/veri.plist"
    "$HELPER_BIN" --hak-denetle-dosya "$d/veri.plist"; rc=$?
    eq "requirement metin değil: uygun değil (4)" 4 "$rc"
    "$HELPER_BIN" --hak-denetle-dosya "$d/olmayan.plist"; rc=$?
    eq "dosya yok: tanım yok (3)" 3 "$rc"

    # Başka argüman kabul edilmez
    "$HELPER_BIN" --hak-denetle "$right" 2>/dev/null; rc=$?
    eq "--hak-denetle fazladan argümanla reddedilir (64)" 64 "$rc"
    "$HELPER_BIN" --hak-denetle-dosya 2>/dev/null; rc=$?
    eq "--hak-denetle-dosya yolsuz reddedilir (64)" 64 "$rc"
    "$HELPER_BIN" --bilinmeyen 2>/dev/null; rc=$?
    eq "bilinmeyen argüman reddedilir (64)" 64 "$rc"

    # Gerçek veritabanı: root olmadan salt okuma; çıktı yok, klasöre yazmaz
    (cd "$d/bos" && HOME="$d/bos" TMPDIR="$d/bos" "$HELPER_BIN" --hak-denetle >"$d/cikti" 2>&1); rc=$?
    if /usr/bin/security authorizationdb read "$RIGHT" >/dev/null 2>&1; then
        check "gerçek hak var: kod 0 ya da 4" test "$rc" -eq 0 -o "$rc" -eq 4
    else
        eq "gerçek hak yok: root olmadan tanım yok (3)" 3 "$rc"
    fi
    eq "denetim hiçbir şey basmaz" "" "$(cat "$d/cikti")"
    eq "denetim klasöre yazmaz" "" "$(ls -A "$d/bos")"
    if [ "$(/usr/bin/id -u)" -ne 0 ]; then
        OUT="$("$HELPER_BIN" 2>&1)"; rc=$?
        eq "servis kipi root olmadan reddedilir (78)" 78 "$rc"
        has "servis kipi iletisi" "$OUT" "root olarak çalışmalıdır"
    fi

    # Kurulum: betiğin kuralından geçip yardımcınınkinden kalan tanım geri alınır (güncelleme ve ilk kurulum)
    before="$(snap "$r")"
    install "$r" "$APP_NEW" --deneme-hata hak-uyusmaz:mechanisms
    eq "güncelleme: yardımcı reddedince çıkış kodu" 1 "$RC"
    has "güncelleme: yardımcı kuralı iletisi" "$OUT" "kurulan yardımcının kuralından geçmedi"
    hasnt "güncelleme: betik kuralı geçmişti" "$OUT" "uyuşmuyor"
    has "güncelleme: geri alındı" "$OUT" "Önceki hâle dönüldü"
    eq "güncelleme: önceki hâl birebir" "$before" "$(snap "$r")"
    r2="$(new_root hakdenetim-ilk)"
    before="$(snap "$r2")"
    install "$r2" "$APP" --deneme-hata hak-uyusmaz:mechanisms
    eq "ilk kurulum: yardımcı reddedince çıkış kodu" 1 "$RC"
    eq "ilk kurulum: iskelet dışında iz yok" "$before" "$(snap "$r2")"
}

# launchctl print biçiminde sahte çıktı. İç içe bloklarda yanıltıcı "state = running", "pid = 77" ve "job state"
# satırları vardır: yalnız servisin kendi (en dış) değerleri sayılmalı.
svc_out() { # <dosya> <durum> [pid]
    local f="$1" state="$2" pid="${3:-}"
    {
        printf 'system/%s = {\n' "$LABEL"
        printf '\tactive count = 1\n\tpath = /Library/LaunchDaemons/%s.plist\n\ttype = LaunchDaemon\n' "$LABEL"
        printf '\tstate = %s\n\n' "$state"
        printf '\tprogram = %s/gateglance-helper\n' "$TOOL_L"
        printf '\tdefault environment = {\n\t\tPATH => /usr/bin:/bin:/usr/sbin:/sbin\n\t}\n\n'
        printf '\tdomain = system\n\truns = 1\n'
        [ -z "$pid" ] || printf '\tpid = %s\n' "$pid"
        printf '\tlast exit code = (never exited)\n\n'
        printf '\tendpoints = {\n\t\t"%s" = {\n\t\t\tport = 0x1703\n\t\t\tstate = running\n\t\t\tpid = 77\n\t\t}\n\t}\n\n' "$LABEL"
        printf '\tresource coalition = {\n\t\tID = 1\n\t\tstate = active\n\t}\n\n'
        printf '\tjob state = running\n'
        printf '}\n'
    } >"$f"
}

svc_case() { # <ad> <adım: "durum[:pid]"...> -> SVC_DIR
    local name="$1" i=0 step
    shift
    SVC_DIR="$T/servis-$name"
    /bin/mkdir -p "$SVC_DIR"
    for step in "$@"; do
        i=$((i + 1))
        case "$step" in
            *:*) svc_out "$SVC_DIR/$i" "${step%%:*}" "${step#*:}" ;;
            *) svc_out "$SVC_DIR/$i" "$step" ;;
        esac
    done
}

t_servis_kararliligi() {
    section "Servis kararlılığı (sahte launchctl çıktısı)"
    local r before prints
    # Aynı pid çalışmaya devam ediyor
    r="$(new_root servis-iyi)"
    svc_case iyi "running:4242"
    install "$r" "$APP" --deneme-servis-ciktisi "$SVC_DIR"
    eq "aynı pid sürüyor: kurulur" 0 "$RC"
    has "ilk pid yazılır" "$OUT" "Servis çalışıyor (pid 4242)"
    has "launchctl yalnız yazdırıldı" "$OUT" "[deneme] launchctl print system/$LABEL"
    eq "iki kez okundu (ilk görülme + kararlılık)" 2 "$(printf '%s\n' "$OUT" | grep -c "^\[deneme\] launchctl print system/$LABEL$")"
    hasnt "geri alma yok" "$OUT" "Geri alınıyor"

    # Önce başlamamış, sonra çalışıyor ve sürüyor
    r="$(new_root servis-gec)"
    svc_case gec "not running" "spawn scheduled" "running:5000"
    install "$r" "$APP" --deneme-servis-ciktisi "$SVC_DIR"
    eq "geç başlayıp süren servis: kurulur" 0 "$RC"
    has "geç başlayanın pid'i" "$OUT" "Servis çalışıyor (pid 5000)"

    # Başarısız durumlar: her birinde kurulum durur ve geri alınır (ilk kurulumda iz kalmaz)
    local spec name steps
    for spec in "pid-degisti|running:4242,running:4243" "durdu|running:4242,not running" "bekliyor|running:4242,waiting" \
        "hic-calismadi|waiting" "pidsiz|running" "pid-bir|running:1"; do
        name="${spec%%|*}"
        IFS=, read -r -a steps <<<"${spec#*|}"
        svc_case "$name" "${steps[@]}"
        r="$(new_root "servis-$name")"
        before="$(snap "$r")"
        install "$r" "$APP" --deneme-servis-ciktisi "$SVC_DIR"
        eq "$name: çıkış kodu" 1 "$RC"
        has "$name: geri alındı" "$OUT" "Önceki hâle dönüldü"
        has "$name: servis durduruldu" "$OUT" "[deneme] launchctl bootout system/$LABEL"
        eq "$name: iskelet dışında iz yok" "$before" "$(snap "$r")"
        case "$name" in
            pid-degisti) has "$name: ileti eski ve yeni pid'i söyler" "$OUT" "önce pid 4242, şimdi durum running, pid 4243" ;;
            durdu) has "$name: ileti durumu söyler" "$OUT" "önce pid 4242, şimdi durum not running, pid -" ;;
            bekliyor) has "$name: ileti" "$OUT" "ayakta kalmadı" ;;
            *) has "$name: ileti" "$OUT" "çalışır duruma gelmedi"
               prints="$(printf '%s\n' "$OUT" | grep -c "^\[deneme\] launchctl print system/$LABEL$")"
               eq "$name: 15 kez yoklandı" 15 "$prints" ;;
        esac
    done

    # Güncellemede servis ayakta kalmazsa önceki kurulum ve servis geri gelir
    r="$(new_root servis-guncelle)"
    install "$r" "$APP"
    before="$(snap "$r")"
    svc_case guncelle "running:4242" "not running"
    install "$r" "$APP_NEW" --deneme-servis-ciktisi "$SVC_DIR"
    eq "güncelleme: çıkış kodu" 1 "$RC"
    eq "güncelleme: önceki hâl birebir" "$before" "$(snap "$r")"
    eq "güncelleme: eski servis yeniden başlatıldı (bootstrap iki kez)" 2 "$(printf '%s\n' "$OUT" | grep -c '\[deneme\] launchctl bootstrap system')"
}

t_surum_denetimi() {
    section "openfortivpn sürümü: onaydan sonra, kullanıcı olarak"
    local trace="$T/iz-surum.txt" brew="$T/brew-iz" r before line me
    me="$(/usr/bin/id -u)"
    build_fake_brew "$brew" "$FORTI_VER" "$trace"

    # "Hayır": hiçbir kopya çalışmaz, hiçbir şey değişmez
    r="$(new_root surum-hayir)"
    before="$(snap "$r")"
    answer_tty h "$KUR" --deneme-koku "$r" --brew-dizini "$brew" --uygulama "$APP"
    eq "hayır: çıkış kodu" 0 "$RC"
    has "hayır: onay soruldu" "$OUT" "Devam edilsin mi?"
    has "hayır: vazgeçildi" "$OUT" "Vazgeçildi"
    has "özet SHA-256'yı onaydan önce gösterir" "$OUT" "SHA-256"
    has "özet sürümü yoldan, çalıştırmadan gösterir" "$OUT" "openfortivpn $FORTI_VER (Homebrew yolundan; çalıştırılmadı)"
    check "hayır: openfortivpn hiç çalışmadı (iz yok)" test ! -e "$trace"
    eq "hayır: hiçbir şey değişmedi" "$before" "$(snap "$r")"
    eq "hayır: geçici klasör kalmadı" "" "$(ls -A "$r" | grep '^\.gateglance-' || true)"

    # "Evet": kurulum boyunca tek çalıştırma; kullanıcı olarak, yalnız --version, temiz ortam, 0755 ayrı klasör
    r="$(new_root surum-evet)"
    answer_tty e "$KUR" --deneme-koku "$r" --brew-dizini "$brew" --uygulama "$APP"
    eq "evet: çıkış kodu" 0 "$RC"
    eq "evet: kurulum boyunca tek çalıştırma" 1 "$(wc -l <"$trace" | tr -d ' ')"
    line="$(cat "$trace")"
    has "evet: kullanıcı olarak (root değil)" "$line" "uid=$me euid=$me "
    has "evet: yalnız --version" "$line" "argc=2 arg=--version "
    has "evet: temiz ortam (PATH, LANG, OPENSSL_CONF)" "$line" "ortam=3 "
    has "evet: kopya 0755" "$line" " kip=755 "
    has "evet: klasör 0755" "$line" "klasor_kip=755 "
    has "evet: ayrı sürüm klasöründen" "$line" "/.gateglance-surum."
    hasnt "evet: hazırlık klasöründen değil" "$line" "/.gateglance-kur."
    has "evet: yetki düşürme komutu yazdırıldı" "$OUT" "[deneme] sudo -n -u #$me -- env -i PATH=/usr/bin:/bin LANG=C OPENSSL_CONF=/dev/null"
    local ask run apply
    ask="$(line_of "$OUT" "Devam edilsin mi?")"; run="$(line_of "$OUT" "openfortivpn sürümü denetleniyor")"; apply="$(line_of "$OUT" "Araçlar yerleştiriliyor")"
    check "sıra: onay < sürüm denetimi < ilk değişiklik ($ask < $run < $apply)" test "$ask" -gt 0 -a "$ask" -lt "$run" -a "$run" -lt "$apply"
    eq "evet: sürüm klasörü kalmadı" "" "$(ls -A "$r" | grep '^\.gateglance-surum' || true)"

    # Sürüm yoldan okunamıyorsa (Cellar dışı) özet yalnız SHA-256 gösterir; denetim yine onaydan sonra yapılır
    rm -f "$brew/bin/openfortivpn" "$trace"
    cp "$brew/Cellar/openfortivpn/$FORTI_VER/bin/openfortivpn" "$brew/bin/openfortivpn"
    r="$(new_root surum-yolsuz)"
    OUT="$("$KUR" --deneme-koku "$r" --brew-dizini "$brew" --uygulama "$APP" --evet 2>&1 </dev/null)"; RC=$?
    eq "Cellar dışı: çıkış kodu" 0 "$RC"
    has "Cellar dışı: özet sürümü bilmediğini söyler" "$OUT" "openfortivpn (sürüm yoldan okunamadı)  SHA-256"
    hasnt "Cellar dışı: yoldan sürüm yazılmaz" "$OUT" "Homebrew yolundan"
    has "Cellar dışı: sürüm onaydan sonra okunur" "$OUT" "openfortivpn $FORTI_VER (kullanıcı $me olarak çalıştırılarak okundu)"
    eq "Cellar dışı: tek çalıştırma" 1 "$(wc -l <"$trace" | tr -d ' ')"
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
cat >"$T/yanit.exp" <<'EXPSON'
set timeout 180
set answer [lindex $argv 0]
set cmd [lrange $argv 1 end]
spawn -noecho {*}$cmd
expect {
    "Devam edilsin mi?" { send -- "$answer
"; exp_continue }
    timeout { puts "expect: zaman aşımı"; exit 99 }
    eof
}
lassign [wait] pid spawnid os_error value
exit $value
EXPSON
# Onay sorusu gelince kurulan openfortivpn kopyasını (sahte) başlatır, pid'ini dosyaya yazar (test o pid'i durdurur),
# sonra "e" yanıtını verir.
cat >"$T/tunel-yanit.exp" <<'EXPSON'
set timeout 180
set tool [lindex $argv 0]
set pidfile [lindex $argv 1]
set cmd [lrange $argv 2 end]
spawn -noecho {*}$cmd
expect {
    "Devam edilsin mi?" {
        set tpid [exec $tool -c /nonexistent >/dev/null 2>/dev/null </dev/null &]
        set f [open $pidfile w]
        puts $f $tpid
        close $f
        after 300
        send -- "e
"
        exp_continue
    }
    timeout { puts "expect: zaman aşımı"; exit 99 }
    eof
}
lassign [wait] pid spawnid os_error value
exit $value
EXPSON

T0=$(date +%s)
if [ -n "${GG_TEST_ONLY:-}" ]; then
    for fn in $GG_TEST_ONLY; do "t_$fn"; done
else
    for fn in t_betik_sozdizimi t_sabitler t_temiz_kurulum t_guncelleme t_eski_surum t_eksik_forti t_bozuk_imza t_sembolik_bag \
        t_geri_alma t_hak_tanimi t_hak_denetimi t_servis_kararliligi t_surum_denetimi t_acik_tunel t_kaldirma_tunel \
        t_okunamayan_kayit t_kaldirma t_bosluklu_yol \
        t_etkilesim t_gercek_sistem; do
        "$fn"
    done
fi
printf '\nSüre: %s sn. Geçen: %s, başarısız: %s\n' "$(( $(date +%s) - T0 ))" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]

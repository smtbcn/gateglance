#!/bin/bash
# GateGlance yardımcısını kurar ya da günceller (sudo ile çalıştırılır). Yeniden çalıştırmak güncellemedir.
#
#   sudo ./scripts/yardimci-kur.sh
#
# Yaptıkları:
#   1. dist/GateGlance.app paketini root'a ait geçici klasöre kopyalar, imzasını orada doğrular ve /Applications
#      altına yerleştirir (sahibi sudo'yu çağıran kullanıcı).
#   2. openfortivpn ve OpenSSL kütüphanelerini Homebrew'dan root'a ait klasöre kopyalar, kütüphane yollarını
#      kopyaya çevirir, ad-hoc imzalar. Onaydan önce hiçbir kopya çalıştırılmaz; sürüm onaydan sonra, hiçbir şey
#      değişmeden önce, kopya sudo'yu çağıran kullanıcı olarak (root değil) çalıştırılarak denetlenir.
#   3. client.json (hangi uygulama yardımcıyı çağırabilir), LaunchDaemon tanımı ve onay hakkını yazar. Hakkı geri
#      okur ve kurulan yardımcıya denetletir (gateglance-helper --hak-denetle). Servisi başlatır ve aynı pid'in
#      birkaç saniye sonra hâlâ çalıştığını görür.
# Hiçbir VPN açmaz. Kasaya (vault.bin, vault.key) dokunmaz. Hata olursa yaptıklarını geri alır.
#
# Seçenekler:
#   --evet                     Onay sorusunu atlar.
#   --uygulama <yol>           Kurulacak GateGlance.app (varsayılan: <depo>/dist/GateGlance.app).
#   --eski-surume-izin         Kayıtlı derleme numarasından düşük bir uygulamanın kurulmasına izin verir.
#   --deneme-koku <dizin>      sudo'suz deneme: her şeyi o dizinin altına kurar; launchctl, authorizationdb ve
#                              chown adımlarını yalnız yazdırır. root olarak çalıştırılırsa reddedilir.
#   --brew-dizini <dizin>      (yalnız --deneme-koku ile) Homebrew önekini değiştirir.
#   --deneme-hata <adım>       (yalnız --deneme-koku ile) Belirtilen adımdan sonra hata üretir (geri alma denemesi).
#                              Adımlar: arac, uygulama, client, plist, hak, servis,
#                              hak-uyusmaz:<shared|timeout|class|group|allow-root|mechanisms>.
#   --deneme-servis-ciktisi <dizin>
#                              (yalnız --deneme-koku ile) Servis denetimi launchctl yerine bu dizindeki 1, 2, 3...
#                              dosyalarını `launchctl print` çıktısı olarak sırayla okur (sonuncusu tekrarlanır).
#                              Verilmezse deneme kipinde servis denetimi atlanır.
set -euo pipefail

export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C
umask 022

# --- Araçlar (mutlak yol) -----------------------------------------------------------------------------------------
readonly AWK=/usr/bin/awk CHMOD=/bin/chmod CHOWN=/usr/sbin/chown CODESIGN=/usr/bin/codesign CP=/bin/cp
readonly DITTO=/usr/bin/ditto ENV=/usr/bin/env FIND=/usr/bin/find GREP=/usr/bin/grep ID=/usr/bin/id
readonly INSTALL_NAME_TOOL=/usr/bin/install_name_tool LAUNCHCTL=/bin/launchctl LSOF=/usr/sbin/lsof
readonly MKDIR=/bin/mkdir MKTEMP=/usr/bin/mktemp MV=/bin/mv OTOOL=/usr/bin/otool PLUTIL=/usr/bin/plutil
readonly PS=/bin/ps REALPATH=/bin/realpath RM=/bin/rm RMDIR=/bin/rmdir SECURITY=/usr/bin/security SED=/usr/bin/sed
readonly SHASUM=/usr/bin/shasum SLEEP=/bin/sleep SORT=/usr/bin/sort SUDO=/usr/bin/sudo

# --- Sabitler (Sources/GateGlanceCore/Helper/HelperProtocol.swift ile aynı olmalı; test denetler) -----------------
readonly LABEL="com.smtbcn.gateglance.helper"
readonly REGISTRATION_NAME="com.smtbcn.gateglance.helper.tanit"
readonly RIGHT="com.smtbcn.gateglance.hassas"
readonly APP_ID="com.smtbcn.gateglance"
readonly HELPER_ID="com.smtbcn.gateglance.helper"
readonly TOOL_DIR_L="/Library/PrivilegedHelperTools/GateGlance"
readonly SUPPORT_DIR_L="/Library/Application Support/GateGlance"
readonly PLIST_L="/Library/LaunchDaemons/$LABEL.plist"
readonly APP_L="/Applications/GateGlance.app"
readonly MIN_FORTI="1.24.0"
readonly RIGHT_TRIES=5
readonly SERVICE_START_TRIES=15   # servis bu kadar yoklamada çalışır duruma gelmeli
readonly SERVICE_SETTLE_L=3       # ilk görülen pid'in bu kadar saniye sonra hâlâ çalışması beklenir

# --- Durum --------------------------------------------------------------------------------------------------------
ROOT=""                 # üretimde boş; denemede sahte kök
DENEME=0
ASSUME_YES=0
OLD_BUILD_OK=0
APP_SRC=""
BREW_DIR_ARG=""
FAIL_AT=""
FAKE_SERVICE_DIR=""     # denemede launchctl print yerine okunacak sahte çıktılar
FILE_UID=0              # dosya sahibi: üretimde root, denemede çalıştıran kullanıcı
FILE_GID=0
USER_UID=""
USER_GID=""
STAGE=""
VDIR=""                 # sürüm denetimi için kullanıcının çalıştırabildiği ayrı kopya
APPLY_STARTED=0
DONE=0
OWN_TUNNELS=""          # "pid" satırları
EXT_TUNNELS=""          # "pid yol" satırları
EXT_UNKNOWN=0

# Geri alma kayıtları
J_SERVICE_WAS_LOADED=0 J_BOOTED_OUT=0 J_BOOTSTRAPPED=0
J_TOOL_OLD=0 J_TOOL_NEW=0 J_APP_OLD=0 J_APP_NEW=0
J_CLIENT_OLD=0 J_CLIENT_NEW=0 J_PLIST_OLD=0 J_PLIST_NEW=0
J_RIGHT_OLD=0 J_RIGHT_NEW=0 J_SUPPORT_NEW=0
ROLLBACK_PROBLEMS=0

say() { printf '%s\n' "$*"; }
note() { printf '%s\n' "$*" >&2; }
die() { printf 'Hata: %s\n' "$*" >&2; exit 1; }
usage_die() { printf 'Hata: %s\n(Seçenekler için: yardimci-kur.sh --yardim)\n' "$*" >&2; exit 2; }
plan() { say "[deneme] $*"; }

usage() { "$SED" -n '2,/^set -euo/p' "$0" | "$SED" '$d; s/^# \{0,1\}//'; }

# --- Bağımsız değişkenler -----------------------------------------------------------------------------------------
while [ $# -gt 0 ]; do
    case "$1" in
        --evet) ASSUME_YES=1 ;;
        --eski-surume-izin) OLD_BUILD_OK=1 ;;
        --uygulama) [ $# -ge 2 ] || usage_die "--uygulama bir yol ister."; APP_SRC="$2"; shift ;;
        --deneme-koku) [ $# -ge 2 ] || usage_die "--deneme-koku bir dizin ister."; ROOT="$2"; DENEME=1; shift ;;
        --brew-dizini) [ $# -ge 2 ] || usage_die "--brew-dizini bir dizin ister."; BREW_DIR_ARG="$2"; shift ;;
        --deneme-hata) [ $# -ge 2 ] || usage_die "--deneme-hata bir adım ister."; FAIL_AT="$2"; shift ;;
        --deneme-servis-ciktisi) [ $# -ge 2 ] || usage_die "--deneme-servis-ciktisi bir dizin ister."; FAKE_SERVICE_DIR="$2"; shift ;;
        --yardim|-h|--help) usage; exit 0 ;;
        *) usage_die "Bilinmeyen seçenek: $1" ;;
    esac
    shift
done
case "$FAIL_AT" in ''|arac|uygulama|client|plist|hak|servis|hak-uyusmaz:shared|hak-uyusmaz:timeout|hak-uyusmaz:class|hak-uyusmaz:group|hak-uyusmaz:allow-root|hak-uyusmaz:mechanisms) ;; *) usage_die "Bilinmeyen --deneme-hata adımı: $FAIL_AT" ;; esac
if [ "$DENEME" -eq 0 ]; then
    [ -z "$BREW_DIR_ARG" ] || usage_die "--brew-dizini yalnız --deneme-koku ile kullanılabilir."
    [ -z "$FAIL_AT" ] || usage_die "--deneme-hata yalnız --deneme-koku ile kullanılabilir."
    [ -z "$FAKE_SERVICE_DIR" ] || usage_die "--deneme-servis-ciktisi yalnız --deneme-koku ile kullanılabilir."
fi
if [ -n "$FAKE_SERVICE_DIR" ]; then
    [ -d "$FAKE_SERVICE_DIR" ] && [ ! -L "$FAKE_SERVICE_DIR" ] || usage_die "--deneme-servis-ciktisi bir dizin olmalı: $FAKE_SERVICE_DIR"
fi
# Üretimde yoklama 1 sn aralıkla, kararlılık 3 sn sonra; sahte çıktıyla beklemek bir şey denemediği için kısa tutulur.
SERVICE_POLL=1
SERVICE_SETTLE="$SERVICE_SETTLE_L"
if [ -n "$FAKE_SERVICE_DIR" ]; then SERVICE_POLL=0.05; SERVICE_SETTLE=0.2; fi

# --- Kullanıcı ve kip ---------------------------------------------------------------------------------------------
if [ "$DENEME" -eq 1 ]; then
    [ "$("$ID" -u)" -ne 0 ] || die "--deneme-koku root olarak çalıştırılamaz (sudo kullanmayın)."
    [ -d "$ROOT" ] && [ ! -L "$ROOT" ] || die "Deneme kökü bir dizin olmalı (sembolik bağ olamaz): $ROOT"
    ROOT="$(cd "$ROOT" && pwd -P)"
    FILE_UID="$("$ID" -u)"
    FILE_GID="$("$ID" -g)"
    USER_UID="$FILE_UID"
    USER_GID="$FILE_GID"
    say "Deneme kipi: kök = $ROOT (launchctl, authorizationdb ve chown yalnız yazdırılır)."
else
    [ "$("$ID" -u)" -eq 0 ] || die "Bu betik sudo ile çalıştırılmalı: sudo $0"
    USER_UID="${SUDO_UID:-}"
    case "$USER_UID" in ''|*[!0-9]*) die "SUDO_UID yok ya da sayı değil: betiği oturumunuzdan sudo ile çalıştırın." ;; esac
    [ "$USER_UID" -ne 0 ] || die "SUDO_UID 0 (root). Betiği normal kullanıcı hesabınızdan sudo ile çalıştırın; uygulama o kullanıcıya ait olacak."
    USER_NAME="$("$ID" -nu "$USER_UID" 2>/dev/null)" || die "SUDO_UID=$USER_UID için kullanıcı bulunamadı."
    USER_GID="$("$ID" -g "$USER_UID")"
    "$ID" -Gn "$USER_NAME" | "$GREP" -qw admin || note "Uyarı: $USER_NAME yönetici grubunda değil; hassas işlemlerin sistem onayı verilemeyebilir."
fi

TOOL_DIR="$ROOT$TOOL_DIR_L"
SUPPORT_DIR="$ROOT$SUPPORT_DIR_L"
PLIST="$ROOT$PLIST_L"
APP_DEST="$ROOT$APP_L"
CLIENT_JSON="$SUPPORT_DIR/client.json"
PID_FILE="$SUPPORT_DIR/tunnel.pid"
AUTHDB_SIM="$ROOT/.deneme-authdb"

# --- Yardımcı işlevler --------------------------------------------------------------------------------------------
# Sistem komutları denemede yalnız yazdırılır.
set_owner() { # [-R] <sahip:grup> yol...
    if [ "$DENEME" -eq 1 ]; then plan "chown $*"; else "$CHOWN" "$@"; fi
}

lc() { # launchctl
    if [ "$DENEME" -eq 1 ]; then plan "launchctl $*"; return 0; fi
    "$LAUNCHCTL" "$@"
}

service_loaded() {
    if [ "$DENEME" -eq 1 ]; then [ -f "$PLIST" ]; return; fi
    "$LAUNCHCTL" print "system/$LABEL" >/dev/null 2>&1
}

# bootout hemen dönebilir; servis listeden çıkmadan bootstrap hata verir.
wait_unloaded() {
    local n=0
    [ "$DENEME" -eq 0 ] || return 0
    while service_loaded; do
        n=$((n + 1))
        [ "$n" -lt 30 ] || return 1
        "$SLEEP" 0.5
    done
}

# `launchctl print system/<etiket>` çıktısından servisin kendi (en dış bloktaki) `state` ve `pid` değerini çıkarır.
# İç içe bloklardaki satırlar (ör. coalition içindeki "state = active") ve "job state" sayılmaz.
# Çıktı: "<pid> <durum>"; bulunamayan "-". Girdi stdin'den okunur; launchctl'i bu işlev çağırmaz.
parse_service_status() {
    "$AWK" '
        /\{[[:space:]]*$/ { depth++; next }
        /^[[:space:]]*\}[[:space:]]*$/ { depth--; next }
        depth == 1 && /^[[:space:]]*state = / { s = $0; sub(/^[[:space:]]*state = /, "", s); sub(/[[:space:]]+$/, "", s) }
        depth == 1 && /^[[:space:]]*pid = [0-9]+[[:space:]]*$/ { p = $0; gsub(/[^0-9]/, "", p) }
        END { printf "%s %s\n", (p == "" ? "-" : p), (s == "" ? "-" : s) }'
}

SVC_PID="-"
SVC_STATE="-"
SVC_READS=0
FAKE_SERVICE_LAST=""
# Servisin durumunu okur, SVC_PID ve SVC_STATE'e yazar (alt kabukta çağrılmamalı: sayaç tutar).
read_service_status() {
    local out parsed
    SVC_READS=$((SVC_READS + 1))
    if [ "$DENEME" -eq 1 ]; then
        plan "launchctl print system/$LABEL"
        if [ -f "$FAKE_SERVICE_DIR/$SVC_READS" ]; then FAKE_SERVICE_LAST="$FAKE_SERVICE_DIR/$SVC_READS"; fi
        out=""
        if [ -n "$FAKE_SERVICE_LAST" ]; then out="$(cat "$FAKE_SERVICE_LAST")"; fi
    else
        out="$("$LAUNCHCTL" print "system/$LABEL" 2>/dev/null || true)"
    fi
    parsed="$(printf '%s\n' "$out" | parse_service_status)"
    SVC_PID="${parsed%% *}"
    SVC_STATE="${parsed#* }"
    case "$SVC_PID" in ''|*[!0-9]*) SVC_PID="-" ;; esac
}

service_is_running() {
    [ "$SVC_STATE" = "running" ] && [ "$SVC_PID" != "-" ] && [ "$SVC_PID" -gt 1 ]
}

# "state = running" ilk görüldüğünde başarı sayılmaz: çöküp yeniden başlayan (KeepAlive) servis de bir an çalışır
# görünür. İlk pid alınır, SERVICE_SETTLE sn sonra aynı pid'in hâlâ çalıştığı görülmelidir.
wait_service_stable() {
    local tries=0 first
    while :; do
        read_service_status
        if service_is_running; then break; fi
        tries=$((tries + 1))
        [ "$tries" -lt "$SERVICE_START_TRIES" ] || die "Yardımcı servisi $SERVICE_START_TRIES yoklamada çalışır duruma gelmedi (durum: $SVC_STATE). Ayrıntı: sudo launchctl print system/$LABEL"
        "$SLEEP" "$SERVICE_POLL"
    done
    first="$SVC_PID"
    say "Servis çalışıyor (pid $first); $SERVICE_SETTLE sn sonra yeniden bakılıyor..."
    "$SLEEP" "$SERVICE_SETTLE"
    read_service_status
    if ! service_is_running || [ "$SVC_PID" != "$first" ]; then
        die "Yardımcı servisi ayakta kalmadı: önce pid $first, şimdi durum $SVC_STATE, pid $SVC_PID (çöküp yeniden başlıyor olabilir). Ayrıntı: sudo launchctl print system/$LABEL"
    fi
}

right_read() { # <hedef dosya>; hak yoksa 1
    if [ "$DENEME" -eq 1 ]; then
        [ -f "$AUTHDB_SIM/$RIGHT.plist" ] || return 1
        "$CP" "$AUTHDB_SIM/$RIGHT.plist" "$1"
        return 0
    fi
    "$SECURITY" authorizationdb read "$RIGHT" >"$1" 2>/dev/null
}

right_write() { # <plist dosyası>
    if [ "$DENEME" -eq 1 ]; then
        plan "security authorizationdb write $RIGHT < $1"
        "$MKDIR" -p "$AUTHDB_SIM"
        "$CP" "$1" "$AUTHDB_SIM/$RIGHT.plist"
        return 0
    fi
    "$SECURITY" authorizationdb write "$RIGHT" <"$1" >/dev/null 2>&1
}

right_delete() {
    if [ "$DENEME" -eq 1 ]; then
        plan "security authorizationdb delete $RIGHT"
        "$RM" -f "$AUTHDB_SIM/$RIGHT.plist"
        "$RMDIR" "$AUTHDB_SIM" 2>/dev/null || true
        return 0
    fi
    "$SECURITY" authorizationdb delete "$RIGHT" >/dev/null 2>&1
}

# Hak tanımının beklenen değerlerle birebir uyuştuğunu denetler (yardımcı da aynısını denetler).
right_matches() { # <plist dosyası>
    local f="$1" v
    "$PLUTIL" -lint "$f" >/dev/null 2>&1 || return 1
    v="$("$PLUTIL" -extract class raw -o - "$f" 2>/dev/null)" && [ "$v" = "user" ] || return 1
    v="$("$PLUTIL" -extract group raw -o - "$f" 2>/dev/null)" && [ "$v" = "admin" ] || return 1
    v="$("$PLUTIL" -extract shared raw -o - "$f" 2>/dev/null)" && [ "$v" = "false" ] || return 1
    v="$("$PLUTIL" -extract timeout raw -o - "$f" 2>/dev/null)" && [ "$v" = "0" ] || return 1
    v="$("$PLUTIL" -extract allow-root raw -o - "$f" 2>/dev/null)" && [ "$v" = "false" ] || return 1
    return 0
}

# Kurulan yardımcı ikilisine onay hakkını denetletir. Betiğin right_matches denetimi yalnız beş alana bakar; yardımcının
# kuralı daha sıkıdır (bilinmeyen anahtar, yanlış tip). Yardımcının reddettiği hakla hassas işlemler hiç çalışmazdı.
# Kodlar (Sources/GateGlanceHelperCore/RightCheck.swift): 0 uygun, 3 tanım yok, 4 uygun değil.
helper_right_check() {
    local rc=0 helper="$TOOL_DIR/gateglance-helper" mode="--hak-denetle"
    if [ "$DENEME" -eq 1 ]; then
        mode="--hak-denetle-dosya"
        run_timeout 15 "$STAGE/hak-denetim.out" "$ENV" -i PATH=/usr/bin:/bin LANG=C "$helper" --hak-denetle-dosya "$AUTHDB_SIM/$RIGHT.plist" || rc=$?
    else
        run_timeout 15 "$STAGE/hak-denetim.out" "$ENV" -i PATH=/usr/bin:/bin LANG=C "$helper" --hak-denetle || rc=$?
    fi
    case "$rc" in
        0) say "Onay hakkı kurulan yardımcının kuralından geçti (gateglance-helper $mode: 0)." ;;
        3) die "Kurulan yardımcı onay hakkını bulamadı ($RIGHT; gateglance-helper $mode: 3)." ;;
        4) die "Onay hakkı kurulan yardımcının kuralından geçmedi ($RIGHT; gateglance-helper $mode: 4). Tanımda yardımcının kabul etmediği bir anahtar ya da değer var; yardımcı bu hakla hassas işlemleri reddederdi. Ayrıntı: security authorizationdb read $RIGHT" ;;
        124) die "Kurulan yardımcının hak denetimi 15 sn içinde bitmedi." ;;
        *) die "Kurulan yardımcının hak denetimi beklenmeyen kodla bitti ($rc)." ;;
    esac
}

# run_timeout'un arka plan alt kabuğunda çalışır: komutu SUDO_UID kullanıcısı olarak, / klasöründe ve dosya boyutu
# sınırıyla başlatır. Denemede betik zaten o kullanıcıdır, komut doğrudan çalışır.
as_user() { # komut...
    cd / || exit 1
    ulimit -f 128 || exit 1
    if [ "$DENEME" -eq 1 ]; then exec "$@"; fi
    exec "$SUDO" -n -u "#$USER_UID" -- "$@"
}

inject() { # deneme hata noktası
    if [ -n "$FAIL_AT" ] && [ "$FAIL_AT" = "$1" ]; then die "deneme hatası: $1"; fi
    return 0
}

# Bir yolun (ROOT'tan sonraki) hiçbir bileşeni sembolik bağ olamaz.
assert_no_symlinks() { # <mutlak yol ROOT ile başlar>
    local rel="${1#"$ROOT"}" cur="$ROOT" part rest
    rest="$rel"
    while [ -n "$rest" ]; do
        rest="${rest#/}"
        [ -n "$rest" ] || break
        part="${rest%%/*}"
        if [ "$part" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
        cur="$cur/$part"
        if [ -L "$cur" ]; then die "Beklenmeyen sembolik bağ: $cur (kurulum durduruldu, hiçbir şey değiştirilmedi)."; fi
    done
}

path_exists() { [ -e "$1" ] || [ -L "$1" ]; }

resolve() { "$REALPATH" "$1" 2>/dev/null || printf '%s' "$1"; }

sha256() { "$SHASUM" -a 256 "$1" | "$AWK" '{print $1}'; }

# Süre sınırlı çalıştırma: run_timeout <sn> <çıktı dosyası> komut...
run_timeout() {
    local limit="$1" out="$2" pid waited=0
    shift 2
    "$@" >"$out" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$waited" -ge $((limit * 10)) ]; then
            kill "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
            return 124
        fi
        "$SLEEP" 0.1
        waited=$((waited + 1))
    done
    wait "$pid"
}

codesign_field() { # <yol> <alan>: Identifier, TeamIdentifier, CDHash
    { "$CODESIGN" -d --verbose=4 "$1" 2>&1 | "$SED" -n "s/^$2=//p" | head -n 1; } || true
}

count_certs() { local n; n="$("$GREP" -c 'BEGIN CERTIFICATE' "$1" 2>/dev/null)" || n=0; printf '%s' "$n"; }

# --- Tünel denetimi -----------------------------------------------------------------------------------------------
proc_path() { # pid -> çalıştırılan ikilinin yolu (okunamazsa boş). lsof ASCII dışı baytları \xHH yazar; çözülür.
    local out
    out="$({ "$LSOF" -a -p "$1" -d txt -Fn 2>/dev/null | "$AWK" '/^n\//{print substr($0,2); exit}'; } || true)"
    case "$out" in *'\x'*) out="$(printf '%b' "$out")" ;; esac
    printf '%s' "$out"
}

detect_tunnels() {
    local ours pid_from_file line pid comm path
    OWN_TUNNELS=""
    EXT_TUNNELS=""
    EXT_UNKNOWN=0
    ours="$(resolve "$TOOL_DIR/openfortivpn")"

    if [ -f "$PID_FILE" ] && [ ! -L "$PID_FILE" ]; then
        pid_from_file="$("$PLUTIL" -extract identity.pid raw -o - "$PID_FILE" 2>/dev/null || true)"
        case "$pid_from_file" in
            ''|*[!0-9]*) ;;
            *)
                if [ "$pid_from_file" -gt 1 ]; then
                    path="$(proc_path "$pid_from_file")"
                    if [ -n "$path" ]; then
                        if [ "$(resolve "$path")" = "$ours" ]; then OWN_TUNNELS="$pid_from_file"; fi
                    elif "$PS" -p "$pid_from_file" -o pid= >/dev/null 2>&1; then
                        # Kayıttaki süreç yaşıyor ama yolu okunamadı: yardımcının tüneli olabilir, dış sayılmaz.
                        note "Kayıtlı tünel süreci (pid $pid_from_file) çalışıyor ama yolu okunamadı; yardımcının tüneli sayılıyor."
                        OWN_TUNNELS="$pid_from_file"
                    fi
                fi
                ;;
        esac
    fi

    while IFS= read -r line; do
        line="${line#"${line%%[![:space:]]*}"}"
        pid="${line%% *}"
        comm="${line#* }"
        case "$pid" in ''|*[!0-9]*) continue ;; esac
        [ "${comm##*/}" = "openfortivpn" ] || continue
        path="$(proc_path "$pid")"
        if [ -z "$path" ]; then
            EXT_UNKNOWN=$((EXT_UNKNOWN + 1))
        elif [ "$(resolve "$path")" = "$ours" ]; then
            case " $OWN_TUNNELS " in *" $pid "*) ;; *) OWN_TUNNELS="${OWN_TUNNELS:+$OWN_TUNNELS }$pid" ;; esac
        else
            EXT_TUNNELS="${EXT_TUNNELS:+$EXT_TUNNELS
}$pid $path"
        fi
    done < <("$PS" -axo pid=,comm= 2>/dev/null)
}

# --- Geri alma ----------------------------------------------------------------------------------------------------
undo() { # geri alma adımı; başarısızsa yedekler silinmez
    "$@" || { note "Uyarı: geri alma adımı başarısız: $*"; ROLLBACK_PROBLEMS=$((ROLLBACK_PROBLEMS + 1)); }
}

rollback() {
    set +e
    note ""
    note "Geri alınıyor..."
    # bootout hatası beklenebilir (servis zaten durmuş); yalnız stderr susturulur, deneme kipinde adım görünür.
    [ "$J_BOOTSTRAPPED" -eq 1 ] && { lc bootout "system/$LABEL" 2>/dev/null; wait_unloaded; }
    if [ "$J_RIGHT_NEW" -eq 1 ]; then
        if [ "$J_RIGHT_OLD" -eq 1 ]; then undo right_write "$STAGE/yedek/hak.plist"
        elif right_read "$STAGE/hak.sil.plist"; then undo right_delete; fi
    fi
    if [ "$J_PLIST_NEW" -eq 1 ]; then undo "$RM" -f "$PLIST"; fi
    if [ "$J_PLIST_OLD" -eq 1 ]; then undo "$CP" -p "$STAGE/yedek/plist" "$PLIST"; fi
    if [ "$J_CLIENT_NEW" -eq 1 ]; then undo "$RM" -f "$CLIENT_JSON"; fi
    if [ "$J_CLIENT_OLD" -eq 1 ]; then undo "$CP" -p "$STAGE/yedek/client.json" "$CLIENT_JSON"; fi
    if [ "$J_APP_NEW" -eq 1 ]; then undo "$RM" -rf "$APP_DEST"; fi
    if [ "$J_APP_OLD" -eq 1 ]; then undo "$MV" "$STAGE/yedek/uygulama" "$APP_DEST"; fi
    if [ "$J_TOOL_NEW" -eq 1 ]; then undo "$RM" -rf "$TOOL_DIR"; fi
    if [ "$J_TOOL_OLD" -eq 1 ]; then undo "$MV" "$STAGE/yedek/arac" "$TOOL_DIR"; fi
    if [ "$J_SUPPORT_NEW" -eq 1 ]; then "$RMDIR" "$SUPPORT_DIR" 2>/dev/null; fi
    if [ "$J_BOOTED_OUT" -eq 1 ] || [ "$J_SERVICE_WAS_LOADED" -eq 1 ]; then
        # Susturulmaz: eski servis geri başlatılamazsa launchctl'in hatası ve undo uyarısı görünmeli.
        [ "$J_SERVICE_WAS_LOADED" -eq 1 ] && [ -f "$PLIST" ] && undo lc bootstrap system "$PLIST"
    fi
    if [ "$ROLLBACK_PROBLEMS" -eq 0 ]; then note "Önceki hâle dönüldü."
    else note "Geri alma $ROLLBACK_PROBLEMS sorunla bitti. Yedekler silinmedi: $STAGE/yedek"; fi
}

on_exit() {
    local status=$?
    trap - EXIT INT TERM
    if [ "$status" -ne 0 ] && [ "$APPLY_STARTED" -eq 1 ] && [ "$DONE" -eq 0 ]; then rollback; fi
    if [ -n "$VDIR" ] && [ -d "$VDIR" ]; then "$RM" -rf "$VDIR"; fi
    if [ -n "$STAGE" ] && [ -d "$STAGE" ] && [ "$ROLLBACK_PROBLEMS" -eq 0 ]; then "$RM" -rf "$STAGE"; fi
    exit "$status"
}
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# --- 1. Ön denetimler ---------------------------------------------------------------------------------------------
for tool in "$AWK" "$CODESIGN" "$DITTO" "$INSTALL_NAME_TOOL" "$LAUNCHCTL" "$LSOF" "$OTOOL" "$PLUTIL" "$REALPATH" "$SECURITY" "$SHASUM" "$SUDO"; do
    [ -x "$tool" ] || die "Gerekli araç yok: $tool"
done

SELF_DIR="$(cd "$(dirname "$0")" && pwd -P)"
if [ -z "$APP_SRC" ]; then APP_SRC="$(dirname "$SELF_DIR")/dist/GateGlance.app"; fi
[ ! -L "$APP_SRC" ] || die "Kaynak uygulama sembolik bağ olamaz: $APP_SRC"
[ -d "$APP_SRC" ] || die "Kaynak uygulama bulunamadı: $APP_SRC (önce ./build.sh çalıştırın)."
APP_SRC="$(cd "$APP_SRC" && pwd -P)"

# Hedef yollar: ROOT'tan sonraki hiçbir bileşen sembolik bağ olamaz.
for target in "$TOOL_DIR" "$SUPPORT_DIR" "$PLIST" "$APP_DEST" "$CLIENT_JSON"; do assert_no_symlinks "$target"; done

# Homebrew openfortivpn
FORTI_SRC=""
if [ "$DENEME" -eq 1 ] && [ -n "$BREW_DIR_ARG" ]; then
    FORTI_CANDIDATES="$BREW_DIR_ARG/bin/openfortivpn"
else
    FORTI_CANDIDATES="/opt/homebrew/bin/openfortivpn
/usr/local/bin/openfortivpn"
fi
while IFS= read -r candidate; do
    if [ -x "$candidate" ]; then FORTI_SRC="$candidate"; break; fi
done <<EOF
$FORTI_CANDIDATES
EOF
if [ -z "$FORTI_SRC" ]; then
    note "openfortivpn bulunamadı."
    note "Homebrew ile kurun, sonra betiği yeniden çalıştırın:  brew install openfortivpn"
    exit 1
fi
FORTI_REAL="$(resolve "$FORTI_SRC")"
BREW_PREFIX="$(dirname "$(dirname "$FORTI_SRC")")"
BREW_PREFIX_REAL="$(resolve "$BREW_PREFIX")"

# Tünel denetimi (hiçbir şey değiştirilmeden önce). Yardımcının kendi tüneli açıkken güncelleme her zaman reddedilir:
# araç klasörü yenisiyle değişince tünelin yolu yeni kopyayla eşleşmez, yeni yardımcı tüneli sahiplenmez ve tünel
# uygulamadan kapatılamaz. Onay beklenirken açılan tünel için servis durdurulmadan hemen önce yeniden bakılır.
refuse_own_tunnel() { # <giriş cümlesi>
    note "$1 (pid: $OWN_TUNNELS)."
    note "Güncellemede araç klasörü değişir; yeni yardımcı bu tüneli sahiplenemez ve tünel uygulamadan kapatılamaz."
    note "Önce GateGlance'ten VPN'i kapatın, sonra betiği yeniden çalıştırın."
}
detect_tunnels
if [ -n "$OWN_TUNNELS" ]; then
    refuse_own_tunnel "Yardımcı şu anda açık bir VPN tüneli tutuyor"
    exit 1
fi
if [ -n "$EXT_TUNNELS" ] || [ "$EXT_UNKNOWN" -gt 0 ]; then
    say "Bilgi: GateGlance dışında açılmış openfortivpn süreci var; ona dokunulmuyor, kurulum sürüyor."
    if [ -n "$EXT_TUNNELS" ]; then printf '%s\n' "$EXT_TUNNELS" | while IFS= read -r l; do say "  pid ${l%% *}  ${l#* }"; done; fi
    [ "$EXT_UNKNOWN" -eq 0 ] || say "  ($EXT_UNKNOWN süreç için yol okunamadı)"
fi

# --- 2. Hazırlık alanı (root'a ait, yalnız root girebilir) ---------------------------------------------------------
if [ "$DENEME" -eq 1 ]; then
    STAGE="$("$MKTEMP" -d "$ROOT/.gateglance-kur.XXXXXX")"
else
    STAGE="$("$MKTEMP" -d /private/var/db/.gateglance-kur.XXXXXX)"
fi
"$CHMOD" 700 "$STAGE"
"$MKDIR" "$STAGE/yedek" "$STAGE/tools" "$STAGE/app"
STAGE_APP="$STAGE/app/GateGlance.app"

# --- 3. Uygulamayı kopyala ve KOPYA üzerinde doğrula --------------------------------------------------------------
say "Uygulama root'a ait geçici klasöre kopyalanıyor ve doğrulanıyor..."
"$DITTO" --noextattr --noqtn --noacl "$APP_SRC" "$STAGE_APP"
set_owner -R "$FILE_UID:$FILE_GID" "$STAGE_APP"
"$CHMOD" -R go-w "$STAGE_APP"

SYMLINKS="$({ "$FIND" "$STAGE_APP" -type l | head -n 3; } || true)"
[ -z "$SYMLINKS" ] || die "Uygulama paketinde sembolik bağ var, kurulmaz: $SYMLINKS"
"$CODESIGN" --verify --deep --strict "$STAGE_APP" >/dev/null 2>&1 || die "Uygulama imzası doğrulanamadı ya da bozuk: $APP_SRC (yeniden ./build.sh çalıştırın)."

STAGE_HELPER="$STAGE_APP/Contents/Library/HelperTools/gateglance-helper"
[ -f "$STAGE_HELPER" ] && [ -x "$STAGE_HELPER" ] || die "Pakette yardımcı ikilisi yok: Contents/Library/HelperTools/gateglance-helper"
"$CODESIGN" --verify --strict "$STAGE_HELPER" >/dev/null 2>&1 || die "Yardımcı ikilisinin imzası doğrulanamadı."

APP_IDENT="$(codesign_field "$STAGE_APP" Identifier)"
APP_TEAM="$(codesign_field "$STAGE_APP" TeamIdentifier)"
APP_CDHASH="$(codesign_field "$STAGE_APP" CDHash)"
HELPER_IDENT="$(codesign_field "$STAGE_HELPER" Identifier)"
HELPER_TEAM="$(codesign_field "$STAGE_HELPER" TeamIdentifier)"
[ "$APP_IDENT" = "$APP_ID" ] || die "Uygulama kimliği beklenen değil: '$APP_IDENT' (beklenen $APP_ID)."
[ "$HELPER_IDENT" = "$HELPER_ID" ] || die "Yardımcı kimliği beklenen değil: '$HELPER_IDENT' (beklenen $HELPER_ID)."
[ "$APP_TEAM" = "$HELPER_TEAM" ] || die "Uygulama ve yardımcı farklı ekip kimlikleriyle imzalanmış."
case "$APP_TEAM" in 'not set') APP_TEAM="" ;; esac
if [ -n "$APP_TEAM" ]; then
    case "$APP_TEAM" in [A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9]) ;; *) die "Ekip kimliği 10 harf/rakam değil." ;; esac
fi
case "$APP_CDHASH" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) die "cdhash okunamadı ya da 40 onaltılık karakter değil." ;;
esac
NEW_BUILD="$("$PLUTIL" -extract CFBundleVersion raw -o - "$STAGE_APP/Contents/Info.plist" 2>/dev/null || true)"
case "$NEW_BUILD" in ''|*[!0-9]*) die "CFBundleVersion sayı değil: '$NEW_BUILD'." ;; esac
NEW_VERSION="$("$PLUTIL" -extract CFBundleShortVersionString raw -o - "$STAGE_APP/Contents/Info.plist" 2>/dev/null || echo '?')"

# Kayıtlı sürümden düşük derleme (eski sürüm) varsayılan olarak reddedilir.
OLD_BUILD=""
if [ -f "$CLIENT_JSON" ] && [ ! -L "$CLIENT_JSON" ]; then
    OLD_BUILD="$("$PLUTIL" -extract build raw -o - "$CLIENT_JSON" 2>/dev/null || true)"
    case "$OLD_BUILD" in ''|*[!0-9]*) OLD_BUILD="" ;; esac
    OLD_UID="$("$PLUTIL" -extract uid raw -o - "$CLIENT_JSON" 2>/dev/null || true)"
    if [ -n "$OLD_UID" ] && [ "$OLD_UID" != "$USER_UID" ]; then
        note "Uyarı: kayıtlı kullanıcı numarası $OLD_UID, bu kurulumdan sonra $USER_UID olacak (yardımcıyı yalnız o kullanıcı çağırabilir)."
    fi
fi
if [ -n "$OLD_BUILD" ] && [ "$NEW_BUILD" -lt "$OLD_BUILD" ] && [ "$OLD_BUILD_OK" -eq 0 ]; then
    die "Kurulacak uygulamanın derleme numarası ($NEW_BUILD) kayıtlıdan ($OLD_BUILD) düşük. Eski sürüme dönmek bilerek yapılacaksa --eski-surume-izin ekleyin."
fi

# --- 4. openfortivpn ve kütüphaneleri hazırla ---------------------------------------------------------------------
say "openfortivpn kopyalanıyor ve kütüphane yolları çevriliyor..."
TOOLS="$STAGE/tools"
"$CP" -L "$FORTI_REAL" "$TOOLS/openfortivpn"
"$CHMOD" 755 "$TOOLS/openfortivpn"
FORTI_SHA="$(sha256 "$TOOLS/openfortivpn")"
# Onaydan önce sürüm yalnız yoldan okunur (Homebrew: .../Cellar/openfortivpn/<sürüm>/bin/openfortivpn); ikili
# çalıştırılmaz. Yoldan okunamazsa özet yalnız SHA-256'yı gösterir. Asıl denetim onaydan sonradır (bölüm 7).
FORTI_PATH_VERSION=""
case "$FORTI_REAL" in
    */Cellar/openfortivpn/*/bin/openfortivpn)
        FORTI_PATH_VERSION="${FORTI_REAL%/bin/openfortivpn}"
        FORTI_PATH_VERSION="${FORTI_PATH_VERSION##*/}"
        printf '%s' "$FORTI_PATH_VERSION" | "$GREP" -Eq '^[0-9]+\.[0-9]+(\.[0-9]+)?(_[0-9]+)?$' || FORTI_PATH_VERSION=""
        ;;
esac
LIB_REPORT=""

# `otool -L` satırlarından yalnız yolu verir (yolda boşluk olabilir).
otool_deps() {
    "$OTOOL" -L "$1" | "$SED" -E '1d; s/^[[:space:]]+//; s/ \(compatibility version [^)]*\)$//'
}

# Bir Mach-O dosyasının başvurduğu tüm yollar (bağımlılıklar + dylib ise kendi kimliği).
macho_ids() {
    otool_deps "$1"
    case "$1" in *.dylib) "$OTOOL" -D "$1" | "$SED" '1d' ;; esac
}

is_system_dep() { case "$1" in /usr/lib/*|/System/Library/*) return 0 ;; esac; return 1; }
is_brew_dep() { case "$1" in "$BREW_PREFIX"/*|"$BREW_PREFIX_REAL"/*) return 0 ;; esac; return 1; }

QUEUE="openfortivpn"
COUNT=0
while [ -n "$QUEUE" ]; do
    current="${QUEUE%% *}"
    case "$QUEUE" in *" "*) QUEUE="${QUEUE#* }" ;; *) QUEUE="" ;; esac
    file="$TOOLS/$current"
    own_id=""
    case "$current" in *.dylib) own_id="$("$OTOOL" -D "$file" | "$SED" -n '2p')" ;; esac
    deps="$(otool_deps "$file")"
    while IFS= read -r dep; do
        [ -n "$dep" ] || continue
        [ "$dep" != "$own_id" ] || continue
        if is_system_dep "$dep"; then continue; fi
        case "$dep" in @loader_path/*|@executable_path/*|@rpath/*) die "Beklenmeyen göreli bağımlılık ($current): $dep" ;; esac
        is_brew_dep "$dep" || die "Beklenmeyen bağımlılık ($current): $dep (Homebrew dışı)."
        name="$(basename "$dep")"
        case "$name" in ''|.*|*[[:space:]]*) die "Geçersiz kütüphane adı: $name" ;; esac
        if [ ! -f "$TOOLS/$name" ]; then
            COUNT=$((COUNT + 1))
            [ "$COUNT" -le 16 ] || die "Çok fazla bağımlılık (16'dan fazla); kurulum durduruldu."
            [ -f "$dep" ] || die "Bağımlılık dosyası yok: $dep"
            "$CP" -L "$dep" "$TOOLS/$name"
            "$CHMOD" 755 "$TOOLS/$name"
            LIB_REPORT="${LIB_REPORT}  $name  SHA-256 $(sha256 "$TOOLS/$name")
"
            QUEUE="${QUEUE:+$QUEUE }$name"
        fi
        "$INSTALL_NAME_TOOL" -change "$dep" "@loader_path/$name" "$file" 2>"$STAGE/inst.log" || die "install_name_tool başarısız ($current): $(cat "$STAGE/inst.log")"
    done <<EOF
$deps
EOF
    case "$current" in *.dylib) "$INSTALL_NAME_TOOL" -id "@loader_path/$current" "$file" 2>"$STAGE/inst.log" || die "install_name_tool -id başarısız ($current)." ;; esac
done

# CA paketi: sistemin kök sertifikaları (root'a ait dosyadan okunur); olmazsa Homebrew'un paketi.
CA_SOURCE="sistem kök sertifikaları"
"$SECURITY" find-certificate -a -p /System/Library/Keychains/SystemRootCertificates.keychain >"$TOOLS/cert.pem" 2>/dev/null || true
if [ "$(count_certs "$TOOLS/cert.pem")" -lt 20 ]; then
    BREW_CA=""
    for c in "$BREW_PREFIX/etc/ca-certificates/cert.pem" "$BREW_PREFIX/etc/openssl@3/cert.pem" "$BREW_PREFIX/etc/openssl@4/cert.pem"; do
        if [ -f "$c" ]; then BREW_CA="$c"; break; fi
    done
    [ -n "$BREW_CA" ] || die "CA paketi hazırlanamadı (sistem kökleri okunamadı, Homebrew paketi yok)."
    "$CP" -L "$BREW_CA" "$TOOLS/cert.pem"
    CA_SOURCE="Homebrew CA paketi ($BREW_CA)"
fi
[ "$(count_certs "$TOOLS/cert.pem")" -ge 20 ] || die "CA paketi geçersiz (20'den az sertifika)."
"$CHMOD" 644 "$TOOLS/cert.pem"
CA_SHA="$(sha256 "$TOOLS/cert.pem")"
"$MKDIR" "$TOOLS/ossl-modules"
"$CHMOD" 755 "$TOOLS/ossl-modules"
# Boş sertifika klasörü. openfortivpn varsayılan CA yollarını her zaman yükler; kopyalanan libcrypto'nun derlemeye
# gömülü klasörü ($BREW_PREFIX/etc/openssl@3/certs) kullanıcının yazabildiği bir yerdir. Yardımcı bu boş klasörü
# SSL_CERT_DIR olarak verir; böylece yalnız cert.pem güvenilir.
"$MKDIR" "$TOOLS/certs"
"$CHMOD" 755 "$TOOLS/certs"

# Yardımcı ikilisi doğrulanmış kopyadan gelir; imzası değiştirilmez.
"$CP" "$STAGE_HELPER" "$TOOLS/gateglance-helper"
"$CHMOD" 755 "$TOOLS/gateglance-helper"

# Kopyalanan Mach-O dosyaları ad-hoc imzalanır (yol değişikliği imzayı bozar); yardımcı hariç.
for f in "$TOOLS"/*.dylib "$TOOLS/openfortivpn"; do
    [ -f "$f" ] || continue
    "$CODESIGN" --force --sign - "$f" >"$STAGE/sign.log" 2>&1 || die "Ad-hoc imzalama başarısız: $(basename "$f"): $(cat "$STAGE/sign.log")"
done

# Kopyada Homebrew (ya da başka kullanıcı yazılabilir) yolu kalmadığını doğrula.
for f in "$TOOLS"/*.dylib "$TOOLS/openfortivpn"; do
    [ -f "$f" ] || continue
    "$CODESIGN" --verify --strict "$f" >/dev/null 2>&1 || die "İmza doğrulanamadı: $(basename "$f")"
    while IFS= read -r dep; do
        [ -n "$dep" ] || continue
        case "$dep" in
            /usr/lib/*|/System/Library/*|@loader_path/*) ;;
            *) die "Kopyada izin verilmeyen yol kaldı ($(basename "$f")): $dep" ;;
        esac
    done <<EOF
$(macho_ids "$f")
EOF
    if "$OTOOL" -l "$f" | "$GREP" -q LC_RPATH; then die "Kopyada LC_RPATH var ($(basename "$f"))."; fi
done

set_owner -R "$FILE_UID:$FILE_GID" "$TOOLS"

# --- 5. Dosya içerikleri ------------------------------------------------------------------------------------------
# LaunchDaemon kararları:
#  - MachServices: ana hizmet ve sürüm tanıtma hizmeti; istemci bağlanınca launchd yardımcıyı da başlatır.
#  - RunAtLoad true: yardımcı açılışta başlar. Böylece yarım kalmış tünel kaydı (tunnel.pid) hemen denetlenir,
#    dışarıdan açık VPN taranır ve uygulama açılmadan önce durum hazırdır.
#  - KeepAlive {SuccessfulExit: false}: yardımcı çökerse launchd yeniden başlatır ve yardımcı çalışan tüneli
#    kayıtlı pid + başlangıç zamanıyla sahiplenir. Temiz çıkışta (exit 0) yeniden başlatılmaz.
#  - AbandonProcessGroup true: openfortivpn kendi oturumunda (SETSID) başlar; servis durunca ya da güncellenince
#    launchd süreç grubundaki artıkları öldürmesin, tünel yaşasın.
#  - Günlük dosyası (StandardOutPath/StandardErrorPath) tanımlı değil: yardımcı stdout/stderr'e hiçbir şey yazmaz;
#    VPN günlüğü root'a ait 0600 tunnel.log dosyasındadır.
cat >"$STAGE/plist" <<PLIST_SON
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$TOOL_DIR_L/gateglance-helper</string>
    </array>
    <key>MachServices</key>
    <dict>
        <key>$LABEL</key>
        <true/>
        <key>$REGISTRATION_NAME</key>
        <true/>
    </dict>
    <key>AbandonProcessGroup</key>
    <true/>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>Umask</key>
    <integer>63</integer>
</dict>
</plist>
PLIST_SON
"$PLUTIL" -lint "$STAGE/plist" >/dev/null || die "LaunchDaemon tanımı geçersiz (plutil -lint)."

cat >"$STAGE/hak.yeni.plist" <<RIGHT_SON
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>class</key>
    <string>user</string>
    <key>comment</key>
    <string>GateGlance hassas işlem onayı: yönetici doğrulaması, her işlemde ayrı.</string>
    <key>group</key>
    <string>admin</string>
    <key>authenticate-user</key>
    <true/>
    <key>allow-root</key>
    <false/>
    <key>session-owner</key>
    <false/>
    <key>shared</key>
    <false/>
    <key>timeout</key>
    <integer>0</integer>
    <key>tries</key>
    <integer>$RIGHT_TRIES</integer>
</dict>
</plist>
RIGHT_SON
"$PLUTIL" -lint "$STAGE/hak.yeni.plist" >/dev/null || die "Hak tanımı geçersiz (plutil -lint)."
right_matches "$STAGE/hak.yeni.plist" || die "Hak tanımı beklenen değerleri içermiyor (iç hata)."

# --- 6. Özet ve onay ----------------------------------------------------------------------------------------------
say ""
say "Yapılacaklar"
say "  Uygulama   : $APP_SRC  ->  $APP_L (sahibi: kullanıcı $USER_UID)"
say "               sürüm $NEW_VERSION, derleme $NEW_BUILD, cdhash $APP_CDHASH"
say "               imza: ${APP_TEAM:-ad-hoc (ekip kimliği yok)}"
say "  Araçlar    : $TOOL_DIR_L (root:wheel)"
if [ -n "$FORTI_PATH_VERSION" ]; then
    say "               openfortivpn $FORTI_PATH_VERSION (Homebrew yolundan; çalıştırılmadı)  SHA-256 $FORTI_SHA  (kaynak: $FORTI_REAL)"
else
    say "               openfortivpn (sürüm yoldan okunamadı)  SHA-256 $FORTI_SHA  (kaynak: $FORTI_REAL)"
fi
say "               sürüm onaydan sonra denetlenir: kopya kullanıcı $USER_UID olarak çalışır (root değil); en az $MIN_FORTI"
if [ -n "$LIB_REPORT" ]; then printf '%s' "$LIB_REPORT" | "$SED" 's/^/             /'; fi
say "               CA paketi: $CA_SOURCE, SHA-256 $CA_SHA"
say "               boş sertifika klasörü: certs (Homebrew'un kullanıcı yazabilir klasörü kullanılmaz)"
say "               yardımcı ikilisi uygulamadan alınır, imzası değişmez"
say "  Kayıt      : $SUPPORT_DIR_L/client.json (yalnız bu derlemenin cdhash'i yardımcıyı çağırabilir)"
say "  Servis     : $PLIST_L (LaunchDaemon, root olarak çalışır)"
say "  Onay hakkı : $RIGHT (yönetici doğrulaması, her işlem için ayrı onay)"
say "  Kasa (vault.bin, vault.key) ve çalışan hiçbir VPN'e dokunulmaz; VPN açılmaz."
if service_loaded; then say "  Mevcut servis durdurulup yeniden başlatılacak (güncelleme)."; fi
if ps_out="$("$PS" -axo comm= 2>/dev/null | "$GREP" -c '/GateGlance.app/Contents/MacOS/GateGlance$')" && [ "$ps_out" -gt 0 ]; then
    say "  Not: GateGlance şu an açık; kurulumdan sonra kapatıp yeniden açın."
fi
say ""
if [ "$ASSUME_YES" -eq 0 ]; then
    [ -t 0 ] || die "Onay için etkileşimli terminal gerekli (ya da --evet verin)."
    printf 'Devam edilsin mi? [e/H] '
    read -r answer || answer=""
    case "$answer" in e|E|evet|Evet) ;; *) say "Vazgeçildi, hiçbir şey değiştirilmedi."; exit 0 ;; esac
fi

# --- 7. openfortivpn sürümü (onaydan sonra, hiçbir şey değişmeden önce, root olarak değil) ------------------------
# Kopya SUDO_UID kullanıcısı olarak ayrı bir klasörden çalışır: klasör ve dosyalar root'a ait ve 0755 (kullanıcı
# okuyup çalıştırabilir, değiştiremez); hazırlık klasörü 0700 kalır. Yetki `sudo -n -u "#uid"` ile düşürülür: root
# çağırınca parola sormaz, uid, gid ve ek grupları hedef kullanıcıya çevirir, komutu kabuksuz çalıştırır ve ortamı
# sıfırlar; ayrıca `env -i` ile temiz başlar. `launchctl asuser` yalnız Mach önyükleme bağlamını değiştirir, uid root
# kalır; `su` kabuk ve PAM üzerinden gider. Dosya boyutu sınırı çıktının root'a ait dosyayı şişirmesini önler.
version_number() { # 1.24.2 -> 1024002
    local v="$1" a b c
    a="${v%%.*}"; v="${v#*.}"
    b="${v%%.*}"
    if [ "$v" = "$b" ]; then c=0; else c="${v#*.}"; fi
    printf '%d' $((10#$a * 1000000 + 10#$b * 1000 + 10#$c))
}
say "openfortivpn sürümü denetleniyor (kopya kullanıcı $USER_UID olarak çalıştırılıyor, root değil)..."
if [ "$DENEME" -eq 1 ]; then
    VDIR="$("$MKTEMP" -d "$ROOT/.gateglance-surum.XXXXXX")"
else
    VDIR="$("$MKTEMP" -d /private/var/db/.gateglance-surum.XXXXXX)"
fi
for f in "$TOOLS/openfortivpn" "$TOOLS"/*.dylib; do
    [ -f "$f" ] || continue
    "$CP" "$f" "$VDIR/"
done
"$CHMOD" 755 "$VDIR" "$VDIR"/*
set_owner -R "$FILE_UID:$FILE_GID" "$VDIR"
if [ "$DENEME" -eq 1 ]; then
    plan "sudo -n -u #$USER_UID -- env -i PATH=/usr/bin:/bin LANG=C OPENSSL_CONF=/dev/null $VDIR/openfortivpn --version (betik zaten kullanıcı $USER_UID; doğrudan çalıştırılır)"
fi
run_timeout 15 "$STAGE/version.out" as_user "$ENV" -i PATH=/usr/bin:/bin LANG=C OPENSSL_CONF=/dev/null "$VDIR/openfortivpn" --version \
    || die "openfortivpn kopyası kullanıcı $USER_UID olarak --version çalıştıramadı: $(head -c 300 "$STAGE/version.out")"
"$RM" -rf "$VDIR"
VDIR=""
FORTI_VERSION="$("$SED" -n 's/^[^0-9]*\([0-9][0-9]*\.[0-9][0-9]*\(\.[0-9][0-9]*\)\{0,1\}\).*/\1/p' "$STAGE/version.out" | head -n 1)"
[ -n "$FORTI_VERSION" ] || die "openfortivpn sürümü okunamadı: $(head -c 200 "$STAGE/version.out")"
if [ "$(version_number "$FORTI_VERSION")" -lt "$(version_number "$MIN_FORTI")" ]; then
    die "openfortivpn $FORTI_VERSION çok eski; en az $MIN_FORTI gerekli. Hiçbir şey değiştirilmedi. brew upgrade openfortivpn"
fi
say "openfortivpn $FORTI_VERSION (kullanıcı $USER_UID olarak çalıştırılarak okundu)."

# --- 8. Uygula (her adım geri alınabilir) -------------------------------------------------------------------------
# Bu bölüm birkaç saniye sürer ve Ctrl-C ile yarıda kesilemez: taşıma ile kaydı arasında kesilirse yedek kaybolurdu.
trap '' INT TERM HUP
APPLY_STARTED=1

for d in "$ROOT/Library" "$ROOT/Library/Application Support" "$ROOT/Library/PrivilegedHelperTools" "$ROOT/Library/LaunchDaemons" "$ROOT/Applications"; do
    if [ ! -d "$d" ]; then
        [ "$DENEME" -eq 1 ] || [ "$d" = "$ROOT/Library/PrivilegedHelperTools" ] || die "Sistem klasörü yok: $d"
        "$MKDIR" -p "$d"
        "$CHMOD" 755 "$d"
        set_owner "$FILE_UID:$FILE_GID" "$d"
    fi
done

# Destek klasörü: yoksa 0700 root; varsa sahibi/sembolik bağ denetlenir. İçine yalnız client.json yazılır.
if [ ! -d "$SUPPORT_DIR" ]; then
    "$MKDIR" "$SUPPORT_DIR"
    J_SUPPORT_NEW=1
    "$CHMOD" 700 "$SUPPORT_DIR"
    set_owner "$FILE_UID:$FILE_GID" "$SUPPORT_DIR"
else
    SUPPORT_OWNER="$(/usr/bin/stat -f '%u' "$SUPPORT_DIR")"
    [ "$SUPPORT_OWNER" = "$FILE_UID" ] || die "Destek klasörü root'a ait değil: $SUPPORT_DIR_L"
    "$CHMOD" 700 "$SUPPORT_DIR"
fi

# Onay beklenirken tünel açılmış olabilir: servis durdurulmadan hemen önce yeniden bakılır. Bu noktaya kadar yalnız
# destek klasörü yaratılmış olabilir; geri alma onu siler, servise dokunmaz (J_SERVICE_WAS_LOADED henüz 0).
detect_tunnels
if [ -n "$OWN_TUNNELS" ]; then
    refuse_own_tunnel "Onay beklenirken yardımcı bir VPN tüneli açtı"
    die "Kurulum durduruldu, hiçbir şey değişmedi."
fi

# Yedekler (hepsi root'a ait hazırlık alanında)
if service_loaded; then J_SERVICE_WAS_LOADED=1; fi
if [ -f "$CLIENT_JSON" ]; then "$CP" -p "$CLIENT_JSON" "$STAGE/yedek/client.json"; J_CLIENT_OLD=1; fi
if [ -f "$PLIST" ]; then "$CP" -p "$PLIST" "$STAGE/yedek/plist"; J_PLIST_OLD=1; fi
if right_read "$STAGE/yedek/hak.plist"; then J_RIGHT_OLD=1; fi

if [ "$J_SERVICE_WAS_LOADED" -eq 1 ]; then
    say "Mevcut servis durduruluyor..."
    lc bootout "system/$LABEL" || note "Uyarı: bootout hata verdi (servis zaten durmuş olabilir)."
    J_BOOTED_OUT=1
    wait_unloaded || die "Eski servis 15 sn içinde durmadı."
    # Son bakış: durdurmayla önceki bakış arasında açılan tünel. Yardımcı artık durduğu için yeni tünel açılamaz;
    # varsa geri alma eski servisi yeniden başlatır ve eski yardımcı tüneli aynı yoldan sahiplenir.
    detect_tunnels
    if [ -n "$OWN_TUNNELS" ]; then
        refuse_own_tunnel "Servis durdurulurken yardımcının bir VPN tüneli açıktı"
        die "Kurulum durduruldu; eski servis yeniden başlatılıyor."
    fi
fi

say "Araçlar yerleştiriliyor..."
if path_exists "$TOOL_DIR"; then "$MV" "$TOOL_DIR" "$STAGE/yedek/arac"; J_TOOL_OLD=1; fi
"$MV" "$TOOLS" "$TOOL_DIR"
J_TOOL_NEW=1
"$CHMOD" 755 "$TOOL_DIR"
inject arac

say "Uygulama yerleştiriliyor..."
if path_exists "$APP_DEST"; then "$MV" "$APP_DEST" "$STAGE/yedek/uygulama"; J_APP_OLD=1; fi
set_owner -R "$USER_UID:$USER_GID" "$STAGE_APP"
"$MV" "$STAGE_APP" "$APP_DEST"
J_APP_NEW=1
inject uygulama

# client.json: cdhash KURULAN kopyadan okunur ve doğrulanmış kopyayla aynı olmalı.
"$CODESIGN" --verify --deep --strict "$APP_DEST" >/dev/null 2>&1 || die "Kurulan uygulamanın imzası doğrulanamadı."
INST_CDHASH="$(codesign_field "$APP_DEST" CDHash)"
[ "$INST_CDHASH" = "$APP_CDHASH" ] || die "Kurulan uygulamanın cdhash'i doğrulanan kopyadan farklı (kurulum sırasında değişmiş)."
INST_BUILD="$("$PLUTIL" -extract CFBundleVersion raw -o - "$APP_DEST/Contents/Info.plist")"
[ "$INST_BUILD" = "$NEW_BUILD" ] || die "Kurulan uygulamanın derleme numarası değişmiş."
if [ -n "$APP_TEAM" ]; then
    REQUIREMENT="identifier \"$APP_ID\" and anchor apple generic and certificate leaf[subject.OU] = \"$APP_TEAM\" and cdhash H\"$INST_CDHASH\""
else
    REQUIREMENT="identifier \"$APP_ID\" and cdhash H\"$INST_CDHASH\""
fi
"$CODESIGN" --verify --strict -R="$REQUIREMENT" "$APP_DEST" >/dev/null 2>&1 || die "Yazılacak imza şartı kurulan uygulamayla sağlanmıyor."
case "$REQUIREMENT" in *\\*) die "İmza şartında ters bölü var." ;; esac
JSON_REQUIREMENT="${REQUIREMENT//\"/\\\"}"
printf '{"build":%s,"requirement":"%s","uid":%s}' "$INST_BUILD" "$JSON_REQUIREMENT" "$USER_UID" >"$STAGE/client.json"
"$CHMOD" 600 "$STAGE/client.json"
set_owner "$FILE_UID:$FILE_GID" "$STAGE/client.json"
"$MV" "$STAGE/client.json" "$CLIENT_JSON"
J_CLIENT_NEW=1
inject client

say "LaunchDaemon tanımı yazılıyor..."
"$CHMOD" 644 "$STAGE/plist"
set_owner "$FILE_UID:$FILE_GID" "$STAGE/plist"
"$MV" "$STAGE/plist" "$PLIST"
J_PLIST_NEW=1
inject plist

say "Onay hakkı yazılıyor..."
J_RIGHT_NEW=1
right_write "$STAGE/hak.yeni.plist" || die "Onay hakkı yazılamadı ($RIGHT)."
if [ "$DENEME" -eq 1 ]; then
    # Geri okumanın uyuşmazlığı yakaladığını denemek için yazılan tanımın bir alanını bozar.
    case "$FAIL_AT" in
        hak-uyusmaz:shared) "$PLUTIL" -replace shared -bool true "$AUTHDB_SIM/$RIGHT.plist" ;;
        hak-uyusmaz:allow-root) "$PLUTIL" -replace allow-root -bool true "$AUTHDB_SIM/$RIGHT.plist" ;;
        hak-uyusmaz:timeout) "$PLUTIL" -replace timeout -integer 300 "$AUTHDB_SIM/$RIGHT.plist" ;;
        hak-uyusmaz:class) "$PLUTIL" -replace class -string rule "$AUTHDB_SIM/$RIGHT.plist" ;;
        hak-uyusmaz:group) "$PLUTIL" -replace group -string staff "$AUTHDB_SIM/$RIGHT.plist" ;;
        # Betiğin beş alanlık denetiminden geçer, yardımcının kuralından kalır.
        hak-uyusmaz:mechanisms) "$PLUTIL" -insert mechanisms -json '["builtin:authenticate"]' "$AUTHDB_SIM/$RIGHT.plist" ;;
    esac
fi
right_read "$STAGE/hak.geri.plist" || die "Yazılan onay hakkı geri okunamadı ($RIGHT)."
right_matches "$STAGE/hak.geri.plist" || die "Onay hakkı geri okunduğunda beklenen değerlerle uyuşmuyor (class user, group admin, shared false, timeout 0, allow-root false)."
helper_right_check
inject hak

say "Servis başlatılıyor..."
lc bootstrap system "$PLIST" || die "launchctl bootstrap başarısız."
J_BOOTSTRAPPED=1
inject servis
if [ "$DENEME" -eq 0 ] || [ -n "$FAKE_SERVICE_DIR" ]; then
    wait_service_stable
else
    plan "launchctl print system/$LABEL (servis kararlılık denetimi: sahte çıktı verilmedi, atlandı)"
fi

DONE=1
say ""
if [ "$J_SERVICE_WAS_LOADED" -eq 1 ]; then say "Tamam. Yardımcı güncellendi. Hiçbir VPN açılmadı."; else say "Tamam. Yardımcı kuruldu. Hiçbir VPN açılmadı."; fi
say "Sonraki adım: GateGlance'i açın ve VPN profilinizi uygulamada girin."

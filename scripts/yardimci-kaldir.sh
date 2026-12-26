#!/bin/bash
# GateGlance yardımcısını kaldırır (sudo ile çalıştırılır).
#
#   sudo ./scripts/yardimci-kaldir.sh [--kasayi-sil] [--uygulamayi-sil | --uygulamayi-koru]
#
# Kaldırılanlar: LaunchDaemon servisi ve tanımı, root'a ait araç klasörü (openfortivpn kopyası, kütüphaneler,
# CA paketi, yardımcı ikilisi), client.json, tunnel.log, tunnel.pid, run/ klasörü ve onay hakkı.
# Kasa (vault.bin) ve anahtarı (vault.key) yalnız --kasayi-sil ile silinir. /Applications/GateGlance.app
# silinmeden önce sorulur. Yardımcı bir VPN tüneli tutuyorsa betik durur; önce VPN'i GateGlance'ten kapatın. Tünel
# onaydan önce, servis durdurulmadan hemen önce ve durdurulduktan sonra yeniden denetlenir; son bakışta bulunursa servis
# geri başlatılır ve hiçbir şey silinmez.
# GateGlance dışında açılmış VPN'e dokunulmaz.
#
# Seçenekler:
#   --kasayi-sil          Şifreli kasayı ve anahtarını da siler (geri alınamaz; kayıtlı VPN bilgileri gider).
#   --uygulamayi-sil      /Applications/GateGlance.app'i sormadan siler.
#   --uygulamayi-koru     Uygulamayı sormadan korur.
#   --evet                Genel onay sorusunu atlar (uygulama sorusu bayraksızsa yine sorulur).
#   --deneme-koku <dizin> sudo'suz deneme: o dizinin altında çalışır; launchctl, authorizationdb ve chown
#                         adımlarını yalnız yazdırır. root olarak çalıştırılırsa reddedilir.
#   --deneme-durdurmada <komut>
#                         (yalnız --deneme-koku ile) Servis durdurulurken (bootout yazdırıldıktan sonra) komutu
#                         çalıştırır; durdurma sırasında açılan tüneli denemek için.
set -euo pipefail

export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C
umask 022

readonly AWK=/usr/bin/awk GREP=/usr/bin/grep ID=/usr/bin/id LAUNCHCTL=/bin/launchctl LSOF=/usr/sbin/lsof
readonly MKDIR=/bin/mkdir PLUTIL=/usr/bin/plutil PS=/bin/ps REALPATH=/bin/realpath RM=/bin/rm RMDIR=/bin/rmdir
readonly SECURITY=/usr/bin/security SED=/usr/bin/sed SLEEP=/bin/sleep STAT=/usr/bin/stat

# Sabitler: yardimci-kur.sh ile aynı (test denetler).
readonly LABEL="com.smtbcn.gateglance.helper"
readonly RIGHT="com.smtbcn.gateglance.hassas"
readonly APP_ID="com.smtbcn.gateglance"
readonly TOOL_DIR_L="/Library/PrivilegedHelperTools/GateGlance"
readonly SUPPORT_DIR_L="/Library/Application Support/GateGlance"
readonly PLIST_L="/Library/LaunchDaemons/$LABEL.plist"
readonly APP_L="/Applications/GateGlance.app"

ROOT=""
DENEME=0
ASSUME_YES=0
WIPE_VAULT=0
APP_MODE="sor"      # sor | sil | koru
STOP_HOOK=""        # denemede bootout'tan sonra çalışan komut
FILE_UID=0
OWN_TUNNELS=""
EXT_TUNNELS=""
EXT_UNKNOWN=0
PROBLEMS=0

say() { printf '%s\n' "$*"; }
note() { printf '%s\n' "$*" >&2; }
die() { printf 'Hata: %s\n' "$*" >&2; exit 1; }
usage_die() { printf 'Hata: %s\n(Seçenekler için: yardimci-kaldir.sh --yardim)\n' "$*" >&2; exit 2; }
plan() { say "[deneme] $*"; }
usage() { "$SED" -n '2,/^set -euo/p' "$0" | "$SED" '$d; s/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
    case "$1" in
        --kasayi-sil) WIPE_VAULT=1 ;;
        --uygulamayi-sil) APP_MODE="sil" ;;
        --uygulamayi-koru) APP_MODE="koru" ;;
        --evet) ASSUME_YES=1 ;;
        --deneme-koku) [ $# -ge 2 ] || usage_die "--deneme-koku bir dizin ister."; ROOT="$2"; DENEME=1; shift ;;
        --deneme-durdurmada) [ $# -ge 2 ] || usage_die "--deneme-durdurmada bir komut ister."; STOP_HOOK="$2"; shift ;;
        --yardim|-h|--help) usage; exit 0 ;;
        *) usage_die "Bilinmeyen seçenek: $1" ;;
    esac
    shift
done
[ -z "$STOP_HOOK" ] || [ "$DENEME" -eq 1 ] || usage_die "--deneme-durdurmada yalnız --deneme-koku ile kullanılabilir."

if [ "$DENEME" -eq 1 ]; then
    [ "$("$ID" -u)" -ne 0 ] || die "--deneme-koku root olarak çalıştırılamaz (sudo kullanmayın)."
    [ -d "$ROOT" ] && [ ! -L "$ROOT" ] || die "Deneme kökü bir dizin olmalı (sembolik bağ olamaz): $ROOT"
    ROOT="$(cd "$ROOT" && pwd -P)"
    FILE_UID="$("$ID" -u)"
    say "Deneme kipi: kök = $ROOT (launchctl ve authorizationdb yalnız yazdırılır)."
else
    [ "$("$ID" -u)" -eq 0 ] || die "Bu betik sudo ile çalıştırılmalı: sudo $0"
fi

TOOL_DIR="$ROOT$TOOL_DIR_L"
SUPPORT_DIR="$ROOT$SUPPORT_DIR_L"
PLIST="$ROOT$PLIST_L"
APP_DEST="$ROOT$APP_L"
PID_FILE="$SUPPORT_DIR/tunnel.pid"
AUTHDB_SIM="$ROOT/.deneme-authdb"

for tool in "$AWK" "$LAUNCHCTL" "$LSOF" "$PLUTIL" "$REALPATH" "$SECURITY"; do
    [ -x "$tool" ] || die "Gerekli araç yok: $tool"
done

lc() {
    if [ "$DENEME" -eq 1 ]; then plan "launchctl $*"; return 0; fi
    "$LAUNCHCTL" "$@"
}
service_loaded() {
    if [ "$DENEME" -eq 1 ]; then [ -f "$PLIST" ]; return; fi
    "$LAUNCHCTL" print "system/$LABEL" >/dev/null 2>&1
}
right_exists() {
    if [ "$DENEME" -eq 1 ]; then [ -f "$AUTHDB_SIM/$RIGHT.plist" ]; return; fi
    "$SECURITY" authorizationdb read "$RIGHT" >/dev/null 2>&1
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

path_exists() { [ -e "$1" ] || [ -L "$1" ]; }
resolve() { "$REALPATH" "$1" 2>/dev/null || printf '%s' "$1"; }

assert_no_symlinks() {
    local rel="${1#"$ROOT"}" cur="$ROOT" part rest
    rest="$rel"
    while [ -n "$rest" ]; do
        rest="${rest#/}"
        [ -n "$rest" ] || break
        part="${rest%%/*}"
        if [ "$part" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
        cur="$cur/$part"
        if [ -L "$cur" ]; then die "Beklenmeyen sembolik bağ: $cur (hiçbir şey silinmedi)."; fi
    done
}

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

# Her silme adımı bağımsızdır; biri başarısız olursa not edilir ve devam edilir (betik yeniden çalıştırılabilir).
remove_path() { # <yol> <açıklama>
    local target="$1"
    if path_exists "$target"; then
        if "$RM" -rf "$target"; then say "  silindi: ${target#"$ROOT"}"; else note "  SİLİNEMEDİ: $target"; PROBLEMS=$((PROBLEMS + 1)); fi
    fi
}

# --- Ön denetimler ------------------------------------------------------------------------------------------------
for target in "$TOOL_DIR" "$SUPPORT_DIR" "$PLIST" "$APP_DEST"; do assert_no_symlinks "$target"; done

detect_tunnels
if [ -n "$OWN_TUNNELS" ]; then
    note "Yardımcı şu anda açık bir VPN tüneli tutuyor (pid: $OWN_TUNNELS)."
    note "Önce GateGlance'ten VPN'i kapatın, sonra betiği yeniden çalıştırın. Hiçbir şey silinmedi."
    exit 1
fi
if [ -n "$EXT_TUNNELS" ] || [ "$EXT_UNKNOWN" -gt 0 ]; then
    say "Bilgi: GateGlance dışında açılmış openfortivpn süreci var; ona dokunulmuyor."
    if [ -n "$EXT_TUNNELS" ]; then printf '%s\n' "$EXT_TUNNELS" | while IFS= read -r l; do say "  pid ${l%% *}  ${l#* }"; done; fi
    [ "$EXT_UNKNOWN" -eq 0 ] || say "  ($EXT_UNKNOWN süreç için yol okunamadı)"
fi

# --- Özet ve onay -------------------------------------------------------------------------------------------------
say ""
say "Kaldırılacaklar"
say "  Servis     : $LABEL (durdurulur) ve $PLIST_L"
say "  Araçlar    : $TOOL_DIR_L"
say "  Kayıtlar   : $SUPPORT_DIR_L içinde client.json, tunnel.log, tunnel.pid, run/"
say "  Onay hakkı : $RIGHT"
if [ "$WIPE_VAULT" -eq 1 ]; then
    say "  KASA       : vault.bin ve vault.key de silinecek. Kayıtlı VPN profilleri ve şifreleri geri alınamaz biçimde gider."
else
    say "  Kasa (vault.bin, vault.key) KORUNUR; yeniden kurulumda aynı kasa kullanılır."
fi
say ""
if [ "$ASSUME_YES" -eq 0 ]; then
    [ -t 0 ] || die "Onay için etkileşimli terminal gerekli (ya da --evet verin)."
    printf 'Devam edilsin mi? [e/H] '
    read -r answer || answer=""
    case "$answer" in e|E|evet|Evet) ;; *) say "Vazgeçildi, hiçbir şey silinmedi."; exit 0 ;; esac
    if [ "$WIPE_VAULT" -eq 1 ]; then
        printf 'Kasa kalıcı olarak silinecek. Onaylamak için SIL yazın: '
        read -r answer || answer=""
        [ "$answer" = "SIL" ] || { say "Vazgeçildi, hiçbir şey silinmedi."; exit 0; }
    fi
fi

# --- Kaldırma -----------------------------------------------------------------------------------------------------
# Onay beklenirken tünel açılmış olabilir: servis durdurulmadan hemen önce yeniden bakılır (yardimci-kur.sh gibi).
detect_tunnels
if [ -n "$OWN_TUNNELS" ]; then
    note "Onay beklenirken yardımcı bir VPN tüneli açtı (pid: $OWN_TUNNELS)."
    note "Önce GateGlance'ten VPN'i kapatın, sonra betiği yeniden çalıştırın. Hiçbir şey silinmedi."
    exit 1
fi
if service_loaded; then
    say "Servis durduruluyor..."
    lc bootout "system/$LABEL" || note "Uyarı: bootout hata verdi (servis zaten durmuş olabilir)."
    if [ -n "$STOP_HOOK" ]; then "$STOP_HOOK" || true; fi
    if [ "$DENEME" -eq 0 ]; then
        tries=0
        while service_loaded; do
            tries=$((tries + 1))
            if [ "$tries" -ge 15 ]; then note "Uyarı: servis 15 sn içinde yüklü listeden çıkmadı."; PROBLEMS=$((PROBLEMS + 1)); break; fi
            "$SLEEP" 1
        done
    fi
    # Son bakış: önceki bakışla durdurma arasında açılan tünel. Varsa servis geri başlatılır (yardımcı tüneli aynı
    # yoldan yeniden sahiplenir) ve hiçbir şey silinmez.
    detect_tunnels
    if [ -n "$OWN_TUNNELS" ]; then
        note "Servis durdurulurken yardımcının bir VPN tüneli açıktı (pid: $OWN_TUNNELS)."
        if lc bootstrap system "$PLIST"; then
            note "Servis yeniden başlatıldı. Hiçbir şey silinmedi."
        else
            note "Uyarı: servis yeniden başlatılamadı; elle başlatın: sudo launchctl bootstrap system $PLIST_L"
        fi
        note "Önce GateGlance'ten VPN'i kapatın, sonra betiği yeniden çalıştırın."
        exit 1
    fi
fi

say "Dosyalar siliniyor..."
remove_path "$PLIST"
remove_path "$TOOL_DIR"
if [ "$WIPE_VAULT" -eq 1 ]; then
    if [ -d "$SUPPORT_DIR" ]; then
        owner="$("$STAT" -f '%u' "$SUPPORT_DIR")"
        [ "$owner" = "$FILE_UID" ] || die "Destek klasörü root'a ait değil, silinmedi: $SUPPORT_DIR_L"
        remove_path "$SUPPORT_DIR"
    fi
else
    for f in client.json tunnel.log tunnel.pid; do remove_path "$SUPPORT_DIR/$f"; done
    for f in "$SUPPORT_DIR"/.client.json.tmp.* "$SUPPORT_DIR"/.tunnel.pid.tmp.*; do
        if [ -e "$f" ]; then remove_path "$f"; fi
    done
    remove_path "$SUPPORT_DIR/run"
    # Kasa yoksa (hiç oluşmamışsa) boş klasör de kalmasın.
    if [ -d "$SUPPORT_DIR" ]; then "$RMDIR" "$SUPPORT_DIR" 2>/dev/null || true; fi
fi

if right_exists; then
    say "Onay hakkı siliniyor..."
    right_delete || { note "Uyarı: hak silinemedi: security authorizationdb delete $RIGHT"; PROBLEMS=$((PROBLEMS + 1)); }
fi
if right_exists; then note "Uyarı: onay hakkı hâlâ tanımlı: $RIGHT"; PROBLEMS=$((PROBLEMS + 1)); fi

# --- Uygulama (silmeden önce sorulur) -----------------------------------------------------------------------------
if path_exists "$APP_DEST"; then
    delete_app=0
    case "$APP_MODE" in
        sil) delete_app=1 ;;
        koru) delete_app=0 ;;
        *)
            if [ -t 0 ]; then
                printf '%s silinsin mi? [e/H] ' "$APP_L"
                read -r answer || answer=""
                case "$answer" in e|E|evet|Evet) delete_app=1 ;; esac
            else
                say "Uygulama korundu ($APP_L): onay için terminal yok; silmek için --uygulamayi-sil verin."
            fi
            ;;
    esac
    if [ "$delete_app" -eq 1 ]; then
        bundle_id="$("$PLUTIL" -extract CFBundleIdentifier raw -o - "$APP_DEST/Contents/Info.plist" 2>/dev/null || true)"
        if [ "$bundle_id" = "$APP_ID" ]; then
            remove_path "$APP_DEST"
        else
            note "Uyarı: $APP_L GateGlance paketi gibi görünmüyor (kimlik: '${bundle_id:-yok}'); silinmedi."
            PROBLEMS=$((PROBLEMS + 1))
        fi
    else
        say "Uygulama korundu: $APP_L"
    fi
fi

say ""
if [ "$PROBLEMS" -gt 0 ]; then
    note "Kaldırma $PROBLEMS sorunla bitti; yukarıdaki uyarılara bakın. Betik yeniden çalıştırılabilir."
    exit 1
fi
if [ "$WIPE_VAULT" -eq 1 ]; then say "Tamam. Yardımcı ve kasa kaldırıldı."; else say "Tamam. Yardımcı kaldırıldı; kasa korundu."; fi

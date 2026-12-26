#!/bin/bash
# ./build.sh çıktısındaki GERÇEK uygulama paketiyle SSH uçtan uca denemesi. Uygulama deneme kipinde açılır
# (ayrı tercih alanı, GATEGLANCE_ALLOW_MULTIPLE=1, GATEGLANCE_TEST_SSH_HOME=<geçici klasör>): taklit VPN ve sunucu
# hizmeti, ama gerçek oturum katmanı, paketteki gerçek imzalı gg-ssh ve gerçek ssh. Sunucular 127.0.0.1'de bu betiğin
# açtığı, kullanıcı yetkisiyle çalışan geçici sshd'dir. Gerçek ~/.ssh, ~/.gateglance, yardımcı, VPN, sudo, launchctl,
# /Library ve Anahtarlık kullanılmaz; yalnız betiğin başlattığı süreçler PID ile sonlandırılır.
#
#   ./Tests/scripts/uygulama-uctan-uca.sh
#
# Gerekenler: dist/GateGlance.app (./build.sh; GG_TEST_APP ile başka yol verilebilir), ssh, sshd, ssh-keygen, git, nc.
# Sır taramaları yalnız sayım yazar; sırrın kendisi hiçbir çıktıya girmez.
set -uo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C

HERE="$(cd "$(dirname "$0")" && pwd -P)"
REPO="$(cd "$HERE/../.." && pwd -P)"
APP="${GG_TEST_APP:-$REPO/dist/GateGlance.app}"
BIN="$APP/Contents/MacOS/GateGlance"
GGSSH="$APP/Contents/MacOS/gg-ssh"
ME="$(id -un)"

PASS=0
FAIL=0
START_TIME="$(date '+%Y-%m-%d %H:%M:%S')"
T=""
APP_PID=""
SSHD_PID=""
SAMPLER_PID=""
BG_PIDS=""
OUT=""
RC=0

ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  HATA  %s\n' "$1"; [ -z "${2:-}" ] || printf '        %s\n' "$2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "beklenen '$2', gelen '$3'"; fi; }
section() { printf '\n== %s\n' "$1"; }
tail_of() { printf '%s' "$1" | tail -n 3 | cut -c1-200 | tr '\n' '|'; }

[ -d "$APP" ] && [ -x "$BIN" ] && [ -x "$GGSSH" ] || { echo "Uygulama paketi yok: $APP (önce ./build.sh çalıştırın ya da GG_TEST_APP verin)"; exit 2; }
for tool in ssh sshd ssh-keygen scp git nc ps awk grep codesign log defaults; do
    command -v "$tool" >/dev/null || { echo "Gerekli araç yok: $tool"; exit 2; }
done
codesign --verify --deep --strict "$APP" 2>/dev/null || { echo "Paket imzası geçersiz: $APP"; exit 2; }

T="$(/usr/bin/mktemp -d /tmp/ggu.XXXXXX)"
T="$(cd "$T" && pwd -P)"
H="$T/h"                      # deneme ev klasörü (GATEGLANCE_TEST_SSH_HOME)
GGDIR="$H/.gateglance"
CONF="$H/.ssh/config"
W="$T/w"                      # çalışma klasörü (scp, git)
SUITE="com.smtbcn.gateglance.uctan-uca.$$"
SECRET="gg-uctan-uca-$(/usr/bin/uuidgen)"
mkdir -p "$H/.ssh" "$W" "$T/sshd"
chmod 700 "$T" "$H" "$H/.ssh" "$W" "$T/sshd"

# --- Yardımcılar ----------------------------------------------------------------------------------------------------

# Betiğin kendi başlattığı süreçleri PID ile sonlandırır; paketin başlattığı ana bağlantılar yalnız deneme klasörünün
# yolunu taşıyorsa (kendi argümanlarında) silinir.
# Uygulama yolları standartlaştırır (/private/tmp -> /tmp); iki yazım da aranır.
master_pids() {
    ps -axww -o pid=,args= | awk -v dir="$GGDIR/" -v alt="${GGDIR#/private}/" \
        '(index($0, dir) || index($0, alt)) && $0 ~ /\/usr\/bin\/ssh / { print $1 }'
}

stop_pid() {
    local pid="$1" i
    [ -n "$pid" ] || return 0
    kill -0 "$pid" 2>/dev/null || return 0
    kill "$pid" 2>/dev/null
    for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || return 0; sleep 0.1; done
    kill -9 "$pid" 2>/dev/null
}

cleanup() {
    local pid
    stop_pid "$SAMPLER_PID"
    for pid in $BG_PIDS; do stop_pid "$pid"; done
    stop_pid "$APP_PID"
    for pid in $(master_pids); do stop_pid "$pid"; done
    stop_pid "$SSHD_PID"
    defaults delete "$SUITE" >/dev/null 2>&1
    rm -f "$HOME/Library/Preferences/$SUITE.plist" 2>/dev/null
    /bin/rm -rf "$T"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# run_to <saniye> <komut...>: çıktı OUT, çıkış kodu RC; süre dolarsa 124.
run_to() {
    local limit="$1" out="$T/cikti.$RANDOM" pid waited=0
    shift
    "$@" >"$out" 2>&1 </dev/null &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$waited" -ge $((limit * 10)) ]; then
            kill "$pid" 2>/dev/null
            sleep 0.2
            kill -9 "$pid" 2>/dev/null
            wait "$pid" 2>/dev/null
            RC=124
            OUT="$(cat "$out")"
            rm -f "$out"
            return 0
        fi
        sleep 0.1
        waited=$((waited + 1))
    done
    wait "$pid"
    RC=$?
    OUT="$(cat "$out")"
    rm -f "$out"
}

wait_for() { # <saniye> <komut...>: koşul sağlanana kadar yoklar
    local limit="$1" i
    shift
    for ((i = 0; i < limit * 10; i++)); do "$@" && return 0; sleep 0.1; done
    "$@"
}

# İstemci: temiz ortam, HOME deneme klasörü, GG_SSH_DIR deneme soketi (gerçek soket asla kullanılmaz).
CENV=(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$H" LANG=C SHELL=/bin/sh USER="$ME" GG_SSH_DIR="$GGDIR")
cssh() { exec "${CENV[@]}" /usr/bin/ssh -F "$CONF" -o BatchMode=yes "$@"; }
cscp() { exec "${CENV[@]}" /usr/bin/scp -F "$CONF" -o BatchMode=yes "$@"; }
cgit() { exec "${CENV[@]}" GIT_CONFIG_NOSYSTEM=1 GIT_SSH_COMMAND="ssh -F $CONF -o BatchMode=yes" /usr/bin/git "$@"; }

port_open() { nc -z "$1" "$2" >/dev/null 2>&1; }
# Uygulama hazır mı: gg-ssh, kayıtlı Şifreli bir ad için "evet" der (soket dinliyor ve sunucu listesi yüklü).
app_ready() { GG_SSH_DIR="$GGDIR" "$GGSSH" hazirla sunucu3 >/dev/null 2>&1; }

start_app() {
    env -u GATEGLANCE_FAKE_SCENARIO GATEGLANCE_DEFAULTS_SUITE="$SUITE" GATEGLANCE_ALLOW_MULTIPLE=1 GATEGLANCE_TEST_SSH_HOME="$H" \
        "$BIN" >>"$T/uygulama.log" 2>&1 </dev/null &
    APP_PID=$!
    wait_for 15 app_ready  # kalıntı soket dosyası değil, dinleyen ve listeyi yüklemiş uygulama
}

quit_app() { # SIGTERM: uygulama kendi çıkış yolundan geçer
    local pid="$APP_PID" i
    kill -TERM "$pid" 2>/dev/null
    for ((i = 0; i < 80; i++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" 2>/dev/null; return 1; fi
    wait "$pid" 2>/dev/null
    return 0
}

entries_in() { find "$1" -mindepth 1 2>/dev/null | wc -l | tr -d ' '; }

cpu_centis() { # <pid>: toplam CPU süresi, yüzde saniye
    ps -o cputime= -p "$1" 2>/dev/null | awk '{ n = split($1, p, ":"); s = 0; for (i = 1; i <= n; i++) s = s * 60 + p[i]; printf "%d", s * 100 + 0.5 }'
}

# --- Geçici sshd ve anahtarlar --------------------------------------------------------------------------------------
section "Hazırlık"
ssh-keygen -q -t ed25519 -N "" -C "" -f "$T/sshd/host" >/dev/null || { echo "Anahtar üretilemedi"; exit 2; }
ssh-keygen -q -t ed25519 -N "" -C "" -f "$T/sshd/baska-host" >/dev/null
ssh-keygen -q -t ed25519 -N "" -C "" -f "$H/k-acik" >/dev/null
ssh-keygen -q -t ed25519 -N "$SECRET" -C "" -f "$H/k-parolali" >/dev/null
cat "$H/k-acik.pub" "$H/k-parolali.pub" >"$T/sshd/authorized_keys"
chmod 600 "$T/sshd/authorized_keys"
HOSTKEY="$(cut -d' ' -f1,2 "$T/sshd/host.pub")"
OTHERKEY="$(cut -d' ' -f1,2 "$T/sshd/baska-host.pub")"

PORT=""
for _ in 1 2 3 4 5 6; do
    candidate=$((20000 + RANDOM % 20000))
    cat >"$T/sshd/sshd_config" <<EOF
ListenAddress 127.0.0.1
Port $candidate
HostKey $T/sshd/host
AuthorizedKeysFile $T/sshd/authorized_keys
PidFile none
UsePAM no
StrictModes no
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitUserRC no
PermitUserEnvironment no
MaxSessions 10
MaxStartups 64
PerSourcePenalties no
Subsystem sftp /usr/libexec/sftp-server
LogLevel VERBOSE
EOF
    /usr/sbin/sshd -D -e -f "$T/sshd/sshd_config" >"$T/sshd/sshd.log" 2>&1 </dev/null &
    SSHD_PID=$!
    if wait_for 3 port_open 127.0.0.1 "$candidate" && kill -0 "$SSHD_PID" 2>/dev/null; then PORT="$candidate"; break; fi
    stop_pid "$SSHD_PID"
    SSHD_PID=""
done
[ -n "$PORT" ] || { echo "Geçici sshd açılamadı"; exit 2; }
ok "geçici sshd 127.0.0.1:$PORT"

cat >"$H/deneme-sunucular.json" <<EOF
[
 {"alias":"sunucu1","host":"127.0.0.1","port":$PORT,"username":"$ME","mode":"passwordless","hostKeys":["$HOSTKEY"],"keyPath":"$H/k-acik"},
 {"alias":"sunucu2","host":"127.0.0.1","port":$PORT,"username":"$ME","mode":"passwordless","hostKeys":["$HOSTKEY"],"keyPath":"$H/k-parolali","passphrase":"$SECRET"},
 {"alias":"sunucu3","host":"127.0.0.1","port":$PORT,"username":"$ME","mode":"prompt","hostKeys":["$HOSTKEY"]},
 {"alias":"sunucu4","host":"127.0.0.1","port":$PORT,"username":"$ME","mode":"passwordless","hostKeys":["$OTHERKEY"],"keyPath":"$H/k-acik"}
]
EOF
chmod 600 "$H/deneme-sunucular.json"

# İstemci ayarı: GateGlance bloğu (uygulamanın yazdığı biçim) ve sunucu anahtarı sabitlemesi.
cat >"$CONF" <<EOF
# >>> GateGlance >>> (uygulama yönetir; elle değiştirmeyin)
Match exec "test -x '$GGSSH' && '$GGSSH' hazirla '%n'"
  Include "$GGDIR/run/%n.conf"
Match all
# <<< GateGlance <<<
Host *
  UserKnownHostsFile $T/known_hosts
  GlobalKnownHostsFile /dev/null
  StrictHostKeyChecking yes
  IdentityFile none
  ConnectTimeout 5
EOF
printf '[127.0.0.1]:%s %s\n' "$PORT" "$HOSTKEY" >"$T/known_hosts"
chmod 600 "$CONF" "$T/known_hosts"

# Sır taramaları yalnız sayım döndürür; sır hiçbir komutun argümanında geçmez (desen dosya betimleyicisinden okunur).
ps_has_secret() { # çıktı önce değişkene alınır: pipefail altında `grep -q` erken çıkınca ps'in SIGPIPE'ı hata sayılırdı
    local list
    list="$(ps -axww -o args=)"
    grep -qFf <(printf '%s' "$SECRET") <<<"$list"
}
files_with_secret() { grep -rlF --binary-files=text -f <(printf '%s' "$SECRET") "$@" 2>/dev/null | wc -l | tr -d ' '; }

# Olumlu denetim: tarayıcılar sırrı gerçekten buluyor mu (yoksa "0 isabet" hiçbir şey kanıtlamaz).
mkdir "$T/kontrol"
printf 'x %s y\n' "$SECRET" >"$T/kontrol/dosya"
eq "dosya tarayıcısı olumlu denetim" "1" "$(files_with_secret "$T/kontrol")"
rm -rf "$T/kontrol"
/bin/bash -c "sleep 20; :" "$SECRET" &
CONTROL_PID=$!
sleep 0.3
if ps_has_secret; then ok "süreç tarayıcısı olumlu denetim"; else bad "süreç tarayıcısı sırrı bulamadı"; fi
kill "$CONTROL_PID" 2>/dev/null
wait "$CONTROL_PID" 2>/dev/null
: >"$T/ps-isabet"

# Örnekleyici: uygulama ve ssh çalışırken sırrı süreç argümanlarında arar, yalnız isabet sayısını tutar.
(
    while :; do
        if ps_has_secret; then echo 1 >>"$T/ps-isabet"; fi
        sleep 0.1
    done
) &
SAMPLER_PID=$!

# --- Uygulama -------------------------------------------------------------------------------------------------------
section "Uygulama açılışı"
start_app
if app_ready && kill -0 "$APP_PID" 2>/dev/null; then ok "uygulama açıldı, gg-ssh soketi dinliyor"; else bad "uygulama açılmadı" "$(tail_of "$(cat "$T/uygulama.log" 2>/dev/null)")"; exit 1; fi
eq "klasör izni 0700" "700" "$(stat -f '%Lp' "$GGDIR")"

section "Şifresiz sunucu (anahtar): ssh, scp, git"
SECONDS=0
run_to 20 cssh sunucu1 echo tamam-bir
eq "ssh sunucu1 komut (BatchMode)" "0:tamam-bir" "$RC:$(printf '%s' "$OUT" | tail -n 1)"
echo "        ilk bağlantı (ana bağlantı açılışı dahil) ~${SECONDS} sn"
run_to 10 cssh sunucu1 echo tamam-iki
eq "ikinci çağrı aynı ana bağlantıdan" "0:tamam-iki" "$RC:$(printf '%s' "$OUT" | tail -n 1)"
eq "tek ana bağlantı süreci" "1" "$(master_pids | wc -l | tr -d ' ')"
FIRST_MASTER="$(master_pids | head -n 1)"

printf 'veri-%s\n' "$RANDOM" >"$W/kaynak.txt"
run_to 15 cscp "$W/kaynak.txt" "sunucu1:$W/scp-gelen.txt"
if [ "$RC" = 0 ] && cmp -s "$W/kaynak.txt" "$W/scp-gelen.txt"; then ok "scp yükleme"; else bad "scp yükleme" "rc=$RC $(tail_of "$OUT")"; fi
run_to 15 cscp "sunucu1:$W/scp-gelen.txt" "$W/scp-indirilen.txt"
if [ "$RC" = 0 ] && cmp -s "$W/kaynak.txt" "$W/scp-indirilen.txt"; then ok "scp indirme"; else bad "scp indirme" "rc=$RC $(tail_of "$OUT")"; fi

run_to 15 cgit init -q --bare "$W/depo.git"
run_to 20 cgit clone -q "sunucu1:$W/depo.git" "$W/klon"
if [ "$RC" = 0 ] && [ -d "$W/klon/.git" ]; then ok "git clone (ssh üzerinden)"; else bad "git clone" "rc=$RC $(tail_of "$OUT")"; fi
run_to 10 cgit -C "$W/klon" config user.email deneme@example.com
run_to 10 cgit -C "$W/klon" config user.name Deneme
echo icerik >"$W/klon/dosya"
run_to 10 cgit -C "$W/klon" add dosya
run_to 10 cgit -C "$W/klon" -c commit.gpgsign=false commit -q -m ilk
if [ "$RC" != 0 ]; then bad "git commit" "rc=$RC $(tail_of "$OUT")"; fi
run_to 20 cgit -C "$W/klon" push -q origin HEAD:refs/heads/deneme
if [ "$RC" = 0 ]; then ok "git push"; else bad "git push" "rc=$RC $(tail_of "$OUT")"; fi
run_to 20 cgit ls-remote "sunucu1:$W/depo.git"
if [ "$RC" = 0 ] && printf '%s' "$OUT" | grep -q "refs/heads/deneme"; then ok "git ls-remote"; else bad "git ls-remote" "rc=$RC $(tail_of "$OUT")"; fi
eq "bu araçlar sonrası da tek ana bağlantı" "1" "$(master_pids | wc -l | tr -d ' ')"

section "Parolalı anahtar (uygulamanın içinde açılır)"
run_to 25 cssh sunucu2 echo tamam-parolali
eq "ssh sunucu2 (parolalı anahtar)" "0:tamam-parolali" "$RC:$(printf '%s' "$OUT" | tail -n 1)"
eq "iki ana bağlantı" "2" "$(master_pids | wc -l | tr -d ' ')"
# ssh-agent ve ssh-add kullanılmaz; uygulamanın ajan soketi giriş bitince silinir.
eq "deneme klasörüne bağlı ssh-agent ya da ssh-add yok" "0" \
    "$(ps -axww -o args= | awk -v dir="$GGDIR/" -v alt="${GGDIR#/private}/" '(index($0, dir) || index($0, alt)) && $0 ~ /ssh-(agent|add)/' | wc -l | tr -d ' ')"
eq "giriş bitince ajan soket klasörü kalmadı" "0" "$(find "$GGDIR" -mindepth 1 -maxdepth 1 -name 'a-*' 2>/dev/null | wc -l | tr -d ' ')"

section "Şifreli kip ve kapalı durumlar"
BEFORE_MASTERS="$(master_pids | wc -l | tr -d ' ')"
run_to 15 cssh sunucu3 echo gecmemeli
if [ "$RC" != 0 ] && [ "$RC" != 124 ] && ! printf '%s' "$OUT" | grep -q gecmemeli; then ok "Şifreli kipte BatchMode girişi reddedildi (çıkış $RC)"; else bad "Şifreli kipte BatchMode reddi" "rc=$RC $(tail_of "$OUT")"; fi
eq "Şifreli kip ana bağlantı açmadı" "$BEFORE_MASTERS" "$(master_pids | wc -l | tr -d ' ')"

CONN_BEFORE="$(grep -c 'Connection from' "$T/sshd/sshd.log" 2>/dev/null || true)"
run_to 20 cssh sunucu4 echo gecmemeli
if [ "$RC" != 0 ] && [ "$RC" != 124 ] && printf '%s' "$OUT" | grep -q "anahtarı değişti"; then ok "değişen sunucu anahtarı: bağlantı durdu, iletide neden var"; else bad "değişen sunucu anahtarı" "rc=$RC $(tail_of "$OUT")"; fi
# Anahtar değişince uygulama sunucu penceresini açıp "Anahtarı al" taramasını başlatır: sshd'ye ikinci bir bağlantı gelir.
scan_seen() { [ "$(grep -c 'Connection from' "$T/sshd/sshd.log")" -ge $((CONN_BEFORE + 2)) ]; }
if wait_for 8 scan_seen; then ok "uygulama anahtar taramasını kendiliğinden başlattı"; else bad "anahtar taraması başlamadı" "sshd bağlantı sayısı $CONN_BEFORE -> $(grep -c 'Connection from' "$T/sshd/sshd.log")"; fi

section "Boşta CPU"
# Bu noktada ana bağlantılar açık, uygulama boşta.
sleep 1
CPU_A="$(cpu_centis "$APP_PID")"
sleep 5
CPU_B="$(cpu_centis "$APP_PID")"
CPU_DELTA=$((CPU_B - CPU_A))
if [ "$CPU_DELTA" -le 15 ]; then ok "5 sn boşta CPU ${CPU_DELTA} cs (<= 15 cs, ~%3)"; else bad "boşta CPU yüksek" "${CPU_DELTA} cs / 5 sn"; fi

section "Uygulamayı kapatma"
cssh sunucu1 sleep 60 >/dev/null 2>&1 </dev/null &
LONG_SSH=$!
BG_PIDS="$BG_PIDS $LONG_SSH"
sleep 1
MASTERS_BEFORE_QUIT="$(master_pids | tr '\n' ' ')"
SECONDS=0
if quit_app; then ok "uygulama SIGTERM ile kapandı (${SECONDS} sn)"; else bad "uygulama zamanında kapanmadı"; fi
APP_PID=""
gone() { for p in $1; do kill -0 "$p" 2>/dev/null && return 1; done; return 0; }
if wait_for 3 gone "$MASTERS_BEFORE_QUIT"; then ok "ana bağlantı süreçleri kapandı"; else bad "ana bağlantı süreçleri kaldı" "$MASTERS_BEFORE_QUIT"; fi
if wait_for 5 gone "$LONG_SSH"; then ok "açık ssh oturumu bağlantıyla birlikte düştü"; else bad "açık ssh oturumu sürüyor"; fi
if [ ! -e "$GGDIR/s" ]; then ok "gg-ssh soketi silindi"; else bad "gg-ssh soketi duruyor"; fi
eq "ana bağlantı soket klasörü boş" "0" "$(entries_in "$GGDIR/m")"
eq "üretilen ayar dosyaları boş" "0" "$(entries_in "$GGDIR/run")"
eq "onaylı anahtar dosyaları boş" "0" "$(entries_in "$GGDIR/kh")"
run_to 10 cssh sunucu1 echo gecmemeli
if [ "$RC" != 0 ] && ! printf '%s' "$OUT" | grep -q gecmemeli; then ok "uygulama kapalıyken kayıtlı ad eski davranışa döndü (sunucu1 çözülemedi)"; else bad "uygulama kapalıyken ssh" "rc=$RC $(tail_of "$OUT")"; fi

section "Yeniden açılış ve zorla kapatma"
start_app
if app_ready; then ok "uygulama yeniden açıldı"; else bad "uygulama yeniden açılmadı"; fi
run_to 20 cssh sunucu1 echo tamam-yeniden
eq "yeniden açılışta bağlantı kuruldu" "0:tamam-yeniden" "$RC:$(printf '%s' "$OUT" | tail -n 1)"
ORPHANS="$(master_pids | tr '\n' ' ')"
kill -9 "$APP_PID" 2>/dev/null
wait "$APP_PID" 2>/dev/null
APP_PID=""
sleep 0.5
if [ -n "$ORPHANS" ] && ! gone "$ORPHANS"; then ok "zorla öldürülünce ana bağlantı yetim kaldı (temizlik gerekli)"; else bad "yetim ana bağlantı beklenirdi" "$ORPHANS"; fi
start_app
if app_ready; then ok "zorla kapanıştan sonra uygulama yeniden açıldı"; else bad "uygulama açılmadı"; fi
if wait_for 5 gone "$ORPHANS"; then ok "açılışta yetim ana bağlantılar temizlendi"; else bad "yetim ana bağlantılar kaldı" "$ORPHANS"; fi
eq "açılışta ana bağlantı soket klasörü boş" "0" "$(entries_in "$GGDIR/m")"
run_to 20 cssh sunucu1 echo tamam-son
eq "temizlikten sonra yeni bağlantı" "0:tamam-son" "$RC:$(printf '%s' "$OUT" | tail -n 1)"

section "Tek örnek koruması"
# İkinci örnek aynı klasörde: soket dolu, hiçbir dosya ya da süreç temizlenmemeli.
MASTERS_NOW="$(master_pids | tr '\n' ' ')"
env -u GATEGLANCE_FAKE_SCENARIO GATEGLANCE_DEFAULTS_SUITE="$SUITE" GATEGLANCE_ALLOW_MULTIPLE=1 GATEGLANCE_TEST_SSH_HOME="$H" \
    "$BIN" >>"$T/uygulama-ikinci.log" 2>&1 </dev/null &
SECOND_PID=$!
BG_PIDS="$BG_PIDS $SECOND_PID"
sleep 2.5
kill -TERM "$SECOND_PID" 2>/dev/null
for ((i = 0; i < 50; i++)); do kill -0 "$SECOND_PID" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$SECOND_PID" 2>/dev/null; then bad "ikinci örnek kapanmadı"; else ok "ikinci örnek kapandı"; fi
if app_ready && ! gone "$MASTERS_NOW"; then ok "birinci örneğin soketi ve ana bağlantıları yerinde"; else bad "ikinci örnek birincinin dosya ya da sürecine dokundu"; fi
run_to 15 cssh sunucu1 echo hala-var
eq "birinci örnek hâlâ hizmet veriyor" "0:hala-var" "$RC:$(printf '%s' "$OUT" | tail -n 1)"

section "Son kapanış"
if quit_app; then ok "uygulama kapandı"; else bad "uygulama zamanında kapanmadı"; fi
APP_PID=""
if [ ! -e "$GGDIR/s" ]; then ok "gg-ssh soketi silindi"; else bad "gg-ssh soketi duruyor"; fi
eq "son temizlik: ana bağlantı klasörü boş" "0" "$(entries_in "$GGDIR/m")"
eq "kayıt dosyası yok ya da boş" "[]" "$(cat "$GGDIR/surecler.json" 2>/dev/null || echo '[]')"

# --- Sır taramaları (yalnız sayım) -----------------------------------------------------------------------------------
section "Test sırrı taraması"
stop_pid "$SAMPLER_PID"
SAMPLER_PID=""
PS_HITS="$(wc -l <"$T/ps-isabet" 2>/dev/null | tr -d ' ')"
eq "süreç argümanlarında (sürekli örnekleme boyunca) isabet" "0" "${PS_HITS:-0}"
FILE_HITS="$(files_with_secret --exclude=deneme-sunucular.json "$T")"
eq "dosyalarda (deneme sunucu dosyası hariç) isabet" "0" "$FILE_HITS"
PREF_HITS="$(defaults export "$SUITE" - 2>/dev/null | grep -cFf <(printf '%s' "$SECRET") || true)"
eq "uygulamanın tercih alanında isabet" "0" "${PREF_HITS:-0}"
LOG_FILE="$T/birlesik-gunluk.txt"
run_to 60 log show --predicate 'process == "GateGlance"' --start "$START_TIME" --style compact
if [ "$RC" = 124 ] || [ "$RC" != 0 ]; then
    printf '  atla  birleşik günlük okunamadı (rc=%s)\n' "$RC"
else
    printf '%s\n' "$OUT" >"$LOG_FILE"
    LOG_LINES="$(grep -c . "$LOG_FILE" || true)"
    LOG_HITS="$(grep -cFf <(printf '%s' "$SECRET") "$LOG_FILE" || true)"
    eq "birleşik günlükte (GateGlance süreci, ${LOG_LINES:-0} satır) isabet" "0" "${LOG_HITS:-0}"
fi

printf '\nSonuç: %d geçti, %d hata\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]

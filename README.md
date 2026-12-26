# GateGlance

Menü çubuğunda yaşayan, açık kaynaklı bir macOS VPN denetleyicisi. Tek tıkla VPN'i açıp kapatır,
durumu simgenin şeklinden gösterir. Arayüz Türkçedir. Dış bağımlılık yoktur
(Swift Package, SwiftUI + AppKit).

## Durum

İlk sürüm. Gerçek bir VPN ve üç sunucuyla, tek bir Mac'te denendi. Derlenmiş paket dağıtılmıyor; uygulamayı kaynaktan
derleyip kurarsınız (aşağıda). Yardımcı kurulu değilken uygulama deneme kipinde açılır: ağa dokunmaz,
diske profil ya da şifre yazmaz.

## Kurulum

macOS 14 ya da üstü ve [Homebrew](https://brew.sh) gerekir. Depo klasöründe:

```sh
xcode-select --install             # Xcode komut satırı araçları (Swift 5.9+); kuruluysa atlayın
brew install openfortivpn          # 1.24.0 ya da üstü
./build.sh                         # dist/GateGlance.app
sudo ./scripts/yardimci-kur.sh     # uygulamayı /Applications'a, yardımcıyı sisteme kurar; önce özet gösterip sorar
open /Applications/GateGlance.app
```

Güncellemek için VPN'i GateGlance'ten kapatın, uygulamadan çıkın ve son üç komutu yeniden çalıştırın. Kaldırmak için
`sudo ./scripts/yardimci-kaldir.sh`. Her adımın açıklaması ve geri dönüşü: [docs/KURULUM.md](docs/KURULUM.md).

**Apple imza kimliğiniz yoksa** `build.sh` paketi ad-hoc imzalar. Yardımcı bu paketle de çalışacak biçimde yazıldı, ama:

- Yardımcı yalnız kurduğunuz derlemeyi tanır. Her yeni derlemeden sonra `sudo ./scripts/yardimci-kur.sh` yeniden
  çalıştırılmalı; uygulamadaki "Sürümü onayla" bu imzayla çalışmaz.
- Ad-hoc kurulum yalnız geçici klasörde çalışan kurulum testinde denendi. Gerçek kurulum denemesi Developer ID imzasıyla
  yapıldı.

## Ne yapar

- Menü çubuğu simgesi: kapalı, açılıyor, açık, kapanıyor, koptu, hata ve dışarıdan açık durumlarını
  şekille ayırır; rengi menü çubuğuna uyar. Hareketi Azalt açıksa simge hareket etmez. Uygulama simgesinin
  kaynağı `Resources/Icon/` altındadır; `Resources/Icon/build-icon.sh` ile `AppIcon.icns` yeniden üretilir.
- Simgeye sol ya da sağ tık (Ctrl+tık, klavye ve VoiceOver dahil) paneli açar ya da kapatır. Panel tek geniş
  penceredir (760x520 pt; küçük ekranda ekrana sığacak kadar küçülür), simgenin altında açılır. Yalnız Esc ve
  simgeye tıklamayla kapanır; dışarı tıklamak, başka uygulamaya geçmek, dosya seçici ve yönetici onayı kapatmaz.
  Açıkken uygulama Dock'ta ve Cmd+Tab'da görünür, kapanınca yalnız menü çubuğundadır. Yeniden açılınca Ana sayfaya
  döner; yarım kalmış bir form ya da açık bir soru varsa onda devam eder.
- Panelin solu (280 pt) liste, sağı seçilen öğenin ayrıntısı ya da formudur:
  - **Ana sayfa:** listenin en üstündeki satır, panel her açıldığında ilk görünen ekran. VPN bloğu (durum, bağlıyken
    anlık indirme/yükleme hızı, son bir dakikanın grafiği, oturum toplamları), sunucu bloğu (her sunucunun durumu,
    şifresiz sunucuda açık oturum sayısı ve programlar) ve "Son hareketler" (en yeni dört kayıt, "Temizle" düğmesi)
    burada. Hız ve grafik yalnız panel açıkken ve tünel açıkken ölçülür.
  - **VPN ve Sunucular:** iki başlık, her birinin yanında + düğmesi. Satırda durum noktası, ad, tek satır durum
    ve anahtar bulunur; anahtar satırdan bağımsız, tek tıkla hemen çalışır ve yalnız soldadır.
    Satıra tıklamak sağda ayrıntıyı açar.
    Şifreli sunucuda başka bir şey yoksa "Terminalde girerken şifre sorar" yazar. Liste kayar, alt satır sabittir:
    solda sürüm (ve varsa "Deneme kipi" rozeti), sağda Ayarlar (⌘,) ve Çık (⌘Q).
  - **VPN ayrıntısı:** üstte durum kartı: zemini durumun rengini alan kartta kalkan simgesi, durum başlığı ("Bağlı",
    "Bağlanıyor…", "Bağlı değil", "Koptu", "Şifre kabul edilmedi" gibi) ve profil adı. Kartın altında adres, port ve
    kullanıcı adı satırları, sonra "Düzenle" ve "Sil…". Açma anahtarı kartta yoktur, yalnız soldaki listededir.
  - **Süre, İndirilen, Yüklenen:** bağlıyken kartta üç sütun. Süre saniye saniye ilerler. Sayaçlar yalnız GateGlance'in kendi tünelinin ppp arayüzünden okunur (`sysctl` `IFMIB_IFDATA`,
    64 bit, kök gerekmez; `getifaddrs` root olmayan süreçte 4 GB'ta başa sarar ve 1 KB'a yuvarlar) ve yalnız
    panel açıkken 2 saniyede bir yenilenir; panel kapalıyken ölçüm yapılmaz. Tek bir
    açık ppp arayüzü yoksa (hiç ya da birden çok) İndirilen ve Yüklenen sütunları gizlenir. Deneme kipinde
    sahte değer gösterilir.
  - **Sorun aynı kartta:** başlık durumu söyler, altında tek cümle, bir ana düğme ve "Gizle". Yardımcıya
    ulaşılamazsa ana düğme "Yeniden dene"dir: bağlantıyı yeniden kurar, durumu ve profil listesini yeniler,
    VPN bağlamaz. Sertifika karşılaştırması, zorla kapatma onayı ve profil geçiş onayı da kartın içinde açılır. Form ya da
    sunucu ayrıntısı açıkken bekleyen bir geçiş sorusu ya da bildirim varsa sağ sütunun üstünde ince bir şerit çıkar.
  - **Sunucu ayrıntısı:** ad, kip rozeti, durum, kopyalanabilir `ssh ad` komutu, "Bağlantıyı dene" ve sonucu, kip
    seçici, erişim anahtarı, "Düzenle" ve "Sil…". Adres ve kullanıcı adı gösterilmez.
- Formlar (profil, sunucu, içe aktarma), sonuç adımı ve Ayarlar sağ sütunda açılır; üstte "‹ Geri" ve başlık,
  altta sabit düğmeler vardır. Kaydedilmemiş yazı varken Esc, simge, "Geri", başka bir satır ya da Ayarlar
  panelin içinde bir soru kartı açar: "Düzenlemeye dön" (Return) ya da "Kaydetmeden kapat". Silme onayları da aynı
  kartla sorulur; ayrı uyarı penceresi yoktur (dosya seçici panele sayfa olarak bağlanır). Panel kapanırken
  formdaki şifreler silinir. Profil formunda realm ve denetim adresi "Gelişmiş" başlığı altındadır (hata varsa
  kendiliğinden açılır).
- Tasarım: SF yazı tipi, gradyan yok. Simge düğmelerinin tıklama alanı en az 28 pt; hepsinde
  erişilebilirlik etiketi ve ipucu var. Metin kontrastı ≥4,5:1 hedeflenir (ikincil metin ve
  belirgin düğme zemini bunun için ayarlıdır). Hareketi Azalt açıksa geçiş animasyonu yoktur.
- Yanlış şifrede ve sertifika değişiminde kendiliğinden yeniden denemez. Sertifika değişince eski ve
  yeni parmak izi yan yana gösterilir; yeni sertifikaya yalnız onayınızla güvenilir.
- Bağlantı koptuğunda macOS bildirimi gösterir ve kendiliğinden yeniden bağlanmaz.

## SSH

Kayıtlı sunucuya terminalden kısa adla bağlanılır (`ssh sunucu1`); `scp`, `sftp`, `rsync` ve `git` de aynı adla çalışır.
Sunucular panelin "Sunucular" listesinde eklenir, düzenlenir ve kipi değiştirilir.

Ekleme panelin sağ sütununda: **Bu Mac'ten al** (ssh ayarınızdaki sunucular), **Yapıştır** (IP, kullanıcı ve şifre ya da `ssh`
komutu) ya da **Elle**. Sonra Ekle, Kur, dene. `~/.ssh` yalnız bu düğmeye basınca okunur ve hiçbir zaman yazılmaz;
sunucunun parmak izi `known_hosts` ile karşılaştırılır, uyuşmayan kaydedilmez.

- **Şifreli:** terminal her girişte şifreyi sorar, uygulama şifre vermez. Bu kipte `BatchMode=yes` ile giriş
  reddedilir. Adrese giren bir anahtar dosyası varsa (`~/.ssh/config` ya da varsayılan `~/.ssh/id_*`) satırda
  "Anahtarla atlanabilir" uyarısı çıkar.
- **Şifresiz:** bağlantıyı uygulama kasadaki şifre ya da anahtarla açar, terminal o bağlantıyı kullanır. Bu Mac'teki
  her program şifre sormadan bağlanabilir. Sunucu anahtarı onaylanmış olmalıdır; anahtar değişirse bağlantı durur
  ve uygulama (panelde yarım iş yoksa) sunucunun formunu açıp anahtarı yeniden almayı önerir. Yanlış şifre kasadaki değer değişene kadar
  yeniden denenmez.
- **Erişim kapalı:** `ssh` hemen hata verir.

Kurulum gerektirenler:

- Sunucu kayıtları ve sırlar yardımcının kasasında durur. Yardımcı kurulu değilken uygulama deneme kipindedir:
  kayıtlar bellekte, terminalden bağlanılmaz.
- Terminalde kısa adların çalışması için Ayarlar'dan "Terminal bağlantısı" kurulur. `~/.ssh/config` başına birkaç
  satır eklenir, önce yedek alınır; kaldırınca yalnız bu satırlar silinir.

### Ana sayfadaki oturum ve program bilgisi

Bu bilgiler yereldir ve yalnızca bilgi içindir; hiçbir erişim, engel ya da izin kararı bunlara bağlı değildir.

- **Açık oturum sayısı** yalnız Şifresiz sunucularda gösterilir. GateGlance kendi açtığı ana `ssh` sürecinin kontrol
  soketine bağlı kaç soket olduğunu sayar (çekirdeğin süreç tablosundan; komut satırı, ortam, `ps` ya da `lsof`
  okunmaz). Sayı okunamazsa uydurulmaz, "Bağlı" yazılır. Şifreli sunucuda terminal şifreyi kendisi sorduğu için yerelden
  kanıtlanamaz: sayı ve "girdi" kaydı yoktur.
- **Program adı** `ssh` sürecinin üst süreçlerinin yollarından çıkarılır: önce bilinen bir yapay zeka aracı (Claude,
  Codex, Gemini, Cursor), yoksa en dıştaki `.app` paketinin adı (ör. Terminal). Bulunamazsa "Bilinmeyen program". Ad
  taklit edilebilir (herhangi bir program kendini başka bir yoldan başlatabilir); güvenlik kararı değil, okunabilir bir
  etikettir. Tam yol ve komut satırı saklanmaz. Ad çözümü girişi geciktirmez; yanıt gittikten sonra yapılır.
- **Son hareketler:** VPN bağlandı, kapandı, koptu; sunucuya girildi; erişimi kapalı, anahtarı değişmiş ya da
  onaylanmamış sunucuya giriş engellendi (ulaşılamayan sunucu kayıt oluşturmaz).
  Uygulama açılırken görülen ilk VPN durumu ve yardımcıya yeniden bağlanınca gelen ilk durum kayıt sayılmaz. Aynı
  sunucu, tür ve program için 2 sn içindeki ikinci kayıt birleşir. Kayıtlar `~/.gateglance/hareketler.json` dosyasında
  (0600) tutulur: yalnız konunun kimliği, tür, program adı ve tarih. Ad, adres, kullanıcı adı, komut ve yol yazılmaz.
  En çok 50 kayıt vardır. "Temizle" dosyayı siler. Dosya bozuksa, izni genişse ya da sürümü tanınmıyorsa yok sayılır ve
  liste boş başlar. Deneme ve test kiplerinde dosya yazılmaz.

Sınırlar: uygulama kapalıyken kısa adlar çalışmaz (`ssh` eskisi gibi davranır). Bir sunucuda en çok 10 eşzamanlı oturum
açılır. Kendi SSH kütüphanesini kullanan programlar ve kendi `ControlPath` değerini veren araçlar (ör. Ansible)
bu düzenden yararlanamaz. Otomatik testlerde şifre yolu
sahte `ssh` ile, anahtar ve parolalı anahtar yolu yerel bir `sshd` ile sınanır. Ayrıntı:
`docs/ANALIZ.md` bölüm 5.

## Gereksinimler

Derleme ve kurulum için gerekenler "Kurulum" bölümündedir. Terminal bağlantısı (`ssh sunucu1`) için OpenSSH 9.9
ya da sonrası gerekir; uygulama `/usr/bin/ssh -V` ile denetler, eskiyse `~/.ssh/config`e dokunmaz ve nedenini yazar.

## Geliştirme

```sh
swift build        # derleme
swift test         # birim testleri; SSH testleri yerel bir sshd (127.0.0.1, geçici klasör) ile de çalışır
./build.sh         # dist/GateGlance.app
open dist/GateGlance.app
```

`build.sh` yardımcıyı `Contents/Library/HelperTools/` altına koyar; önce yardımcıyı, sonra uygulamayı
hardened runtime ile imzalar. `CFBundleVersion` artan bir derleme numarasıdır (`BUILD` değişkeni). İmza kimliği `GATEGLANCE_SIGN_ID` ortam
değişkeninden ya da depoya girmeyen `.signing.local` dosyasından (tek satır, sertifikanın SHA-1 özeti)
okunur; ikisi de yoksa ad-hoc imzalanır.

Deneme için ortam değişkenleri:

| Değişken | Etki |
|---|---|
| `GATEGLANCE_DEFAULTS_SUITE` | Gerçek tercihlere dokunmadan ayrı bir tercih alanı kullanır. |
| `GATEGLANCE_ALLOW_MULTIPLE=1` | Tek örnek korumasını atlar. |
| `GATEGLANCE_TEST_SSH_HOME` | Yalnız deneme kipinde (ayrı tercih alanı ya da senaryo verilmiş, taklit VPN): gerçek SSH oturum katmanı verilen geçici klasördeki `.gateglance` ve `.ssh/config` ile çalışır, sunucular klasördeki `deneme-sunucular.json` dosyasından gelir. Gerçek ev klasörü ve gerçek `.ssh`/`.gateglance`'e çıkan klasörler reddedilir; yardımcıya bağlanılmaz. |
| `GATEGLANCE_FAKE_SCENARIO` | Sahte hizmetin senaryosu: `success`, `wrongPassword`, `certificateChanged`, `dropsAfter`, `slowDisconnect`, `stuckDisconnect`, `external`. İki örnek profil yükler, bildirim izni istenmez. |

```sh
./Tests/scripts/kurulum-testi.sh        # kurulum betiklerinin geçici klasörde denemesi
./Tests/scripts/uygulama-uctan-uca.sh   # ./build.sh paketiyle SSH uçtan uca (geçici sshd, ~20 sn)
dist/GateGlance.app/Contents/MacOS/GateGlance --snapshot <dizin>   # panelin bütün ekranları ve simgeler PNG (açık/koyu)
GATEGLANCE_FAKE_SCENARIO=success GATEGLANCE_DEFAULTS_SUITE=deneme GATEGLANCE_ALLOW_MULTIPLE=1 \
  GATEGLANCE_SELF_CHECK=panel-click dist/GateGlance.app/Contents/MacOS/GateGlance   # panele süreç içinden gerçek fare olayı
```

## Yapı

- `GateGlanceCore`: AppKit içermeyen mantık (profil, girdi denetimi, durum makinesi, günlük çözümleyici, sahte hizmet, XPC istemcisi).
- `GateGlanceHelperCore`: yardımcının kütüphanesi (kasa, anahtar sağlayıcı, tünel denetleyicisi, istemci politikası, XPC sunucusu).
- `gateglance-helper`: yardımcı ikilisi (yalnız `main`; root değilse hiçbir şey yazmadan çıkar).
- `GateGlanceSSH`: SSH oturum katmanı (ana bağlantılar, `gg-ssh` soketi, `~/.ssh/config` bağlayıcısı, yerel oturum
  ölçümü, program adı ve hareket kayıt dosyası).
- `gg-ssh`: `ssh` ile uygulama arasındaki küçük aracı (`Match exec` ve askpass).
- `GateGlance`: menü çubuğu uygulaması.
- `docs/ANALIZ.md`: mimari, tehdit modeli ve aşamalar.

## Lisans

MIT, bkz. `LICENSE`.

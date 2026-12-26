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
  Açıkken uygulama Dock'ta ve Cmd+Tab'da görünür, kapanınca yalnız menü çubuğundadır. Yeniden açılınca son ekranda
  devam eder.
- Panelin solu (280 pt) liste, sağı seçilen öğenin ayrıntısı ya da formudur:
  - **VPN ve Sunucular:** iki başlık, her birinin yanında + düğmesi. Satırda durum noktası, ad, tek satır durum
    ve anahtar bulunur; anahtar satırdan bağımsız, tek tıkla hemen çalışır. Satıra tıklamak sağda ayrıntıyı açar.
    Şifreli sunucuda başka bir şey yoksa "Terminalde girerken şifre sorar" yazar. Liste kayar, alt satır sabittir:
    solda sürüm (ve varsa "Deneme kipi" rozeti), sağda Ayarlar (⌘,) ve Çık (⌘Q).
  - **VPN ayrıntısı:** üstte durum kartı: zemini durumun rengini alan kartta kalkan simgesi, durum başlığı ("Bağlı",
    "Bağlanıyor…", "Bağlı değil", "Koptu", "Şifre kabul edilmedi" gibi), profil adı ve "Düzenle", sağda anahtar.
    Seçilen profil kartın gösterdiği profil değilse altında profilin kendi bloğu çıkar. En altta "Sil…".
  - **Süre, İndirilen, Yüklenen:** bağlıyken kartta üç sütun. Süre saniye saniye ilerler. Sayaçlar yalnız GateGlance'in kendi tünelinin ppp arayüzünden okunur (`sysctl` `IFMIB_IFDATA`,
    64 bit, kök gerekmez; `getifaddrs` root olmayan süreçte 4 GB'ta başa sarar ve 1 KB'a yuvarlar) ve yalnız
    panel açıkken 2 saniyede bir yenilenir; panel kapalıyken ölçüm yapılmaz. Tek bir
    açık ppp arayüzü yoksa (hiç ya da birden çok) İndirilen ve Yüklenen sütunları gizlenir. Deneme kipinde
    sahte değer gösterilir.
  - **Sorun aynı kartta:** başlık durumu söyler, altında tek cümle, bir ana düğme ve "Gizle". Yardımcıya
    ulaşılamazsa ana düğme "Yeniden dene"dir: bağlantıyı yeniden kurar, durumu ve profil listesini yeniler,
    VPN bağlamaz. Sertifika karşılaştırması, zorla kapatma onayı ve profil geçiş onayı da kartın içinde açılır.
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
swift test         # birim testleri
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
./Tests/scripts/uygulama-uctan-uca.sh   # ./build.sh paketiyle SSH uçtan uca (geçici sshd, ~20 sn)
dist/GateGlance.app/Contents/MacOS/GateGlance --snapshot <dizin>   # panelin bütün ekranları ve simgeler PNG (açık/koyu)
```

## Yapı

- `GateGlanceCore`: AppKit içermeyen mantık (profil, girdi denetimi, durum makinesi, günlük çözümleyici, sahte hizmet, XPC istemcisi).
- `GateGlanceHelperCore`: yardımcının kütüphanesi (kasa, anahtar sağlayıcı, tünel denetleyicisi, istemci politikası, XPC sunucusu).
- `gateglance-helper`: yardımcı ikilisi (yalnız `main`; root değilse hiçbir şey yazmadan çıkar).
- `GateGlanceSSH`: SSH oturum katmanı (ana bağlantılar, `gg-ssh` soketi, `~/.ssh/config` bağlayıcısı).
- `gg-ssh`: `ssh` ile uygulama arasındaki küçük aracı (`Match exec` ve askpass).
- `GateGlance`: menü çubuğu uygulaması.
- `docs/ANALIZ.md`: mimari, tehdit modeli ve aşamalar.

## Lisans

MIT, bkz. `LICENSE`.

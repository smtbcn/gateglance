# GateGlance

Menü çubuğunda yaşayan, açık kaynaklı bir macOS VPN denetleyicisi. Tek tıkla VPN'i açıp kapatır,
durumu simgenin şeklinden ve renginden gösterir. Arayüz Türkçedir. Dış bağımlılık yoktur
(Swift Package, SwiftUI + AppKit).

## Durum

**Geliştirme aşamasında. Henüz gerçek VPN bağlantısı kurmaz.**

Yetkili yardımcı (`gateglance-helper`) yazıldı ve test edildi: şifreli kasa, openfortivpn süreç
denetimi, XPC arayüzü, istemci denetimi. **Kurulumu henüz yok** (kurulum betiği bir sonraki
aşamada gelecek). Yardımcı kurulu değilken uygulama bellekte çalışan sahte hizmetle açılır; panelin
alt satırında "Deneme kipi" rozeti görünür, hiçbir süreç başlatılmaz, ağa dokunulmaz, diske profil ya da şifre
yazılmaz. Yardımcı kurulunca uygulama otomatik olarak ona bağlanır.

## Ne yapar

- Menü çubuğu simgesi: kapalı, açılıyor, açık, kapanıyor, koptu, hata ve dışarıdan açık durumlarını
  hem renkle hem şekille ayırır. Hareketi Azalt açıksa simge yanıp sönmez.
- Simgeye sol ya da sağ tık (Ctrl+tık, klavye ve VoiceOver dahil) paneli açar ya da kapatır.
  VPN panelde profilin anahtarıyla açılıp kapanır.
- Panel yukarıdan aşağıya şöyle kurulur:
  - **Durum kartı:** 40 pt simge karesi (kalkan, durum renginde), durum başlığı ("Bağlı", "Bağlanıyor…",
    "Bağlı değil", "Koptu", "Şifre kabul edilmedi" gibi), altında profil adı, sağda anahtar. Kartta etkin
    profil görünür; yoksa son kullanılan (yalnız kimliği saklanır), o da yoksa ilk profil.
  - **Süre, İndirilen, Yüklenen:** bağlıyken kartta üç sütun. Süre dakika çözünürlüğündedir (ilk dakika
    "az önce"). Sayaçlar yalnız GateGlance'in kendi tünelinin ppp arayüzünden okunur (`sysctl` `IFMIB_IFDATA`,
    64 bit, kök gerekmez; `getifaddrs` root olmayan süreçte 4 GB'ta başa sarar ve 1 KB'a yuvarlar) ve yalnız
    panel açıkken 2 saniyede bir yenilenir; panel kapalıyken ölçüm yapılmaz. Tek bir
    açık ppp arayüzü yoksa (hiç ya da birden çok) İndirilen ve Yüklenen sütunları gizlenir. Deneme kipinde
    sahte değer gösterilir.
  - **Sorun aynı kartta:** başlık durumu söyler, altında tek cümle, bir ana düğme ve "Gizle". Yardımcıya
    ulaşılamazsa ana düğme "Yeniden dene"dir: bağlantıyı yeniden kurar, durumu ve profil listesini yeniler,
    VPN bağlamaz. Sertifika karşılaştırması, zorla kapatma onayı ve profil geçiş onayı da kartın içinde açılır.
  - **Diğer VPN'ler:** başlığın sağında + düğmesi; satırlar ince ayraçlı tek yuvarlatılmış grupta
    (simge, ad, anahtar). Satıra tıklamak ya da klavyeyle seçmek profili düzenler; kalem üzerine gelince
    ve klavye odağında görünür. Adres ve kullanıcı adı panelde gösterilmez. "Sunucular" grubu SSH
    aşamasında aynı `PanelGroup` bileşeniyle eklenecek.
  - **Alt satır:** solda sürüm (ve varsa "Deneme kipi" rozeti), sağda Ayarlar ve Çık simge düğmeleri.
- Profil ve ayar pencereleri aynı gruplu düzendedir; profil penceresinde realm ve denetim adresi
  "Gelişmiş" başlığı altındadır (hata varsa kendiliğinden açılır).
- Tasarım: SF yazı tipi, sistem renkleri, gradyan ve gölge yok. Tıklanan alanlar en az 24 pt, simge
  düğmelerinde erişilebilirlik etiketi ve ipucu var. Metin kontrastı ≥4,5:1 hedeflenir (ikincil metin ve
  belirgin düğme zemini bunun için ayarlıdır). Hareketi Azalt açıksa geçiş animasyonu yoktur.
- Yanlış şifrede ve sertifika değişiminde kendiliğinden yeniden denemez. Sertifika değişince eski ve
  yeni parmak izi yan yana gösterilir; yeni sertifikaya yalnız onayınızla güvenilir.
- Bağlantı koptuğunda macOS bildirimi gösterir ve kendiliğinden yeniden bağlanmaz.

## Gereksinimler

macOS 14 veya üstü, Xcode komut satırı araçları (Swift 5.9+).

## Derleme ve deneme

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
| `GATEGLANCE_FAKE_SCENARIO` | Sahte hizmetin senaryosu: `success`, `wrongPassword`, `certificateChanged`, `dropsAfter`, `slowDisconnect`, `stuckDisconnect`, `external`. İki örnek profil yükler, bildirim izni istenmez. |

```sh
dist/GateGlance.app/Contents/MacOS/GateGlance --snapshot <dizin>   # panelin bütün durumları, pencereler ve simgeler PNG (açık/koyu)
```

## Yapı

- `GateGlanceCore`: AppKit içermeyen mantık (profil, girdi denetimi, durum makinesi, günlük çözümleyici, sahte hizmet, XPC istemcisi).
- `GateGlanceHelperCore`: yardımcının kütüphanesi (kasa, anahtar sağlayıcı, tünel denetleyicisi, istemci politikası, XPC sunucusu).
- `gateglance-helper`: yardımcı ikilisi (yalnız `main`; root değilse hiçbir şey yazmadan çıkar).
- `GateGlance`: menü çubuğu uygulaması.
- `docs/ANALIZ.md`: mimari, tehdit modeli ve aşamalar.

## Lisans

MIT, bkz. `LICENSE`.

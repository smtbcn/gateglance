# GateGlance

Menü çubuğunda yaşayan, açık kaynaklı bir macOS VPN denetleyicisi. Tek tıkla VPN'i açıp kapatır,
durumu simgenin şeklinden ve renginden gösterir. Arayüz Türkçedir. Dış bağımlılık yoktur
(Swift Package, SwiftUI + AppKit).

## Durum

**Geliştirme aşamasında. Henüz gerçek VPN bağlantısı kurmaz.**

Yetkili yardımcı (`gateglance-helper`) yazıldı ve test edildi: şifreli kasa, openfortivpn süreç
denetimi, XPC arayüzü, istemci denetimi. **Kurulumu henüz yok** (kurulum betiği bir sonraki
aşamada gelecek). Yardımcı kurulu değilken uygulama bellekte çalışan sahte hizmetle açılır; panelde
"Deneme kipi" satırı görünür, hiçbir süreç başlatılmaz, ağa dokunulmaz, diske profil ya da şifre
yazılmaz. Yardımcı kurulunca uygulama otomatik olarak ona bağlanır.

## Ne yapar

- Menü çubuğu simgesi: kapalı, açılıyor, açık, kapanıyor, koptu, hata ve dışarıdan açık durumlarını
  hem renkle hem şekille ayırır. Hareketi Azalt açıksa simge yanıp sönmez.
- Simgeye sol ya da sağ tık (Ctrl+tık, klavye ve VoiceOver dahil) paneli açar ya da kapatır.
  VPN panelde profilin anahtarıyla açılıp kapanır.
- Panel: profil listesi, durum, hata ve uyarı kutusu. Adres ve kullanıcı adı panelde gösterilmez.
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
dist/GateGlance.app/Contents/MacOS/GateGlance --snapshot <dizin>   # panel, pencereler ve simgeler PNG (açık/koyu)
```

## Yapı

- `GateGlanceCore`: AppKit içermeyen mantık (profil, girdi denetimi, durum makinesi, günlük çözümleyici, sahte hizmet, XPC istemcisi).
- `GateGlanceHelperCore`: yardımcının kütüphanesi (kasa, anahtar sağlayıcı, tünel denetleyicisi, istemci politikası, XPC sunucusu).
- `gateglance-helper`: yardımcı ikilisi (yalnız `main`; root değilse hiçbir şey yazmadan çıkar).
- `GateGlance`: menü çubuğu uygulaması.
- `docs/ANALIZ.md`: mimari, tehdit modeli ve aşamalar.

## Lisans

MIT, bkz. `LICENSE`.

# GateGlance

Menü çubuğunda yaşayan, açık kaynaklı bir macOS VPN denetleyicisi. Tek tıkla VPN'i açıp kapatır,
durumu simgenin şeklinden ve renginden gösterir. Arayüz Türkçedir. Dış bağımlılık yoktur
(Swift Package, SwiftUI + AppKit).

## Durum

**Geliştirme aşamasında. Şimdilik gerçek VPN bağlantısı kurmaz.**

Bugünkü sürümde arayüz, durum makinesi ve girdi denetimi hazırdır; bağlantılar bellekte çalışan
sahte bir hizmetle taklit edilir ve panelde "Deneme kipi" satırı görünür. Hiçbir süreç başlatılmaz,
ağa dokunulmaz, diske profil ya da şifre yazılmaz (uygulama kapanınca profiller kaybolur).
Gerçek bağlantıyı kuracak yetkili yardımcı sonraki aşamalarda gelecek.

## Ne yapar

- Menü çubuğu simgesi: kapalı, açılıyor, açık, kapanıyor, koptu, hata ve dışarıdan açık durumlarını
  hem renkle hem şekille ayırır. Hareketi Azalt açıksa simge yanıp sönmez.
- Sol tık varsayılan profili açar ya da kapatır; sağ tık (ya da Ctrl+tık) paneli açar.
  VoiceOver ve klavye ile etkinleştirme doğrudan paneli açar.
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

`build.sh` uygulamayı hardened runtime ile imzalar. İmza kimliği `GATEGLANCE_SIGN_ID` ortam
değişkeninden ya da depoya girmeyen `.signing.local` dosyasından (tek satır, sertifikanın SHA-1 özeti)
okunur; ikisi de yoksa ad-hoc imzalanır.

Deneme için ortam değişkenleri:

| Değişken | Etki |
|---|---|
| `GATEGLANCE_DEFAULTS_SUITE` | Gerçek tercihlere dokunmadan ayrı bir tercih alanı kullanır. |
| `GATEGLANCE_ALLOW_MULTIPLE=1` | Tek örnek korumasını atlar. |
| `GATEGLANCE_FAKE_SCENARIO` | Sahte hizmetin senaryosu: `success`, `wrongPassword`, `certificateChanged`, `dropsAfter`, `slowDisconnect`, `external`. İki örnek profil yükler, bildirim izni istenmez. |

```sh
dist/GateGlance.app/Contents/MacOS/GateGlance --snapshot <dizin>   # panel, pencereler ve simgeler PNG (açık/koyu)
```

## Yapı

- `GateGlanceCore`: AppKit içermeyen mantık (profil, girdi denetimi, durum makinesi, günlük çözümleyici, sahte hizmet).
- `GateGlance`: menü çubuğu uygulaması.
- `docs/ANALIZ.md`: mimari, tehdit modeli ve aşamalar.

## Lisans

MIT, bkz. `LICENSE`.

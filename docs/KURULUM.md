# GateGlance kurulum adımları

Sırayla gidin. Her adımın altında, o adımı geri almak için komut var. Hiçbir adım bugün kullandığınız VPN komutuna dokunmaz; GateGlance kurulumu VPN açmaz.

Komutlar depo klasöründen çalıştırılır (`cd gateglance`).

## 1. VPN bölümü

### 1.1 Derle

```
brew install openfortivpn      # kurulu değilse; sürüm en az 1.24.0 olmalı
./build.sh
```

Çıktı `dist/GateGlance.app` olur. `build.sh` imza kimliğini yerel `.signing.local` dosyasından okur; dosya yoksa ad-hoc imzalar. Ad-hoc imzada sürüm tanıtma kapalıdır: her yeni derlemeden sonra 1.3 adımını yeniden çalıştırırsınız.

Geri dönüş: `rm -rf dist .build` (yalnız derleme çıktısını siler).

### 1.2 Betiği oku, sudo'suz dene

```
less scripts/yardimci-kur.sh
./Tests/scripts/kurulum-testi.sh
```

Test yaklaşık 40 saniye sürer; her şeyi geçici klasörde yapar, sisteme yazmaz. İsterseniz betiğin ne yazacağını kendiniz de görebilirsiniz:

```
mkdir /tmp/gg-kok
./scripts/yardimci-kur.sh --deneme-koku /tmp/gg-kok
```

Bu komut `launchctl`, `chown` ve yetkilendirme adımlarını yalnız ekrana yazar.

Geri dönüş: `rm -rf /tmp/gg-kok`

### 1.3 Yardımcıyı kur (sudo)

```
sudo ./scripts/yardimci-kur.sh
```

Betik önce neyi nereye kuracağını, kopyaladığı `openfortivpn` sürümünü ve SHA-256 değerlerini yazar, sonra onay ister. Kurulumdan sonra:

- Uygulama `/Applications/GateGlance.app` olur, sahibi siz olursunuz.
- Yardımcı, `openfortivpn` kopyası ve kütüphaneler `/Library/PrivilegedHelperTools/GateGlance/` altına (root) gider.
- `/Library/Application Support/GateGlance/client.json` yalnız bu uygulama derlemesinin yardımcıyı çağırmasına izin verir.
- `/Library/LaunchDaemons/com.smtbcn.gateglance.helper.plist` servisi tanımlar, servis başlar.
- Hassas işlemler için `com.smtbcn.gateglance.hassas` onay hakkı tanımlanır.

Betik yarıda hata verirse yaptıklarını kendisi geri alır. Çalıştıktan sonra servisin ayakta olduğunu görmek için:

```
sudo launchctl print system/com.smtbcn.gateglance.helper | grep -E 'state|pid'
```

Geri dönüş (kasa korunur, uygulama silinmeden önce sorulur):

```
sudo ./scripts/yardimci-kaldir.sh
```

Yeniden çalıştırmak güncellemedir. Yardımcı açık bir VPN tüneli tutuyorsa betik durur; önce GateGlance'ten VPN'i kapatın. Tünel açıkken bilerek güncellemek için `--acik-tunelle-guncelle` ekleyin.

### 1.4 Uygulamada VPN profilini girin

```
open /Applications/GateGlance.app
```

Menü çubuğundaki simgeye tıklayın, "Profil ekle" düğmesine basın (sonraki profiller için "Diğer VPN'ler" yanındaki +) ve doldurun: ad, adres, port, kullanıcı adı, şifre. Şifreyi yalnız bu pencereye yazın; hiçbir yere kopyalanmaz. Sunucu sertifikası ilk bağlanışta sorulursa parmak izini kendi kayıtlarınızla karşılaştırıp onaylayın.

Geri dönüş: profili uygulamada silin (profil adına tıklayın, "Sil…"), ya da uygulamadan çıkın. Kasa root'a ait dosyada durur; tamamen silmek için `sudo ./scripts/yardimci-kaldir.sh --kasayi-sil`.

### 1.5 Eski VPN'i kapatın, GateGlance ile açın

1. Bugün kullandığınız VPN komutunu kapatmak için kullandığınız yolla kapatın ve bağlantının gerçekten kalktığını görün.
2. GateGlance panelinde profilin anahtarını açın. Durum "Bağlanıyor…" sonra "Bağlı" olmalı.

Başka bir VPN açıkken GateGlance "Başka VPN açık" der ve ikinci bağlantı açmaz; bu beklenen davranıştır. Şifre kabul edilmezse uygulama kendiliğinden yeniden denemez (hesap kilitlenmesin diye); şifreyi düzeltip kendiniz yeniden açın.

Geri dönüş: GateGlance'te anahtarı kapatın, sonra bugün kullandığınız VPN komutuyla açın.

### 1.6 Kontrol

- Panelde durum "Bağlı", simge yeşil.
- Erişmek istediğiniz iç adrese gidebiliyorsunuz.
- Anahtarı kapatınca bağlantı gidiyor ve eski ağ ayarlarınız (rotalar, DNS) geri geliyor.
- GateGlance'i kapatıp açın: VPN açıksa panel hâlâ "Bağlı" göstermeli.

Geri dönüş: yukarıdakilerden biri tutmuyorsa anahtarı kapatın, bugün kullandığınız VPN komutuyla devam edin ve sorunu not edin. Yardımcıyı kaldırmak gerekmez.

### 1.7 Birkaç gün sonra (isteğe bağlı)

Sorunsuz birkaç gün geçtiyse bugün kullandığınız VPN betiğini ve onun Anahtarlık kaydını kaldırabilirsiniz. Bu adım geri alınamaz; önce betiği başka bir klasöre yedekleyin. Bu belge kaldırma komutu vermez; ne sileceğinize siz karar verin.

## 2. bölümle eklenecek: SSH adımları

(Bu başlık SSH aşaması bitince doldurulacak: sunucuları uygulamaya ekleme, `~/.ssh/config` bağlantısı, geri dönüş komutları.)

## Kaldırma

```
sudo ./scripts/yardimci-kaldir.sh                      # servis, dosyalar, onay hakkı; kasa kalır
sudo ./scripts/yardimci-kaldir.sh --uygulamayi-sil     # uygulamayı da sormadan siler
sudo ./scripts/yardimci-kaldir.sh --kasayi-sil         # kasayı da siler (geri alınamaz)
```

Betik GateGlance tüneli açıksa durur. GateGlance dışında açılmış bir VPN'e dokunmaz. Kaldırdıktan sonra `sudo launchctl print system/com.smtbcn.gateglance.helper` "Could not find service" demelidir.

## İlk kurulumda dikkat edilecekler

Bu noktalar sudo'suz test ortamında denenemedi; ilk kurulumda gözleyin ve takılırsanız bildirin:

- Servis başlıyor mu (1.3'teki `launchctl print` çıktısında `state = running`).
- Sürüm tanıtma ya da hassas işlemde çıkan sistem onay penceresi Touch ID (ya da Mac şifresi) soruyor mu; pencere metni işlemi söylüyor mu.
- Kasa anahtarı Secure Enclave ile mi yoksa dosyayla mı oluştu (uygulama ayarlarında görünür).
- Servis durdurulunca ya da güncellenince açık tünelin yaşaması (`AbandonProcessGroup`). Güncellemeyi ilk kez tünel açıkken değil, kapalıyken yapın; `--acik-tunelle-guncelle` ancak bundan sonra kullanılsın.
- Anahtar açıkken yeşil mi; panelde Tab ile gezerken odak halkası görünüyor mu.
- Yardımcı çökerse launchd'nin yeniden başlatıp tüneli sahiplenmesi.

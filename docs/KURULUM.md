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

Test yaklaşık bir buçuk dakika sürer; her şeyi geçici klasörde yapar, sisteme yazmaz. İsterseniz betiğin ne yazacağını kendiniz de görebilirsiniz:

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

Betik önce neyi nereye kuracağını ve kopyaladığı dosyaların SHA-256 değerlerini yazar, sonra onay ister. `openfortivpn` sürümü bu aşamada yalnız Homebrew yolundan (`Cellar/openfortivpn/<sürüm>`) okunur, kopya çalıştırılmaz; yoldan okunamazsa yalnız SHA-256 görünür. Onay verdikten sonra, sistemde hiçbir şey değişmeden önce, kopya sizin kullanıcınızla (`sudo -n -u "#<uid>"`, root değil) `--version` ile bir kez çalıştırılır. Sürüm 1.24.0'dan eskiyse betik hiçbir şeyi değiştirmeden durur. Kurulumdan sonra:

- Uygulama `/Applications/GateGlance.app` olur, sahibi siz olursunuz.
- Yardımcı, `openfortivpn` kopyası ve kütüphaneler `/Library/PrivilegedHelperTools/GateGlance/` altına (root) gider.
- `/Library/Application Support/GateGlance/client.json` yalnız bu uygulama derlemesinin yardımcıyı çağırmasına izin verir.
- `/Library/LaunchDaemons/com.smtbcn.gateglance.helper.plist` servisi tanımlar, servis başlar.
- Hassas işlemler için `com.smtbcn.gateglance.hassas` onay hakkı tanımlanır.

Betik yarıda hata verirse yaptıklarını kendisi geri alır. Onay hakkını yazdıktan sonra hakkı geri okur ve kurulan yardımcıya denetletir (`gateglance-helper --hak-denetle`); yardımcı hakkı kabul etmezse kurulum geri alınır. Servisi başlattıktan sonra ilk gördüğü pid'in 3 saniye sonra hâlâ çalıştığına bakar; servis çöküp yeniden başlıyorsa ya da durduysa yine geri alır. Çalıştıktan sonra servisin ayakta olduğunu görmek için:

```
sudo launchctl print system/com.smtbcn.gateglance.helper | grep -E 'state|pid'
```

Geri dönüş (kasa korunur, uygulama silinmeden önce sorulur):

```
sudo ./scripts/yardimci-kaldir.sh
```

Yeniden çalıştırmak güncellemedir. Yardımcı açık bir VPN tüneli tutuyorsa betik durur; önce GateGlance'ten VPN'i kapatın. Bunun bir atlatma seçeneği yok: güncellemede araç klasörü değişir, yeni yardımcı eski tüneli sahiplenemez ve tünel uygulamadan kapatılamaz. Onay sorusu beklenirken bir tünel açılırsa betik servisi durdurmadan önce bunu görür ve hiçbir şeyi değiştirmeden durur.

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

- Panelde durum "Bağlı", simge dolu (kemerin içinde raflar ve ışık).
- Erişmek istediğiniz iç adrese gidebiliyorsunuz.
- Anahtarı kapatınca bağlantı gidiyor ve eski ağ ayarlarınız (rotalar, DNS) geri geliyor.
- GateGlance'i kapatıp açın: VPN açıksa panel hâlâ "Bağlı" göstermeli.

Geri dönüş: yukarıdakilerden biri tutmuyorsa anahtarı kapatın, bugün kullandığınız VPN komutuyla devam edin ve sorunu not edin. Yardımcıyı kaldırmak gerekmez.

### 1.7 Birkaç gün sonra (isteğe bağlı)

Sorunsuz birkaç gün geçtiyse bugün kullandığınız VPN betiğini ve onun Anahtarlık kaydını kaldırabilirsiniz. Bu adım geri alınamaz; önce betiği başka bir klasöre yedekleyin. Bu belge kaldırma komutu vermez; ne sileceğinize siz karar verin.

## 2. SSH bölümü

Önce 1. bölüm bitmiş olmalı: sunucu kayıtları da yardımcının kasasında durur. Bugün kullandığınız `ssh` adları bu adımlarda değişmez; yalnız uygulamaya aynı adla bir sunucu eklerseniz o ad artık GateGlance'ten geçer. İlk denemede farklı bir ad kullanın (ör. `gg-sunucu1`).

### 2.1 Sunucuyu ekle

Panelde "Sunucular" başlığındaki "Ekle"ye basın, üç yoldan birini seçin:

- **Bu Mac'ten al:** `~/.ssh/config` içindeki sunucular listelenir (yalnız bu düğmeye basınca okunur, dosyalara yazılmaz). İstediklerinizi işaretleyin, gerekirse şifre yazın, "Ekle". Sunucunun parmak izi `known_hosts` ile karşılaştırılır; aynıysa soru çıkmaz, farklıysa kaydedilmez.
- **Yapıştır:** IP, kullanıcı ve şifre ya da `ssh` komutunu kutuya yapıştırın; yalnız eksik alanlar sorulur. İlk bağlanışta parmak izi gösterilir; bilgiyi verenden aldığınız izle karşılaştırıp "Devam et".
- **Elle:** kısa ad, adres, kullanıcı, şifre ya da özel anahtar. Port, kip ve VPN "Gelişmiş" altındadır.

Özel anahtar ed25519, ecdsa ya da rsa olmalı (OpenSSH biçimi). Dosya seçerken pencere `~/.ssh` içinde, gizli dosyalar görünür açılır; `.ppk` (PuTTY) desteklenmez, PuTTYgen'de "Export OpenSSH key" ile kaydedin. Şifreli eski PEM anahtarını `ssh-keygen -p -f <dosya>` ile OpenSSH biçimine çevirin.

- **Şifresiz** (varsayılan): `ssh ad` sormadan girer. Bu Mac'te sizin hesabınızla çalışan her program (yapay zekâ araçları dahil) aynı yoldan girebilir ve o sunucu kullanıcısının bütün yetkisine sahip olur. GateGlance komutları süzmez. Yalnız okuma istiyorsanız sunucuda yazma yetkisi olmayan ayrı bir kullanıcı açıp onu girin.
- **Şifreli:** terminal her girişte şifreyi sorar.

Ekledikten sonra aynı pencerede sonuç adımı açılır: "Bağlantıyı dene" kendiliğinden çalışır ("Çalışıyor" ya da nedeni). Şifresiz kipte ana bağlantı açılır, sunucuda komut çalıştırılmaz. Şifreli kipte yalnız ulaşılabilirlik ve anahtar denetlenir.

Geri dönüş: sunucuya tıklayın, "Sil…".

### 2.2 Terminal bağlantısını kur

Sonuç adımında terminal bağlantısı kurulu değilse "Kur" düğmesi çıkar; Ayarlar > "Terminal bağlantısı" > "Kur…" da aynı işi yapar. Uygulama `~/.ssh/config` başına birkaç satır ekler, önce yedek alır; geri kalanına dokunmaz. Dosya ya da `~/.ssh` yoksa oluşturur (klasör 0700, dosya 0600). OpenSSH 9.9 ya da üstü gerekir (`ssh -V`); sürüm eskiyse uygulama dosyaya dokunmaz ve nedenini yazar.

Elle yedek almak isterseniz:

```
cp -p ~/.ssh/config ~/.ssh/config.elle-yedek     # dosya varsa
```

Geri dönüş: Ayarlar > "Terminal bağlantısı" > "Kaldır…". Dosyayı biz oluşturduysak ve içinde başka bir şey yoksa dosya (ve boşsa klasör) silinir, yani ilk hâle dönülür. Uygulama silinmişse `~/.ssh/config` dosyasının başındaki GateGlance bloğunu (başlangıç ve bitiş satırları dahil) elle silin ya da yedeği geri koyun:

```
cp -p ~/.ssh/config.elle-yedek ~/.ssh/config
```

Yedekten dönmek, yedekten sonra yaptığınız değişiklikleri de siler.

### 2.3 Dene

```
ssh gg-sunucu1
```

- Şifresiz kipte sormadan girmeli, Şifreli kipte şifre sormalı.
- Panelde o sunucunun erişimini kapatın: aynı komut hemen hata vermeli.
- Eski adlarınız (`ssh` ile bugün kullandıklarınız) eskisi gibi çalışmalı.

Uygulama kapalıyken `ssh`, GateGlance hiç yokmuş gibi davranır.

Geri dönüş: 2.2'deki "Kaldır…". Eski `ssh` düzeniniz olduğu gibi durur.

## Kaldırma

Terminal bağlantısını kurduysanız önce uygulamada Ayarlar > "Terminal bağlantısı" > "Kaldır…" deyin; kaldırma betiği `~/.ssh/config` dosyasına dokunmaz.

```
sudo ./scripts/yardimci-kaldir.sh                      # servis, dosyalar, onay hakkı; kasa kalır
sudo ./scripts/yardimci-kaldir.sh --uygulamayi-sil     # uygulamayı da sormadan siler
sudo ./scripts/yardimci-kaldir.sh --kasayi-sil         # kasayı da siler (geri alınamaz)
```

Betik GateGlance tüneli açıksa durur. GateGlance dışında açılmış bir VPN'e dokunmaz. Kaldırdıktan sonra `sudo launchctl print system/com.smtbcn.gateglance.helper` "Could not find service" demelidir.

## İlk kurulumda dikkat edilecekler

Bu noktalar sudo'suz test ortamında denenemedi; ilk kurulumda gözleyin ve takılırsanız bildirin:

- Servis ayakta kalıyor mu. Betik "Servis çalışıyor (pid N)" deyip bittiyse birkaç dakika sonra `sudo launchctl print system/com.smtbcn.gateglance.helper | grep -E 'state|pid|runs'` yine `state = running`, aynı pid ve `runs = 1` göstermeli. `runs` artıyorsa yardımcı çöküp yeniden başlıyordur.
- Onay hakkının sistemdeki hâli. Gerçek kurulumdan sonra salt okuyarak bakın:

  ```
  security authorizationdb read com.smtbcn.gateglance.hassas
  /Library/PrivilegedHelperTools/GateGlance/gateglance-helper --hak-denetle; echo $?
  ```

  İkinci komut sudo istemez ve hiçbir şey yazmaz: `0` uygun, `3` tanım yok, `4` uygun değil. Betik aynı denetimi yaptığı için kurulum bittiyse `0` beklenir; `4` görürseniz hassas işlemler (profilde sunucu ya da sertifika değişikliği, sürüm tanıtma) çalışmaz.

  İlk komutun çıktısında betiğin yazdıkları: `class` user, `group` admin, `shared` false, `timeout` 0, `allow-root` false, `authenticate-user` true, `session-owner` false, `tries` 5 ve `comment`. Sistemin eklemesi beklenenler: `created` ve `modified` (kesirli sayı), `version` (tam sayı), `identifier` (hakkı yazan program, `com.apple.security` olmalı) ve `requirement` (o programın imza şartı, `identifier "com.apple.security" and anchor apple` gibi bir metin). Başka anahtar (`mechanisms`, `rule`, `k-of-n`, `entitled`, `default-prompt` gibi) görünmemeli; görünürse yardımcı hakkı reddeder.

  Bu beklenen değerler çıkarımdır, gerçek bir yazmayla denenmedi. Apple'ın açık kaynak authd kodundaki (Security, `OSX/authd/rule.c`) hakkı dışarı veren işleve ve bu Mac'te başka programların yazdığı hakların salt okunmasına dayanır. Farklı bir alan, tip ya da değer görürseniz iki komutun çıktısını not edip bildirin.
- Sürüm denetiminde kullanıcıya geçiş (`sudo -n -u "#<uid>"`). Root'tan çağrıldığı için parola sormaması beklenir; sudoers ayarı farklıysa betik "çalıştıramadı" deyip hiçbir şey değiştirmeden durur. Böyle olursa iletiyi bildirin.
- Sürüm tanıtma ya da hassas işlemde çıkan sistem onay penceresi Touch ID (ya da Mac şifresi) soruyor mu; pencere metni işlemi söylüyor mu.
- Kasa anahtarı Secure Enclave ile mi yoksa dosyayla mı oluştu (uygulama ayarlarında görünür).
- Servis durdurulunca açık tünelin yaşaması (`AbandonProcessGroup`) ve yardımcı yeniden başlayınca tüneli sahiplenmesi. Güncelleme tünel açıkken her zaman reddedilir.
- Anahtar açıkken yeşil mi; panelde Tab ile gezerken odak halkası görünüyor mu.
- Yardımcı çökerse launchd'nin yeniden başlatıp tüneli sahiplenmesi.

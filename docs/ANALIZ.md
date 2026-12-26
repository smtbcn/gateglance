# GateGlance: analiz ve plan

Tarih: 26.12.2026. Durum: onaylandı. 1a tamam, 1b yazıldı ve test edildi (onay bekliyor), 1c ve sonrası yapılmadı.

İşaretler: **[Ö]** bu Mac'te ölçüldü. **[B]** belgeden veya kaynak koddan okundu. **[T]** tahmin, ilgili aşamada denenecek.

## 1. Önerilen mimari

```
 GateGlance.app (kullanıcı)          gateglance-helper (root, LaunchDaemon)
 ┌───────────────────────┐   XPC    ┌─────────────────────────────────────┐
 │ menü çubuğu, panel,   │ ───────► │ şifreli kasa (yalnız root okur)     │
 │ ayar pencereleri      │ ◄─────── │ VPN aç / kapat / durum              │
 │ SSH ana bağlantıları  │  durum   │ root'a ait openfortivpn kopyası     │
 └───────────▲───────────┘          └──────────────────┬──────────────────┘
             │ yerel soket                             │ şifre: stdin borusu
        gg-ssh (küçük komut)                           ▼
             ▲                                 openfortivpn → pppd
             │ Match exec
   ssh / scp / rsync / git
```

- Menü çubuğu uygulaması MacGlance düzeninde kurulur: Swift Package, SwiftUI + AppKit, `build.sh`, `LSUIElement`, dış bağımlılık yok, macOS 14+, Türkçe arayüz.
- Root yetkisi gereken işi küçük bir yardımcı yapar. Yardımcı bir kez `sudo` ile kurulur, sonra Mac şifresi sorulmaz ve hiçbir yerde saklanmaz.
- Tüm profiller ve şifreler yardımcının kasasında durur. VPN şifresi kasadan doğrudan `openfortivpn`'e gider. Yardımcıda VPN şifresini geri veren bir çağrı bulunmaz.
- `ssh sunucu1` için `~/.ssh/config` dosyasının başına üç satır eklenir. Adres ve kullanıcı bağlantı anında uygulamadan gelir.
- Şifresiz sunucuda bağlantıyı uygulama açar, terminaldeki `ssh` bu hazır bağlantıyı paylaşır. Şifre terminale geçmez ve `BatchMode=yes` çalışır.

## 2. Root yetkisi

| Seçenek | Sonuç |
|---|---|
| **LaunchDaemon yardımcı, `sudo` betiğiyle kurulur** | **Öneri.** İmza türünden bağımsız çalışması bekleniyor [T, 1. bölümde denenecek]. Kaynaktan derleyen herkes kurabilir. |
| `SMAppService.daemon` | Kurulumu daha rahat. Ad-hoc imzayla kayıt hatası bildirilmiş ([Apple forumu](https://developer.apple.com/forums/thread/799910)) [B]. Kesin engel olduğu ölçülmedi: denemek sisteme kayıt eklemek demek. Geliştirici imzalı sürüm çıkarsa yeniden bakılır. |
| sudoers `NOPASSWD` | Elendi. Aynı hesaptaki her süreç komutu çağırabilir, çağıran doğrulanamaz. |
| Her seferinde yönetici onayı | Elendi. Tek tık isteğini karşılamıyor. |

### Homebrew ikilisi neden doğrudan çalıştırılmaz

- `openfortivpn` ve bağlı olduğu OpenSSL kütüphaneleri `/opt/homebrew` altında, kullanıcı tarafından yazılabilir [Ö].
- OpenSSL'in varsayılan ayar klasörü de orada ve yazılabilir [Ö]. Ayar dosyasına eklenen bir satır, sürece yabancı kütüphane yükletiyor. Denemede yüklendi [Ö]. Yalnız ikiliyi kopyalamak bu yüzden yetmez.
- `-c` verilmezse `openfortivpn` yine `/opt/homebrew/etc` altındaki ayarı okur [B].

Alınacak önlemler:

1. Kurulum betiği `openfortivpn`, `libssl` ve `libcrypto` dosyalarını root'a ait `/Library/PrivilegedHelperTools/GateGlance/` altına kopyalar, kütüphane yollarını oraya çevirir ve yeniden imzalar. Taşınmış kopya denendi: çalışıyor, Homebrew'dan kütüphane yüklemiyor, toplam 5,8 MB [Ö].
2. Ortam sıfırdan kurulur. `OPENSSL_CONF=/dev/null` denendi, yabancı kütüphane yüklenmedi [Ö]. `OPENSSL_MODULES`, `OPENSSL_ENGINES` ve `SSL_CERT_FILE` de root'a ait yolları gösterir. `SSL_CERT_DIR` araç klasöründeki root'a ait boş `certs` klasörünü gösterir. Nedeni: openfortivpn 1.24.2 her bağlantıda önce OpenSSL'in varsayılan yollarını yükler (tunnel.c, `SSL_CTX_set_default_verify_paths`), `ca-file` verilse bile. Kopyalanan libcrypto'nun derlemeye gömülü klasörü `/opt/homebrew/etc/openssl@3/certs` kullanıcı tarafından yazılabilir [Ö]; oraya konan bir CA'yı root openfortivpn kabul ederdi. Aynı sırayı uygulayan küçük bir C denemesinde sahte CA ve yerel `openssl s_server` ile: bu klasör `SSL_CERT_DIR` olarak verildiğinde `ca-file` olsa da sahte sunucu kabul edildi, boş klasörle reddedildi [Ö]. Motor yalnız ayarla ya da `user-cert = pkcs11:` ile yüklenir, ikisi de yok; `OPENSSL_ENGINES` ek önlemdir. Vekil (proxy) değişkenleri aktarılmaz.
3. Yardımcı serbest parametre kabul etmez. Uygulama yalnız profil kimliği yollar.
4. Ayarı yardımcı üretir: root'a ait, 0600 izinli, yalnız bilinen alanlar. `pppd-plugin`, `pppd-call`, `pppd-log`, `user-cert`, `insecure-ssl` hiçbir zaman yazılmaz. `ca-file` her bağlantıda yazılır ve değeri yardımcının sabit CA paketidir (`cert.pem`); profilden gelmez. openfortivpn bu paketi varsayılan yollara ek olarak yükler, yükleyemezse bağlanmaz.
5. Girdi denetimi: adres için harf, rakam, nokta, tire; port 1-65535; parmak izi 64 onaltılık karakter; kullanıcı adında satır sonu, denetim karakteri ve `#` yok; hiçbir değer `-` ile başlayamaz. Denetim hem kayıtta hem bağlantı anında yapılır.
6. Betik kopyaladığı sürümü ve SHA-256 değerini gösterir. Homebrew güncellemesi root kopyasını değiştirmez; uygulama sürüm farkını bildirir ve kurulum yeniden istenir.

Kurulum anında Homebrew'daki dosya zaten bozulmuşsa bu önlemler onu yakalamaz.

### Yardımcıyı kim çağırabilir

Kurulum betiği uygulamanın imza şartını root'a ait bir dosyaya yazar. Yardımcı her XPC bağlantısında bu şartı (`setCodeSigningRequirement`) ve kullanıcı numarasını denetler. Şart, Developer ID ile imzalı sürümde bile o derlemenin özetini (`cdhash`) içerir; nedeni aşağıda. `cdhash` içermeyen bir şart kayıtta dursa bile bağlantı kabul edilmez.

Bağlantı kabul edilirken istemcinin süreci pid ile ölçülmez. Ölçüm, istemcinin diskteki ikilisini okur; aynı kullanıcıdaki bir süreç ikilisini silip yerine FIFO koyunca okuma hiç dönmüyordu ve bağlantıları sırayla kabul eden dinleyici kilitleniyordu. Şart denetimini `setCodeSigningRequirement` bağlantının denetim belirtecine bağlı olarak her iletide yapar. Derleme numarası bağlantıda denetlenmez, yalnız sürüm tanıtılırken: eski bir derlemenin özeti kayıtlı `cdhash`'le zaten tutmaz (testle gösterildi).

| İmza | Kaydedilen şart | Yeniden derlemede |
|---|---|---|
| Ad-hoc | O derlemenin özeti (`cdhash`) | Özet değişiyor [Ö]. Her güncellemede `sudo` ile yeniden kurulum gerekir. |
| Developer ID | Ekip kimliği + uygulama kimliği + `cdhash` | Özet değişir. Yeni sürüm sistem onay penceresiyle tanıtılır, `sudo` gerekmez [T, 1c'de denenecek]. |

Ad-hoc imzada yalnız uygulama kimliğine bakmak işe yaramıyor: aynı kimliği taşıyan sahte bir ikili denetimi geçti, `cdhash` şartı ise onu reddetti [Ö]. Uygulama "hardened runtime" ile imzalanır; bununla `DYLD_INSERT_LIBRARIES` enjeksiyonu engellendi [Ö].

Kullanıcının kendi adına kayıtlı bir Developer ID kimliği var [Ö]; geliştirme derlemeleri onunla imzalanacak (karar 1). `build.sh` kimliği depoya girmeyen yerel bir ayardan okur, ayar yoksa ad-hoc imzalar. Bu kimlikle imzalama 1a'da çalıştı [Ö].

### İmza anahtarının aynı Mac'te durması

Developer ID anahtarı kullanıcının Anahtarlığında durur. 1a derlemesi terminalden bu kimlikle, izin penceresi beklemeden imzalandı [Ö]. Yani aynı hesaptaki bir süreç aynı ekip ve uygulama kimliğiyle sahte uygulama imzalayabilir. Yalnız ekip kimliğine bakan bir yardımcı onu gerçek uygulama sanar. Aynı şart, `/Applications` altına geri konan eski ve açıklı bir sürümü de kabul eder.

| Seçenek | Sonuç |
|---|---|
| **`cdhash` sabitleme, yeni sürüme sistem onayı** | **Öneri.** Sahte istemcinin ve eski sürümün özeti tutmaz. Güncellemede bir kez Mac şifresi ya da Touch ID istenir. |
| `cdhash` sabitleme, her güncellemede `sudo` | Aynı koruma, daha zahmetli. Ad-hoc imzada bu kullanılır, sistem onayı çalışmazsa Developer ID'de de buna dönülür. |
| İmza anahtarının her kullanımda sorması | Tek başına yetmez. Bir kez verilen "Her Zaman İzin Ver" korumayı kaldırır, eski sürüm sorununu çözmez. Ek önlem olarak kullanıcıya önerilebilir. |

Yeni sürüm tanıtılırken yardımcı ekip kimliğini de arar ve kayıtlıdan düşük derleme numarasını reddeder. İmza incelemesinden önce paketin içi sınırlı sayıda girdiyle gezilir: yalnız düz dosya, klasör ve paket içini gösteren göreli bağ kabul edilir; FIFO, soket ya da aygıt varsa inceleme başlamaz. İnceleme ayrı bir thread'de ve 30 sn sınırla yürür, aynı anda en çok iki inceleme olur. Ana ikilisi ya da imza kaydı FIFO olan pakette Security çerçevesi süresiz bekliyordu [Ö]; gezintiden sonra araya konan FIFO da artık yalnız o isteği zaman aşımına düşürür.

Uygulamanın yardımcı çağrıları sonsuza dek beklemez: sıradan çağrı 10 sn, sistem onayı bekleyebilen çağrı 5 dk sonra "yardımcıya ulaşılamadı" ile biter. Geç gelen yanıt yok sayılır.

Kullanıcının izniyle, gerçek Developer ID ile imzalanmış istemciler süreçler arası XPC üzerinden denendi (geçici kullanıcı servisi, deneme sonunda kaldırıldı) [Ö]:

| İstemci | Yalnız ekip + kimlik şartı | `cdhash` sabit | Sürüm tanıtma hizmeti |
|---|---|---|---|
| Kayıtlı uygulama | Kabul | Kabul | Sistem onayı ister |
| Aynı imzalı sahte uygulama | **Kabul** | Ret | Sistem onayı ister |
| Aynı imzalı eski sürüm | **Kabul** | Ret | Ret (düşük derleme) |
| Ad-hoc sahte uygulama | Ret | Ret | Ret |

Aynı imzalı sahte uygulama sistem onay penceresini açtırabilir. Kullanıcı kendi başlatmadığı bir pencereyi onaylamamalıdır.

### Hassas işlemlerin onayı yardımcıda denetlenir

Onay yalnız uygulamada sorulsaydı, uygulamanın yerine geçen bir istemci onu atlardı. Bu yüzden onay penceresini yardımcının isteğiyle macOS (Authorization Services) gösterir, sonucu yardımcı doğrular [B, gerçek pencere kurulumdan sonra denenecek]. Yetki kısa ömürlüdür ve başka işleme devredilmez. Kapsamı: yeni uygulama sürümünü tanıtma, sunucuyu Şifresiz yapma, kapalı erişimi açma, kayıtlı SSH şifresini gösterme, güvenilen sertifikayı değiştirme. Var olan sunucuda erişimi yalnız erişim anahtarı (`setAccess`) değiştirir; sunucu penceresinin kaydı kayıtlı değeri korur. Pencere açıkken kip menüden değiştiyse pencere kaydetmek yerine formu yeniler ve bunu söyler.

Kalan sınır: kullanıcı kendi başlatmadığı bir onay penceresini kabul ederse korumalar aşılır. Pencere metni hangi işlemin onaylandığını yazar.

## 3. VPN şifresinin geçişi

`openfortivpn` şifreyi standart girdiden okuyor ve girdi boru olduğunda da çalışıyor [Ö]. Akış:

1. Kullanıcı şifreyi uygulama penceresine yazar, uygulama XPC ile yardımcıya verir.
2. Yardımcı onu kasaya şifreli yazar.
3. Bağlanırken belleğe açar, borudan `openfortivpn`'e yollar ve kendi tamponunu sıfırlar.

Şifre komut satırına, ortam değişkenine, günlüğe veya geçici dosyaya düşmez. Adres ve kullanıcı da 0600 ayar dosyasından gider, `ps` çıktısında görünmez. Pinentry elendi: root adına ek bir program çalıştırmayı gerektirir, faydası yok.

Uygulama belleğindeki kopya Swift/AppKit metin alanlarında kesin olarak silinemez. Pencere kapanınca alan boşaltılır, daha fazlası vaat edilmez.

Tek kullanımlık kod (OTP) isteyen sunucular ilk sürümde desteklenmez; istem görülürse bağlantı "Doğrulama kodu isteniyor, desteklenmiyor" hatasıyla durur.

## 4. Saklama

| Seçenek | Sonuç |
|---|---|
| **Root'a ait şifreli kasa** | **Öneri.** Aynı hesaptaki süreçler dosyayı okuyamaz. Ad-hoc yeniden derleme kasayı bozmaz. |
| Oturum Anahtarlığı (dosya tabanlı) | Elendi. İzin uygulamanın imzasına bağlı; ad-hoc imza her derlemede değiştiği için yeniden izin sorar [T]. Verilen "Her Zaman İzin Ver" onayı başka süreçlere kapı açabilir. |
| Veri koruma Anahtarlığı | Elendi. Ad-hoc imzaya `keychain-access-groups` yetkisi eklenince uygulama açılmıyor, sistem süreci öldürüyor [Ö]. |

Kasa `/Library/Application Support/GateGlance/` altında, 0600 root. İçerik AES-GCM ile şifrelenir, anahtarı Secure Enclave ile sarılır. Anahtar kaydı yazılmadan önce geri açılıp karşılaştırılır; açılamazsa kayıt yazılmaz ve dosya sağlayıcısına düşülür, böylece kasa kalıcı kilitlenmez. Secure Enclave ad-hoc imzalı uygulamada, kullanıcı oturumunda çalıştı [Ö]; 1b'deki anahtar sarma testi de bu Mac'te kullanıcı oturumunda geçti [Ö]. Root yardımcı içinde çalışması [T] (1c'de denenecek); çalışmazsa anahtar root'a ait 0600 dosyada durur.

Şifreleme, diskten veya yedekten kopyalanan kasayı işe yaramaz hale getirir. Aynı hesaptaki süreçlere karşı korumayı dosya sahipliği ve çağıran denetimi sağlar. Mac değişirse kasa taşınamaz, bilgiler yeniden girilir.

Sır olmayan alanlar (ad, adres, kullanıcı) da kasadadır. `UserDefaults` yalnız görünüm tercihlerini tutar.

Hassas işlemler Touch ID ya da Mac şifresi ister; onayı yardımcı doğrular (bölüm 2). Ölçüm anında bu Mac'te biyometri kullanılamıyordu [Ö], o durumda macOS Mac şifresini sorar; uygulama şifreyi görmez.

## 5. `ssh sunucu1` nasıl çalışır

`~/.ssh/config` başına, kullanıcı onayıyla ve yedek alınarak (`config.gateglance-yedek-<tarih>`, 0600) eklenir. Yazmadan önce yeni dosya `ssh -G` ile denetlenir; dosya bir simge bağıysa hedefi düzenlenir. Kaldırma yalnız bu bloğu siler.

OpenSSH 9.9 ya da sonrası gerekir. `Include` içindeki `%n` daha eski sürümlerde açılmaz: blok sessizce hiçbir şey yapmaz, Kapalı ve Şifreli kipler devre dışı kalırdı. Uygulama kurmadan önce ve durumu gösterirken `/usr/bin/ssh -V` okur; sürüm 9.9'dan eskiyse ya da okunamazsa bloğu yazmaz, "Kurulu" demez, nedeni Türkçe yazar. Kurmadan önce ayrıca geçici bir klasörde deneme adı ve işaret değerli (`HostName gg-isaret-<rastgele>.invalid`) bir deneme dosyasıyla aynı biçimdeki blok `ssh -G` ile çalıştırılır; çıktıda işaret yoksa Include okunmuyordur ve dosya yazılmaz. Kaldırma sürümden bağımsız çalışır. CRLF satır sonlu dosyadaki blok tanınır ve kaldırmada geri kalan baytlar aynen kalır. Sağlam ama dosyanın başında durmayan blok için "yerinde değil" denir (kullanıcının önceki satırları onu ezebilir): kurma dokunmaz, Kaldır siler, sonra yeniden kurulur.

```
# >>> GateGlance >>> (uygulama yönetir; elle değiştirmeyin)
Match exec "test -x '/Applications/GateGlance.app/Contents/MacOS/gg-ssh' && '/Applications/GateGlance.app/Contents/MacOS/gg-ssh' hazirla '%n'"
  Include "/Users/<kullanıcı>/.gateglance/run/%n.conf"
Match all
# <<< GateGlance <<<
```

1. `ssh` bağlanmadan önce `gg-ssh hazirla <ad>` çalıştırır. `gg-ssh` `~/.gateglance/s` soketine sorar.
2. Ad kayıtlı değilse, uygulama kapalıysa, paket silinmişse (`test -x` sessizce eşleşmez) ya da uygulama 2 sn içinde yanıt vermezse komut "hayır" der, `ssh` kullanıcının kendi ayarıyla eskisi gibi davranır. Çıktıya satır eklenmez; uygulama yokken ek süre 1 sn'nin altında, donmuş uygulamada en çok ~2 sn.
3. Ad kayıtlıysa uygulama o sunucunun ayarını 0700 klasörde 0600 bir dosyaya yazar, `ssh` okur, dosya 10 sn sonra silinir. Ana bağlantı açılacaksa uygulama önce "kapalı" yer tutucu ayarı yazar ve "bekle" der; açılış bitince (en çok 20 sn) dosyayı gerçek ayarla değiştirir. Böylece ad kayıtlıyken `ssh` hiçbir durumda kullanıcının anahtarlarıyla yedek girişe düşmez.
4. Aynı anda gelen istekler (ör. paralel `git` ya da `rsync`) açılışı birlikte bekler. Soket sunucusu istek satırını okurken en çok 32 bağlantı tutar; satır ayrıştırılınca bu yuva bırakılır, yanıt bekleyenler ayrı bir sayaçla en çok 256'dır.

`%n` kabuktan geçer ve dosya yolunun parçası olur. Bağlantı kurmadan denendi (OpenSSH 10.3) [Ö]:

- `$(...)`, ters tırnak, `;`, `|`, `&`, tırnak, boşluk içeren ve `-` ile başlayan adları `ssh` komutu çalıştırmadan reddediyor.
- `*` adı tırnaksız `%n` ile kabukta dosya adlarına açılıyor. Bu yüzden `'%n'` tırnaklı yazılır.
- `../ad` komuta ulaşıyor. Komut "evet" derse `ssh` klasör dışındaki dosyayı okuyor; `*` da klasördeki başka bir sunucunun ayarını okutuyor.

`gg-ssh` bu nedenle adı `[A-Za-z0-9_][A-Za-z0-9._-]{0,63}` dışında uygulamaya hiç sormaz; uygulama adı kayıtlı kısa adlarla birebir karşılaştırır ve dosya yolunu kayıttan üretir. Yalnız büyük/küçük harfle ayrılan iki kayıt varsa ikisi de "kapalı" ayar alır (macOS dosya sistemi bu iki dosyayı ayırmaz). `ProxyCommand` ve `Match exec` kullanıcının `$SHELL`'iyle çalışır; üretilen satırlar bash, zsh ve fish (3.0 ve sonrası) için aynı anlamı taşıyan tek tırnaklı biçimdedir.

Dosyada şifre veya anahtar olmaz. Adres, kullanıcı ve port kısa süre diskte durur; bunları `ssh -G sunucu1` da gösterir. Yani bu alanlar terminalden gizlenmiş sayılmaz.

### Deneme sonuçları (127.0.0.1, geçici `sshd`) [Ö]

| Deneme | Sonuç |
|---|---|
| `Match exec` içinde üretilen dosyanın aynı anda `Include` edilmesi | Çalıştı |
| Bilinmeyen ad | Normal `ssh` davranışı |
| `SSH_ASKPASS` + `REQUIRE=force`, `BatchMode` yok | Çalıştı |
| `SSH_ASKPASS` + `BatchMode=yes` | Çalışmadı |
| Hazır ana bağlantı üzerinden `BatchMode=yes` ile `ssh`, `scp`, `rsync`, `git` | Dördü de çalıştı |
| Aynı ana bağlantıda 8 paralel oturum | 8/8 |
| Aynı ana bağlantıda 20 paralel oturum | 10/20; sınır sunucudaki `MaxSessions` (varsayılan 10) |
| Ana bağlantıyı kapatma (`-O exit`) | Açık oturumlar da kapandı |
| Anahtarı uygulamanın içindeki ajanla yalnız ana `ssh`'a imzalatma: ed25519, ecdsa, rsa ve parolalı ed25519 | Çalıştı; `ssh-agent`/`ssh-add` başlatılmadı |
| Ajan soketini bilen başka süreç (`ssh-add -l`, ham imza isteği) | Yanıtsız kapatıldı; giriş yine başarılı |
| Ajan soketi aynı hesaptan sahte dinleyiciyle değiştirildi | Sahte uca anahtar baytı gitmedi; `ssh` imza alamadı, giriş başarısız |
| Ana bağlantı açılırken 40 eşzamanlı `gg-ssh hazirla` | 40/40 "evet" |
| `gg-ssh` benzeri basit betiğin her `ssh` çağrısına eklediği süre | Yaklaşık 5 ms |

Şifreyle kimlik doğrulayan gerçek bir sunucu hâlâ denenmedi: root olmayan `sshd` Mac hesabının şifresini doğrulayamıyor, bu Mac'te Docker imajı ve paramiko da yok. Testlerde anahtar ve parolalı anahtar yolu gerçek `sshd`'ye girilerek, şifre yolu ise askpass'i gerçek `ssh` gibi kendi çocuğu olarak çağıran sahte bir `ssh` ile sınanıyor. Şifre kabul eden yerel bir test sunucusu hâlâ açık iş.

#### Gerçek paketle uçtan uca (`Tests/scripts/uygulama-uctan-uca.sh`) [Ö]

`./build.sh` çıktısındaki imzalı uygulama, gömülü `gg-ssh` ile, deneme kipinde (taklit VPN ve sunucu hizmeti, gerçek oturum katmanı, `GATEGLANCE_TEST_SSH_HOME`) açılır; sunucu 127.0.0.1'deki geçici `sshd`'dir. Tüm `ssh` çağrıları `-F` ve temiz ortamla yapılır. Betik yaklaşık 20 sn sürer (derleme hariç). Son koşuda 49 denetimin hepsi geçti:

| Deneme | Sonuç |
|---|---|
| `ssh sunucu1 komut`, `BatchMode=yes` | Çalıştı; ikinci çağrı aynı ana bağlantıdan, ana bağlantı sayısı 1 |
| `scp` yükleme ve indirme, `git clone`, `push`, `ls-remote` | Çalıştı; ana bağlantı sayısı yine 1 |
| Parolalı anahtar (uygulamanın içinde açılır) | Çalıştı; ana bağlantı 2. `ssh-agent`/`ssh-add` başlatılmadı, ajan soket klasörü giriş bitince silindi |
| Şifreli kipte `BatchMode=yes` | Reddedildi (çıkış 255), ana bağlantı açılmadı |
| Kayıtlı anahtardan farklı sunucu anahtarı | Bağlantı durdu, ileti "anahtarı değişti" dedi; uygulama sunucu penceresinde "Anahtarı al" taramasını kendiliğinden başlattı (sshd'ye ikinci bağlantı geldi) |
| Uygulama SIGTERM ile kapanınca | 1 sn içinde çıktı; ana bağlantılar, açık `ssh` oturumu, soket, ayar ve anahtar dosyaları temizlendi; kayıtlı ad eski davranışa döndü |
| Uygulama `kill -9` ile öldürülünce | Ana bağlantı yetim kaldı; yeniden açılışta kayıt dosyasındaki süreç sonlandırıldı, klasörler temizlendi, yeni bağlantı çalıştı |
| Aynı klasörde ikinci örnek | Soket dolu, ikinci örnek kendiliğinden kapandı; birincinin soketi ve ana bağlantıları yerinde kaldı |
| Test sırrı (`ps` sürekli örneklenerek, dosyalar, tercih alanı, birleşik günlük) | 0 isabet; tarayıcıların sırrı bulduğu olumlu denetimle gösterildi |
| Boşta CPU (5 sn, iki ana bağlantı açık) | 0 cs |

### Seçenekler

| Seçenek | Sonuç |
|---|---|
| **`Match exec` + `Include` + uygulamanın açtığı ana bağlantı** | **Öneri.** Sistem `ssh`'ını kullanan her araçta çalışır, `BatchMode` sorununu çözer, terminale şifre vermez. |
| `ProxyCommand` | Tek başına yetmez. Kullanıcı adını ve kimlik doğrulamayı değiştiremez. |
| PATH'e konan `ssh` sarmalayıcısı | Elendi. `/usr/bin/ssh` yazan araçlar atlar. |
| Terminalde `SSH_ASKPASS` | Elendi. `BatchMode=yes` ile çalışmaz, şifre aynı hesaptaki sürece verilmiş olur. Yalnız uygulamanın kendi açtığı ana bağlantıda kullanılır. |
| Terminale açık bir ssh-agent soketi | Elendi. Şifreyle girilen sunucularda işe yaramaz, soketi bilen her süreç imza alır. Anahtarlı sunucuda yalnız ana bağlantı açılırken uygulamanın içindeki tek anahtarlı ajan çalışır (aşağıda), giriş bitince kapanır. |

### Kipler

| | Şifreli | Şifresiz | Erişim kapalı |
|---|---|---|---|
| Üretilen ayar | `PubkeyAuthentication no`, `IdentityAgent none`, `IdentityFile none`, `ControlPath none`, yalnız şifre yöntemleri | `ControlPath` = uygulamanın ana bağlantısı, `BatchMode yes`, yedek giriş yöntemleri kapalı | Adres yazılmaz, hemen hata veren `ProxyCommand` |
| `ssh sunucu1` | Terminal şifreyi sorar | Kendiliğinden girer | "GateGlance: 'sunucu1' için erişim kapalı. Uygulamadan açabilirsiniz." |
| `BatchMode=yes` | Hata verir, istenen davranış bu | Çalışır | Hata verir |
| Kasadaki şifre ya da anahtar | Bağlantı için verilmez | Şifreyi yalnız uygulamanın başlattığı ana `ssh` alır; anahtar uygulamadan çıkmaz, yalnız imza verilir | Verilmez |

Sunucu anahtarı onaylıysa ayar `HostKeyAlias gg-<kimlik>`, uygulamanın yazdığı tek satırlık `UserKnownHostsFile` ve `StrictHostKeyChecking yes` içerir; anahtar değişirse bağlantı durur. Şifreli kayıtta onaylı anahtar yoksa bu satırlar yazılmaz ve `ssh`'ın normal sorusu kalır. Hiçbir üretilen ayar `StrictHostKeyChecking no`/`accept-new` içermez.

Ana bağlantı ilk `ssh` çağrısında açılır; ayar dosyası değil, `ssh -F /dev/null` ve komut satırı seçenekleriyle kurulur, kullanıcının ayarı karışmaz. Askpass isteğini yanıtlamadan önce uygulama sırayla denetler: numara açık bir denemeye ait mi, soran sürecin ebeveyni o deneme için başlatılan ana `ssh` mi (pid ve başlangıç zamanı), soran süreç derlemede Info.plist'e yazılmış özetle imzalı `gg-ssh` mi, istem şifre sorusu mu (anahtar parolası, evet/hayır ve parmak izi soruları hiç yanıtlanmaz). Sır bir kez verilir. Yanlış ebeveynden gelen istek denemeyi bozmaz; özet tutmazsa deneme biter ve ayar "şifre aktarılamadı" iletisiyle kapanır. Yanlış şifre ya da parola kasadaki değer değişene kadar yeniden gönderilmez (hesap kilitlenmesin).

Anahtarlı girişte `ssh-agent` ve `ssh-add` kullanılmaz. Anahtar kasadan uygulamaya gelir ve uygulamanın içinde açılır: openssh-key-v1 (şifresiz ya da bcrypt + aes256-ctr, aes256-cbc, aes256-gcm@openssh.com; aes128/192 türevleri de), ed25519 ve ecdsa nistp256/384/521 (CryptoKit), rsa (Security; yalnız rsa-sha2-256/512, SHA-1 yok); şifresiz PKCS#1, PKCS#8 ve SEC1 PEM de okunur. bcrypt_pbkdf OpenBSD'den Swift'e aktarıldı (lisans notu dosya başında), OpenBSD'nin bilinen değerleri ve ssh-keygen'in ürettiği parolalı anahtarlarla sınandı. Şifreli eski PEM, şifreli PKCS#8, DSA, güvenlik anahtarı (`sk-*`), PuTTY, chacha20 ile şifrelenmiş ya da 1024'ten çok KDF turlu anahtar açıkça reddedilir; ileti `ssh-keygen -p` ile çevirmeyi ya da yeni anahtar üretmeyi söyler. Aynı denetim anahtar kaydedilirken başlıktan yapılır. Bozuk, kesik ya da kocaman uzunluk alanlı girdi sınır denetimleriyle "bozuk" sayılır.

Ana bağlantı açılırken uygulama `~/.gateglance/a-<rastgele>/` (0700) altında 0600 bir soket açar ve ajan protokolünden yalnız kimlik listesini (11 → 12) ve imzayı (13 → 14) yanıtlar; anahtar ekleme, silme, kilit ve `session-bind@openssh.com` dahil her ileti FAILURE alır. Soket, `ssh` başlatılıp kimliği (pid, başlangıç zamanı, yol) kaydedilene kadar bağlantı kabul etmez; bekleyen bağlantılar çekirdek kuyruğunda durur, yarış olmaz. Her bağlantıda karşı uç denetim belirtecinden okunur; başlatılan ana `ssh` değilse yanıtsız kapatılır. Giriş bitince (ana bağlantı hazır ya da başarısız) soket ve klasör silinir, açık bağlantılar kesilir, anahtar baytları sıfırlanır ve nesneler bırakılır. CryptoKit ve SecKey'in kendi iç kopyaları uygulamanın denetiminde değildir; onlar nesne bırakılınca çerçevenin silmesine kalır. Anahtar diske ve komut satırına yazılmaz. Parola yanlışsa sunucuya hiç gidilmez ve kasadaki değer değişene kadar yeniden denenmez; desteklenmeyen ya da bozuk anahtarda engel konmaz, ayar "anahtar okunamadı" iletisiyle kapanır.

Kayıtlı ama ana bağlantısı açılamayan sunucu (ulaşılamıyor, zaman aşımı, yanlış şifre, anahtar değişti, anahtar okunamadı) nedenini söyleyen "kapalı" ayar alır; `ssh` istem beklemeden hata verir. Açılış sürerken sunucu kapatılırsa açılış iptal edilir, başlatılmış `ssh` sonlandırılır ve durum kapalı kalır. Uygulama durdurulunca yanlış şifre engelleri de silinir: yeniden başlayınca kayıtlı sır bir kez daha denenir.

Sınırlar:

- 10'dan fazla eşzamanlı oturumda fazlası reddedilir. Gerekirse sunucu başına ikinci ana bağlantı açılır.
- OpenSSH 9.9'dan eski `ssh` ile bağlantı kurulmaz (yukarıda).
- Kendi `ControlPath` değerini veren araçlar (ör. Ansible'ın `-o ControlPath=...` seçeneği) Şifresiz sunucuda çalışmaz: komut satırı ayardaki ana bağlantı yolunu ezer, yedek giriş yöntemleri kapalı olduğu için giriş başarısız olur. `gg-ssh`'in "ana bağlantı açık değil" iletisi bunu söyler; çözüm o seçeneği kaldırmaktır.
- Aynı hesaptaki bir süreç ajan klasörüne yazabildiği için soketi kendi dinleyicisiyle değiştirebilir. Uygulama sokete bir şey yollamadığından anahtar ele geçmez; yalnız o giriş başarısız olur.
- Uygulama kapalıyken kayıtlı adlar GateGlance üzerinden çalışmaz; `ssh` kullanıcının kendi ayarıyla eskisi gibi davranır. `gg-ssh` uygulamayı başlatmaz.
- Uyku ve ağ değişikliğinde kopan ana bağlantı `ServerAliveInterval 10`, `ServerAliveCountMax 3` ile en geç ~30 sn'de fark edilir; sonraki `ssh` yenisini açar.
- Kendi SSH kütüphanesini kullanan programlar (bazı veritabanı ve FTP istemcileri) bu düzenden yararlanamaz.
- Uygulama çıkarken (Çık ya da SIGTERM) ana bağlantıları, soketi ve üretilen dosyaları en çok ~3 sn içinde temizler. Zorla öldürülürse sonraki açılış kayıt dosyasındaki (pid, başlangıç zamanı ve yol birebir tutan) süreçleri sonlandırır. Soketi başka bir kopya tutuyorsa ikinci kopya hiçbir dosyaya ya da sürece dokunmaz, panelde "başka bir kopya açık" yazar.
- "Anahtarla atlanabilir" uyarısı Şifreli sunucularda `~/.ssh/config`te adrese giren, dosyası duran `IdentityFile` satırını ve ssh'ın varsayılan denediği `~/.ssh/id_rsa`, `id_ecdsa`, `id_ed25519` gibi özel anahtar dosyalarının varlığını sayar (yalnız `stat`, içerik okunmaz). Ajandaki anahtarlar görülmez.

## 6. Tehdit modeli

Varsayılan karşı taraf: kullanıcıyla aynı Mac hesabında çalışan, terminal kullanabilen, root olmayan bir süreç. Yapay zekâ aracı bu gruptadır.

**Engeller**

- VPN şifresini okumayı. Kasa root'a ait, yardımcıda şifreyi döndüren çağrı yok.
- Şifresiz sunucunun şifresini veya özel anahtarını terminalden istemeyi. Terminal açık bağlantıyı kullanır, sırrı görmez.
- Şifreli sunucuya `ssh sunucu1` ile şifresiz girmeyi.
- Şifresiz sunucunun anahtarını uygulamanın ajanından almayı ya da ona imza attırmayı. Soketi bilen başka süreç yanıt alamaz, giriş bitince soket kalmaz.
- Yardımcıya başka bir programdan komut vermeyi. Aynı Developer ID ile imzalanmış sahte uygulama ve geri konan eski sürüm de buna dahildir. Denendi (bölüm 2) [Ö].
- Yardımcı üzerinden root yetkisi almayı.
- Diskten veya yedekten kopyalanan kasayı başka makinede açmayı.

**Engellemez**

- `~/.ssh` içinde sunucunun anahtarı kaldıkça `ssh -i anahtar kullanıcı@adres` ile girişi. Kip ayarı komut satırından eziliyor [Ö]. Şifreli kipin gerçekten bağlayıcı olması için o anahtar bu klasörden kaldırılmalı ya da sunucudaki `authorized_keys` satırı silinmeli. Uygulama uyuşan anahtar bulursa sunucunun yanında "Anahtarla atlanabilir" uyarısı gösterir.
- Şifresiz sunucuda aynı hesaptaki her sürecin bağlanmasını. Kip bunun için var; program ayırt edilmez.
- Şifreyi başka yerden bilen birinin onu terminale yazmasını (sohbet geçmişi, not dosyası, eski betikler).
- Kullanıcının yazdığı şifreyi klavye izleme, ekran okuma veya sahte `ssh` ile yakalamayı. Şifre, denetlenen bir terminale yazılırsa o terminali yöneten süreç görebilir.
- Erişilebilirlik izni olan bir sürecin GateGlance düğmelerine tıklamasını. VPN'i açıp kapatabilir; hassas işlemler ayrıca sistem onayı ister.
- `~/.ssh/config` satırlarının silinmesini veya değiştirilmesini. Bu durumda sır sızmaz, kayıtlı ad çalışmaz.
- Kullanıcının, kendi başlatmadığı bir sistem onay penceresini kabul etmesini.
- Root yetkisi almış bir süreci. Mac şifresini bilen veya açık `sudo` oturumunu kullanan süreç her şeyi yapabilir.

VPN şifresini Anahtarlık'a `security` komutuyla yazan betiklerden geçişte eski kayıt silinmelidir. Böyle bir kayda varsayılan olarak aynı komut sormadan erişir [T, sır okumamak için denenmedi]; kayıt durdukça terminal kullanan bir süreç şifreyi oradan alabilir.

## 7. VPN durumları

Durumlar: Kapalı, Açılıyor, Açık, Kapanıyor, Koptu, Hata, Dışarıdan açık. Yardımcı durumu `openfortivpn` günlük satırlarından ve sürecin yaşayıp yaşamadığından çıkarır. Günlük root'a ait 0600 dosyadır, her bağlantıda sıfırlanır, arayüze sadeleştirilmiş ileti gider.

| Olay | Davranış |
|---|---|
| `Tunnel is up and running` satırı [B] | Açık, simge dolu |
| Yanlış şifre (`Could not authenticate`) [B] | Hata. Kendiliğinden yeniden denenmez, hesap kilitlenmesin. |
| Sertifika değişti (`certificate validation failed`) [B] | Hata. Eski ve yeni parmak izi yan yana gösterilir, yenisi ancak kullanıcı onayıyla kaydedilir. |
| Uyku-uyanma, ağ değişimi | Süreç ve `ppp` arayüzü denetlenir. Kopmuşsa "Koptu": simgede ünlem çıkar ve macOS bildirimi gelir. Kendiliğinden yeniden bağlanmaz. |
| Tünel sessizce ölür | `openfortivpn`, `pppd`'yi canlılık denetimi olmadan başlatıyor [B]. Profile isteğe bağlı "denetim adresi" (adres:port) eklenir; yanıt yoksa simgede üç nokta çıkar. |
| Uygulama çöker veya kapanır | VPN açık kalır, uygulama açılınca durumu yardımcıdan alır. |
| Yardımcı çöker | launchd yeniden başlatır. Tünel sürer, yardımcı süreci kayıtlı numara ve başlangıç zamanıyla yeniden sahiplenir. Sahiplenme, aynı süreçte denetleyici yeniden kurularak sahte süreçle denendi [Ö]; launchd yeniden başlatması 1c'de denenecek [T]. |
| Kapatma | Yalnız kendi başlattığı sürece SIGTERM. `openfortivpn` rotaları geri alır [B]. 10 saniyede kapanmazsa uyarı çıkar; zorla kapatma rota temizliğini atlattığı için ayrıca sorulur. |
| Terminalden bir betikle açılmış VPN | Root süreci olduğu halde ad ve yoluyla tanınıyor [Ö]. "Dışarıdan açık" gösterilir. Uygulama onu kapatmaz ve ikinci bağlantı açmaz. |

Aynı anda tek VPN açılır; başka profil seçilirse önce açık olanı kapatmak için sorulur.

## 8. Veri modeli

```
Kasa          { sürüm, vpn: [VPNProfili], sunucular: [Sunucu] }

VPNProfili    { id, ad, adres, port, kullanıcı, şifre*, parmakİzleri[],
                realm?, denetimAdresi? }

Sunucu        { id, kısaAd, adres, port, kullanıcı, şifre*?, özelAnahtar*?,
                anahtarParolası*?, sunucuAnahtarları[], kip: şifreli|şifresiz,
                erişimAçık, vpnProfilId? }
```

`*` sırdır. Yardımcı listede yalnız "kayıtlı / kayıtlı değil" bilgisini verir. Şifreli kipte şifreyi kaydetmek isteğe bağlıdır, önerilen boş bırakmaktır. Kısa ad harf, rakam, nokta, tire ve alt çizgiyle sınırlıdır.

Yardımcı çağrıları: `liste`, `vpnKaydet`, `vpnSil`, `vpnAç(id)`, `vpnKapat`, `durum`; 2. bölümde `sunucuKaydet`, `sunucuSil`, `kipDeğiştir`, `sunucuSırrı(id)`. Sonuncusu yalnız imzası doğrulanmış uygulamaya, erişimi açık ve Şifresiz sunucular için yanıt verir. Kayıtlı şifreyi gösterme ayrı bir çağrıdır; yardımcı sistem onayını doğrulamadan yanıt vermez.

## 9. Ekranlar

1. **Menü çubuğu simgesi.** Tünel kemeri; rengi sistem verir, durum şekille ayrılır. Kapalı: boş kemer. Açılıyor: raflar dolar. Açık: dolu kemer, ışık yanık. Koptu: ünlem. Yanıt yok: üç nokta. Hata: çarpı. Dışarıdan açık: dolu kemerde ok. Sol ya da sağ tık paneli açar/kapatır; VPN yalnız paneldeki anahtarla açılıp kapanır.
2. **Panel** (tek geniş pencere, 760x520 pt). Solda VPN profilleri ve SSH sunucuları listesi (ad, durum, anahtar), en altta Ayarlar ve Çıkış; sağda seçilen öğenin ayrıntısı.
3. **VPN profili formu (panelin sağ sütunu).** Ad, adres, port, kullanıcı, şifre, parmak izi, denetim adresi.
4. **Sunucu formu (panelin sağ sütunu).** Kısa ad, adres, port, kullanıcı, kip, şifre, anahtar yükleme, varsa "Anahtarla atlanabilir" uyarısı.
5. **Kurulum.** Yardımcı durumu, çalıştırılacak `sudo` komutu, `ssh` bağlantısını ekle/kaldır, oturum açılınca başlat.

## 10. Geçiş ve geri dönüş

**VPN**

1. Bugün kullanılan VPN betiği olduğu gibi kalır. Yardımcı kurulur, bilgileri kullanıcı pencereye kendisi girer.
2. Kullanıcı uygun gördüğü bir anda eski VPN'i kapatır ve GateGlance ile açar. Sorun çıkarsa eski betikle döner.
3. Birkaç gün sorunsuz kullanımdan sonra, kullanıcı onayıyla eski betik ve Anahtarlık kaydı kaldırılır.

**SSH**

1. `~/.ssh/config` yedeklenir, üç satır eklenir. Uygulamada kayıtlı olmayan adlar etkilenmez.
2. Sunucular tek tek taşınır: uygulamaya girilir, denenir, sonra eski `Host` bloğu kaldırılır. Blok kalırsa eski `IdentityFile` satırı yeni ayara eklenir.
3. Taşınacak üç sunucu aynı anahtar dosyasını kullanıyor (denetimde görüldü). Dosyayı kaldırmak üçünü birden etkiler. Sıra şöyledir: üç sunucu da uygulamaya taşınır ve denenir; anahtarı git veya başka bir araç kullanıyor mu bakılır; Şifresiz kalacaklar için anahtar kasaya alınır; dosya en son, şifreli bir yedeği alındıktan sonra kaldırılır. Şifreli olacak sunucunun `authorized_keys` satırını silmek daha kesin çözümdür, sunucuda değişiklik olduğu için ayrıca kullanıcı onayı ister.
4. Şifreli olacak sunucuda anahtar en son kaldırılır. Öncesinde sunucunun şifreyle girişi kabul ettiği ayrı bir oturumla doğrulanır; yoksa erişim kilitlenebilir.

Geri dönüş: üç satırı silmek veya yedeği geri koymak. Yardımcı için `sudo ./yardimci-kaldir.sh`.

## 11. Lisans

- GateGlance MIT olur. `openfortivpn` GPLv3 ve OpenSSL istisnası taşır [B]. Ayrı süreç olarak çalıştırıldığı için GateGlance kodunun GPL olması gerekmez (yaygın yorum, hukuki görüş değildir).
- Depoya ve pakete `openfortivpn` konmaz. Kullanıcı `brew install openfortivpn` ile kurar, betik yerelde kopyalar. Paketle dağıtılsaydı GPL kaynak sunma yükümlülüğü doğardı.
- Kaynaktan derleyen için imza gerekmez. Hazır paket indirilecekse Gatekeeper için Developer ID ve noter onayı gerekir.

## 12. Aşamalar ve testler

Her aşama sonunda durulur ve onay beklenir.

| Aşama | İş | Test |
|---|---|---|
| 1a | Uygulama iskeleti, simge, panel, profil penceresi, sahte yardımcı | Durum makinesi birim testleri, açık/koyu ekran görüntüleri |
| 1b | Yardımcı, kasa, XPC, girdi denetimi, sahte `openfortivpn` | Root'suz test kipinde: doğru/yanlış şifre, sertifika değişimi, kopma, geç kapanma. Zararlı girdiler (satır sonu, `-` ile başlayan, `pppd-plugin`). Gerçek `openfortivpn` günlük satırlarıyla çözümleyici karşılaştırması (sertifika ve doğrulama kodu satırları 1a'da tahmine dayanıyordu; 1b'de openfortivpn 1.24.2 kaynağından okunan biçimlerle karşılaştırıldı [B]. Gerçek bir sunucuyla denenmedi). Derleme numarası her sürümde artar. İstemci reddi: ad-hoc sahte, düşük derleme numarası ve aynı kimlikle imzalanmış sahte istemci. Sonuncusu gerçek imza kullanır, önce kullanıcıya sorulur. Test şifresinin `ps`, ortam, günlük ve dosyalarda aranması. |
| 1c | Kurulum/kaldırma betikleri, sistem onayı | Kullanıcı inceler ve `sudo` ile çalıştırır. Dosya sahipliği, Secure Enclave, onaysız hassas işlem çağrısının reddi, yeni sürüm tanıtma, çökme sonrası sahiplenme, kaldırınca iz kalmaması. VPN açılmaz. |
| 1d | Gerçek VPN denemesi | Yalnız kullanıcı onayıyla ve VPN'e bağlı iş yokken. Aç, kapat, uyku-uyanma, ağ değişimi; rota ve DNS'in eski haline dönmesi. |
| 2a | `gg-ssh`, sunucu penceresi, kipler | Yerel şifreli ve anahtarlı test sunucuları, ayrı `-F` ayarıyla. `ssh`, `scp`, `rsync`, `git`, `BatchMode`, paralel oturum, erişim kapatma. Kötü niyetli adlar: `$(...)`, ters tırnak, `;`, boşluk, `*`, `../`, `-` ile başlayan. `~/.ssh` dosyalarına dokunulmaz. |
| 2b | `~/.ssh/config` bağlantısı ve geçiş | Kullanıcı onayıyla, tek sunucuyla başlanır. Kayıtlı olmayan adların önce/sonra `ssh -G` karşılaştırması. |
| 3 | Açık kaynak hazırlığı | README, lisans, sır taraması. Yayını kullanıcı yapar. |

## 13. Kullanıcıdan beklenen kararlar

| # | Karar | Öneri |
|---|---|---|
| 1 | İmza: ad-hoc mu, Developer ID mi? | **Karar verildi:** kullanıcının kişisel Developer ID kimliği. Güvenlik için her yeni sürümde bir kez Mac şifresi ya da Touch ID onayı istenecek. |
| 2 | Sol tık ne yapsın? | **Karar verildi:** sol ve sağ tık paneli açar; VPN paneldeki anahtarla açılıp kapanır. Uygulama üzerinden açık SSH oturumu varsa kapatmadan önce sorulması öneri olarak duruyor (2. bölüm). |
| 3 | Şifreli olacak sunucular şifreyle girişi kabul ediyor mu? | Üç sunucu da şifre yöntemini ilan ediyor (denetimde ölçüldü, şifre gönderilmedi). Gerçek şifreyle giriş geçişte denenecek. "Onaylı" kip ilk sürümde yok. |
| 4 | Şifreli sunucuların anahtarları `~/.ssh` klasöründen kaldırılsın mı? | Evet, geçişin son adımında. Üç sunucu aynı dosyayı kullandığı için bölüm 10'daki sırayla. Yoksa kip `ssh -i` ile atlanır. |
| 5 | Bağlantı kopunca VPN kendiliğinden yeniden açılsın mı? | **Karar verildi:** hayır, yalnız uyarı verilir. Otomatik açma ileride eklenebilir. |
| 6 | Yardımcının bir kez `sudo` ile kurulması uygun mu? | Evet. Betik önce kullanıcıya gösterilir. |

1a ve 1b için bekleyen karar yok. 6 numara, 1c aşamasındaki kurulumdan önce gerekli.

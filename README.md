# Kanko DarkRoom

Fotoğraf düzenleyici. RAW (NEF, CR2, CR3, ARW, RAF, DNG…), JPEG, PNG, HEIC, AVIF, TIFF, WebP, BMP ve GIF açar.
Tek kod tabanıyla Windows, macOS, Linux, Android ve iOS hedefler.
Şu an ilk prototip aşamasında.

## Yapı

- `engine/`: Rust motoru. LibRaw ile RAW açar, bütün renk işlemlerini wgpu ile ekran kartında yapar.
  - `src/develop.wgsl`: renk ve ton işlemleri
  - `src/detail.wgsl`: komşuluk işlemleri (gürültü azaltma, doku, keskinlik); sonucu önbellekte kalır
  - `src/noise.rs`, `src/guide.rs`: gürültü ölçümü ve yerel ışık haritası (gölge/ışık, berraklık, pus)
  - `src/exif.rs`: çekim bilgilerinin JPEG'e taşınması
  - `src/thumb.rs`: galeri için küçük resimler
  - `src/mask.rs`: bölgesel düzenleme maskeleri ve fırça
  - `src/heal.rs`: leke silme
  - `src/select.rs`: gökyüzü ve kişi seçimi
  - `src/lens.rs`: lens tanıma, lens düzeltme ve perspektif
  - `src/color.rs`: Kelvin/ton modeli
  - `src/geometry.rs`, `src/curve.rs`: kırpma/döndürme ve ton eğrisi
  - `src/ffi.rs`: uygulamanın çağırdığı C arayüzü
- `app/`: Flutter arayüzü. `hook/build.dart` motoru her derlemede kendiliğinden derler.
  - `lib/panel.dart`: araçlar ve ayarları; yeni ayar buradaki `Tool` ya da `Sub` listesine girer
  - `lib/shortcuts.dart`, `lib/settings_page.dart`: kısayollar ve ayarlar sayfası
  - `lib/l10n.dart`, `lib/lang/`: diller

Veri kamera renk uzayında 16 bit doğrusal tutulur, GPU'da kayan noktayla işlenir ve ancak
en sonda 8 bit sRGB'ye çevrilir. Ekranda yalnızca görünen bölge, uygun boyda işlenir;
dışa aktarma tam çözünürlükte ve parça parça yapılır. Ayarlar uygulamanın veri klasöründe,
fotoğrafın içeriğine göre saklanır (`app/lib/store.dart`). Galeri, yıldızlar ve toplu işler `app/lib/library.dart`tadır. Orijinal dosyaya hiç yazılmaz.

## Çalıştırma

Gerekenler: Flutter 3.50+, güncel Rust ve platformun C++ derleyicisi.

```bash
git clone --recurse-submodules https://github.com/LibertasPopuli/Kanko-DarkRoom.git
cd Kanko-DarkRoom/app
flutter run
```

## Dil ekleme

Metinler kodda Türkçe yazılır. Yeni dil için `app/lib/lang/en.dart` dosyasını kopyalayıp
sağdaki metinleri çevir, dili `app/lib/l10n.dart` içindeki `languages` ve `translations`
listelerine, kurulumda da sorulsun diye aynı kodla `app/windows/installer.iss` içindeki
`[Languages]` ve `[CustomMessages]` bölümlerine ekle. Eksik ya da fazla çeviriyi `flutter test` söyler.

## Sürüm çıkarma ve güncelleme

`app/pubspec.yaml` içindeki `version` değerini artırıp (`+` sonrası da artmalı) `main`'e yükle.
Bütün platformlar başarıyla derlenirse GitHub Releases'te yeni sürüm yayımlanır.

Windows'ta kurulu uygulama güncellemeyi arka planda indirir, SHA-256 özetini doğrular ve
kapanınca kurar. macOS, Linux ve Android'de indirme sayfasına yönlendirir.

Şunlar asla değişmemeli, yoksa kurulu uygulamalar güncellenemez: uygulama kimliği
(`io.github.libertaspopuli.kankodarkroom`), `installer.iss` içindeki `AppId` ve kurulum
dosyasının adı (`KankoDarkRoom-Setup.exe`).

## Testler

```bash
cd engine && cargo test --release
cd app && flutter test
```

Gerçek RAW dosyalarıyla denemek için:

```bash
NEGATIF_RAWS=/raw/klasoru NEGATIF_OUT=/cikti cargo test --release -- --ignored --nocapture
```

## Üçüncü taraf

RAW okuma: [LibRaw](https://www.libraw.org) (LGPL 2.1 / CDDL 1.0).
Nikon HE/HE★ desteği için henüz numaralı sürümü çıkmamış geliştirme dalına sabitlendi.

HEIC/AVIF okuma: [heifer](https://github.com/HarpeLm/Heifer) (MIT / Apache 2.0).

Yazılımsal Vulkan (llvmpipe) testlerde `SIGILL` ile çökerse `GALLIUM_OVERRIDE_CPU_CAPS=avx` ile
çalıştır; bazı sanal makinelerde işlemcinin desteklemediği komutlar üretiyor.

## Seçim modelleri

`engine/data/sky.onnx` ve `person.onnx`, Google'ın
[DeepLab](https://github.com/tensorflow/models/tree/master/research/deeplab)
modellerinden `engine/tools/models.py` ile dönüştürülmüştür
([Apache 2.0](engine/data/LICENSE-models.txt)). Cihazda
[rten](https://github.com/robertknight/rten) (MIT / Apache 2.0) ile çalışırlar;
fotoğraf hiçbir yere gönderilmez.

## Lens verisi

`engine/data/lenses.json`, [Lensfun](https://github.com/lensfun/lensfun) lens
veritabanından `engine/tools/lensfun.py` ile dönüştürülmüştür ve
[CC BY-SA 3.0](engine/data/LICENSE-lenses.txt) ile lisanslıdır.

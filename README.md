# Kanko DarkRoom

Fotoğraf düzenleyici. RAW (NEF, CR2, CR3, ARW, RAF, DNG…), JPEG, PNG, HEIC, AVIF, TIFF, WebP, BMP ve GIF açar.
Tek kod tabanıyla Windows, macOS, Linux, Android ve iOS hedefler.
Şu an ilk prototip aşamasında.

## Yapı

- `engine/`: Rust motoru. LibRaw ile RAW açar, bütün renk işlemlerini wgpu ile ekran kartında yapar.
  - `src/develop.wgsl`: renk ve ton işlemleri
  - `src/color.rs`: Kelvin/ton modeli
  - `src/geometry.rs`, `src/curve.rs`: kırpma/döndürme ve ton eğrisi
  - `src/ffi.rs`: uygulamanın çağırdığı C arayüzü
- `app/`: Flutter arayüzü. `hook/build.dart` motoru her derlemede kendiliğinden derler.

Veri kamera renk uzayında 16 bit doğrusal tutulur, GPU'da kayan noktayla işlenir ve ancak
en sonda 8 bit sRGB'ye çevrilir. Ekranda yalnızca görünen bölge, uygun boyda işlenir;
dışa aktarma tam çözünürlükte ve parça parça yapılır. Ayarlar uygulamanın veri klasöründe,
fotoğrafın içeriğine göre saklanır (`app/lib/store.dart`). Orijinal dosyaya hiç yazılmaz.

## Çalıştırma

Gerekenler: Flutter 3.50+, güncel Rust ve platformun C++ derleyicisi.

```bash
git clone --recurse-submodules https://github.com/LibertasPopuli/Kanko-DarkRoom.git
cd Kanko-DarkRoom/app
flutter run
```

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

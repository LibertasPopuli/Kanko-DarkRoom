use negatif_engine::{Photo, Settings};
use std::path::PathBuf;

fn tmp(name: &str) -> PathBuf {
    std::env::temp_dir().join(format!("negatif-{}-{name}", std::process::id()))
}
fn png(name: &str, w: u32, h: u32, f: impl Fn(u32, u32) -> [u8; 3]) -> PathBuf {
    let p = tmp(name);
    image::RgbImage::from_fn(w, h, |x, y| image::Rgb(f(x, y))).save(&p).unwrap();
    p
}
fn set(f: impl Fn(&mut Settings)) -> Settings {
    let mut s = Settings::default();
    f(&mut s);
    s
}

#[test]
fn default_settings_leave_standard_images_unchanged() {
    let f = |x: u32, y: u32| [x as u8, y as u8, ((x * 7 + y * 3) % 256) as u8];
    let p = Photo::open(&png("id.png", 256, 256, f)).unwrap();
    let img = p.develop_full(&Settings::default()).unwrap();
    for (x, y, px) in img.enumerate_pixels() {
        for (a, b) in px.0.iter().zip(f(x, y)) {
            assert!(a.abs_diff(b) <= 1, "({x},{y}) {:?} != {:?}", px.0, f(x, y));
        }
    }
}

#[test]
fn opens_every_standard_format() {
    // Uzantı yanlış olsa da içerikten tanınmalı (TIFF hariç; RAW'larla aynı imzayı taşır).
    for (ext, name) in [("png", "x.dat"), ("jpg", "x.nef"), ("webp", "y.dat"), ("bmp", "z.dat"), ("gif", "w.dat"), ("tiff", "t.tiff")] {
        let made = tmp(&format!("fmt.{ext}"));
        image::RgbImage::from_pixel(32, 16, image::Rgb([128; 3])).save(&made).unwrap();
        let path = tmp(name);
        std::fs::rename(&made, &path).unwrap();
        let p = Photo::open(&path).unwrap_or_else(|e| panic!("{ext}: {e}"));
        let px = p.develop_full(&Settings::default()).unwrap().get_pixel(8, 8).0;
        assert!(px.iter().all(|v| v.abs_diff(128) <= 2), "{ext}: {px:?}");
    }
}

/// tests/data: dört renkli çeyrek; sol üst kırmızı, sağ üst yeşil, sol alt mavi, sağ alt gri.
#[test]
fn opens_heic_and_avif() {
    for name in ["quad.heic", "quad.avif"] {
        let p = Photo::open(&PathBuf::from("tests/data").join(name)).unwrap();
        let img = p.develop_full(&Settings::default()).unwrap();
        assert_eq!(img.dimensions(), (128, 96));
        for (x, y, want) in [(30, 20, [200, 40, 40]), (90, 20, [40, 200, 40]), (30, 70, [40, 40, 200]), (90, 70, [128; 3])] {
            let got = img.get_pixel(x, y).0;
            assert!(got.iter().zip(want).all(|(a, b): (&u8, u8)| a.abs_diff(b) <= 4), "{name} {got:?} {want:?}");
        }
    }
}

#[test]
fn as_shot_white_balance_is_neutral_and_warmer_is_warmer() {
    let p = Photo::open(&png("wb.png", 8, 8, |_, _| [128; 3])).unwrap();
    let i = p.info();
    assert!((i.temp - 6500.0).abs() < 100.0);
    let px = |s: &Settings| p.develop_full(s).unwrap().get_pixel(0, 0).0;
    let same = px(&set(|s| { s.temp = Some(i.temp); s.tint = Some(i.tint) }));
    assert!(same.iter().all(|v| v.abs_diff(128) <= 1), "{same:?}");
    let warm = px(&set(|s| s.temp = Some(9000.0)));
    assert!(warm[0] > warm[2] + 10, "{warm:?}");
    let magenta = px(&set(|s| s.tint = Some(i.tint + 50.0)));
    assert!(magenta[0] > magenta[1] && magenta[2] > magenta[1], "{magenta:?}");
}

#[test]
fn tone_order_never_inverts() {
    let p = Photo::open(&png("ramp.png", 256, 1, |x, _| [x as u8; 3])).unwrap();
    for bits in 0..64u32 {
        let v = |b: u32| if bits >> b & 1 == 1 { 100.0 } else { -100.0 };
        let s = set(|s| {
            s.exposure = v(0) / 50.0;
            s.contrast = v(1);
            s.highlights = v(2);
            s.shadows = v(3);
            s.whites = v(4);
            s.blacks = v(5);
        });
        let img = p.develop_full(&s).unwrap();
        let g: Vec<u8> = img.pixels().map(|p| p.0[1]).collect();
        assert!(g.windows(2).all(|w| w[1].saturating_add(1) >= w[0]), "{s:?}\n{g:?}");
    }
}

#[test]
fn tiles_join_without_gaps() {
    let f = |x: u32, y: u32| [(x / 9) as u8, (y / 9) as u8, ((x ^ y) & 255) as u8];
    let p = Photo::open(&png("tiles.png", 2100, 2060, f)).unwrap();
    let img = p.develop_full(&Settings::default()).unwrap();
    for (x, y, px) in img.enumerate_pixels() {
        assert!(px.0.iter().zip(f(x, y)).all(|(a, b)| a.abs_diff(b) <= 1), "({x},{y})");
    }
}

#[test]
fn preview_histogram_and_errors() {
    let path = png("h.png", 3000, 1500, |_, _| [10, 20, 30]);
    let p = Photo::open(&path).unwrap();
    let i = p.info();
    assert_eq!((i.preview_width, i.preview_height), (2048, 1024));
    let mut buf = vec![0; p.preview_len()];
    let h = p.render(&Settings::default(), &mut buf).unwrap();
    assert_eq!(h[..256].iter().sum::<u32>(), 2048 * 1024);
    assert!(p.export_jpeg(&Settings::default(), &path, 90).is_err(), "orijinal korunmalı");
    let bad = tmp("bad.nef");
    std::fs::write(&bad, b"not a raw file").unwrap();
    assert!(Photo::open(&bad).is_err());
}

/// Gerçek RAW'larla deneme: NEGATIF_RAWS=<klasör> cargo test --release -- --ignored --nocapture
#[test]
#[ignore]
fn real_raws() {
    let dir = std::env::var("NEGATIF_RAWS").expect("NEGATIF_RAWS");
    let out = std::env::var("NEGATIF_OUT").map(PathBuf::from).unwrap_or(std::env::temp_dir());
    for e in std::fs::read_dir(dir).unwrap() {
        let path = e.unwrap().path();
        let ext = path.extension().unwrap_or_default().to_string_lossy().to_lowercase();
        if !["cr2", "cr3", "nef", "arw", "raf", "dng", "kdc", "x3f", "heic", "heif", "hif", "avif"].contains(&ext.as_str()) {
            continue;
        }
        let t = std::time::Instant::now();
        let p = match Photo::open(&path) {
            Ok(p) => p,
            Err(e) => { println!("{path:?}: {e}"); continue; }
        };
        let opened = t.elapsed();
        let mut buf = vec![0; p.preview_len()];
        p.render(&Settings::default(), &mut buf).unwrap();
        let t = std::time::Instant::now();
        for k in 0..10 {
            p.render(&set(|s| s.exposure = k as f64 / 10.0), &mut buf).unwrap();
        }
        let frame = t.elapsed() / 10;
        let t = std::time::Instant::now();
        let name = path.file_name().unwrap().to_string_lossy().to_string();
        p.export_jpeg(&Settings::default(), &out.join(format!("{name}.jpg")), 92).unwrap();
        println!("{name}: açma {opened:?}, kare {frame:?}, dışa aktarma {:?}\n  {}", t.elapsed(),
            serde_json::to_string(&p.info()).unwrap());
    }
}

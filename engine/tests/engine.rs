use negatif_engine::{Photo, Settings, View};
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

fn whole(p: &Photo, s: &Settings, max: u32) -> View {
    let (w, h) = p.output_size(s);
    let k = (max as f64 / w.max(h) as f64).min(1.0);
    View {
        x: 0.0,
        y: 0.0,
        width: w as f64,
        height: h as f64,
        out_width: (w as f64 * k).round() as u32,
        out_height: (h as f64 * k).round() as u32,
        uncropped: false,
    }
}
fn render(p: &Photo, s: &Settings, v: &View) -> image::RgbaImage {
    let mut buf = vec![0; (v.out_width * v.out_height * 4) as usize];
    p.render(s, v, &mut buf).unwrap();
    image::RgbaImage::from_raw(v.out_width, v.out_height, buf).unwrap()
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
    assert_eq!((i.width, i.height), (3000, 1500));
    let s = Settings::default();
    let v = whole(&p, &s, 1000);
    let mut buf = vec![0; 1000 * 500 * 4];
    let h = p.render(&s, &v, &mut buf).unwrap();
    assert_eq!(h[..256].iter().sum::<u32>(), 512 * 256);
    assert_eq!((h[10], h[256 + 20], h[512 + 30]), (512 * 256, 512 * 256, 512 * 256));
    assert!(p.render(&s, &v, &mut buf[4..]).is_err());
    assert!(p.export_jpeg(&Settings::default(), &path, 90).is_err(), "orijinal korunmalı");
    let bad = tmp("bad.nef");
    std::fs::write(&bad, b"not a raw file").unwrap();
    assert!(Photo::open(&bad).is_err());
}

#[test]
fn rotate_flip_and_crop_move_pixels_exactly() {
    let f = |x: u32, y: u32| [(x * 6) as u8, (y * 8) as u8, 77];
    let p = Photo::open(&png("geo.png", 40, 30, f)).unwrap();
    let check = |s: &Settings, size: (u32, u32), src: &dyn Fn(u32, u32) -> (u32, u32)| {
        let img = p.develop_full(s).unwrap();
        assert_eq!(img.dimensions(), size, "{s:?}");
        for (x, y, px) in img.enumerate_pixels() {
            let (sx, sy) = src(x, y);
            assert!(px.0.iter().zip(f(sx, sy)).all(|(a, b)| a.abs_diff(b) <= 1), "({x},{y}) {s:?}");
        }
    };
    check(&set(|s| s.rotate = 1), (30, 40), &|x, y| (y, 29 - x));
    check(&set(|s| s.rotate = 2), (40, 30), &|x, y| (39 - x, 29 - y));
    check(&set(|s| s.rotate = -1), (30, 40), &|x, y| (39 - y, x));
    check(&set(|s| s.flip = true), (40, 30), &|x, y| (39 - x, y));
    check(&set(|s| { s.rotate = 1; s.flip = true }), (30, 40), &|x, y| (y, x));
    check(&set(|s| s.crop = Some([0.25, 0.5, 0.5, 0.5])), (20, 15), &|x, y| (x + 10, y + 15));
}

#[test]
fn straightening_has_no_empty_corners_and_turns_clockwise() {
    let p = Photo::open(&png("ang.png", 600, 400, |_, _| [200; 3])).unwrap();
    for angle in [-45.0, -7.0, 0.5, 20.0] {
        let s = set(|s| s.angle = angle);
        let img = p.develop_full(&s).unwrap();
        assert!(img.width() < 600 && img.pixels().all(|p| p.0[0] >= 199), "{angle}");
        // Kırpma ekranında ise tüm çerçeve ve boş köşeler görünür.
        let v = View { x: 0.0, y: 0.0, width: 600.0, height: 400.0, out_width: 600, out_height: 400, uncropped: true };
        let full = render(&p, &s, &v);
        assert!(full.get_pixel(0, 0).0[0] == 0 || angle.abs() < 1.0);
        assert!(full.get_pixel(300, 200).0[0] >= 199);
    }
    // Yatay çizgi, saat yönünde dönünce sağda aşağı iner.
    let p = Photo::open(&png("line.png", 400, 400, |_, y| if y < 200 { [0; 3] } else { [255; 3] })).unwrap();
    let img = p.develop_full(&set(|s| s.angle = 10.0)).unwrap();
    let edge = |x: u32| (0..img.height()).find(|y| img.get_pixel(x, *y).0[0] > 128).unwrap();
    assert!(edge(img.width() - 5) > edge(5) + 20);
}

#[test]
fn zoomed_view_matches_export() {
    let f = |x: u32, y: u32| [(x ^ y) as u8, (x * 3) as u8, (y * 5) as u8];
    let p = Photo::open(&png("zoom.png", 1500, 1100, f)).unwrap();
    let s = set(|s| { s.crop = Some([0.1, 0.1, 0.8, 0.8]); s.exposure = 0.3 });
    let full = p.develop_full(&s).unwrap();
    let v = View { x: 700.0, y: 500.0, width: 300.0, height: 200.0, out_width: 300, out_height: 200, uncropped: false };
    for (x, y, px) in render(&p, &s, &v).enumerate_pixels() {
        let want = full.get_pixel(x + 700, y + 500).0;
        assert!((0..3).all(|i| px.0[i].abs_diff(want[i]) <= 1), "%100 görünüm dışa aktarmayla aynı olmalı");
    }
}

#[test]
fn tone_curve() {
    let p = Photo::open(&png("curve.png", 256, 1, |x, _| [x as u8; 3])).unwrap();
    let run = |s: &Settings| p.develop_full(s).unwrap();
    let line = run(&set(|s| s.curve.rgb = vec![[0.0, 0.0], [0.5, 0.5], [1.0, 1.0]]));
    assert!(line.enumerate_pixels().all(|(x, _, p)| p.0[1].abs_diff(x as u8) <= 1));
    let inv = run(&set(|s| s.curve.rgb = vec![[0.0, 1.0], [1.0, 0.0]]));
    assert!(inv.get_pixel(0, 0).0[0] == 255 && inv.get_pixel(255, 0).0[0] == 0);
    let red = run(&set(|s| s.curve.r = vec![[0.0, 0.0], [0.5, 0.7], [1.0, 1.0]]));
    let m = red.get_pixel(128, 0).0;
    assert!(m[0] > m[1] + 15 && m[0] > m[2] + 15, "{m:?}");
}

#[test]
fn hsl_targets_one_colour_and_spares_greys() {
    let colors = [[210, 40, 40], [40, 160, 60], [50, 90, 210], [128, 128, 128]];
    let p = Photo::open(&png("hsl.png", 4, 1, |x, _| colors[x as usize])).unwrap();
    let run = |s: &Settings| { let i = p.develop_full(s).unwrap(); [0, 1, 2, 3].map(|x| i.get_pixel(x, 0).0) };
    let near = |a: [u8; 3], b: [u8; 3]| a.iter().zip(b).all(|(a, b)| a.abs_diff(b) <= 3);
    let range = |c: [u8; 3]| c.iter().max().unwrap() - c.iter().min().unwrap();
    let base = run(&Settings::default());
    let sat = run(&set(|s| s.sat[5] = -100.0));
    assert!(range(sat[2]) < 40, "mavi solmalı: {:?}", sat[2]);
    assert!(near(sat[0], base[0]) && near(sat[1], base[1]) && near(sat[3], base[3]), "{sat:?}");
    let lum = run(&set(|s| s.lum[5] = -100.0));
    assert!(lum[2][2] < base[2][2] - 40 && near(lum[3], base[3]), "{lum:?}");
    let hue = run(&set(|s| s.hue = [100.0; 8]));
    assert!(!near(hue[0], base[0]) && near(hue[3], base[3]), "{hue:?}");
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
        let v = whole(&p, &Settings::default(), 2048);
        let mut buf = vec![0; (v.out_width * v.out_height * 4) as usize];
        p.render(&Settings::default(), &v, &mut buf).unwrap();
        let t = std::time::Instant::now();
        for k in 0..10 {
            p.render(&set(|s| s.exposure = k as f64 / 10.0), &v, &mut buf).unwrap();
        }
        let frame = t.elapsed() / 10;
        let t = std::time::Instant::now();
        let name = path.file_name().unwrap().to_string_lossy().to_string();
        p.export_jpeg(&Settings::default(), &out.join(format!("{name}.jpg")), 92).unwrap();
        println!("{name}: açma {opened:?}, kare {frame:?}, dışa aktarma {:?}\n  {}", t.elapsed(),
            serde_json::to_string(&p.info()).unwrap());
    }
}

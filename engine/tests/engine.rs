use negatif_engine::{Export, Photo, Settings, View};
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
        show_mask: None,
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
    assert!(p.export_jpeg(&Settings::default(), &path, &Export { quality: 90, ..Default::default() }).is_err(), "orijinal korunmalı");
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
        let v = View { x: 0.0, y: 0.0, width: 600.0, height: 400.0, out_width: 600, out_height: 400, uncropped: true, show_mask: None };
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
    let v = View { x: 700.0, y: 500.0, width: 300.0, height: 200.0, out_width: 300, out_height: 200, uncropped: false, show_mask: None };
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

fn hash(x: u32, y: u32) -> f64 {
    let mut h = x.wrapping_mul(0x9E3779B1) ^ y.wrapping_mul(0x85EBCA77);
    h = (h ^ (h >> 15)).wrapping_mul(0x2C1B3C6D);
    h = (h ^ (h >> 12)).wrapping_mul(0x297A2D39);
    (h ^ (h >> 15)) as f64 / u32::MAX as f64 - 0.5
}
/// Bölgedeki yeşil kanalın ortalaması ve standart sapması.
fn stats(img: &image::RgbImage, r: [u32; 4]) -> (f64, f64) {
    let v: Vec<f64> = (r[1]..r[3]).flat_map(|y| (r[0]..r[2]).map(move |x| (x, y))).map(|(x, y)| img.get_pixel(x, y).0[1] as f64).collect();
    let m = v.iter().sum::<f64>() / v.len() as f64;
    (m, (v.iter().map(|x| (x - m).powi(2)).sum::<f64>() / v.len() as f64).sqrt())
}

#[test]
fn noise_reduction_smooths_flats_and_keeps_edges() {
    let p = Photo::open(&png("noise.png", 400, 400, |x, y| {
        let base = if x < 200 { 80.0 } else { 160.0 };
        [0, 1, 2].map(|c| (base + 24.0 * hash(x + c * 1000, y)) as u8)
    }))
    .unwrap();
    let before = p.develop_full(&Settings::default()).unwrap();
    let after = p
        .develop_full(&set(|s| {
            s.noise_luma = 60.0;
            s.noise_color = Some(60.0);
        }))
        .unwrap();
    let flat = [20, 20, 180, 380];
    assert!(stats(&after, flat).1 < 0.4 * stats(&before, flat).1);
    assert!((stats(&after, flat).0 - stats(&before, flat).0).abs() < 2.0);
    let side = |x| stats(&after, [x, 20, x + 1, 380]).0;
    assert!(side(201) - side(198) > 65.0, "{} {}", side(198), side(201));
    // Renk gürültüsü de azalmalı.
    let colour = |i: &image::RgbImage| i.pixels().map(|p| p.0[0].abs_diff(p.0[2]) as f64).sum::<f64>();
    assert!(colour(&after) < 0.4 * colour(&before));
}

#[test]
fn local_tools_change_what_they_should() {
    // Yumuşak kenar, orta boy desen ve düz alan.
    let p = Photo::open(&png("local.png", 600, 400, |x, y| {
        let edge = 90.0 + 70.0 / (1.0 + (-(x as f64 - 100.0) / 0.7).exp());
        let wave = if x > 300 { 12.0 * (x as f64 / 2.0).sin() * (y as f64 / 2.0).sin() } else { 0.0 };
        [(edge + wave) as u8; 3]
    }))
    .unwrap();
    let run = |f: fn(&mut Settings)| p.develop_full(&set(f)).unwrap();
    let base = run(|_| {});
    let slope = |i: &image::RgbImage| i.get_pixel(102, 50).0[1] as i32 - i.get_pixel(97, 50).0[1] as i32;
    let pattern = |i: &image::RgbImage| stats(i, [340, 40, 560, 360]).1;
    let flat = |i: &image::RgbImage| stats(i, [20, 20, 70, 380]);
    let sharp = run(|s| s.sharpen = Some(80.0));
    assert!(slope(&sharp) > slope(&base) + 5, "{} {}", slope(&sharp), slope(&base));
    assert!((flat(&sharp).0 - flat(&base).0).abs() < 0.6);
    let (up, down) = (run(|s| s.texture = 80.0), run(|s| s.texture = -80.0));
    assert!(pattern(&up) > pattern(&base) * 1.05 && pattern(&down) < pattern(&base) * 0.95, "{} {} {}", pattern(&down), pattern(&base), pattern(&up));
    let (up, down) = (run(|s| s.clarity = 100.0), run(|s| s.clarity = -100.0));
    assert!(pattern(&up) > pattern(&base) * 1.2 && pattern(&down) < pattern(&base) * 0.8);
}

#[test]
fn shadows_lift_keeps_local_contrast() {
    let p = Photo::open(&png("shadow.png", 600, 400, |x, y| {
        let base = if x < 300 { 30.0 } else { 200.0 };
        [(base * if (x / 4 + y / 4) % 2 == 0 { 1.15 } else { 0.85 }) as u8; 3]
    }))
    .unwrap();
    let area = [60, 60, 240, 340];
    let (a, b) = (stats(&p.develop_full(&Settings::default()).unwrap(), area), stats(&p.develop_full(&set(|s| s.shadows = 100.0)).unwrap(), area));
    assert!(b.0 > a.0 * 1.4, "{a:?} {b:?}");
    // sRGB'nin 0.055'lik kaymasını çıkarınca oran, ışıktaki orana karşılık gelir.
    let rel = |s: (f64, f64)| s.1 / (s.0 + 14.0);
    assert!(rel(b) > 0.85 * rel(a), "{a:?} {b:?}");
}

#[test]
fn dehaze_restores_contrast() {
    let haze = |v: f64, t: f64| (((v / 255.0).powf(2.2) * t + 0.6 * (1.0 - t)).powf(1.0 / 2.2) * 255.0) as u8;
    let p = Photo::open(&png("haze.png", 600, 400, |x, y| {
        let c = if (x / 20 + y / 20) % 2 == 0 { [190.0, 150.0, 90.0] } else { [20.0, 40.0, 30.0] };
        let t = if y < 60 { 0.0 } else { 0.5 };
        c.map(|v| haze(v, t))
    }))
    .unwrap();
    let area = [40, 160, 560, 360];
    let at = |k: f64| stats(&p.develop_full(&set(|s| s.dehaze = k)).unwrap(), area);
    let (less, none, more) = (at(-60.0), at(0.0), at(60.0));
    assert!(more.0 < none.0 - 10.0 && more.1 > none.1 * 1.2 && less.1 < none.1, "{less:?} {none:?} {more:?}");
}

#[test]
fn vignette_grain_and_grading() {
    let p = Photo::open(&png("fx.png", 600, 400, |x, _| [(x * 255 / 600) as u8; 3])).unwrap();
    let grey = Photo::open(&png("fx2.png", 600, 400, |_, _| [128; 3])).unwrap();
    let v = grey.develop_full(&set(|s| s.vignette = -80.0)).unwrap();
    assert!(v.get_pixel(2, 2).0[1] < 90 && v.get_pixel(300, 200).0[1] >= 127);
    // Kırpınca vinyet yeni kareye göre yeniden çizilir.
    let c = grey.develop_full(&set(|s| { s.vignette = -80.0; s.crop = Some([0.0, 0.0, 0.5, 0.5]); })).unwrap();
    assert!(c.get_pixel(150, 100).0[1] >= 127 && c.get_pixel(298, 198).0[1] < 90);
    let g = stats(&grey.develop_full(&set(|s| s.grain = 60.0)).unwrap(), [0, 0, 600, 400]);
    assert!(g.1 > 3.0 && g.1 < 20.0 && (g.0 - 128.0).abs() < 2.0, "{g:?}");
    // Gölgeye mavi, ışığa turuncu.
    let t = p.develop_full(&set(|s| { s.grade_hue = [220.0, 0.0, 35.0, 0.0]; s.grade_sat = [60.0, 0.0, 60.0, 0.0]; })).unwrap();
    let (d, l) = (t.get_pixel(120, 9).0, t.get_pixel(520, 9).0);
    assert!(d[2] > d[0] + 8 && l[0] > l[2] + 8, "{d:?} {l:?}");
}

#[test]
fn heavy_settings_have_no_seams_and_match_zoom() {
    let p = Photo::open(&png("seam.png", 2300, 200, |x, y| {
        let v = 128.0 + 60.0 * (x as f64 / 40.0).sin() * (y as f64 / 25.0).cos() + 30.0 * hash(x, y);
        [v as u8, (v * 0.8) as u8, (v * 0.6) as u8]
    }))
    .unwrap();
    let s = set(|s| {
        s.noise_luma = 50.0;
        s.noise_color = Some(50.0);
        s.texture = 60.0;
        s.sharpen = Some(80.0);
        s.clarity = 50.0;
        s.shadows = 60.0;
        s.dehaze = 30.0;
        s.vignette = -40.0;
        s.grain = 30.0;
    });
    // 2048'deki parça sınırını tek parça olarak çizilen görünümle karşılaştır.
    let full = p.develop_full(&s).unwrap();
    let v = View { x: 1950.0, y: 0.0, width: 200.0, height: 200.0, out_width: 200, out_height: 200, uncropped: false, show_mask: None };
    let zoom = render(&p, &s, &v);
    for (x, y, px) in zoom.enumerate_pixels() {
        let q = full.get_pixel(x + 1950, y).0;
        assert!((0..3).all(|c| px.0[c].abs_diff(q[c]) <= 1), "({x},{y}) {:?} {q:?}", px.0);
    }
}

#[test]
fn exif_survives_export() {
    use image::{ImageDecoder, ImageEncoder};
    // Yön 6 (sağa yatık) ve model adı içeren küçük bir EXIF.
    let mut e = b"MM\0*\0\0\0\x08\0\x02".to_vec();
    e.extend(b"\x01\x10\0\x02\0\0\0\x04D90\0\x01\x12\0\x03\0\0\0\x01\0\x06\0\0\0\0\0\0");
    let src = tmp("exif.jpg");
    let mut enc = image::codecs::jpeg::JpegEncoder::new(std::fs::File::create(&src).unwrap());
    enc.set_exif_metadata(e).unwrap();
    enc.encode_image(&image::RgbImage::new(40, 20)).unwrap();
    let out = tmp("exif-out.jpg");
    Photo::open(&src).unwrap().export_jpeg(&Settings::default(), &out, &Export { quality: 90, ..Default::default() }).unwrap();
    let file = std::io::BufReader::new(std::fs::File::open(&out).unwrap());
    let mut d = image::codecs::jpeg::JpegDecoder::new(file).unwrap();
    assert_eq!(d.dimensions(), (20, 40));
    let exif = d.exif_metadata().unwrap().unwrap();
    assert!(exif.windows(3).any(|w| w == b"D90"));
    // Pikseller zaten döndü; yön bir daha uygulanmamalı.
    assert_eq!(d.orientation().unwrap(), image::metadata::Orientation::NoTransforms);
}

#[test]
fn masks_change_only_their_area() {
    use negatif_engine::mask::{Kind, Mask, Stroke};
    let p = Photo::open(&png("mask.png", 600, 400, |_, _| [100; 3])).unwrap();
    let run = |m: Mask, f: fn(&mut Settings)| {
        let mut s = set(f);
        s.masks = vec![Mask::default(), m];
        p.develop_full(&s).unwrap()
    };
    let g = |i: &image::RgbImage, x, y| i.get_pixel(x, y).0[1];
    let same = |v: u8| v.abs_diff(100) <= 1;

    // Üstten alta geçiş.
    let linear = Mask { kind: Kind::Linear, a: [0.5, 0.25], b: [0.5, 0.75], exposure: 1.0, ..Default::default() };
    let i = run(linear.clone(), |_| {});
    assert!(g(&i, 300, 20) > 130 && same(g(&i, 300, 380)), "{} {}", g(&i, 300, 20), g(&i, 300, 380));
    let mid = g(&i, 300, 200);
    assert!(mid > 105 && mid < g(&i, 300, 20) - 5);
    let i = run(Mask { invert: true, ..linear.clone() }, |_| {});
    assert!(same(g(&i, 300, 20)) && g(&i, 300, 380) > 130);
    let i = run(Mask { off: true, ..linear.clone() }, |_| {});
    assert!(same(g(&i, 300, 20)));
    // Fotoğraf döndürülünce maske içerikle birlikte döner.
    let i = run(linear, |s| s.rotate = 1);
    assert_eq!(i.dimensions(), (400, 600));
    assert!(g(&i, 380, 300) > 130 && same(g(&i, 20, 300)));

    // Yatay elips: x yarıçapı 120, y yarıçapı 60 piksel; 90° dönünce yer değiştirir.
    let radial = Mask { kind: Kind::Radial, center: [0.5, 0.5], radius: [0.2, 0.1], feather: 10.0, exposure: -2.0, ..Default::default() };
    let i = run(radial.clone(), |_| {});
    assert!(g(&i, 300, 200) < 60 && g(&i, 390, 200) < 60 && same(g(&i, 300, 290)) && same(g(&i, 450, 200)));
    let i = run(Mask { angle: 90.0, ..radial }, |_| {});
    assert!(g(&i, 300, 290) < 60 && same(g(&i, 390, 200)));

    // Fırça ve silgi.
    let stroke = |points: Vec<f64>, erase| Stroke { radius: 0.05, feather: 20.0, flow: 100.0, erase, points };
    let brush = Mask {
        strokes: vec![stroke(vec![0.1, 0.5, 0.9, 0.5], false), stroke(vec![0.5, 0.5], true)],
        exposure: 1.0,
        ..Default::default()
    };
    let i = run(brush.clone(), |_| {});
    assert!(g(&i, 120, 200) > 130 && same(g(&i, 300, 200)) && same(g(&i, 120, 300)));
    // Yalnızca sarıya kaydırma; parlaklık yakın kalır.
    let i = run(Mask { exposure: 0.0, temp: 80.0, ..brush }, |_| {});
    let c = i.get_pixel(120, 200).0;
    assert!(c[0] > c[2] + 15, "{c:?}");
}

/// Yavaş geçişli, ince dokulu zemin; `spot` içindeyse koyu leke.
fn textured(x: u32, y: u32, spots: &[(f64, f64, f64)]) -> [u8; 3] {
    let v = 90.0 + 80.0 * x as f64 / 900.0 + 12.0 * (hash(x / 2, y / 2) - 0.5);
    let hit = spots.iter().any(|s| (x as f64 - s.0).hypot(y as f64 - s.1) < s.2);
    let v = if hit { v * 0.4 } else { v };
    [(v * 1.1) as u8, v as u8, (v * 0.8) as u8]
}

#[test]
fn healing_hides_spots_and_nothing_else() {
    use negatif_engine::heal::Spot;
    let spots = [(200.0, 200.0, 9.0), (240.0, 206.0, 9.0), (700.0, 420.0, 30.0), (4.0, 300.0, 9.0), (895.0, 595.0, 12.0)];
    let p = Photo::open(&png("heal.png", 900, 600, |x, y| textured(x, y, &spots))).unwrap();
    let clean = Photo::open(&png("heal0.png", 900, 600, |x, y| textured(x, y, &[]))).unwrap();
    let dot = |x: f64, y: f64, r: f64| Spot { points: vec![x / 900.0, y / 600.0], radius: r / 900.0, source: None };
    let mut s = Settings { heals: spots.iter().map(|s| dot(s.0, s.1, s.2 * 1.5)).collect(), ..Default::default() };
    let before = p.develop_full(&Settings::default()).unwrap();
    let want = clean.develop_full(&Settings::default()).unwrap();
    let after = p.develop_full(&s).unwrap();
    // Lekelerin yerinde ortalama ve doku lekesiz fotoğraftaki gibi.
    for (i, (x, y, r)) in spots.iter().enumerate() {
        let k = (r * 0.7) as u32;
        let (x, y) = (*x as u32, *y as u32);
        let area = [x.saturating_sub(k), y.saturating_sub(k), (x + k).min(900), (y + k).min(600)];
        let ((m, d), (wm, wd)) = (stats(&after, area), stats(&want, area));
        assert!((m - wm).abs() < 4.0 && (d - wd).abs() < 2.5, "{i}: {m} {d}, beklenen {wm} {wd}");
        assert!((stats(&before, area).0 - wm).abs() > 25.0);
    }
    for (x, y, c) in after.enumerate_pixels() {
        let near = spots.iter().any(|s| (x as f64 + 0.5 - s.0).hypot(y as f64 + 0.5 - s.1) <= s.2 * 1.5 + 1.0);
        assert!(near || c == before.get_pixel(x, y), "{x} {y}");
    }
    // Küçültülmüş önizleme de aynı şeyi gösterir.
    let v = whole(&p, &s, 225);
    let small = render(&p, &s, &v);
    let plain = render(&clean, &Settings::default(), &v);
    for (x, y, _) in spots {
        let (x, y) = ((x / 4.0) as u32, (y / 4.0) as u32);
        let (a, b) = (small.get_pixel(x, y).0[1], plain.get_pixel(x, y).0[1]);
        assert!(a.abs_diff(b) <= 8, "{x} {y}: {a} {b}");
    }
    // Elle seçilen kaynak ve sonradan silinen leke.
    let auto = p.heal_sources(&s);
    assert_eq!(auto.len(), spots.len());
    s.heals[2].source = Some([-0.3, 0.0]);
    assert_eq!(p.heal_sources(&s)[2], [-0.3, 0.0]);
    assert!(p.develop_full(&s).unwrap() != after);
    s.heals.clear();
    assert!(p.develop_full(&s).unwrap() == before);
}

#[test]
fn healing_a_stroke_follows_edges_and_light() {
    use negatif_engine::heal::Spot;
    // Yatay çizgili zemin üzerinde dikey tel.
    let wall = |_: u32, y: u32| if y % 60 < 30 { 180u8 } else { 100 };
    let p = Photo::open(&png("wire.png", 800, 600, |x, y| if x.abs_diff(400) < 4 { [20; 3] } else { [wall(x, y); 3] })).unwrap();
    let s = Settings {
        heals: vec![Spot { points: vec![0.5, 0.1, 0.5, 0.9], radius: 9.0 / 800.0, source: None }],
        ..Default::default()
    };
    let i = p.develop_full(&s).unwrap();
    for y in (75..525).step_by(15) {
        let c = i.get_pixel(400, y).0[1];
        assert!(c.abs_diff(wall(400, y)) < 12 || y % 30 < 3 || y % 30 > 27, "{y}: {c}");
    }
}

#[test]
fn locate_round_trips_through_lens_and_geometry() {
    let p = Photo::open(&png("loc.png", 900, 600, |x, y| textured(x, y, &[]))).unwrap();
    let s = set(|s| {
        s.rotate = 1;
        s.flip = true;
        s.angle = 7.0;
        s.crop = Some([0.2, 0.1, 0.6, 0.7]);
        s.lens_distortion = 60.0;
        s.perspective_y = 40.0;
    });
    let (w, h) = p.output_size(&s);
    let all = [[0.0, 0.0], [w as f64, h as f64], [w as f64 * 0.3, h as f64 * 0.8]];
    let mut q = all;
    p.locate(&s, &mut q, true);
    assert!(q.iter().flatten().all(|v| (0.0..=1.0).contains(v)), "{q:?}");
    p.locate(&s, &mut q, false);
    for (a, b) in all.iter().zip(q) {
        assert!((a[0] - b[0]).hypot(a[1] - b[1]) < 0.05, "{a:?} {b:?}");
    }
}

/// Mavi gökyüzü, dalgalı ufuk, yeşil dokulu yer.
fn meadow(x: u32, y: u32) -> [u8; 3] {
    let horizon = 330.0 + 25.0 * (x as f64 / 90.0).sin();
    if (y as f64) < horizon {
        let t = y as f64 / horizon;
        return [(70.0 + 110.0 * t) as u8, (130.0 + 80.0 * t) as u8, (215.0 + 30.0 * t) as u8];
    }
    let v = 40.0 * hash(x / 3, y / 3);
    [(50.0 + v) as u8, (85.0 + v) as u8, 30]
}

#[test]
fn sky_is_found_and_edited_alone() {
    use negatif_engine::mask::{Kind, Mask, Stroke};
    let p = Photo::open(&png("sky.png", 900, 600, meadow)).unwrap();
    let sky = |x: u32, y: u32| (y as f64) < 330.0 + 25.0 * (x as f64 / 90.0).sin();
    let sel = p.selection(Kind::Sky, 0).unwrap();
    assert_eq!((sel.width, sel.height), (900, 600));
    let wrong = (0..900 * 600).filter(|i| (sel.data[*i as usize] > 127) != sky(i % 900, i / 900)).count();
    assert!(wrong < 900 * 600 / 100, "yanlış piksel: {wrong}");
    assert!(p.selection(Kind::Person, 0).unwrap().coverage() < 0.002);

    let mask = |strokes| Mask { kind: Kind::Sky, exposure: -1.5, strokes, ..Default::default() };
    let before = p.develop_full(&Settings::default()).unwrap();
    let s = set(|s| s.masks = vec![mask(vec![])]);
    let after = p.develop_full(&s).unwrap();
    for x in (50..900).step_by(100) {
        assert!(after.get_pixel(x, 150).0[2] < before.get_pixel(x, 150).0[2] - 40);
        assert_eq!(after.get_pixel(x, 500), before.get_pixel(x, 500));
    }
    // Fırça seçimden çıkarır ve ekler.
    let dab = |y: f64, erase| Stroke { radius: 0.05, feather: 0.0, flow: 100.0, erase, points: vec![0.5, y] };
    let t = p.develop_full(&set(|s| s.masks = vec![mask(vec![dab(0.25, true), dab(0.83, false)])])).unwrap();
    assert_eq!(t.get_pixel(450, 150), before.get_pixel(450, 150));
    assert!(t.get_pixel(450, 498).0[1] < before.get_pixel(450, 498).0[1]);
    assert_eq!(t.get_pixel(50, 150), after.get_pixel(50, 150));
    // Darbeler geri alınınca seçim, tür değişince yalnızca fırça kalır.
    assert!(p.develop_full(&s).unwrap() == after);
    let brush = set(|s| s.masks = vec![Mask { exposure: -1.5, ..Default::default() }]);
    assert!(p.develop_full(&brush).unwrap() == before);

    // Lens düzeltmesi fotoğrafı bükse de seçim ufka oturur.
    let bend = |m: Vec<Mask>| set(|s| { s.lens_distortion = 80.0; s.perspective_y = 30.0; s.masks = m.clone() });
    let (a, b) = (p.develop_full(&bend(vec![])).unwrap(), p.develop_full(&bend(vec![mask(vec![])])).unwrap());
    let bad = a.pixels().zip(b.pixels()).filter(|(a, b)| (a.0[2] > 120) != (a.0[2] > b.0[2].saturating_add(25))).count();
    assert!(bad < 900 * 600 / 50, "{bad}");
}

#[test]
fn sideways_photo_is_selected_after_rotating() {
    use negatif_engine::mask::Kind;
    // Yan yatmış fotoğraf: gökyüzü solda; saat yönünde bir çeyrekte üste gelir.
    let p = Photo::open(&png("side.png", 600, 900, |x, y| meadow(899 - y, x))).unwrap();
    let s = p.selection(Kind::Sky, 1).unwrap();
    assert_eq!((s.width, s.height), (600, 900));
    let at = |x: usize, y: usize| s.data[y * 600 + x];
    for y in (50..900).step_by(100) {
        assert!(at(100, y) > 200 && at(500, y) < 50, "{y}: {} {}", at(100, y), at(500, y));
    }
}

#[test]
fn mask_luminance_range_and_overlay() {
    use negatif_engine::mask::{Kind, Mask};
    let p = Photo::open(&png("lum.png", 600, 400, |x, _| if x < 300 { [60; 3] } else { [210; 3] })).unwrap();
    let mut s = Settings::default();
    // Her yeri kaplayan maske, yalnızca açık tonlar.
    s.masks = vec![Mask { kind: Kind::Brush, invert: true, lum: Some([60.0, 100.0]), exposure: -1.0, ..Default::default() }];
    let i = p.develop_full(&s).unwrap();
    let (dark, light) = (i.get_pixel(50, 50).0[1], i.get_pixel(550, 50).0[1]);
    assert!(dark.abs_diff(60) <= 1 && light < 180, "{dark} {light}");
    let mut v = whole(&p, &s, 600);
    v.show_mask = Some(0);
    let o = render(&p, &s, &v);
    let c = o.get_pixel(550, 50).0;
    assert!(c[0] > c[1] + 60 && o.get_pixel(50, 50).0[0].abs_diff(60) <= 1, "{c:?}");
}

#[test]
fn manual_lens_corrections_bend_the_photo() {
    let p = Photo::open(&png("lens.png", 900, 600, |x, y| if (x / 100 + y / 100) % 2 == 0 { [110; 3] } else { [200; 3] })).unwrap();
    let plain = p.develop_full(&Settings::default()).unwrap();
    assert_eq!(p.develop_full(&set(|s| s.lens = true)).unwrap(), plain, "lensi bilinmeyen dosya değişmemeli");
    for f in [
        (|s: &mut Settings| s.lens_distortion = 100.0) as fn(&mut Settings),
        |s| s.lens_distortion = -100.0,
        |s| s.perspective_y = 80.0,
        |s| s.perspective_x = -80.0,
        |s| { s.perspective_y = 50.0; s.rotate = 1; s.flip = true; s.angle = 3.0 },
    ] {
        let i = p.develop_full(&set(f)).unwrap();
        // Boş (tam siyah) kenar yok.
        let (w, h) = i.dimensions();
        for (x, y) in (0..w).flat_map(|x| [(x, 0), (x, h - 1)]).chain((0..h).flat_map(|y| [(0, y), (w - 1, y)])) {
            assert!(i.get_pixel(x, y).0[1] > 80, "{x} {y}");
        }
        // Önizleme ile kayıt aynı yeri gösterir.
        let v = render(&p, &set(f), &whole(&p, &set(f), w.max(h)));
        let far = i.pixels().zip(v.pixels()).filter(|(a, b)| a.0[1].abs_diff(b.0[1]) > 60).count();
        assert!(far < (w * h / 200) as usize, "{far}");
    }
    // Dikey perspektif: üst kenarda daha dar bir bölge görünür.
    let i = p.develop_full(&set(|s| s.perspective_y = 80.0)).unwrap();
    let turns = |y| (1..900).filter(|x| i.get_pixel(*x, y).0[1].abs_diff(i.get_pixel(x - 1, y).0[1]) > 50).count();
    assert!(turns(3) < turns(596), "{} {}", turns(3), turns(596));
    // Köşe ışığı merkezi değiştirmez.
    let i = p.develop_full(&set(|s| s.lens_vignette = 60.0)).unwrap();
    assert!(i.get_pixel(3, 3).0[1] > plain.get_pixel(3, 3).0[1] + 15);
    assert!(i.get_pixel(451, 301).0[1].abs_diff(plain.get_pixel(451, 301).0[1]) <= 1);
}

#[test]
fn export_resizes_and_strips_location() {
    use image::{ImageDecoder, ImageEncoder};
    for le in [true, false] {
        let n2 = |v: u16| if le { v.to_le_bytes() } else { v.to_be_bytes() };
        let n4 = |v: u32| if le { v.to_le_bytes() } else { v.to_be_bytes() };
        // Model (iç), GPS (adres 50), yazılım (iç); GPS'te 24 baytlık enlem.
        let mut e = if le { b"II*\0".to_vec() } else { b"MM\0*".to_vec() };
        e.extend(n4(8));
        e.extend(n2(3));
        let mut entry = |tag: u16, kind: u16, count: u32, v: [u8; 4]| {
            e.extend(n2(tag));
            e.extend(n2(kind));
            e.extend(n4(count));
            e.extend(v);
        };
        entry(0x0110, 2, 4, *b"D90\0");
        entry(0x8825, 4, 1, n4(50));
        entry(0x9999, 2, 4, *b"SON\0");
        e.extend(n4(0));
        assert_eq!(e.len(), 50);
        e.extend(n2(1));
        e.extend(n2(2));
        e.extend(n2(5));
        e.extend(n4(3));
        e.extend(n4(68));
        e.extend(n4(0));
        e.extend(b"KONUMKONUMKONUMKONUMKONU");
        let src = tmp(&format!("gps{le}.jpg"));
        let mut enc = image::codecs::jpeg::JpegEncoder::new(std::fs::File::create(&src).unwrap());
        enc.set_exif_metadata(e).unwrap();
        enc.encode_image(&image::RgbImage::new(400, 200)).unwrap();
        for strip in [false, true] {
            let out = tmp("gps-out.jpg");
            let opts = Export { max_edge: 100, strip_location: strip, ..Default::default() };
            Photo::open(&src).unwrap().export_jpeg(&Settings::default(), &out, &opts).unwrap();
            let bytes = std::fs::read(&out).unwrap();
            assert_eq!(bytes.windows(5).any(|w| w == b"KONUM"), !strip);
            let mut d = image::codecs::jpeg::JpegDecoder::new(std::io::Cursor::new(bytes)).unwrap();
            assert_eq!(d.dimensions(), (100, 50));
            let x = d.exif_metadata().unwrap().unwrap();
            assert!(x.windows(3).any(|w| w == b"D90") && x.windows(3).any(|w| w == b"SON"));
        }
    }
}

#[test]
fn thumbnails_for_files_and_edits() {
    let src = png("th.png", 1200, 600, |x, _| if x < 600 { [200, 0, 0] } else { [0, 0, 200] });
    let out = tmp("th.jpg");
    negatif_engine::thumb::from_file(&src, &out).unwrap();
    let t = image::open(&out).unwrap().into_rgb8();
    assert_eq!(t.dimensions(), (480, 240));
    assert!(t.get_pixel(20, 20).0[0] > 180 && t.get_pixel(460, 20).0[2] > 180);
    let p = Photo::open(&src).unwrap();
    p.save_thumbnail(&set(|s| s.rotate = 1), &out).unwrap();
    let t = image::open(&out).unwrap().into_rgb8();
    assert_eq!(t.dimensions(), (240, 480));
    assert!(t.get_pixel(20, 20).0[0] > 180 && t.get_pixel(20, 460).0[2] > 180);
    negatif_engine::thumb::from_file(&PathBuf::from("tests/data/quad.heic"), &out).unwrap();
    assert_eq!(image::open(&out).unwrap().into_rgb8().dimensions(), (128, 96));
}

/// NEGATIF_RAWS=<klasör>: RAW'ların gömülü önizlemeleri.
#[test]
#[ignore]
fn raw_thumbs() {
    let v = |k: &str| PathBuf::from(std::env::var(k).unwrap_or_else(|_| panic!("{k}")));
    for f in std::fs::read_dir(v("NEGATIF_RAWS")).unwrap().flatten() {
        let t = std::time::Instant::now();
        let out = v("NEGATIF_OUT").join(f.file_name()).with_added_extension("jpg");
        let r = negatif_engine::thumb::from_file(&f.path(), &out);
        println!("{:?} {:?} {r:?}", f.file_name(), t.elapsed());
    }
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
        p.export_jpeg(&Settings::default(), &out.join(format!("{name}.jpg")), &Export { quality: 92, ..Default::default() }).unwrap();
        println!("{name}: açma {opened:?}, kare {frame:?}, dışa aktarma {:?}\n  {}", t.elapsed(),
            serde_json::to_string(&p.info()).unwrap());
    }
}

/// Tek bir ayarı gerçek fotoğrafta görmek için:
/// NEGATIF_RAWS=<dosya> NEGATIF_SET='{"dehaze":50}' NEGATIF_OUT=<jpg>
#[test]
#[ignore]
fn develop_one() {
    let v = |k: &str| std::env::var(k).unwrap_or_else(|_| panic!("{k}"));
    let s: Settings = serde_json::from_str(&v("NEGATIF_SET")).unwrap();
    let p = Photo::open(&PathBuf::from(v("NEGATIF_RAWS"))).unwrap();
    p.export_jpeg(&s, &PathBuf::from(v("NEGATIF_OUT")), &Export { quality: 95, ..Default::default() }).unwrap();
}

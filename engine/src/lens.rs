//! Lens kusurlarının düzeltilmesi: eğrilik, renk saçağı, köşe kararması ve
//! perspektif. Ölçümler Lensfun projesinden (data/lenses.json, CC BY-SA 3.0).
//!
//! Buradaki konumlar fotoğrafın merkezine göredir ve yarım köşegen 1'dir.
use crate::decode::Source;
use crate::settings::Settings;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::OnceLock;

#[derive(Deserialize)]
struct Db {
    mounts: HashMap<String, Vec<String>>,
    /// Marka, model adları, bağlantı, kırpma çarpanı.
    cameras: Vec<(String, Vec<String>, String, f64)>,
    lenses: Vec<Lens>,
}

#[derive(Deserialize)]
struct Lens {
    maker: String,
    names: Vec<String>,
    mounts: Vec<String>,
    crop: f64,
    aspect: f64,
    focal: [f64; 2],
    aperture: Option<[f64; 2]>,
    /// Odak uzaklığı, c0 - 1, c1..c4.
    distortion: Vec<[f64; 6]>,
    /// Odak uzaklığı, kırmızı v c b, mavi v c b.
    tca: Vec<[f64; 7]>,
    /// Odak uzaklığı, diyafram, k1..k3.
    vignetting: Vec<[f64; 5]>,
}

impl Lens {
    fn id(&self) -> String {
        format!("{}|{}", self.maker, self.names[0])
    }
}

fn db() -> &'static Db {
    static DB: OnceLock<Db> = OnceLock::new();
    DB.get_or_init(|| serde_json::from_str(include_str!("../data/lenses.json")).expect("lens verisi"))
}

/// Harf ve rakam öbekleri: "18-55mm f/3.5G" -> 18 55 mm f 3 5 g
fn words(s: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let mut kind = 0;
    for c in s.to_lowercase().chars() {
        let k = if c.is_ascii_digit() { 1 } else if c.is_alphabetic() { 2 } else { 0 };
        if k != 0 && k == kind {
            out.last_mut().unwrap().push(c);
        } else if k != 0 {
            out.push(c.into());
        }
        kind = k;
    }
    out
}

fn camera(src: &Source) -> Option<&'static (String, Vec<String>, String, f64)> {
    let maker = words(&src.make).into_iter().next()?;
    let plain = |s: &str| {
        words(s).into_iter().filter(|w| *w != maker && w != "digital" && w != "corporation").collect::<String>()
    };
    let model = plain(&src.model);
    if model.is_empty() {
        return None;
    }
    db().cameras.iter().find(|c| words(&c.0).first() == Some(&maker) && c.1.iter().any(|m| plain(m) == model))
}

/// "18-55mm f/3.5-5.6" içindeki odak ve diyafram aralıkları.
fn spec(name: &str) -> (Option<[f64; 2]>, Option<[f64; 2]>) {
    let s = name.to_lowercase();
    let range = |t: &str| -> Option<[f64; 2]> {
        let mut n = t.split('-').map(|v| v.trim().parse::<f64>().ok());
        let a = n.next()??;
        Some([a, n.next().flatten().unwrap_or(a)])
    };
    let numeric = |c: char| c.is_ascii_digit() || c == '.' || c == '-';
    let focal = s.match_indices("mm").find_map(|(i, _)| {
        let head = s[..i].trim_end();
        range(&head[head.rfind(|c| !numeric(c)).map_or(0, |p| p + head[p..].chars().next().unwrap().len_utf8())..])
    });
    let aperture = s.match_indices('f').find_map(|(i, _)| {
        let t = s[i + 1..].trim_start_matches(['/', ' ']);
        range(t[..t.find(|c| !numeric(c)).unwrap_or(t.len())].trim_end_matches('-'))
    });
    (focal, aperture)
}

/// Fotoğraftaki lensin adı; aynı lensle çekilmiş fotoğraflarda aynıdır.
pub fn key(src: &Source) -> String {
    if !src.lens.is_empty() {
        return src.lens.clone();
    }
    let [a, b, c, d] = src.lens_spec;
    let n = |v: f32| format!("{}", (v * 10.0).round() / 10.0);
    let range = |a: f32, b: f32| if b > a { format!("{}-{}", n(a), n(b)) } else { n(a) };
    match (a > 0.0, c > 0.0) {
        (true, true) => format!("{}mm f/{}", range(a, b), range(c, d)),
        (true, false) => format!("{}mm", range(a, b)),
        _ => String::new(),
    }
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Match {
    pub id: String,
    pub name: String,
    /// Fotoğraftaki bilgilerle uyuşuyor; değilse yalnızca takılabilen bir lens.
    pub sure: bool,
}

/// Bu kamera ve odak uzaklığıyla kullanılmış olabilecek lensler, en olası başta.
pub fn matches(src: &Source) -> Vec<Match> {
    let Some((maker, _, mount, crop)) = camera(src) else { return Vec::new() };
    let compat = db().mounts.get(mount);
    let fits = |l: &Lens| l.mounts.iter().any(|m| m == mount || compat.is_some_and(|c| c.contains(m)));
    let key = key(src);
    let (named_focal, named_aperture) = spec(&key);
    let [a, b, c, d] = src.lens_spec.map(|v| v as f64);
    let focal = if a > 0.0 { Some([a, b.max(a)]) } else { named_focal };
    let aperture = if c > 0.0 { Some([c, d.max(c)]) } else { named_aperture };
    let near = |x: [f64; 2], y: [f64; 2], by: f64| (0..2).all(|i| (x[i] / y[i] - 1.0).abs() < by);
    let tokens = |s: &str| {
        let mut w = words(s);
        w.retain(|w| !matches!(&w[..], "mm" | "f" | "lens" | "zoom" | "nikkor") && w.parse::<f64>().is_err());
        w.sort();
        w.dedup();
        w
    };
    let mine = tokens(&key);
    // Sabit lensli kameranın bağlantısı yalnızca ona özgüdür.
    let fixed = db().lenses.iter().filter(|l| l.mounts.contains(mount)).map(|l| l.id()).collect::<std::collections::HashSet<_>>().len() == 1
        && compat.is_none_or(Vec::is_empty);
    let mut found: Vec<(f64, Match)> = Vec::new();
    for l in &db().lenses {
        let shot = src.focal as f64;
        if !fits(l)
            || crop / l.crop < 0.96
            || (shot > 0.0 && (shot < l.focal[0] * 0.95 || shot > l.focal[1] * 1.05))
        {
            continue;
        }
        let same_focal = focal.map(|f| near(f, l.focal, 0.04));
        let same_aperture = match (aperture, l.aperture) {
            (Some(x), Some(y)) => Some(near(x, y, 0.06)),
            _ => None,
        };
        let alike = l
            .names
            .iter()
            .map(|n| {
                let t = tokens(n);
                let both = t.iter().filter(|w| mine.contains(w)).count() as f64;
                both / (t.len() + mine.len()).max(1) as f64 * 2.0
            })
            .fold(0.0, f64::max);
        let sure = fixed || same_focal == Some(true) && same_aperture != Some(false);
        let score = sure as u8 as f64 * 10.0
            + (same_aperture == Some(true)) as u8 as f64 * 2.0
            + alike * 4.0
            + (words(&l.maker).first() == words(maker).first()) as u8 as f64;
        let id = l.id();
        // Aynı lens farklı algılayıcılarda ölçülmüş olabilir.
        if !found.iter().any(|(_, m)| m.id == id) {
            found.push((score, Match { id, name: l.names[0].clone(), sure }));
        }
    }
    found.sort_by(|a, b| b.0.total_cmp(&a.0).then_with(|| a.1.name.cmp(&b.1.name)));
    found.into_iter().map(|m| m.1).collect()
}

/// Fotoğrafa uygulanacak düzeltme.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Warp {
    /// rd = r (1 + c0 r + c1 r² + c2 r³ + c3 r⁴)
    pub bend: [f64; 4],
    /// Kırmızı ve mavi için ek ölçek: v + c r + b r².
    pub red: [f64; 3],
    pub blue: [f64; 3],
    /// Köşe ışığı: 1 + k1 r² + k2 r⁴ + k3 r⁶.
    pub shade: [f64; 3],
    /// Elle köşe ışığı, r = 1'de EV.
    pub lift: f64,
    /// p / (1 + g·p)
    pub tilt: [f64; 2],
    /// Boş kenar kalmaması için ölçek.
    pub fit: f64,
}

pub const NONE: Warp = Warp {
    bend: [0.0; 4],
    red: [1.0, 0.0, 0.0],
    blue: [1.0, 0.0, 0.0],
    shade: [0.0; 3],
    lift: 0.0,
    tilt: [0.0; 2],
    fit: 1.0,
};

/// Komşu ölçümlerden Hermite eğrisi; aralık dışında en yakın ölçüm. `scaled`
/// sütunları Lensfun gibi odak uzaklığıyla çarpılarak ara değerlenir.
fn along<const N: usize>(rows: &[[f64; N]], focal: f64, scaled: [bool; N]) -> Option<[f64; N]> {
    let i = rows.partition_point(|r| r[0] <= focal);
    if i == 0 || i == rows.len() {
        return rows.get(i.saturating_sub(1)).copied();
    }
    let row = |j: usize| -> Option<[f64; N]> {
        let r = rows.get(j)?;
        Some(std::array::from_fn(|k| if scaled[k] { r[k] * r[0] } else { r[k] }))
    };
    let (p, q) = (row(i - 1)?, row(i)?);
    let before = i.checked_sub(2).and_then(row);
    let after = row(i + 1);
    let t = (focal - p[0]) / (q[0] - p[0]);
    let (t2, t3) = (t * t, t * t * t);
    Some(std::array::from_fn(|k| {
        let m0 = before.map_or(q[k] - p[k], |b| (q[k] - b[k]) / 2.0);
        let m1 = after.map_or(q[k] - p[k], |a| (a[k] - p[k]) / 2.0);
        let v = (2.0 * t3 - 3.0 * t2 + 1.0) * p[k]
            + (t3 - 2.0 * t2 + t) * m0
            + (3.0 * t2 - 2.0 * t3) * q[k]
            + (t3 - t2) * m1;
        if scaled[k] { v / focal } else { v }
    }))
}

/// Yakın ölçümlerin uzaklığa göre ağırlıklı ortalaması.
fn shade(l: &Lens, focal: f64, aperture: f64) -> Option<[f64; 3]> {
    if aperture <= 0.0 {
        return None;
    }
    let span = (l.focal[1] - l.focal[0]).max(1e-6);
    let (mut sum, mut total, mut nearest) = ([0.0; 3], 0.0, f64::MAX);
    for r in &l.vignetting {
        let d = ((r[0] - focal) / span).hypot(4.0 / r[1] - 4.0 / aperture);
        let k = [r[2], r[3], r[4]];
        if d < 1e-4 {
            return Some(k);
        }
        nearest = nearest.min(d);
        let w = d.powf(-3.5);
        total += w;
        for i in 0..3 {
            sum[i] += k[i] * w;
        }
    }
    (nearest <= 1.0).then(|| sum.map(|v| v / total))
}

/// `id` lensinin bu fotoğraftaki düzeltmesi.
fn profile(src: &Source, id: &str) -> Warp {
    let mut w = NONE;
    let Some(crop) = camera(src).map(|c| c.3) else { return w };
    // Algılayıcısı bizimkine en yakın (ve daha küçük olmayan) ölçüm.
    let best = |has: fn(&Lens) -> bool| {
        db().lenses
            .iter()
            .filter(|l| l.id() == id && has(l) && crop / l.crop >= 0.96)
            .min_by(|a, b| (crop / a.crop).total_cmp(&(crop / b.crop)))
    };
    let focal = |l: &Lens| if src.focal > 0.0 { src.focal as f64 } else { l.focal[0] };
    // Lensfun'da r = 1, ölçüm karesinin yarım kısa kenarıdır.
    let unit = |l: &Lens| l.crop / crop * l.aspect.hypot(1.0);
    if let Some(l) = best(|l| !l.distortion.is_empty()) {
        let u = unit(l);
        let c = along(&l.distortion, focal(l), [false, true, true, true, true, true]).unwrap();
        w.bend = std::array::from_fn(|i| c[i + 2] * (u / (1.0 + c[1])).powi(i as i32 + 1) / (1.0 + c[1]));
    }
    if let Some(l) = best(|l| !l.tca.is_empty()) {
        let u = unit(l);
        let c = along(&l.tca, focal(l), [false, false, true, true, false, true, true]).unwrap();
        w.red = [c[1], c[2] * u, c[3] * u * u];
        w.blue = [c[4], c[5] * u, c[6] * u * u];
    }
    if let Some(l) = best(|l| !l.vignetting.is_empty())
        && let Some(k) = shade(l, focal(l), src.aperture as f64)
    {
        let u = l.crop / crop;
        w.shade = [k[0] * u.powi(2), k[1] * u.powi(4), k[2] * u.powi(6)];
    }
    w
}

impl Warp {
    /// `turn`: çıktı eksenlerinin kaynaktaki yönleri (geometry.rs'teki map).
    pub fn new(src: &Source, s: &Settings, found: &[Match], turn: &[[f64; 3]; 2]) -> Warp {
        let mut w = NONE;
        if s.lens {
            let key = key(src);
            let picked = s.lens_pick.as_ref().filter(|p| p[0] == key).map(|p| &p[1]);
            let auto = found.first().filter(|m| m.sure).map(|m| &m.id);
            if let Some(id) = picked.or(auto) {
                w = profile(src, id);
            }
        }
        let n = |v: f64| (v / 100.0).clamp(-1.0, 1.0);
        w.bend[1] += n(s.lens_distortion) * 0.25;
        w.lift = n(s.lens_vignette) * 2.0;
        let g = [n(s.perspective_x) * 0.6, n(s.perspective_y) * -0.6];
        w.tilt = std::array::from_fn(|i| turn[i][0] * g[0] + turn[i][1] * g[1]);
        if w.moves() {
            w.fit = w.largest(src.width as f64, src.height as f64);
        }
        w
    }

    /// Pikselleri yerinden oynatıyor mu?
    pub fn moves(&self) -> bool {
        self.bend != [0.0; 4] || self.tilt != [0.0; 2] || self.fringes()
    }
    pub fn fringes(&self) -> bool {
        self.red != NONE.red || self.blue != NONE.blue
    }

    /// Düzeltilmiş konumdan kaynaktaki konuma (yeşil kanal).
    pub fn map(&self, p: [f64; 2]) -> [f64; 2] {
        let k = self.fit / (1.0 + self.fit * (self.tilt[0] * p[0] + self.tilt[1] * p[1])).max(0.05);
        let q = [p[0] * k, p[1] * k];
        let r = q[0].hypot(q[1]);
        let [a, b, c, d] = self.bend;
        let m = 1.0 + r * (a + r * (b + r * (c + r * d)));
        [q[0] * m, q[1] * m]
    }

    /// [`Warp::map`]in tersi, yinelemeyle.
    pub fn unmap(&self, q: [f64; 2]) -> [f64; 2] {
        let mut p = q;
        for _ in 0..40 {
            let m = self.map(p);
            p = std::array::from_fn(|i| p[i] + (q[i] - m[i]) * 0.8);
        }
        p
    }

    /// Çerçevenin hiçbir noktasının fotoğrafın dışına düşmediği en büyük ölçek.
    fn largest(&self, w: f64, h: f64) -> f64 {
        let d = w.hypot(h);
        let (hw, hh) = (w / d, h / d);
        let edge: Vec<[f64; 2]> = (0..=32)
            .map(|i| i as f64 / 16.0 - 1.0)
            .flat_map(|t| [[t * hw, -hh], [t * hw, hh], [-hw, t * hh], [hw, t * hh]])
            .collect();
        let inside = |fit: f64| {
            let t = Warp { fit, ..*self };
            edge.iter().all(|p| {
                let q = t.map(*p);
                q[0].abs() <= hw + 1e-9 && q[1].abs() <= hh + 1e-9
            })
        };
        let (mut lo, mut hi) = (0.1, 1.5);
        while lo < hi && inside(lo + 0.02) {
            lo += 0.02;
        }
        hi = hi.min(lo + 0.02);
        for _ in 0..20 {
            let m = (lo + hi) / 2.0;
            if inside(m) { lo = m } else { hi = m }
        }
        lo
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shot(make: &str, model: &str, lens: &str, spec: [f32; 4], focal: f32, aperture: f32) -> Source {
        let mut s = crate::decode::blank(4288, 2848);
        (s.make, s.model, s.lens) = (make.into(), model.into(), lens.into());
        (s.lens_spec, s.focal, s.aperture) = (spec, focal, aperture);
        s
    }

    #[test]
    fn reads_names() {
        assert_eq!(spec("AF-S DX 18-105mm f/3.5-5.6G"), (Some([18.0, 105.0]), Some([3.5, 5.6])));
        assert_eq!(spec("Sigma 24mm F1.4 DG"), (Some([24.0, 24.0]), Some([1.4, 1.4])));
        assert_eq!(spec("AF-S Nikkor 24-85 mm f/4"), (Some([24.0, 85.0]), Some([4.0, 4.0])));
        assert_eq!(spec("ğüş"), (None, None));
    }

    #[test]
    fn finds_lenses() {
        for (src, want) in [
            (shot("Nikon", "D90", "AF-S 18-105mm f/3.5-5.6 G VR", [18.0, 105.0, 3.5, 5.6], 35.0, 5.6), "18-105mm f/3.5-5.6G ED VR"),
            (shot("NIKON CORPORATION", "NIKON D90", "", [18.0, 105.0, 3.5, 5.6], 18.0, 3.5), "18-105mm"),
            (shot("Nikon", "D90", "", [35.0, 35.0, 1.8, 1.8], 35.0, 1.8), "AF-S DX Nikkor 35mm f/1.8G"),
            (shot("Nikon", "D90", "", [50.0, 50.0, 1.8, 1.8], 50.0, 1.8), "50mm f/1.8"),
            (shot("Nikon", "D90", "", [55.0, 200.0, 4.0, 5.6], 100.0, 8.0), "55-200mm"),
            (shot("Nikon", "D90", "VR", [18.0, 55.0, 3.5, 5.6], 18.0, 8.0), "18-55mm f/3.5-5.6G VR"),
            (shot("Canon", "EOS 40D", "EF-S 17-85mm f/4-5.6 IS USM", [0.0; 4], 17.0, 4.0), "17-85mm"),
        ] {
            let m = matches(&src);
            assert!(m[0].sure && m[0].name.contains(want), "{want}: {:?}", &m[..3.min(m.len())]);
        }
        // Lens bilgisi yoksa seçmek kullanıcıya kalır.
        let m = matches(&shot("Nikon", "D90", "", [0.0; 4], 35.0, 4.0));
        assert!(m.len() > 10 && m.iter().all(|m| !m.sure));
        assert!(matches(&shot("Apple", "iPhone 99", "", [0.0; 4], 4.0, 1.8)).is_empty());
    }

    /// Değerler Lensfun'ın kendi kitaplığıyla üretildi (tools/lensfun_check.cpp).
    #[test]
    fn agrees_with_lensfun() {
        for line in include_str!("../tests/lensfun.txt").lines() {
            let (name, rest) = line.split_once('\t').unwrap();
            let v: Vec<f64> = rest.split('\t').map(|v| v.parse().unwrap()).collect();
            let src = shot("Nikon", "D90", "", [0.0; 4], v[0] as f32, v[1] as f32);
            let id = matches(&src).into_iter().find(|m| m.name == name).expect(name).id;
            let w = profile(&src, &id);
            let hd = 4288f64.hypot(2848.0) / 2.0;
            for p in v[2..].as_chunks::<9>().0 {
                let at = [(p[0] + 0.5 - 2144.0) / hd, (p[1] + 0.5 - 1424.0) / hd];
                let q = w.map(at);
                let r = q[0].hypot(q[1]);
                let px = |c: [f64; 3]| {
                    let m = c[0] + r * (c[1] + r * c[2]);
                    [q[0] * m * hd + 2143.5, q[1] * m * hd + 1423.5]
                };
                let got = [px(w.red), px(NONE.red), px(w.blue)].concat();
                for (a, b) in got.iter().zip(&p[2..8]) {
                    assert!((a - b).abs() < 0.3, "{name} {} {at:?}: {got:?} {:?}", v[0], &p[2..8]);
                }
                let r2 = at[0] * at[0] + at[1] * at[1];
                let gain = 1.0 / (1.0 + r2 * (w.shade[0] + r2 * (w.shade[1] + r2 * w.shade[2])));
                assert!((gain - p[8]).abs() < 0.01, "{name}: ışık {gain} {}", p[8]);
            }
        }
    }

    #[test]
    fn never_shows_empty_edges() {
        let src = shot("Nikon", "D90", "", [18.0, 105.0, 3.5, 5.6], 18.0, 3.5);
        let found = matches(&src);
        let turn = [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0]];
        let d = 4288f64.hypot(2848.0);
        let (hw, hh) = (4288.0 / d, 2848.0 / d);
        for lens_distortion in [-100.0, 0.0, 100.0] {
            for perspective_x in [-100.0, 0.0] {
                for perspective_y in [-60.0, 0.0, 100.0] {
                    let s = Settings { lens: true, lens_distortion, perspective_x, perspective_y, ..Default::default() };
                    let w = Warp::new(&src, &s, &found, &turn);
                    let mut reach = 0f64;
                    for i in 0..=100 {
                        for j in 0..=100 {
                            let q = w.map([hw * (i as f64 / 50.0 - 1.0), hh * (j as f64 / 50.0 - 1.0)]);
                            reach = reach.max(q[0].abs() / hw).max(q[1].abs() / hh);
                        }
                    }
                    assert!(reach < 1.0005 && reach > 0.995, "{s:?}: {reach}");
                }
            }
        }
    }
}

//! Düzenleme ayarları ve bunların GPU parametrelerine çevrilmesi.
use crate::{color, curve};
use crate::decode::Source;
use serde::{Deserialize, Serialize};

/// Taşınabilir (JSON) ayarlar. Eksik alanlar varsayılan alır; böylece eski
/// dosyalar yeni sürümlerde açılmaya devam eder. Kaydırıcılar -100..100.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    /// EV cinsinden.
    pub exposure: f64,
    /// Kelvin; yoksa çekim anındaki değer.
    pub temp: Option<f64>,
    pub tint: Option<f64>,
    pub contrast: f64,
    pub highlights: f64,
    pub shadows: f64,
    pub whites: f64,
    pub blacks: f64,
    pub saturation: f64,
    pub vibrance: f64,
    /// Renk bazlı ayarlar; sıra: kırmızı, turuncu, sarı, yeşil, turkuaz, mavi, mor, eflatun.
    pub hue: [f64; 8],
    pub sat: [f64; 8],
    pub lum: [f64; 8],
    pub curve: Curves,
    /// Bkz. geometry.rs. Yoksa fotoğrafın tamamı (ufuk açısının izin verdiği kadarı).
    pub crop: Option<[f64; 4]>,
    /// Ufuk düzeltme, derece; pozitif saat yönü.
    pub angle: f64,
    /// Saat yönünde 90° dönüş sayısı.
    pub rotate: i32,
    pub flip: bool,
}

/// Ton eğrisi noktaları ([girdi, çıktı], 0..1). Boş liste düz çizgidir.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Curves {
    pub rgb: Vec<[f64; 2]>,
    pub r: Vec<[f64; 2]>,
    pub g: Vec<[f64; 2]>,
    pub b: Vec<[f64; 2]>,
}

#[repr(C)]
#[derive(Clone, Copy, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Params {
    /// Kamera -> çalışma uzayı (satırlar); beyaz dengesi ve pozlama dahil.
    matrix: [[f32; 4]; 3],
    /// contrast, highlights, shadows, base_curve
    tone: [f32; 4],
    /// siyah, beyaz noktası, saturation, vibrance
    range: [f32; 4],
    /// hsl açık mı, eğri açık mı
    flags: [f32; 4],
    /// Çıktı pikseli -> yüklenen doku pikseli; w: örnekleme (0 çift doğrusal, 1 kübik)
    pub map: [[f32; 4]; 2],
    /// Fotoğrafın doku içindeki sınırları (x0, y0, x1, y1); dışı siyah.
    pub bounds: [f32; 4],
    hsl: [[f32; 4]; 8],
    curve: [[f32; 4]; curve::SIZE],
}

/// RAW'lar için başlangıç pozlaması (EV): kameralar üst bölgeyi korumak için
/// orta griyi düşük kaydeder.
const RAW_BASE_EV: f64 = 0.7;

pub fn as_shot(src: &Source) -> (f64, f64) {
    let inv = color::invert(&src.cam_xyz).expect("cam_xyz decode sırasında doğrulandı");
    color::temp_tint(color::apply(&inv, src.mul.map(|m| 1.0 / m)))
}

impl Settings {
    pub fn params(&self, src: &Source) -> Params {
        let mut wb = [1.0; 3];
        if self.temp.is_some() || self.tint.is_some() {
            let (t0, k0) = as_shot(src);
            // Hedefi çekim anına oranla: ayar çekim değerindeyken sonuç birebir aynı kalır.
            let neutral = |t: f64, k: f64| {
                color::apply(&src.cam_xyz, color::white_xyz(t.clamp(color::TEMP_MIN, color::TEMP_MAX), k))
            };
            let a = neutral(t0, k0);
            let b = neutral(self.temp.unwrap_or(t0), self.tint.unwrap_or(k0).clamp(-150.0, 150.0));
            let r: [f64; 3] = std::array::from_fn(|i| a[i].max(1e-4) / b[i].max(1e-4));
            wb = r.map(|x| x / r[1]);
        }
        let ev = self.exposure.clamp(-10.0, 10.0) + if src.is_raw { RAW_BASE_EV } else { 0.0 };
        let g = src.gain * 2f64.powf(ev);
        let m = color::mul(
            &color::mul(&color::SRGB_TO_WORK, &src.rgb_cam),
            &color::diag(wb.map(|x| x * g)),
        );
        let c = &self.curve;
        let has_curve = [&c.rgb, &c.r, &c.g, &c.b].iter().any(|p| !p.is_empty());
        let (all, rgb) = (curve::sample(&c.rgb), [&c.r, &c.g, &c.b].map(|p| curve::sample(p)));
        let has_hsl = [self.hue, self.sat, self.lum].as_flattened().iter().any(|v| *v != 0.0);
        let n = |v: f64| (v / 100.0).clamp(-1.0, 1.0) as f32;
        Params {
            matrix: m.map(|r| [r[0] as f32, r[1] as f32, r[2] as f32, 0.0]),
            tone: [
                n(self.contrast),
                n(self.highlights),
                n(self.shadows),
                if src.is_raw { 1.0 } else { 0.0 },
            ],
            range: [
                -0.15 * n(self.blacks),
                1.0 - 0.25 * n(self.whites),
                n(self.saturation),
                n(self.vibrance),
            ],
            flags: [has_hsl as u8 as f32, has_curve as u8 as f32, 0.0, 0.0],
            map: [[0.0; 4]; 2],
            bounds: [0.0; 4],
            hsl: std::array::from_fn(|i| [n(self.hue[i]), n(self.sat[i]), n(self.lum[i]), 0.0]),
            curve: std::array::from_fn(|i| {
                let v = |c: usize| curve::eval(&rgb[c], all[i]);
                [v(0), v(1), v(2), 0.0]
            }),
        }
    }
}

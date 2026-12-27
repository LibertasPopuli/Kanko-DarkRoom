//! Düzenleme ayarları ve bunların GPU parametrelerine çevrilmesi.
use crate::decode::Source;
use crate::gpu::{Pass, Step};
use crate::heal::Spot;
use crate::lens::Warp;
use crate::mask::{self, Kind, Mask};
use crate::noise::{Noise, SCALES};
use crate::{color, curve};
use serde::{Deserialize, Serialize};

/// Taşınabilir (JSON) ayarlar. Eksik alanlar varsayılan alır; böylece eski
/// dosyalar yeni sürümlerde açılmaya devam eder. Kaydırıcılar -100..100.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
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
    pub texture: f64,
    pub clarity: f64,
    pub dehaze: f64,
    /// Yoksa RAW'da [`RAW_SHARPEN`], diğerlerinde 0: kamera JPEG'i zaten işlemiştir.
    pub sharpen: Option<f64>,
    /// Piksel.
    pub sharpen_radius: Option<f64>,
    pub sharpen_mask: f64,
    pub noise_luma: f64,
    /// Yoksa RAW'da [`RAW_NOISE_COLOR`], diğerlerinde 0.
    pub noise_color: Option<f64>,
    pub vignette: f64,
    /// 0..100, yoksa 50.
    pub vignette_mid: Option<f64>,
    pub vignette_feather: Option<f64>,
    pub grain: f64,
    pub grain_size: Option<f64>,
    /// Renk tonlama: gölge, orta ton, ışık, genel.
    pub grade_hue: [f64; 4],
    pub grade_sat: [f64; 4],
    pub grade_lum: [f64; 4],
    pub grade_blend: Option<f64>,
    pub grade_balance: f64,
    pub masks: Vec<Mask>,
    /// Kapatılan lekeler, uygulanma sırasıyla (heal.rs).
    pub heals: Vec<Spot>,
    /// Renk bazlı ayarlar; sıra: kırmızı, turuncu, sarı, yeşil, turkuaz, mavi, mor, eflatun.
    pub hue: [f64; 8],
    pub sat: [f64; 8],
    pub lum: [f64; 8],
    pub curve: Curves,
    /// Lens düzeltme (lens.rs).
    pub lens: bool,
    /// Kullanıcının seçtiği lens: fotoğraftaki lens adı (lens::key) ve seçilen
    /// kayıt. Başka lensle çekilmiş fotoğrafa kopyalanırsa etkisizdir.
    pub lens_pick: Option<[String; 2]>,
    pub lens_distortion: f64,
    pub lens_vignette: f64,
    pub perspective_x: f64,
    pub perspective_y: f64,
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
    /// Doku pikseli -> ışık haritası pikseli: ölçek x, y, kayma x, y.
    pub guide: [f32; 4],
    /// Hedef pikseli -> çıktı pikseli: ölçek x, y, kayma x, y.
    pub view: [f32; 4],
    /// Çıktı genişliği, yüksekliği, tane boyu, tane miktarı.
    pub size: [f32; 4],
    /// clarity, dehaze, vinyet miktarı, vinyet orta noktası
    local: [f32; 4],
    /// Haritanın parlaklık katsayıları; w: vinyet yumuşaklığı
    luma: [f32; 4],
    haze: [f32; 4],
    grade: [[f32; 4]; 4],
    /// geçiş, denge
    blend: [f32; 4],
    /// Doku pikseli -> maske konumu: ölçek, kayma x, y; maske sayısı.
    pub place: [f32; 4],
    /// Gösterilen maske (-1 yok), fırça katmanının uzun kenarı.
    pub show: [f32; 4],
    /// Fotoğrafın merkezi (doku pikseli), yarım köşegen (doku pikseli), ölçek.
    pub center: [f32; 4],
    /// Perspektif x, y; konum değişiyor mu, renk saçağı düzeltiliyor mu.
    tilt: [f32; 4],
    bend: [f32; 4],
    red: [f32; 4],
    blue: [f32; 4],
    /// k1..k3, elle köşe ışığı.
    shade: [f32; 4],
    masks: [MaskParams; mask::MAX],
    hsl: [[f32; 4]; 8],
    curve: [[f32; 4]; curve::SIZE],
}

/// develop.wgsl'deki Mask.
#[repr(C)]
#[derive(Clone, Copy, bytemuck::Pod, bytemuck::Zeroable)]
struct MaskParams {
    shape: [f32; 4],
    geo: [f32; 4],
    more: [f32; 4],
    tone: [f32; 4],
    look: [f32; 4],
    gain: [f32; 4],
}

/// RAW'lar için başlangıç pozlaması (EV): kameralar üst bölgeyi korumak için
/// orta griyi düşük kaydeder.
const RAW_BASE_EV: f64 = 0.7;
/// RAW'da kameranın yapmadığı işler için başlangıç değerleri (arayüz de kullanır).
pub const RAW_SHARPEN: f64 = 40.0;
pub const RAW_NOISE_COLOR: f64 = 25.0;

/// Işık haritasının çıkarıldığı parlaklık: çekim ayarlarıyla Rec.2020 Y.
pub fn guide_luma(src: &Source) -> [f32; 3] {
    let m = color::mul(&color::SRGB_TO_WORK, &src.rgb_cam);
    let y = [0.2627, 0.6780, 0.0593];
    std::array::from_fn(|c| (0..3).map(|r| y[r] * m[r][c]).sum::<f64>() as f32)
}

/// Beyaz dengesini bir (Kelvin, ton) değerinden ötekine taşıyan kamera çarpanları.
/// İki değer aynıysa sonuç tam 1'dir.
fn white_gain(src: &Source, from: (f64, f64), to: (f64, f64)) -> [f64; 3] {
    let neutral = |(t, k): (f64, f64)| {
        let k = k.clamp(-210.0, 210.0);
        color::apply(&src.cam_xyz, color::white_xyz(t.clamp(color::TEMP_MIN, color::TEMP_MAX), k))
    };
    let (a, b) = (neutral(from), neutral(to));
    let r: [f64; 3] = std::array::from_fn(|i| a[i].max(1e-4) / b[i].max(1e-4));
    r.map(|x| x / r[1])
}

/// Doygun HSV renginin OKLab'daki yönü.
fn hue_direction(deg: f64) -> [f64; 2] {
    let rgb: [f64; 3] = [5.0, 3.0, 1.0].map(|n| {
        let k = (n + deg.rem_euclid(360.0) / 60.0) % 6.0;
        let v: f64 = 1.0 - k.min(4.0 - k).clamp(0.0, 1.0);
        v.powf(2.2)
    });
    let lms = [
        0.4122214708 * rgb[0] + 0.5363325363 * rgb[1] + 0.0514459929 * rgb[2],
        0.2119034982 * rgb[0] + 0.6806995451 * rgb[1] + 0.1073969566 * rgb[2],
        0.0883024619 * rgb[0] + 0.2817188376 * rgb[1] + 0.6299787005 * rgb[2],
    ]
    .map(f64::cbrt);
    let a = 1.9779984951 * lms[0] - 2.4285922050 * lms[1] + 0.4505937099 * lms[2];
    let b = 0.0259040371 * lms[0] + 0.7827717662 * lms[1] - 0.8086757660 * lms[2];
    let l = a.hypot(b).max(1e-9);
    [a / l, b / l]
}

pub fn as_shot(src: &Source) -> (f64, f64) {
    let inv = color::invert(&src.cam_xyz).expect("cam_xyz decode sırasında doğrulandı");
    color::temp_tint(color::apply(&inv, src.mul.map(|m| 1.0 / m)))
}

impl Settings {
    fn mask_params(&self, src: &Source, at: usize) -> MaskParams {
        let Some(m) = self.masks.get(at) else { return bytemuck::Zeroable::zeroed() };
        let n = |v: f64| (v / 100.0).clamp(-1.0, 1.0) as f32;
        let long = src.width.max(src.height) as f64;
        // 0..1 konumdan, uzun kenarı 1 olan düzleme.
        let pos = |p: [f64; 2]| [(p[0] * src.width as f64 / long) as f32, (p[1] * src.height as f64 / long) as f32];
        let geo = match m.kind {
            Kind::Radial => {
                let c = pos(m.center);
                [c[0], c[1], m.radius[0].max(1e-4) as f32, m.radius[1].max(1e-4) as f32]
            }
            _ => {
                let (a, b) = (pos(m.a), pos(m.b));
                [a[0], a[1], b[0], b[1]]
            }
        };
        let (sin, cos) = m.angle.to_radians().sin_cos();
        let lum = m.lum.unwrap_or([0.0, 100.0]);
        let mut gain = [1.0; 3];
        if m.temp != 0.0 || m.tint != 0.0 {
            // Genel beyaz dengesine göre kayma; mired ölçeğinde eşit adım eşit etkidir.
            let (t0, k0) = as_shot(src);
            let (t0, k0) = (self.temp.unwrap_or(t0), self.tint.unwrap_or(k0));
            let mired = 1e6 / t0.clamp(color::TEMP_MIN, color::TEMP_MAX) - m.temp.clamp(-100.0, 100.0) * 0.8;
            let t = (1e6 / mired.max(1.0)).clamp(color::TEMP_MIN, color::TEMP_MAX);
            gain = white_gain(src, (t0, k0), (t, k0 + m.tint.clamp(-100.0, 100.0) * 0.6));
        }
        let on = !m.off;
        let v = |x: f32| if on { x } else { 0.0 };
        MaskParams {
            shape: [
                match m.kind {
                    Kind::Brush | Kind::Sky | Kind::Person => 0.0,
                    Kind::Linear => 1.0,
                    Kind::Radial => 2.0,
                },
                m.invert as u8 as f32,
                n(m.feather).max(0.01),
                m.lum.is_some() as u8 as f32,
            ],
            geo,
            more: [cos as f32, sin as f32, n(lum[0]), n(lum[1])],
            tone: [v(m.exposure.clamp(-5.0, 5.0) as f32), v(n(m.contrast)), v(n(m.highlights)), v(n(m.shadows))],
            look: [
                v(n(m.saturation)),
                v(n(m.clarity)),
                v(n(m.dehaze)),
                if m.layered() { at as f32 } else { -1.0 },
            ],
            gain: if on { [gain[0] as f32, gain[1] as f32, gain[2] as f32, 0.0] } else { [1.0; 4] },
        }
    }

    /// Verilen küçültme düzeyindeki parça için komşuluk işlemleri. Ölçekler
    /// kaynak pikselidir; küçültülmüş düzeyde görünmeyecek ince ölçekler atlanır.
    pub fn detail(&self, src: &Source, noise: &[Noise; SCALES], level: usize) -> Vec<(Pass, Step)> {
        let n = |v: f64| (v / 100.0).clamp(-1.0, 1.0) as f32;
        let zero = Step { a: [0.0; 4], b: [0.0; 4], c: [0.0; 4] };
        let raw = |v: f64| if src.is_raw { v } else { 0.0 };
        let luma = n(self.noise_luma).max(0.0).sqrt();
        let chroma = n(self.noise_color.unwrap_or(raw(RAW_NOISE_COLOR))).max(0.0).sqrt();
        let mut out = Vec::new();
        if luma > 0.0 || chroma > 0.0 {
            for (i, s) in noise.iter().enumerate().skip(level) {
                let a = [
                    (1u32 << (i - level)) as f32,
                    (s.luma * 4.0 * luma).max(1e-6),
                    (s.chroma * 6.0 * chroma).max(1e-6),
                    (s.luma * 8.0).max(0.05),
                ];
                out.push((Pass::Denoise, Step { a, ..zero }));
            }
        }
        let texture = n(self.texture);
        if texture != 0.0 {
            let long = src.width.max(src.height) as f64;
            let scales = ((long / 1000.0).log2().round() as i64 + 1).clamp(2, 4) as usize;
            for i in level..scales.max(level + 1) {
                out.push((Pass::Smooth, Step { a: [(1u32 << (i - level)) as f32, 0.0, 0.0, 0.0], ..zero }));
            }
        }
        let radius = self.sharpen_radius.unwrap_or(1.0).clamp(0.5, 2.0) as f32 / (1u32 << level) as f32;
        let sharpen = n(self.sharpen.unwrap_or(raw(RAW_SHARPEN))).max(0.0);
        let left = noise[level.min(SCALES - 1)].luma * (1.0 - 0.8 * luma);
        out.push((
            Pass::Finish,
            Step {
                b: [
                    texture * if texture > 0.0 { 1.3 } else { 0.8 },
                    // Yarım pikselden ince keskinlik bu düzeyde görünmez.
                    if radius < 0.4 { 0.0 } else { sharpen * 2.5 },
                    radius,
                    n(self.sharpen_mask).max(0.0),
                ],
                c: [left, 0.0, 0.0, 0.0],
                ..zero
            },
        ));
        out
    }

    pub fn params(&self, src: &Source, haze: [f32; 3]) -> Params {
        let mut wb = [1.0; 3];
        if self.temp.is_some() || self.tint.is_some() {
            let (t0, k0) = as_shot(src);
            wb = white_gain(src, (t0, k0), (self.temp.unwrap_or(t0), self.tint.unwrap_or(k0)));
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
        let has_grade = [self.grade_sat, self.grade_lum].as_flattened().iter().any(|v| *v != 0.0);
        let luma = guide_luma(src);
        let n = |v: f64| (v / 100.0).clamp(-1.0, 1.0) as f32;
        let half = |v: Option<f64>| n(v.unwrap_or(50.0)).max(0.0);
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
            flags: [
                has_hsl as u8 as f32,
                has_curve as u8 as f32,
                has_grade as u8 as f32,
                ([self.highlights, self.shadows, self.clarity, self.dehaze].iter().any(|v| *v != 0.0)
                    || self.masks.iter().any(|m| {
                        !m.off && [m.highlights, m.shadows, m.clarity, m.dehaze].iter().any(|v| *v != 0.0)
                    })) as u8 as f32,
            ],
            map: [[0.0; 4]; 2],
            bounds: [0.0; 4],
            guide: [0.0; 4],
            view: [0.0; 4],
            // Tane boyu burada göreli; çağıran çıktı boyutuyla çarpar.
            size: [0.0, 0.0, half(self.grain_size) * 0.0014 + 0.0003, n(self.grain).max(0.0) * 0.16],
            local: [
                n(self.clarity),
                n(self.dehaze),
                n(self.vignette),
                0.35 + 0.6 * half(self.vignette_mid),
            ],
            luma: [luma[0], luma[1], luma[2], 0.5 * half(self.vignette_feather)],
            haze: [haze[0], haze[1], haze[2], (src.gain * 2f64.powf(if src.is_raw { RAW_BASE_EV } else { 0.0 })) as f32],
            grade: std::array::from_fn(|i| {
                let d = hue_direction(self.grade_hue[i]);
                let s = n(self.grade_sat[i]).max(0.0) as f64 * 0.13;
                [(d[0] * s) as f32, (d[1] * s) as f32, n(self.grade_lum[i]), 0.0]
            }),
            blend: [half(self.grade_blend), n(self.grade_balance), 0.0, 0.0],
            place: [0.0, 0.0, 0.0, self.masks.len().min(mask::MAX) as f32],
            show: [-1.0, 0.0, 0.0, 0.0],
            center: [0.0, 0.0, 1.0, 1.0],
            tilt: [0.0; 4],
            bend: [0.0; 4],
            red: [0.0; 4],
            blue: [0.0; 4],
            shade: [0.0; 4],
            masks: std::array::from_fn(|i| self.mask_params(src, i)),
            hsl: std::array::from_fn(|i| [n(self.hue[i]), n(self.sat[i]), n(self.lum[i]), 0.0]),
            curve: std::array::from_fn(|i| {
                let v = |c: usize| curve::eval(&rgb[c], all[i]);
                [v(0), v(1), v(2), 0.0]
            }),
        }
    }
}

impl Params {
    pub fn warp(&mut self, w: &Warp) {
        let three = |v: [f64; 3], last: f64| [v[0], v[1], v[2], last].map(|v| v as f32);
        self.center[3] = w.fit as f32;
        self.tilt = [w.tilt[0], w.tilt[1], w.moves() as u8 as f64, w.fringes() as u8 as f64].map(|v| v as f32);
        self.bend = w.bend.map(|v| v as f32);
        self.red = three(w.red, 0.0);
        self.blue = three(w.blue, 0.0);
        self.shade = three(w.shade, w.lift);
    }

    pub fn hide_vignette(&mut self) {
        self.local[2] = 0.0;
    }
}

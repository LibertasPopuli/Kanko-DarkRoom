//! Gökyüzünü ve kişileri kendiliğinden bulan seçim.
//!
//! Küçük bir yapay sinir ağı (tools/models.py) fotoğrafın 513 piksellik kopyasında
//! aranan şeyin kabaca nerede olduğunu söyler. Sınırlar sonra fotoğrafın kendi
//! kenarlarına oturtulur (renkli "guided filter"). Her şey bu cihazda çalışır.
use crate::guide::Plane;
use crate::mask::Kind;
use rayon::prelude::*;
use rten::Model;
use rten_tensor::NdTensor;
use rten_tensor::prelude::*;
use std::sync::OnceLock;

/// Modellerin girdi boyutu; çıktı ızgarası buna uçlardan hizalıdır.
const SIZE: usize = 513;

/// Fotoğrafın her noktasının seçime ne kadar ait olduğu.
#[derive(Clone)]
pub struct Selection {
    pub width: u32,
    pub height: u32,
    pub data: Vec<u8>,
}

impl Selection {
    /// Fotoğrafın seçilen kısmı, 0..1.
    pub fn coverage(&self) -> f64 {
        self.data.iter().map(|v| *v as f64).sum::<f64>() / 255.0 / self.data.len().max(1) as f64
    }

    /// Saat yönünün tersine `q` çeyrek döndürür: `rotate: q` ile çizilmiş
    /// görüntünün seçimini kaynağın yönüne getirir.
    pub fn unrotate(self, q: i32) -> Selection {
        let (w, h) = (self.width as usize, self.height as usize);
        let q = q.rem_euclid(4);
        let (nw, nh) = if q % 2 == 1 { (h, w) } else { (w, h) };
        let data = (0..nw * nh)
            .into_par_iter()
            .map(|i| {
                let (x, y) = (i % nw, i / nw);
                let (sx, sy) = match q {
                    0 => (x, y),
                    1 => (w - 1 - y, x),
                    2 => (w - 1 - x, h - 1 - y),
                    _ => (y, h - 1 - x),
                };
                self.data[sy * w + sx]
            })
            .collect();
        Selection { width: nw as u32, height: nh as u32, data }
    }
}

/// Ağ ve aradığı sınıf.
fn model(kind: Kind) -> Result<(&'static Model, usize), String> {
    static SKY: OnceLock<Result<Model, String>> = OnceLock::new();
    static PERSON: OnceLock<Result<Model, String>> = OnceLock::new();
    let load = |b: &'static [u8]| Model::load_static_slice(b).map_err(|e| e.to_string());
    let (m, class) = match kind {
        Kind::Sky => (SKY.get_or_init(|| load(include_bytes!("../data/sky.onnx"))), 3),
        Kind::Person => (PERSON.get_or_init(|| load(include_bytes!("../data/person.onnx"))), 15),
        _ => return Err("Geçersiz seçim".into()),
    };
    m.as_ref().map(|m| (m, class)).map_err(|e| format!("Seçim yapılamadı: {e}"))
}

/// Görüntünün (RGBA8, ekranda göründüğü hâliyle ve dik) seçimi.
pub fn find(kind: Kind, width: u32, height: u32, rgba: Vec<u8>) -> Result<Selection, String> {
    let (net, class) = model(kind)?;
    let (w, h) = (width as usize, height as usize);
    let img = image::RgbaImage::from_raw(width, height, rgba).ok_or("Geçersiz seçim")?;
    let k = SIZE as f64 / w.max(h) as f64;
    let fit = |v: usize| ((v as f64 * k).round() as u32).clamp(1, SIZE as u32);
    let small = image::imageops::resize(&img, fit(w), fit(h), image::imageops::FilterType::Triangle);
    // Boş kalan yer ortalama gridir (0).
    let mut input = NdTensor::<f32, 4>::zeros([1, 3, SIZE, SIZE]);
    for (x, y, p) in small.enumerate_pixels() {
        for c in 0..3 {
            input[[0, c, y as usize, x as usize]] = p.0[c] as f32 / 127.5 - 1.0;
        }
    }
    let fail = |e: String| format!("Seçim yapılamadı: {e}");
    let out = net.run_one(input.view().into(), None).map_err(|e| fail(e.to_string()))?;
    let out: NdTensor<f32, 4> = out.try_into().map_err(|_| fail("çıktı".into()))?;
    let [_, classes, gh, gw] = out.shape();
    let grid: Vec<f32> = (0..gh * gw)
        .into_par_iter()
        .map(|i| {
            let v = |c: usize| out[[0, c, i / gw, i % gw]];
            let top = (0..classes).map(v).fold(f32::MIN, f32::max);
            let all: f32 = (0..classes).map(|c| (v(c) - top).exp()).sum();
            (v(class) - top).exp() / all
        })
        .collect();
    let (sx, sy) = (fit(w) as f32 / w as f32, fit(h) as f32 / h as f32);
    let cell = (SIZE - 1) as f32 / (gw - 1) as f32;
    let coarse = |x: f32, y: f32| {
        let at = |v: f32, s: f32, n: usize| {
            let v = ((v * s - 0.5) / cell).clamp(0.0, (n - 1) as f32);
            let i = (v as usize).min(n - 2);
            (i, v - i as f32)
        };
        let ((i, fx), (j, fy)) = (at(x, sx, gw), at(y, sy, gh));
        let g = |i: usize, j: usize| grid[j * gw + i];
        let a = g(i, j) + (g(i + 1, j) - g(i, j)) * fx;
        let b = g(i, j + 1) + (g(i + 1, j + 1) - g(i, j + 1)) * fx;
        a + (b - a) * fy
    };
    Ok(Selection { width, height, data: refine(&img, coarse, cell / sx) })
}

/// Kaba seçimi görüntünün kenarlarına oturtur. `cell`: kaba ızgaranın aralığı, piksel.
fn refine(img: &image::RgbaImage, coarse: impl Fn(f32, f32) -> f32 + Sync, cell: f32) -> Vec<u8> {
    let (w, h) = (img.width() as usize, img.height() as usize);
    // Katsayılar yarı boyda hesaplanır, tam boyda uygulanır.
    let (hw, hh) = (w.div_ceil(2), h.div_ceil(2));
    let plane = Plane { w: hw, h: hh };
    let px = img.as_raw();
    let at = |x: usize, y: usize, c: usize| px[(y.min(h - 1) * w + x.min(w - 1)) * 4 + c] as f32 / 255.0;
    let half = |f: &(dyn Fn(usize, usize) -> f32 + Sync)| -> Vec<f32> {
        (0..hw * hh).into_par_iter().map(|i| f(i % hw, i / hw)).collect()
    };
    let i: [Vec<f32>; 3] = std::array::from_fn(|c| {
        half(&|x, y| {
            let (x, y) = (x * 2, y * 2);
            (at(x, y, c) + at(x + 1, y, c) + at(x, y + 1, c) + at(x + 1, y + 1, c)) / 4.0
        })
    });
    let mut p = half(&|x, y| coarse(x as f32 * 2.0 + 1.0, y as f32 * 2.0 + 1.0));
    let mut fit: Vec<[f32; 4]> = Vec::new();
    // İkinci tur, ilkinin bulduğu kenarın dar çevresinde çalışır.
    for (scale, eps) in [(0.75, 1e-3f32), (0.3, 3e-4)] {
        let r = ((cell * scale / 2.0) as usize).max(2);
        let mean = |v: &(dyn Fn(usize) -> f32 + Sync)| {
            plane.blur(&(0..hw * hh).into_par_iter().map(v).collect::<Vec<_>>(), r)
        };
        let mi: [Vec<f32>; 3] = std::array::from_fn(|c| plane.blur(&i[c], r));
        let mp = plane.blur(&p, r);
        let ip: [Vec<f32>; 3] = std::array::from_fn(|c| mean(&|n| i[c][n] * p[n]));
        const PAIRS: [(usize, usize); 6] = [(0, 0), (0, 1), (0, 2), (1, 1), (1, 2), (2, 2)];
        let ii: [Vec<f32>; 6] = std::array::from_fn(|k| mean(&|n| i[PAIRS[k].0][n] * i[PAIRS[k].1][n]));
        let ab: Vec<[f32; 4]> = (0..hw * hh)
            .into_par_iter()
            .map(|n| {
                let m = [mi[0][n], mi[1][n], mi[2][n]];
                let s: [f32; 6] = std::array::from_fn(|k| {
                    let (a, b) = PAIRS[k];
                    ii[k][n] - m[a] * m[b] + if a == b { eps } else { 0.0 }
                });
                let v: [f32; 3] = std::array::from_fn(|c| ip[c][n] - m[c] * mp[n]);
                // Simetrik 3x3 matrisin tersi.
                let c0 = s[3] * s[5] - s[4] * s[4];
                let c1 = s[2] * s[4] - s[1] * s[5];
                let c2 = s[1] * s[4] - s[2] * s[3];
                let det = (s[0] * c0 + s[1] * c1 + s[2] * c2).max(1e-12);
                let c3 = s[0] * s[5] - s[2] * s[2];
                let c4 = s[1] * s[2] - s[0] * s[4];
                let c5 = s[0] * s[3] - s[1] * s[1];
                let a = [
                    (c0 * v[0] + c1 * v[1] + c2 * v[2]) / det,
                    (c1 * v[0] + c3 * v[1] + c4 * v[2]) / det,
                    (c2 * v[0] + c4 * v[1] + c5 * v[2]) / det,
                ];
                [a[0], a[1], a[2], mp[n] - a[0] * m[0] - a[1] * m[1] - a[2] * m[2]]
            })
            .collect();
        let ab: [Vec<f32>; 4] = std::array::from_fn(|c| mean(&|n| ab[n][c]));
        fit = (0..hw * hh).into_par_iter().map(|n| std::array::from_fn(|c| ab[c][n])).collect();
        p.par_iter_mut().enumerate().for_each(|(n, p)| {
            let f = fit[n];
            *p = firm(f[0] * i[0][n] + f[1] * i[1][n] + f[2] * i[2][n] + f[3]);
        });
    }
    let mut out = vec![0u8; w * h];
    out.par_chunks_mut(w).enumerate().for_each(|(y, row)| {
        let v = (y as f32 / 2.0 - 0.25).clamp(0.0, (hh - 1) as f32);
        let (j, fy) = (v as usize, v.fract());
        let j1 = (j + 1).min(hh - 1);
        for (x, d) in row.iter_mut().enumerate() {
            let u = (x as f32 / 2.0 - 0.25).clamp(0.0, (hw - 1) as f32);
            let (k, fx) = (u as usize, u.fract());
            let k1 = (k + 1).min(hw - 1);
            let f: [f32; 4] = std::array::from_fn(|c| {
                let a = fit[j * hw + k][c] * (1.0 - fx) + fit[j * hw + k1][c] * fx;
                let b = fit[j1 * hw + k][c] * (1.0 - fx) + fit[j1 * hw + k1][c] * fx;
                a * (1.0 - fy) + b * fy
            });
            let v = f[0] * at(x, y, 0) + f[1] * at(x, y, 1) + f[2] * at(x, y, 2) + f[3];
            *d = (firm(v) * 255.0).round() as u8;
        }
    });
    out
}

/// Kararsız yerleri iki uca yaklaştırır; ince geçişler kalır.
fn firm(v: f32) -> f32 {
    let t = ((v - 0.15) / 0.7).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn unrotate_undoes_rotation() {
        let s = Selection { width: 3, height: 2, data: vec![1, 2, 3, 4, 5, 6] };
        let once = s.clone().unrotate(1);
        assert_eq!((once.width, once.height), (2, 3));
        assert_eq!(once.clone().unrotate(3).data, s.data);
        assert_eq!(once.clone().unrotate(1).data, s.clone().unrotate(2).data);
    }
}

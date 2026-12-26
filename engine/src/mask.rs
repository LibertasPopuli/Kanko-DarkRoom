//! Bölgesel düzenleme maskeleri.
//!
//! Konumlar kaynağın genişlik ve yüksekliğine göre 0..1, uzunluklar uzun kenara
//! görelidir. Böylece maske, sonradan kırpılan veya döndürülen fotoğrafta da
//! aynı nesnenin üzerinde kalır.
use rayon::prelude::*;
use serde::{Deserialize, Serialize};

pub const MAX: usize = 8;
/// Fırça katmanının uzun kenarı.
const LONG: u32 = 2048;

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Kind {
    /// Yalnızca fırça darbeleri.
    #[default]
    Brush,
    /// `a`da tam etkili, `b`de etkisiz.
    Linear,
    /// Elipsin içi.
    Radial,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Mask {
    pub kind: Kind,
    pub a: [f64; 2],
    pub b: [f64; 2],
    pub center: [f64; 2],
    pub radius: [f64; 2],
    /// Elipsin dönüşü, derece.
    pub angle: f64,
    /// 0..100
    pub feather: f64,
    pub invert: bool,
    /// Geçici olarak kapalı.
    pub off: bool,
    /// Şeklin üzerine sırayla eklenen ve silinen bölgeler.
    pub strokes: Vec<Stroke>,
    /// Yalnızca bu parlaklık aralığı (0..100).
    pub lum: Option<[f64; 2]>,

    pub exposure: f64,
    pub contrast: f64,
    pub highlights: f64,
    pub shadows: f64,
    pub temp: f64,
    pub tint: f64,
    pub saturation: f64,
    pub clarity: f64,
    pub dehaze: f64,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Stroke {
    /// Uzun kenara göre.
    pub radius: f64,
    /// 0..100
    pub feather: f64,
    /// 0..100
    pub flow: f64,
    pub erase: bool,
    /// x0, y0, x1, y1, …
    pub points: Vec<f64>,
}

/// Darbelerin toplu etkisi: sonuç = taban * k + b.
/// Sırayla ekleme ve silme böylece tabandan bağımsız biriktirilebilir.
type Texel = [u8; 2];

pub struct Layer {
    pub width: u32,
    pub height: u32,
    pub data: Vec<Texel>,
    strokes: Vec<Stroke>,
    /// Son darbe hariç hepsi; çizim sürerken yalnızca son darbe yeniden işlenir.
    before: Vec<Texel>,
    settled: usize,
}

impl Layer {
    pub fn new(sw: u32, sh: u32) -> Layer {
        let k = (LONG as f64 / sw.max(sh) as f64).min(1.0);
        let px = |v: u32| ((v as f64 * k).round() as u32).max(1);
        let (width, height) = (px(sw), px(sh));
        let data = vec![[255, 0]; width as usize * height as usize];
        Layer { width, height, before: data.clone(), data, strokes: Vec::new(), settled: 0 }
    }

    /// Değişiklik olduysa true.
    pub fn update(&mut self, strokes: &[Stroke]) -> bool {
        if self.strokes == strokes {
            return false;
        }
        let settle = strokes.len().saturating_sub(1);
        if self.settled > settle || self.strokes.get(..self.settled) != strokes.get(..self.settled) {
            self.before.fill([255, 0]);
            self.settled = 0;
        }
        for s in &strokes[self.settled..settle] {
            stamp(self.width, self.height, &mut self.before, s);
        }
        self.settled = settle;
        self.data.copy_from_slice(&self.before);
        if let Some(s) = strokes.last() {
            stamp(self.width, self.height, &mut self.data, s);
        }
        self.strokes = strokes.to_vec();
        true
    }
}

fn stamp(w: u32, h: u32, data: &mut [Texel], s: &Stroke) {
    let long = w.max(h) as f32;
    let r = (s.radius as f32 * long).clamp(0.5, long);
    let pts: Vec<[f32; 2]> = s
        .points
        .as_chunks::<2>()
        .0
        .iter()
        .filter(|p| p.iter().all(|v| v.is_finite()))
        .map(|p| [p[0] as f32 * w as f32, p[1] as f32 * h as f32])
        .collect();
    let (Some(first), Some(last)) = (pts.first(), pts.last()) else { return };
    let segments: Vec<_> = if pts.len() == 1 {
        vec![(*first, *last)]
    } else {
        pts.windows(2).map(|p| (p[0], p[1])).collect()
    };
    let inner = r * (1.0 - (s.feather as f32 / 100.0).clamp(0.0, 1.0) * 0.98) - 0.5;
    let flow = (s.flow as f32 / 100.0).clamp(0.0, 1.0);
    data.par_chunks_mut(w as usize).enumerate().for_each(|(y, row)| {
        let y = y as f32 + 0.5;
        // Bu satırda her pikselin darbeye en kısa uzaklığının karesi.
        let mut near: Vec<f32> = Vec::new();
        for (a, b) in &segments {
            if y < a[1].min(b[1]) - r || y > a[1].max(b[1]) + r {
                continue;
            }
            if near.is_empty() {
                near.resize(w as usize, f32::MAX);
            }
            let x0 = (a[0].min(b[0]) - r).floor().clamp(0.0, w as f32) as usize;
            let x1 = (a[0].max(b[0]) + r).ceil().clamp(0.0, w as f32) as usize;
            let (dx, dy) = (b[0] - a[0], b[1] - a[1]);
            let len = (dx * dx + dy * dy).max(1e-6);
            for (x, d) in near[x0..x1.max(x0)].iter_mut().enumerate() {
                let (px, py) = ((x + x0) as f32 + 0.5 - a[0], y - a[1]);
                let t = ((px * dx + py * dy) / len).clamp(0.0, 1.0);
                let (ex, ey) = (px - t * dx, py - t * dy);
                *d = d.min(ex * ex + ey * ey);
            }
        }
        for (t, d) in row.iter_mut().zip(near) {
            if d >= (r + 0.5) * (r + 0.5) {
                continue;
            }
            let q = 1.0 - ((d.sqrt() - inner) / (r + 0.5 - inner)).clamp(0.0, 1.0);
            let alpha = q * q * (3.0 - 2.0 * q) * flow;
            let add = if s.erase { 0.0 } else { 255.0 * alpha };
            *t = [
                (t[0] as f32 * (1.0 - alpha)).round() as u8,
                (t[1] as f32 * (1.0 - alpha) + add).round() as u8,
            ];
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    fn s(points: &[f64], erase: bool) -> Stroke {
        Stroke { radius: 0.05, feather: 50.0, flow: 100.0, erase, points: points.to_vec() }
    }
    #[test]
    fn drawing_step_by_step_equals_drawing_at_once() {
        let all = [s(&[0.1, 0.1, 0.5, 0.5, 0.9, 0.2], false), s(&[0.5, 0.0, 0.5, 1.0], true), s(&[0.5, 0.5], false)];
        let mut live = Layer::new(400, 300);
        for n in 0..all.len() {
            for m in 1..=all[n].points.len() / 2 {
                let mut now = all[..=n].to_vec();
                now[n].points.truncate(m * 2);
                assert!(live.update(&now));
            }
        }
        let mut once = Layer::new(400, 300);
        once.update(&all);
        assert!(live.data == once.data);
        assert!(!live.update(&all));
        // Geri alma.
        live.update(&all[..1]);
        once.update(&all[..1]);
        assert!(live.data == once.data && live.data != vec![[255, 0]; 400 * 300]);
        live.update(&[]);
        assert!(live.data.iter().all(|t| *t == [255, 0]));
    }
}

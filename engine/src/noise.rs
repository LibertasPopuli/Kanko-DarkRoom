//! Fotoğrafın gürültü düzeyini ölçer; böylece gürültü azaltma her ISO'da aynı
//! kaydırıcı değeriyle benzer çalışır.
//!
//! Ölçüm shader'daki gibi karekök ölçeğinde ve parlaklık/renk ayrılmış yapılır:
//! karekök, ışığın doğal (Poisson) gürültüsünü her parlaklıkta aynı yapar.
use rayon::prelude::*;

/// Kaç ölçek için (1, 2, 4, 8, 16 piksel) ölçüm yapıldığı.
pub const SCALES: usize = 5;

#[derive(Clone, Copy, Debug)]
pub struct Noise {
    pub luma: f32,
    pub chroma: f32,
}

fn ycc(p: &[u16]) -> [f32; 3] {
    let s = |v: u16| (v as f32 / 65535.0).sqrt();
    let (r, g, b) = (s(p[0]), s(p[1]), s(p[2]));
    [(r + 2.0 * g + b) / 4.0, r - b, g - (r + b) / 2.0]
}

fn median(v: &mut [f32]) -> f32 {
    let m = v.len() / 2;
    *v.select_nth_unstable_by(m, f32::total_cmp).1
}

fn measure(w: usize, h: usize, data: &[u16]) -> Option<Noise> {
    const B: usize = 16;
    let (bw, bh) = (w / B, h / B);
    let step = ((bw * bh) as f64 / 3000.0).sqrt().ceil().max(1.0) as usize;
    let blocks: Vec<(usize, usize)> =
        (0..bh).step_by(step).flat_map(|y| (0..bw).step_by(step).map(move |x| (x * B, y * B))).collect();
    let mut found: Vec<Noise> = blocks
        .par_iter()
        .filter_map(|&(x0, y0)| {
            let (mut luma, mut chroma, mut mean) = (Vec::with_capacity(64), Vec::with_capacity(128), 0.0);
            for y in (y0..y0 + B).step_by(2) {
                for x in (x0..x0 + B).step_by(2) {
                    let at = |x: usize, y: usize| ycc(&data[(y * w + x) * 3..][..3]);
                    let (a, b, c, d) = (at(x, y), at(x + 1, y), at(x, y + 1), at(x + 1, y + 1));
                    // Çapraz fark: düz alan ve yumuşak geçişlerde yalnızca gürültü kalır.
                    let diff = |i: usize| ((a[i] - b[i] - c[i] + d[i]) / 2.0).abs();
                    luma.push(diff(0));
                    chroma.push(diff(1));
                    chroma.push(diff(2));
                    mean += a[0] / 64.0;
                }
            }
            // Simsiyah ve patlamış bloklarda gürültü kesilmiştir, yanıltır.
            (0.03..0.97)
                .contains(&mean)
                .then(|| Noise { luma: median(&mut luma) / 0.6745, chroma: median(&mut chroma) / 0.6745 })
        })
        .collect();
    if found.len() < 8 {
        return None;
    }
    // Dokulu bloklar gürültüyü yüksek gösterir; en düz beşte birine bak.
    let mut low = |f: fn(&Noise) -> f32| {
        let i = found.len() / 5;
        found.select_nth_unstable_by(i, |a, b| f(a).total_cmp(&f(b)));
        f(&found[i]) * 1.2
    };
    Some(Noise { luma: low(|n| n.luma), chroma: low(|n| n.chroma) })
}

/// `scales`: her biri öncekinin yarı boyu (genişlik, yükseklik, veri).
pub fn estimate<'a>(scales: impl Iterator<Item = (u32, u32, &'a [u16])>) -> [Noise; SCALES] {
    let floor = Noise { luma: 0.0015, chroma: 0.0015 };
    let mut m: Vec<Noise> =
        scales.take(SCALES).map(|(w, h, d)| measure(w as usize, h as usize, d).unwrap_or(floor)).collect();
    // Demosaic en ince ölçekteki gürültüyü gizler.
    if m.len() > 1 {
        m[0] = Noise { luma: m[0].luma.max(m[1].luma), chroma: m[0].chroma.max(m[1].chroma) };
    }
    let mut last = m[0];
    std::array::from_fn(|i| {
        // Küçültülünce gürültü artmaz; artmış görünüyorsa ölçülen şey dokudur.
        let n = m.get(i).copied().unwrap_or(Noise { luma: last.luma * 0.6, chroma: last.chroma * 0.6 });
        last = Noise {
            luma: n.luma.min(last.luma).max(floor.luma * 0.5),
            chroma: n.chroma.min(last.chroma).max(floor.chroma * 0.5),
        };
        last
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn finds_known_noise() {
        // Karekök ölçeğinde bilinen gürültü eklenmiş yumuşak geçiş.
        let (w, h, sigma) = (512u32, 512u32, 0.03f32);
        let mut seed = 1u32;
        let mut rnd = || {
            (0..12).map(|_| { seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); seed as f32 / u32::MAX as f32 }).sum::<f32>() - 6.0
        };
        let data: Vec<u16> = (0..w * h)
            .flat_map(|i| {
                let v = 0.3 + 0.4 * (i % w) as f32 / w as f32 + sigma * rnd();
                [(v * v * 65535.0) as u16; 3]
            })
            .collect();
        let n = estimate([(w, h, &data[..])].into_iter());
        assert!((n[0].luma / sigma - 1.0).abs() < 0.3, "{n:?}");
    }
}

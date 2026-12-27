//! Yerel ışık haritası: her noktanın çevresinin ne kadar aydınlık olduğu.
//!
//! Fotoğrafın küçük bir kopyasında bir kez hesaplanır ("guided filter"). Shader
//! haritadaki katsayılarla, kenarları koruyan bir taban parlaklık bulur:
//! taban = a * log2(Y) + b. Harita fotoğrafın tamamına ait olduğundan sonuç
//! yakınlaştırmadan ve parçalı dışa aktarmadan etkilenmez, dikiş izi bırakmaz.
use rayon::prelude::*;

pub struct Guide {
    pub width: u32,
    pub height: u32,
    /// Nokta başına: taban a, b; pus a, b.
    pub data: Vec<[f32; 4]>,
    /// Pusun rengi (kamera uzayı).
    pub haze: [f32; 3],
}

/// Shader'daki ile aynı olmalı.
pub fn log_luma(row: &[f32; 3], p: [f32; 3]) -> f32 {
    (row[0] * p[0] + row[1] * p[1] + row[2] * p[2]).max(1e-5).log2()
}

pub struct Plane {
    pub w: usize,
    pub h: usize,
}
impl Plane {
    /// Yarıçapı r olan kutu ortalaması; kenarda yalnızca içerideki pikseller sayılır.
    pub fn blur(&self, v: &[f32], r: usize) -> Vec<f32> {
        fn line(src: impl Fn(usize) -> f32, n: usize, r: usize, mut out: impl FnMut(usize, f32)) {
            let mut sum: f64 = (0..r.min(n)).map(|i| src(i) as f64).sum();
            let mut count = r.min(n);
            for i in 0..n {
                if i + r < n {
                    sum += src(i + r) as f64;
                    count += 1;
                }
                if i > r {
                    sum -= src(i - r - 1) as f64;
                    count -= 1;
                }
                out(i, (sum / count as f64) as f32);
            }
        }
        let mut a = vec![0.0; v.len()];
        a.par_chunks_mut(self.w).enumerate().for_each(|(y, row)| {
            line(|x| v[y * self.w + x], self.w, r, |x, s| row[x] = s);
        });
        let cols: Vec<Vec<f32>> = (0..self.w)
            .into_par_iter()
            .map(|x| {
                let mut c = vec![0.0; self.h];
                line(|y| a[y * self.w + x], self.h, r, |y, s| c[y] = s);
                c
            })
            .collect();
        a.par_chunks_mut(self.w).enumerate().for_each(|(y, row)| {
            for (x, d) in row.iter_mut().enumerate() {
                *d = cols[x][y];
            }
        });
        a
    }

    fn min(&self, v: &[f32], r: usize) -> Vec<f32> {
        let at = |v: &[f32], x: usize, y: usize, dx: usize, dy: usize| {
            let (x0, x1) = (x.saturating_sub(r * dx), (x + r * dx).min(self.w - 1));
            let (y0, y1) = (y.saturating_sub(r * dy), (y + r * dy).min(self.h - 1));
            let mut m = f32::MAX;
            for y in y0..=y1 {
                for x in x0..=x1 {
                    m = m.min(v[y * self.w + x]);
                }
            }
            m
        };
        let pass = |v: &[f32], dx, dy| -> Vec<f32> {
            (0..v.len()).into_par_iter().map(|i| at(v, i % self.w, i / self.w, dx, dy)).collect()
        };
        pass(&pass(v, 1, 0), 0, 1)
    }

    /// `p`yi `i`nin kenarlarına uyarak yumuşatan katsayılar.
    fn guided(&self, i: &[f32], p: &[f32], r: usize, eps: f32) -> (Vec<f32>, Vec<f32>) {
        let mul = |a: &[f32], b: &[f32]| -> Vec<f32> { a.iter().zip(b).map(|(a, b)| a * b).collect() };
        let (mi, mp) = (self.blur(i, r), self.blur(p, r));
        let (ii, ip) = (self.blur(&mul(i, i), r), self.blur(&mul(i, p), r));
        let a: Vec<f32> = (0..i.len())
            .map(|k| (ip[k] - mi[k] * mp[k]) / ((ii[k] - mi[k] * mi[k]).max(0.0) + eps))
            .collect();
        let b: Vec<f32> = (0..i.len()).map(|k| mp[k] - a[k] * mi[k]).collect();
        (self.blur(&a, r), self.blur(&b, r))
    }
}

impl Guide {
    pub fn new(width: u32, height: u32, data: &[u16], luma: &[f32; 3]) -> Guide {
        let pl = Plane { w: width as usize, h: height as usize };
        let long = width.max(height) as usize;
        let px: Vec<[f32; 3]> =
            data.as_chunks::<3>().0.iter().map(|p| p.map(|v| v as f32 / 65535.0)).collect();
        let l: Vec<f32> = px.iter().map(|p| log_luma(luma, *p)).collect();
        let (a, b) = pl.guided(&l, &l, (long / 32).max(1), 0.5);

        // "Dark channel": pussuz bölgede en az bir renk kanalı koyudur.
        let least: Vec<f32> = px.iter().map(|p| p[0].min(p[1]).min(p[2])).collect();
        let dark = pl.min(&least, (long / 80).max(1));
        let mut order: Vec<usize> = (0..dark.len()).collect();
        order.sort_unstable_by(|a, b| dark[*b].total_cmp(&dark[*a]));
        let top = &order[..(order.len() / 500).max(1)];
        let haze: [f32; 3] =
            std::array::from_fn(|c| (top.iter().map(|i| px[*i][c]).sum::<f32>() / top.len() as f32).max(0.02));
        let ratio: Vec<f32> = px
            .iter()
            .map(|p| (0..3).map(|c| p[c] / haze[c]).fold(f32::MAX, f32::min))
            .collect();
        let veil: Vec<f32> = pl.min(&ratio, (long / 80).max(1)).iter().map(|v| v.min(1.0)).collect();
        let (c, d) = pl.guided(&l, &veil, (long / 24).max(1), 0.05);
        Guide { width, height, data: (0..l.len()).map(|i| [a[i], b[i], c[i], d[i]]).collect(), haze }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn base_keeps_edges_and_drops_texture() {
        // Solda koyu, sağda aydınlık; üstünde ince doku.
        let (w, h) = (256u32, 64u32);
        let data: Vec<u16> = (0..w * h)
            .flat_map(|i| {
                let (x, y) = (i % w, i / w);
                let base = if x < w / 2 { 2000.0 } else { 40000.0 };
                [(base * if (x + y) % 2 == 0 { 1.1 } else { 0.9 }) as u16; 3]
            })
            .collect();
        let row = [0.2, 0.7, 0.1];
        let g = Guide::new(w, h, &data, &row);
        for (x, want) in [(20usize, 2000.0f32), (120, 2000.0), (136, 40000.0), (230, 40000.0)] {
            let i = 32 * w as usize + x;
            let l = log_luma(&row, [data[i * 3] as f32 / 65535.0; 3]);
            let base = g.data[i][0] * l + g.data[i][1];
            assert!((base - (want / 65535.0).log2()).abs() < 0.3, "{x}: {base}");
        }
    }
}

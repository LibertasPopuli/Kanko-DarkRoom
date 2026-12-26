//! Renk matematiği: 3x3 matrisler ve sıcaklık/ton (Kelvin, tint) modeli.
pub type Mat3 = [[f64; 3]; 3];
pub type Vec3 = [f64; 3];

pub const IDENTITY: Mat3 = [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]];
pub const XYZ_TO_SRGB: Mat3 = [
    [3.2404542, -1.5371385, -0.4985314],
    [-0.9692660, 1.8760108, 0.0415560],
    [0.0556434, -0.2040259, 1.0572252],
];
/// Doğrusal sRGB -> doğrusal Rec.2020 (motorun geniş çalışma uzayı).
pub const SRGB_TO_WORK: Mat3 = [
    [0.627403896, 0.329283039, 0.043313065],
    [0.069097289, 0.919540395, 0.011362316],
    [0.016391439, 0.088013308, 0.895595253],
];

pub fn mul(a: &Mat3, b: &Mat3) -> Mat3 {
    std::array::from_fn(|i| std::array::from_fn(|j| (0..3).map(|k| a[i][k] * b[k][j]).sum()))
}
pub fn apply(a: &Mat3, v: Vec3) -> Vec3 {
    std::array::from_fn(|i| (0..3).map(|k| a[i][k] * v[k]).sum())
}
pub fn diag(v: Vec3) -> Mat3 {
    [[v[0], 0.0, 0.0], [0.0, v[1], 0.0], [0.0, 0.0, v[2]]]
}
pub fn invert(m: &Mat3) -> Option<Mat3> {
    let c = |a: usize, b: usize, c: usize, d: usize| m[a][b] * m[c][d] - m[a][d] * m[c][b];
    let det = m[0][0] * c(1, 1, 2, 2) - m[0][1] * c(1, 0, 2, 2) + m[0][2] * c(1, 0, 2, 1);
    if !det.is_finite() || det.abs() < 1e-9 {
        return None;
    }
    let adj = [
        [c(1, 1, 2, 2), -c(0, 1, 2, 2), c(0, 1, 1, 2)],
        [-c(1, 0, 2, 2), c(0, 0, 2, 2), -c(0, 0, 1, 2)],
        [c(1, 0, 2, 1), -c(0, 0, 2, 1), c(0, 0, 1, 1)],
    ];
    Some(adj.map(|r| r.map(|x| x / det)))
}

pub const TEMP_MIN: f64 = 2000.0;
pub const TEMP_MAX: f64 = 15000.0;
/// Bir tint birimi = CIE 1960 uv düzleminde 1/3000.
const TINT_SCALE: f64 = 3000.0;

/// Planck eğrisi, CIE 1960 uv (Krystek yaklaşımı).
fn locus(t: f64) -> [f64; 2] {
    let u = (0.860117757 + 1.54118254e-4 * t + 1.28641212e-7 * t * t)
        / (1.0 + 8.42420235e-4 * t + 7.08145163e-7 * t * t);
    let v = (0.317398726 + 4.22806245e-5 * t + 4.20481691e-8 * t * t)
        / (1.0 - 2.89741816e-5 * t + 1.61456053e-7 * t * t);
    [u, v]
}
/// Eğriye dik birim vektör; pozitif yön yeşil taraf.
fn normal(t: f64) -> [f64; 2] {
    let (a, b) = (locus(t - 1.0), locus(t + 1.0));
    let d = [b[0] - a[0], b[1] - a[1]];
    let n = (d[0] * d[0] + d[1] * d[1]).sqrt();
    let p = [-d[1] / n, d[0] / n];
    if p[1] < 0.0 { [-p[0], -p[1]] } else { p }
}

pub fn white_xyz(temp: f64, tint: f64) -> Vec3 {
    let (l, n) = (locus(temp), normal(temp));
    let d = tint / TINT_SCALE;
    let (u, v) = (l[0] + n[0] * d, l[1] + n[1] * d);
    let k = 2.0 * u - 8.0 * v + 4.0;
    let (x, y) = (3.0 * u / k, 2.0 * v / k);
    [x / y, 1.0, (1.0 - x - y) / y]
}

pub fn temp_tint(xyz: Vec3) -> (f64, f64) {
    let s = xyz[0] + 15.0 * xyz[1] + 3.0 * xyz[2];
    let (u, v) = (4.0 * xyz[0] / s, 6.0 * xyz[1] / s);
    let dist = |m: f64| {
        let l = locus(1e6 / m);
        (l[0] - u).powi(2) + (l[1] - v).powi(2)
    };
    // Mired ölçeğinde altın oran araması.
    let (mut a, mut b) = (1e6 / TEMP_MAX, 1e6 / TEMP_MIN);
    let g = 0.618033988749895;
    for _ in 0..80 {
        let (c, d) = (b - g * (b - a), a + g * (b - a));
        if dist(c) < dist(d) { b = d } else { a = c }
    }
    let t = 2e6 / (a + b);
    let (l, n) = (locus(t), normal(t));
    (t, ((u - l[0]) * n[0] + (v - l[1]) * n[1]) * TINT_SCALE)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn inverse() {
        let p = mul(&XYZ_TO_SRGB, &invert(&XYZ_TO_SRGB).unwrap());
        for i in 0..3 {
            for j in 0..3 {
                assert!((p[i][j] - IDENTITY[i][j]).abs() < 1e-9);
            }
        }
    }
    #[test]
    fn d65_is_about_6500() {
        let (t, tint) = temp_tint([0.95047, 1.0, 1.08883]);
        assert!((t - 6504.0).abs() < 60.0, "{t}");
        assert!((5.0..15.0).contains(&tint), "{tint}");
    }
    #[test]
    fn temp_tint_round_trip() {
        for t in [2500.0, 4000.0, 5500.0, 9000.0, 13000.0] {
            for k in [-30.0, 0.0, 30.0] {
                let (a, b) = temp_tint(white_xyz(t, k));
                assert!((a - t).abs() < t * 0.005 && (b - k).abs() < 0.5, "{t} {k} -> {a} {b}");
            }
        }
    }
}

//! Ton eğrisi: noktalardan geçen, taşma yapmayan (monoton kübik) eğri.
pub const SIZE: usize = 256;

/// 0..1 aralığını SIZE adımda örnekler. İkiden az nokta düz çizgidir.
pub fn sample(points: &[[f64; 2]]) -> [f32; SIZE] {
    let mut p: Vec<[f64; 2]> =
        points.iter().filter(|p| p.iter().all(|v| v.is_finite())).map(|p| p.map(|v| v.clamp(0.0, 1.0))).collect();
    p.sort_by(|a, b| a[0].total_cmp(&b[0]));
    p.dedup_by(|b, a| b[0] - a[0] < 1e-4);
    let at = |i: usize| i as f64 / (SIZE - 1) as f64;
    if p.len() < 2 {
        return std::array::from_fn(|i| at(i) as f32);
    }
    // Fritsch-Carlson eğimleri.
    let n = p.len();
    let d: Vec<f64> = p.windows(2).map(|w| (w[1][1] - w[0][1]) / (w[1][0] - w[0][0])).collect();
    let mut m = vec![0.0; n];
    m[0] = d[0];
    m[n - 1] = d[n - 2];
    for i in 1..n - 1 {
        if d[i - 1] * d[i] > 0.0 {
            let (h0, h1) = (p[i][0] - p[i - 1][0], p[i + 1][0] - p[i][0]);
            let (w0, w1) = (2.0 * h1 + h0, h1 + 2.0 * h0);
            m[i] = (w0 + w1) / (w0 / d[i - 1] + w1 / d[i]);
        }
    }
    std::array::from_fn(|i| {
        let x = at(i);
        if x <= p[0][0] {
            return p[0][1] as f32;
        }
        if x >= p[n - 1][0] {
            return p[n - 1][1] as f32;
        }
        let k = p.partition_point(|q| q[0] <= x) - 1;
        let h = p[k + 1][0] - p[k][0];
        let t = (x - p[k][0]) / h;
        let (t2, t3) = (t * t, t * t * t);
        let y = (2.0 * t3 - 3.0 * t2 + 1.0) * p[k][1]
            + (t3 - 2.0 * t2 + t) * h * m[k]
            + (3.0 * t2 - 2.0 * t3) * p[k + 1][1]
            + (t3 - t2) * h * m[k + 1];
        y.clamp(0.0, 1.0) as f32
    })
}

/// Örneklenmiş eğriyi ara değerle okur.
pub fn eval(lut: &[f32; SIZE], x: f32) -> f32 {
    let f = x.clamp(0.0, 1.0) * (SIZE - 1) as f32;
    let i = (f as usize).min(SIZE - 2);
    lut[i] + (lut[i + 1] - lut[i]) * (f - i as f32)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn passes_through_points_without_overshoot() {
        let c = sample(&[[0.0, 0.0], [0.25, 0.1], [0.3, 0.8], [1.0, 1.0]]);
        assert!((eval(&c, 0.25) - 0.1).abs() < 0.02 && (eval(&c, 0.3) - 0.8).abs() < 0.03);
        assert!(c.windows(2).all(|w| w[1] >= w[0] - 1e-6), "monoton noktalar monoton eğri vermeli");
        assert_eq!(sample(&[]), sample(&[[0.0, 0.0], [1.0, 1.0]]));
    }
}

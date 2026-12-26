//! Kırpma, döndürme ve ufuk düzeltme.
//!
//! Sıra: kaynak -> 90° döndürme -> yatay çevirme -> ufuk açısı -> kırpma.
//! Kırpma, 90° döndürülmüş çerçevenin boyutuna göre 0..1 aralığındadır.
use crate::settings::Settings;

pub type Rect = [f64; 4]; // x, y, genişlik, yükseklik
pub const FULL: Rect = [0.0, 0.0, 1.0, 1.0];

/// Kırpmayı, ufuk açısı uygulanmış fotoğrafın içinde kalana dek merkezinden
/// küçültür. Zaten içindeyse olduğu gibi döner; boş köşe hiç oluşmaz.
pub fn fit(fw: f64, fh: f64, angle: f64, r: Rect) -> Rect {
    let (s, c) = angle.to_radians().sin_cos();
    let (cx, cy) = ((r[0] + r[2] / 2.0 - 0.5) * fw, (r[1] + r[3] / 2.0 - 0.5) * fh);
    let (hw, hh) = (r[2] * fw / 2.0, r[3] * fh / 2.0);
    let (dx, dy) = ((cx * c + cy * s).abs(), (cy * c - cx * s).abs());
    let room = |half: f64, d: f64, need: f64| (half - d) / need.max(1e-9);
    let k = room(fw / 2.0, dx, c.abs() * hw + s.abs() * hh)
        .min(room(fh / 2.0, dy, s.abs() * hw + c.abs() * hh))
        // Çerçevenin kendisinden de taşmasın.
        .min(room(fw / 2.0, cx.abs(), hw))
        .min(room(fh / 2.0, cy.abs(), hh));
    if !k.is_finite() || k < 0.01 {
        return if r == FULL { FULL } else { fit(fw, fh, angle, FULL) };
    }
    if k >= 1.0 - 1e-9 {
        return r;
    }
    let (w, h) = (r[2] * k, r[3] * k);
    [r[0] + (r[2] - w) / 2.0, r[1] + (r[3] - h) / 2.0, w, h]
}

pub struct Geometry {
    pub width: u32,
    pub height: u32,
    /// Çıktı pikseli -> kaynak pikseli: [a, b, tx], [c, d, ty].
    pub map: [[f64; 3]; 2],
}

impl Geometry {
    /// `uncropped`: kırpma ekranı için tüm çerçeve (boş köşeler dahil).
    pub fn new(sw: u32, sh: u32, s: &Settings, uncropped: bool) -> Geometry {
        let (sw, sh) = (sw as f64, sh as f64);
        let q = s.rotate.rem_euclid(4);
        let (fw, fh) = if q % 2 == 1 { (sh, sw) } else { (sw, sh) };
        let angle = s.angle.clamp(-45.0, 45.0);
        let crop = match s.crop {
            _ if uncropped => FULL,
            Some(c) if c.iter().all(|v| v.is_finite()) && c[2] > 0.0 && c[3] > 0.0 => fit(fw, fh, angle, c),
            _ => fit(fw, fh, angle, FULL),
        };
        let width = (crop[2] * fw).round().max(1.0);
        let height = (crop[3] * fh).round().max(1.0);
        // Tam piksele oturt: döndürme yoksa pikseller birebir kopyalanır.
        let ox = (crop[0] * fw).round().min(fw - width) - fw / 2.0;
        let oy = (crop[1] * fh).round().min(fh - height) - fh / 2.0;

        let (sin, cos) = angle.to_radians().sin_cos();
        let mut m = [[cos, sin], [-sin, cos]];
        if s.flip {
            m[0] = m[0].map(|v| -v);
        }
        for _ in 0..q {
            m = [m[1], m[0].map(|v| -v)];
        }
        let half = [sw / 2.0, sh / 2.0];
        let map = std::array::from_fn(|i| [m[i][0], m[i][1], m[i][0] * ox + m[i][1] * oy + half[i]]);
        Geometry { width: width as u32, height: height as u32, map }
    }

    /// Eksenlere paralel mi (yeniden örnekleme gerekmiyor mu)?
    pub fn aligned(&self) -> bool {
        self.map.iter().all(|r| r[0].abs() < 1e-9 || r[1].abs() < 1e-9)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn fitted_crop_never_leaves_photo() {
        for angle in [-45.0, -13.0, -0.3, 0.0, 2.0, 30.0, 45.0] {
            for r in [FULL, [0.0, 0.0, 0.3, 0.9], [0.6, 0.5, 0.4, 0.5], [0.2, 0.2, 0.1, 0.1]] {
                let (w, h) = (4288.0, 2848.0);
                let f = fit(w, h, angle, r);
                let s = Settings { crop: Some(f), angle, ..Default::default() };
                let g = Geometry::new(w as u32, h as u32, &s, false);
                for (x, y) in [(0, 0), (g.width, 0), (0, g.height), (g.width, g.height)] {
                    let p = g.map.map(|m| m[0] * x as f64 + m[1] * y as f64 + m[2]);
                    assert!(p[0] > -2.0 && p[0] < w + 2.0 && p[1] > -2.0 && p[1] < h + 2.0, "{angle} {r:?} {p:?}");
                }
                let again = fit(w, h, angle, f);
                assert!(again.iter().zip(f).all(|(a, b)| (a - b).abs() < 1e-6));
            }
        }
    }
}

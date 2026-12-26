//! Negatif görüntü motoru.
mod color;
pub mod curve;
mod decode;
pub mod ffi;
pub mod geometry;
mod gpu;
mod settings;

pub use settings::Settings;

use decode::Source;
use geometry::Geometry;
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

/// Dışa aktarmada bir seferde işlenen parçanın kenarı.
const TILE: u32 = 2048;
/// Histogram, görünümden bağımsız olarak fotoğrafın bu boydaki kopyasından çıkarılır.
const HISTOGRAM: u32 = 512;

pub struct Photo {
    path: PathBuf,
    src: Source,
    /// Yarı yarıya küçültülmüş kopyalar; `src` sıfırıncı düzeydir.
    levels: Vec<Level>,
    view: Mutex<Slot>,
    histogram: Mutex<Slot>,
}

struct Level {
    width: u32,
    height: u32,
    data: Vec<u16>,
}

/// Son kullanılan GPU kaynakları. Yalnızca ayar değişince yeniden yükleme yapılmaz.
#[derive(Default)]
struct Slot {
    tile: Option<(TileRect, gpu::Tile)>,
    target: Option<gpu::Target>,
}

#[derive(Clone, Copy, PartialEq)]
struct TileRect {
    level: usize,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
}

/// Çıktının (kırpılmış fotoğrafın) hangi bölgesinin hangi boyutta çizileceği.
#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct View {
    /// Çıktı pikseli cinsinden bölge.
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    /// Üretilecek görüntünün boyutu.
    pub out_width: u32,
    pub out_height: u32,
    /// Kırpma ekranı: kırpmayı yok say, tüm çerçeveyi göster.
    #[serde(default)]
    pub uncropped: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Info {
    pub width: u32,
    pub height: u32,
    pub is_raw: bool,
    pub damaged: bool,
    pub camera: String,
    pub iso: f32,
    pub shutter: f32,
    pub aperture: f32,
    pub focal: f32,
    pub temp: f64,
    pub tint: f64,
    pub gpu: String,
}

/// R, G, B için 256'şar kutu.
pub type Histogram = [u32; 768];

impl Photo {
    pub fn open(path: &Path) -> Result<Photo, String> {
        let src = decode::open(path)?;
        gpu::gpu()?;
        let mut levels: Vec<Level> = Vec::new();
        loop {
            let (w, h, data) = match levels.last() {
                Some(l) => (l.width, l.height, &l.data),
                None => (src.width, src.height, &src.data),
            };
            if w.max(h) <= HISTOGRAM {
                break;
            }
            let next = halve(w, h, data);
            levels.push(next);
        }
        Ok(Photo { path: path.to_owned(), src, levels, view: Mutex::default(), histogram: Mutex::default() })
    }

    pub fn info(&self) -> Info {
        let (temp, tint) = settings::as_shot(&self.src);
        let s = &self.src;
        Info {
            width: s.width,
            height: s.height,
            is_raw: s.is_raw,
            damaged: s.damaged,
            camera: s.camera.clone(),
            iso: s.iso,
            shutter: s.shutter,
            aperture: s.aperture,
            focal: s.focal,
            temp,
            tint,
            gpu: gpu::gpu().map(|g| g.name.clone()).unwrap_or_default(),
        }
    }

    /// Kırpılmış fotoğrafın tam çözünürlükteki boyutu.
    pub fn output_size(&self, settings: &Settings) -> (u32, u32) {
        let g = Geometry::new(self.src.width, self.src.height, settings, false);
        (g.width, g.height)
    }

    /// Görünümü RGBA8 (sRGB) olarak `out` içine yazar.
    pub fn render(&self, settings: &Settings, view: &View, out: &mut [u8]) -> Result<Histogram, String> {
        let stride = view.out_width as usize * 4;
        if stride == 0 || out.len() != stride * view.out_height as usize {
            return Err("Önizleme tamponu yanlış boyutta".into());
        }
        let geo = Geometry::new(self.src.width, self.src.height, settings, view.uncropped);
        self.draw(&self.view, settings, &geo, view, false, |y, row| {
            out[y * stride..(y + 1) * stride].copy_from_slice(row);
        })?;

        let geo = Geometry::new(self.src.width, self.src.height, settings, false);
        let k = (HISTOGRAM as f64 / geo.width.max(geo.height) as f64).min(1.0);
        let whole = View {
            x: 0.0,
            y: 0.0,
            width: geo.width as f64,
            height: geo.height as f64,
            out_width: (geo.width as f64 * k).ceil() as u32,
            out_height: (geo.height as f64 * k).ceil() as u32,
            uncropped: false,
        };
        let mut hist = [0u32; 768];
        self.draw(&self.histogram, settings, &geo, &whole, false, |_, row| {
            for p in row.as_chunks::<4>().0 {
                hist[p[0] as usize] += 1;
                hist[256 + p[1] as usize] += 1;
                hist[512 + p[2] as usize] += 1;
            }
        })?;
        Ok(hist)
    }

    fn draw(
        &self,
        slot: &Mutex<Slot>,
        settings: &Settings,
        geo: &Geometry,
        view: &View,
        fine: bool,
        row: impl FnMut(usize, &[u8]),
    ) -> Result<(), String> {
        let gpu = gpu::gpu()?;
        let ok = [view.x, view.y, view.width, view.height].iter().all(|v| v.is_finite());
        if !ok || view.width <= 0.0 || view.height <= 0.0 || view.out_width.max(view.out_height) > gpu.max_dim {
            return Err("Geçersiz görünüm".into());
        }
        let (kx, ky) = (view.width / view.out_width as f64, view.height / view.out_height as f64);
        // Hedef pikseli -> kaynak pikseli.
        let map = geo.map.map(|m| [m[0] * kx, m[1] * ky, m[0] * view.x + m[1] * view.y + m[2]]);
        let mut level = (kx.max(ky).max(1.0).log2().floor() as usize).min(self.levels.len());
        let rect = loop {
            let r = self.tile_rect(&map, view, level);
            if r.width.max(r.height) <= gpu.max_dim {
                break r;
            }
            if level == self.levels.len() {
                return Err("Fotoğraf bu ekran kartı için fazla büyük".into());
            }
            level += 1;
        };

        let mut slot = slot.lock().unwrap_or_else(|e| e.into_inner());
        let Slot { tile, target } = &mut *slot;
        if !tile.as_ref().is_some_and(|(r, _)| *r == rect) {
            let reuse = tile.take().filter(|(_, t)| t.width == rect.width && t.height == rect.height);
            let t = reuse.map_or_else(|| gpu.tile(rect.width, rect.height), |(_, t)| t);
            gpu.upload(&t, &self.pixels(&rect));
            *tile = Some((rect, t));
        }
        if !target.as_ref().is_some_and(|t| t.width == view.out_width && t.height == view.out_height) {
            *target = Some(gpu.target(view.out_width, view.out_height));
        }

        let f = (1u64 << level) as f64;
        let origin = [rect.x as f64, rect.y as f64];
        let mut params = settings.params(&self.src);
        for i in 0..2 {
            params.map[i] =
                [(map[i][0] / f) as f32, (map[i][1] / f) as f32, (map[i][2] / f - origin[i]) as f32, 0.0];
        }
        params.map[0][3] = (fine && !geo.aligned()) as u8 as f32;
        // Yarım piksellik pay: kenardaki yuvarlama hatası siyah çizgi bırakmasın.
        let edge = |full: u32, i: usize| (full as f64 / f - origin[i] + 0.5) as f32;
        params.bounds = [
            (-origin[0] - 0.5) as f32,
            (-origin[1] - 0.5) as f32,
            edge(self.src.width, 0),
            edge(self.src.height, 1),
        ];
        gpu.render(&tile.as_ref().unwrap().1, target.as_ref().unwrap(), &params, row)
    }

    /// Görünüm için gereken kaynak bölgesi (örnekleme payıyla).
    fn tile_rect(&self, map: &[[f64; 3]; 2], view: &View, level: usize) -> TileRect {
        let (lw, lh) = match level {
            0 => (self.src.width, self.src.height),
            l => (self.levels[l - 1].width, self.levels[l - 1].height),
        };
        let f = (1u64 << level) as f64;
        let (ow, oh) = (view.out_width as f64, view.out_height as f64);
        let span = |m: &[f64; 3], full: u32| {
            let c = [m[2], m[0] * ow + m[2], m[1] * oh + m[2], m[0] * ow + m[1] * oh + m[2]];
            let lo = c.iter().cloned().fold(f64::MAX, f64::min) / f - 2.0;
            let hi = c.iter().cloned().fold(f64::MIN, f64::max) / f + 2.0;
            let a = lo.floor().clamp(0.0, full as f64 - 1.0) as u32;
            let b = hi.ceil().clamp(a as f64 + 1.0, full as f64) as u32;
            (a, b - a)
        };
        let (x, width) = span(&map[0], lw);
        let (y, height) = span(&map[1], lh);
        TileRect { level, x, y, width, height }
    }

    fn pixels(&self, r: &TileRect) -> Vec<u16> {
        let (w, data) = match r.level {
            0 => (self.src.width, &self.src.data),
            l => (self.levels[l - 1].width, &self.levels[l - 1].data),
        };
        let mut px = vec![0u16; r.width as usize * r.height as usize * 4];
        px.par_chunks_mut(r.width as usize * 4).enumerate().for_each(|(y, row)| {
            let o = ((r.y as usize + y) * w as usize + r.x as usize) * 3;
            let src = data[o..o + r.width as usize * 3].as_chunks::<3>().0;
            for (d, s) in row.as_chunks_mut::<4>().0.iter_mut().zip(src) {
                *d = [s[0], s[1], s[2], 0];
            }
        });
        px
    }

    /// Tam çözünürlükte işler. GPU belleğini sınırlı tutmak için parça parça çalışır.
    pub fn develop_full(&self, settings: &Settings) -> Result<image::RgbImage, String> {
        let geo = Geometry::new(self.src.width, self.src.height, settings, false);
        let (w, h) = (geo.width, geo.height);
        let mut out = vec![0u8; w as usize * h as usize * 3];
        let slot = Mutex::default();
        for ty in (0..h).step_by(TILE as usize) {
            for tx in (0..w).step_by(TILE as usize) {
                let (tw, th) = (TILE.min(w - tx), TILE.min(h - ty));
                let view = View {
                    x: tx as f64,
                    y: ty as f64,
                    width: tw as f64,
                    height: th as f64,
                    out_width: tw,
                    out_height: th,
                    uncropped: false,
                };
                self.draw(&slot, settings, &geo, &view, true, |y, row| {
                    let o = ((ty as usize + y) * w as usize + tx as usize) * 3;
                    let dst = &mut out[o..o + tw as usize * 3];
                    for (d, s) in dst.as_chunks_mut::<3>().0.iter_mut().zip(row.as_chunks::<4>().0) {
                        d.copy_from_slice(&s[..3]);
                    }
                })?;
            }
        }
        Ok(image::RgbImage::from_raw(w, h, out).unwrap())
    }

    pub fn export_jpeg(&self, settings: &Settings, path: &Path, quality: u8) -> Result<(), String> {
        // Orijinale asla dokunma.
        if let (Ok(a), Ok(b)) = (path.canonicalize(), self.path.canonicalize())
            && a == b
        {
            return Err("Orijinal dosyanın üzerine yazılamaz; başka bir ad seç.".into());
        }
        let img = self.develop_full(settings)?;
        let mut buf = Vec::new();
        image::codecs::jpeg::JpegEncoder::new_with_quality(&mut buf, quality.clamp(1, 100))
            .encode_image(&img)
            .map_err(|e| format!("JPEG oluşturulamadı: {e}"))?;
        std::fs::write(path, buf).map_err(|e| format!("Dosya kaydedilemedi: {e}"))
    }
}

/// Doğrusal ışıkta 2x2 ortalamayla yarıya küçültme.
fn halve(w: u32, h: u32, data: &[u16]) -> Level {
    let (nw, nh) = (w.div_ceil(2), h.div_ceil(2));
    let mut out = vec![0u16; nw as usize * nh as usize * 3];
    let stride = w as usize * 3;
    out.par_chunks_mut(nw as usize * 3).enumerate().for_each(|(y, row)| {
        let a = &data[y * 2 * stride..][..stride];
        let b = &data[(y * 2 + 1).min(h as usize - 1) * stride..][..stride];
        for (x, d) in row.as_chunks_mut::<3>().0.iter_mut().enumerate() {
            let x0 = x * 6;
            let x1 = (x * 2 + 1).min(w as usize - 1) * 3;
            for i in 0..3 {
                let sum = a[x0 + i] as u32 + a[x1 + i] as u32 + b[x0 + i] as u32 + b[x1 + i] as u32;
                d[i] = ((sum + 2) / 4) as u16;
            }
        }
    });
    Level { width: nw, height: nh, data: out }
}

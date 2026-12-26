//! Negatif görüntü motoru.
mod color;
mod decode;
pub mod ffi;
mod gpu;
mod settings;

pub use settings::Settings;

use decode::Source;
use half::f16;
use rayon::prelude::*;
use serde::Serialize;
use std::path::{Path, PathBuf};

/// Önizlemenin uzun kenarı. Düzenleme bunun üzerinde, dışa aktarma tam boyutta yapılır.
const PREVIEW: u32 = 2048;
const TILE: u32 = 2048;

pub struct Photo {
    path: PathBuf,
    src: Source,
    preview: gpu::Surface,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Info {
    pub width: u32,
    pub height: u32,
    pub preview_width: u32,
    pub preview_height: u32,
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
        let gpu = gpu::gpu()?;
        let (w, h, px) = downscale(&src, PREVIEW.min(gpu.max_dim));
        let preview = gpu.surface(w, h);
        gpu.upload(&preview, &px);
        Ok(Photo { path: path.to_owned(), src, preview })
    }

    pub fn info(&self) -> Info {
        let (temp, tint) = settings::as_shot(&self.src);
        let s = &self.src;
        Info {
            width: s.width,
            height: s.height,
            preview_width: self.preview.width,
            preview_height: self.preview.height,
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

    pub fn preview_len(&self) -> usize {
        self.preview.width as usize * self.preview.height as usize * 4
    }

    /// Önizlemeyi RGBA8 (sRGB) olarak `out` içine yazar.
    pub fn render(&self, settings: &Settings, out: &mut [u8]) -> Result<Histogram, String> {
        if out.len() != self.preview_len() {
            return Err("Önizleme tamponu yanlış boyutta".into());
        }
        let mut hist = [0u32; 768];
        let stride = self.preview.width as usize * 4;
        gpu::gpu()?.render(&self.preview, &settings.params(&self.src), |y, row| {
            out[y * stride..(y + 1) * stride].copy_from_slice(row);
            for p in row.as_chunks::<4>().0 {
                hist[p[0] as usize] += 1;
                hist[256 + p[1] as usize] += 1;
                hist[512 + p[2] as usize] += 1;
            }
        })?;
        Ok(hist)
    }

    /// Tam çözünürlükte işler. GPU belleğini sınırlı tutmak için parça parça çalışır.
    pub fn develop_full(&self, settings: &Settings) -> Result<image::RgbImage, String> {
        let gpu = gpu::gpu()?;
        let params = settings.params(&self.src);
        let (w, h) = (self.src.width, self.src.height);
        let tile = TILE.min(gpu.max_dim);
        let mut out = vec![0u8; w as usize * h as usize * 3];
        let mut surface: Option<gpu::Surface> = None;
        for ty in (0..h).step_by(tile as usize) {
            for tx in (0..w).step_by(tile as usize) {
                let (tw, th) = (tile.min(w - tx), tile.min(h - ty));
                if !surface.as_ref().is_some_and(|s| s.width == tw && s.height == th) {
                    surface = Some(gpu.surface(tw, th));
                }
                let s = surface.as_ref().unwrap();
                let mut px = vec![f16::ONE; tw as usize * th as usize * 4];
                px.par_chunks_mut(tw as usize * 4).enumerate().for_each(|(y, row)| {
                    let o = ((ty as usize + y) * w as usize + tx as usize) * 3;
                    let src = &self.src.data[o..o + tw as usize * 3];
                    for (d, s) in row.as_chunks_mut::<4>().0.iter_mut().zip(src.as_chunks::<3>().0) {
                        for i in 0..3 {
                            d[i] = f16::from_f32(s[i] as f32 / 65535.0);
                        }
                    }
                });
                gpu.upload(s, &px);
                gpu.render(s, &params, |y, row| {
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

/// Doğrusal ışıkta alan ortalamasıyla küçültme.
fn downscale(src: &Source, max: u32) -> (u32, u32, Vec<f16>) {
    let k = (max as f64 / src.width.max(src.height) as f64).min(1.0);
    let w = ((src.width as f64 * k).round() as u32).max(1);
    let h = ((src.height as f64 * k).round() as u32).max(1);
    let mut out = vec![f16::ONE; w as usize * h as usize * 4];
    let span = |i: usize, n: u32, full: u32| {
        let a = i as u64 * full as u64 / n as u64;
        let b = ((i as u64 + 1) * full as u64 / n as u64).max(a + 1);
        a as usize..b as usize
    };
    out.par_chunks_mut(w as usize * 4).enumerate().for_each(|(y, row)| {
        let ys = span(y, h, src.height);
        for (x, d) in row.as_chunks_mut::<4>().0.iter_mut().enumerate() {
            let xs = span(x, w, src.width);
            let mut sum = [0u64; 3];
            for sy in ys.clone() {
                let o = sy * src.width as usize * 3;
                for p in src.data[o + xs.start * 3..o + xs.end * 3].as_chunks::<3>().0 {
                    for i in 0..3 {
                        sum[i] += p[i] as u64;
                    }
                }
            }
            let n = (ys.len() * xs.len()) as f32 * 65535.0;
            for i in 0..3 {
                d[i] = f16::from_f32(sum[i] as f32 / n);
            }
        }
    });
    (w, h, out)
}

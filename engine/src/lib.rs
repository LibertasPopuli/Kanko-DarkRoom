//! Negatif görüntü motoru.
mod color;
pub mod curve;
mod decode;
mod exif;
pub mod ffi;
pub mod geometry;
mod gpu;
mod guide;
pub mod heal;
pub mod lens;
pub mod mask;
mod noise;
pub mod select;
mod settings;
pub mod thumb;

pub use settings::Settings;

use decode::Source;
use geometry::Geometry;
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};

/// Dışa aktarmada bir seferde işlenen parçanın kenarı.
const TILE: u32 = 2048;
/// Histogram, görünümden bağımsız olarak fotoğrafın bu boydaki kopyasından çıkarılır.
const HISTOGRAM: u32 = 512;
/// Komşuluk işlemlerinin eriştiği uzaklık (piksel): gürültü 62, doku 30, keskinlik 4.
const REACH: f64 = 96.0;

pub struct Photo {
    path: PathBuf,
    src: Source,
    /// Yarı yarıya küçültülmüş kopyalar; `src` sıfırıncı düzeydir.
    levels: Vec<Level>,
    noise: [noise::Noise; noise::SCALES],
    guide: wgpu::TextureView,
    guide_size: [f64; 2],
    haze: [f32; 3],
    brushes: Mutex<Brushes>,
    heals: Mutex<heal::Heals>,
    lenses: OnceLock<Vec<lens::Match>>,
    /// Bulunan seçimler; tür ve çeyrek dönüşe göre.
    selections: Mutex<HashMap<(mask::Kind, i32), Arc<select::Selection>>>,
    view: Mutex<Slot>,
    histogram: Mutex<Slot>,
}

struct Level {
    width: u32,
    height: u32,
    data: Vec<u16>,
}

/// Fırça darbelerinin GPU'daki hâli; yalnızca değişen maske yeniden çizilir.
struct Brushes {
    texture: wgpu::Texture,
    layers: Vec<mask::Layer>,
}

/// Son kullanılan GPU kaynakları. Yalnızca ayar değişince yeniden yükleme yapılmaz.
#[derive(Default)]
struct Slot {
    /// Bölge ve içindeki leke silmenin sürümü (heal::Heals).
    tile: Option<(TileRect, u64, gpu::Tile)>,
    /// `tile`a uygulanmış komşuluk işlemleri.
    detail: Vec<(gpu::Pass, gpu::Step)>,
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
    /// Bu sıradaki maskenin kapladığı yeri kırmızı göster.
    #[serde(default)]
    pub show_mask: Option<usize>,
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
    /// RAW'da farklı olan başlangıç değerleri.
    pub sharpen: f64,
    pub noise_color: f64,
    /// Fotoğraftaki lens adı ve kendiliğinden seçilen düzeltme kaydı.
    pub lens: String,
    pub lens_match: Option<String>,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Export {
    pub quality: u8,
    /// Uzun kenar en fazla bu kadar piksel; 0 özgün boyut.
    pub max_edge: u32,
    pub strip_location: bool,
}
impl Default for Export {
    fn default() -> Self {
        Export { quality: 92, max_edge: 0, strip_location: false }
    }
}

/// Yarıda kesilirse bozuk dosya kalmasın diye önce yanına yazar.
pub(crate) fn save_atomic(to: &Path, data: &[u8]) -> Result<(), String> {
    let mut tmp = to.as_os_str().to_owned();
    tmp.push(".tmp");
    std::fs::write(&tmp, data)
        .and_then(|_| std::fs::rename(&tmp, to))
        .map_err(|e| {
            let _ = std::fs::remove_file(&tmp);
            format!("Dosya kaydedilemedi: {e}")
        })
}

/// R, G, B için 256'şar kutu.
pub type Histogram = [u32; 768];

impl Photo {
    pub fn open(path: &Path) -> Result<Photo, String> {
        let src = decode::open(path)?;
        let gpu = gpu::gpu()?;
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
        let all = || {
            std::iter::once((src.width, src.height, &src.data[..]))
                .chain(levels.iter().map(|l| (l.width, l.height, &l.data[..])))
        };
        let noise = noise::estimate(all());
        let (w, h, data) = all().last().unwrap();
        let g = guide::Guide::new(w, h, data, &settings::guide_luma(&src));
        let guide = gpu.guide(g.width, g.height, &g.data);
        let guide_size = [g.width as f64, g.height as f64];
        let brushes = Mutex::new(Brushes { texture: gpu.brushes(1, 1, 1), layers: Vec::new() });
        Ok(Photo { path: path.to_owned(), src, levels, noise, guide, guide_size, haze: g.haze, brushes, heals: Mutex::default(), lenses: OnceLock::new(), selections: Mutex::default(), view: Mutex::default(), histogram: Mutex::default() })
    }

    pub fn info(&self) -> Info {
        let (temp, tint) = settings::as_shot(&self.src);
        let s = &self.src;
        Info {
            width: s.width,
            height: s.height,
            is_raw: s.is_raw,
            damaged: s.damaged,
            camera: format!("{} {}", s.make, s.model).trim().to_string(),
            iso: s.iso,
            shutter: s.shutter,
            aperture: s.aperture,
            focal: s.focal,
            temp,
            tint,
            gpu: gpu::gpu().map(|g| g.name.clone()).unwrap_or_default(),
            sharpen: if s.is_raw { settings::RAW_SHARPEN } else { 0.0 },
            noise_color: if s.is_raw { settings::RAW_NOISE_COLOR } else { 0.0 },
            lens: lens::key(s),
            lens_match: self.lenses().first().filter(|m| m.sure).map(|m| m.name.clone()),
        }
    }

    /// Seçilebilecek lensler, en olası başta.
    pub fn lenses(&self) -> &[lens::Match] {
        self.lenses.get_or_init(|| lens::matches(&self.src))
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
            show_mask: None,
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

    /// Fırça katmanlarını ayarlara uydurur; dokuyu ve uzun kenarını döndürür.
    fn brushes(&self, gpu: &gpu::Gpu, settings: &Settings, warp: &lens::Warp) -> Result<(wgpu::Texture, u32), String> {
        let masks = &settings.masks;
        let turn = settings.rotate.rem_euclid(4);
        // Seçim de bir çizimdir; kilit alınmadan önce bulunmalı.
        let found = masks.iter().take(mask::MAX).map(|m| match m.kind.found() {
            true => self.selection(m.kind, turn).map(Some),
            false => Ok(None),
        });
        let found = found.collect::<Result<Vec<_>, _>>()?;
        let mut b = self.brushes.lock().unwrap_or_else(|e| e.into_inner());
        let need = masks.iter().take(mask::MAX).rposition(mask::Mask::layered).map_or(0, |i| i + 1);
        if need > b.layers.len() {
            b.layers.resize_with(need, || mask::Layer::new(self.src.width, self.src.height));
            b.texture = gpu.brushes(b.layers[0].width, b.layers[0].height, need as u32);
            for (i, l) in b.layers.iter().enumerate() {
                gpu.write_brush(&b.texture, i as u32, &l.data);
            }
        }
        let Brushes { texture, layers } = &mut *b;
        for (i, (l, m)) in layers.iter_mut().zip(masks).enumerate() {
            let found = &found[i];
            l.place(found.as_ref().map(|_| (m.kind, turn, *warp)), || found.clone().unwrap());
            if l.update(&m.strokes) {
                gpu.write_brush(texture, i as u32, &l.data);
            }
        }
        Ok((texture.clone(), texture.width().max(texture.height())))
    }

    /// Fotoğraftaki gökyüzü ya da kişiler, kaynağın yönünde. İlk seferinde bir
    /// saniye kadar sürer. `turn`: ağ fotoğrafı dik görsün diye uygulanan dönüş.
    pub fn selection(&self, kind: mask::Kind, turn: i32) -> Result<Arc<select::Selection>, String> {
        let turn = turn.rem_euclid(4);
        let mut all = self.selections.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(s) = all.get(&(kind, turn)) {
            return Ok(s.clone());
        }
        let look = Settings { rotate: turn, ..Default::default() };
        let geo = Geometry::new(self.src.width, self.src.height, &look, false);
        let k = (mask::LONG as f64 / geo.width.max(geo.height) as f64).min(1.0);
        let px = |v: u32| ((v as f64 * k).round() as u32).max(1);
        let view = View {
            x: 0.0,
            y: 0.0,
            width: geo.width as f64,
            height: geo.height as f64,
            out_width: px(geo.width),
            out_height: px(geo.height),
            uncropped: false,
            show_mask: None,
        };
        let mut rgba = Vec::with_capacity(view.out_width as usize * view.out_height as usize * 4);
        self.draw(&Mutex::default(), &look, &geo, &view, false, |_, row| rgba.extend_from_slice(row))?;
        let s = select::find(kind, view.out_width, view.out_height, rgba)?.unrotate(turn);
        let s = Arc::new(s);
        all.insert((kind, turn), s.clone());
        Ok(s)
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
        let found: &[lens::Match] = if settings.lens { self.lenses() } else { &[] };
        let warp = lens::Warp::new(&self.src, settings, found, &geo.map);
        let mut level = (kx.max(ky).max(1.0).log2().floor() as usize).min(self.levels.len());
        let rect = loop {
            let r = self.tile_rect(&map, &warp, view, level);
            if r.width.max(r.height) <= gpu.max_dim {
                break r;
            }
            if level == self.levels.len() {
                return Err("Fotoğraf bu ekran kartı için fazla büyük".into());
            }
            level += 1;
        };

        let (healed, version) = self.heals(&settings.heals);
        let mut slot = slot.lock().unwrap_or_else(|e| e.into_inner());
        let Slot { tile, detail, target } = &mut *slot;
        if !tile.as_ref().is_some_and(|(r, v, _)| (*r, *v) == (rect, version)) {
            let reuse = tile.take().filter(|(_, _, t)| t.width == rect.width && t.height == rect.height);
            let t = reuse.map_or_else(|| gpu.tile(rect.width, rect.height), |(_, _, t)| t);
            gpu.upload(&t, &self.pixels(&rect, &healed));
            *tile = Some((rect, version, t));
            detail.clear();
        }
        let steps = settings.detail(&self.src, &self.noise, rect.level);
        if *detail != steps {
            gpu.run_detail(&mut tile.as_mut().unwrap().2, &steps);
            *detail = steps;
        }
        if !target.as_ref().is_some_and(|t| t.width == view.out_width && t.height == view.out_height) {
            *target = Some(gpu.target(view.out_width, view.out_height));
        }

        let f = (1u64 << level) as f64;
        let origin = [rect.x as f64, rect.y as f64];
        let mut params = settings.params(&self.src, self.haze);
        for i in 0..2 {
            params.map[i] =
                [(map[i][0] / f) as f32, (map[i][1] / f) as f32, (map[i][2] / f - origin[i]) as f32, 0.0];
        }
        params.map[0][3] = (fine && (!geo.aligned() || warp.moves())) as u8 as f32;
        // Yarım piksellik pay: kenardaki yuvarlama hatası siyah çizgi bırakmasın.
        let edge = |full: u32, i: usize| (full as f64 / f - origin[i] + 0.5) as f32;
        params.bounds = [
            (-origin[0] - 0.5) as f32,
            (-origin[1] - 0.5) as f32,
            edge(self.src.width, 0),
            edge(self.src.height, 1),
        ];
        let full = [self.src.width as f64, self.src.height as f64];
        let center: [f64; 2] = std::array::from_fn(|i| full[i] / 2.0 / f - origin[i]);
        params.center = [center[0], center[1], full[0].hypot(full[1]) / 2.0 / f, 1.0].map(|v| v as f32);
        params.warp(&warp);
        let g: [f64; 2] = std::array::from_fn(|i| f / full[i] * self.guide_size[i]);
        params.guide = [g[0], g[1], g[0] * origin[0], g[1] * origin[1]].map(|v| v as f32);
        params.view = [kx, ky, view.x, view.y].map(|v| v as f32);
        let long = geo.width.max(geo.height) as f32;
        params.size[0] = geo.width as f32;
        params.size[1] = geo.height as f32;
        params.size[2] = (params.size[2] * long).max(1.0);
        if view.uncropped {
            // Vinyet kırpılmış kareye göredir; kırpma ekranında gösterilmez.
            params.hide_vignette();
        }
        let (brushes, brush_long) = self.brushes(gpu, settings, &warp)?;
        let long = full[0].max(full[1]);
        params.place[..3].copy_from_slice(&[f / long, f * origin[0] / long, f * origin[1] / long].map(|v| v as f32));
        params.show = [view.show_mask.map_or(-1.0, |i| i as f32), brush_long as f32, 0.0, 0.0];
        gpu.render(&tile.as_ref().unwrap().2, target.as_ref().unwrap(), &self.guide, &brushes, &params, row)
    }

    /// Görünüm için gereken kaynak bölgesi (örnekleme payıyla).
    fn tile_rect(&self, map: &[[f64; 3]; 2], warp: &lens::Warp, view: &View, level: usize) -> TileRect {
        let (lw, lh) = match level {
            0 => (self.src.width, self.src.height),
            l => (self.levels[l - 1].width, self.levels[l - 1].height),
        };
        let f = (1u64 << level) as f64;
        // Komşuluk işlemlerinin en uzağa bakanı; parçalar arasında iz kalmasın.
        let pad = (REACH / f).ceil() + 2.0;
        let (ow, oh) = (view.out_width as f64, view.out_height as f64);
        let half = [self.src.width as f64 / 2.0, self.src.height as f64 / 2.0];
        let hd = half[0].hypot(half[1]);
        // Lens düzeltmesi kenarları büker: ara noktalara da bak.
        let (n, extra) = if warp.moves() { (16, hd * 0.004 / f) } else { (1, 0.0) };
        let pad = pad + extra;
        let mut lo = [f64::MAX; 2];
        let mut hi = [f64::MIN; 2];
        for i in 0..=n {
            for j in 0..=n {
                let (x, y) = (ow * i as f64 / n as f64, oh * j as f64 / n as f64);
                let mut p: [f64; 2] = std::array::from_fn(|k| map[k][0] * x + map[k][1] * y + map[k][2]);
                if warp.moves() {
                    let q = warp.map(std::array::from_fn(|k| (p[k] - half[k]) / hd));
                    p = std::array::from_fn(|k| q[k] * hd + half[k]);
                }
                for k in 0..2 {
                    lo[k] = lo[k].min(p[k]);
                    hi[k] = hi[k].max(p[k]);
                }
            }
        }
        let span = |k: usize, full: u32| {
            let lo = lo[k] / f - pad;
            let hi = hi[k] / f + pad;
            let a = lo.floor().clamp(0.0, full as f64 - 1.0) as u32;
            let b = hi.ceil().clamp(a as f64 + 1.0, full as f64) as u32;
            (a, b - a)
        };
        let (x, width) = span(0, lw);
        let (y, height) = span(1, lh);
        TileRect { level, x, y, width, height }
    }

    fn planes(&self) -> Vec<heal::Plane<'_>> {
        std::iter::once((self.src.width, self.src.height, &self.src.data))
            .chain(self.levels.iter().map(|l| (l.width, l.height, &l.data)))
            .map(|(w, h, data)| heal::Plane { width: w as usize, height: h as usize, data })
            .collect()
    }

    /// Lekeleri silinmiş bölgeler ve sürümü.
    fn heals(&self, spots: &[heal::Spot]) -> (Arc<heal::Overlay>, u64) {
        let mut h = self.heals.lock().unwrap_or_else(|e| e.into_inner());
        h.update(&self.planes(), spots);
        (h.done.clone(), h.version)
    }

    /// Her lekenin kapatıldığı dokunun uzaklığı (0..1).
    pub fn heal_sources(&self, settings: &Settings) -> Vec<[f64; 2]> {
        self.heals(&settings.heals);
        self.heals.lock().unwrap_or_else(|e| e.into_inner()).sources.clone()
    }

    /// Çıktı pikselini ham fotoğraftaki yerine (0..1) ya da tersine çevirir;
    /// lens düzeltmesi dahil.
    pub fn locate(&self, settings: &Settings, points: &mut [[f64; 2]], to_source: bool) {
        let size = [self.src.width as f64, self.src.height as f64];
        let geo = Geometry::new(self.src.width, self.src.height, settings, false);
        let found: &[lens::Match] = if settings.lens { self.lenses() } else { &[] };
        let warp = lens::Warp::new(&self.src, settings, found, &geo.map);
        let hd = size[0].hypot(size[1]) / 2.0;
        let [a, b] = geo.map;
        for p in points {
            if to_source {
                let q = [a[0] * p[0] + a[1] * p[1] + a[2], b[0] * p[0] + b[1] * p[1] + b[2]];
                let q = warp.map(std::array::from_fn(|i| (q[i] - size[i] / 2.0) / hd));
                *p = std::array::from_fn(|i| (q[i] * hd + size[i] / 2.0) / size[i]);
            } else {
                let q = warp.unmap(std::array::from_fn(|i| (p[i] - 0.5) * size[i] / hd));
                let (x, y) = (q[0] * hd + size[0] / 2.0 - a[2], q[1] * hd + size[1] / 2.0 - b[2]);
                let det = a[0] * b[1] - a[1] * b[0];
                *p = [(b[1] * x - a[1] * y) / det, (a[0] * y - b[0] * x) / det];
            }
        }
    }

    fn pixels(&self, r: &TileRect, healed: &heal::Overlay) -> Vec<u16> {
        let plane = self.planes()[r.level];
        let mut px = vec![0u16; r.width as usize * r.height as usize * 4];
        let blank = || vec![0u16; r.width as usize * 3];
        px.par_chunks_mut(r.width as usize * 4).enumerate().for_each_init(blank, |src, (y, row)| {
            healed.read(plane, r.level, r.x as usize, r.y as usize + y, src);
            for (d, s) in row.as_chunks_mut::<4>().0.iter_mut().zip(src.as_chunks::<3>().0) {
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
                    show_mask: None,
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

    pub fn export_jpeg(&self, settings: &Settings, path: &Path, opts: &Export) -> Result<(), String> {
        // Orijinale asla dokunma.
        if let (Ok(a), Ok(b)) = (path.canonicalize(), self.path.canonicalize())
            && a == b
        {
            return Err("Orijinal dosyanın üzerine yazılamaz; başka bir ad seç.".into());
        }
        let mut img = self.develop_full(settings)?;
        let long = img.width().max(img.height());
        if opts.max_edge > 0 && long > opts.max_edge {
            let px = |v: u32| ((v as f64 * opts.max_edge as f64 / long as f64).round() as u32).max(1);
            let (w, h) = (px(img.width()), px(img.height()));
            img = image::imageops::resize(&img, w, h, image::imageops::FilterType::Lanczos3);
        }
        let mut buf = Vec::new();
        let mut enc = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut buf, opts.quality.clamp(1, 100));
        let exif = match &self.src.exif {
            Some(e) => exif::adapt(e.clone(), opts.strip_location),
            None if self.src.is_raw => Some(exif::build(&self.src)),
            None => None,
        };
        if let Some(e) = exif {
            // Çekim bilgisi yazılamasa da fotoğraf kaydedilsin.
            let _ = image::ImageEncoder::set_exif_metadata(&mut enc, e);
        }
        enc.encode_image(&img)
            .map_err(|e| format!("JPEG oluşturulamadı: {e}"))?;
        save_atomic(path, &buf)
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

//! Dosya açma: RAW (LibRaw) ve JPEG, PNG, TIFF, WebP, BMP, GIF, HEIC, AVIF.
use crate::color::{self, Mat3, Vec3};
use crate::exif;
use image::ImageDecoder;
use rayon::prelude::*;
use std::ffi::{CStr, c_char, c_int, c_void};
use std::path::Path;

/// Kamera uzayında doğrusal, 16 bit RGB kaynak görüntü.
pub struct Source {
    pub width: u32,
    pub height: u32,
    pub data: Vec<u16>,
    /// Veriyi 1.0 = kanal doygunluğu ölçeğine getiren çarpan. Üstü highlight payıdır.
    pub gain: f64,
    pub cam_xyz: Mat3,
    pub rgb_cam: Mat3,
    /// Veriye önceden uygulanmış beyaz dengesi çarpanları.
    pub mul: Vec3,
    pub is_raw: bool,
    /// Dosyanın bir kısmı okunamadı.
    pub damaged: bool,
    pub make: String,
    pub model: String,
    pub lens: String,
    /// EXIF biçiminde çekim tarihi.
    pub date: String,
    /// RAW dışındaki dosyalarda özgün EXIF verisi.
    pub exif: Option<Vec<u8>>,
    pub iso: f32,
    pub shutter: f32,
    pub aperture: f32,
    pub focal: f32,
    /// En kısa/uzun odak ve bu odaklardaki en açık diyafram; bilinmiyorsa 0.
    pub lens_spec: [f32; 4],
}

#[repr(C)]
struct NgRaw {
    width: i32,
    height: i32,
    data: *mut u16,
    cam_xyz: [f32; 9],
    rgb_cam: [f32; 9],
    mul: [f32; 3],
    damaged: i32,
    iso: f32,
    shutter: f32,
    aperture: f32,
    focal: f32,
    lens_spec: [f32; 4],
    make: [c_char; 64],
    model: [c_char; 64],
    lens: [c_char; 128],
    date: [c_char; 20],
    owner: *mut c_void,
}
#[repr(C)]
struct NgThumb {
    width: i32,
    height: i32,
    flip: i32,
    data: *const u8,
    len: usize,
    owner: *mut c_void,
}
unsafe extern "C" {
    fn ng_raw_thumb(buf: *const u8, len: usize, out: *mut NgThumb) -> c_int;
    fn ng_raw_thumb_free(t: *mut NgThumb);
    fn ng_raw_decode(buf: *const u8, len: usize, out: *mut NgRaw) -> c_int;
    fn ng_raw_free(r: *mut NgRaw);
    fn ng_raw_error(e: c_int) -> *const c_char;
}

/// CR2, NEF, DNG gibi RAW'lar da TIFF imzası taşır; bu yüzden TIFF'te uzantıya bakılır.
fn is_standard(bytes: &[u8], ext: &str) -> bool {
    use image::ImageFormat::*;
    match image::guess_format(bytes) {
        Ok(Jpeg | Png | WebP | Bmp | Gif) => true,
        Ok(Tiff) => matches!(ext, "tif" | "tiff"),
        _ => false,
    }
}

pub fn open(path: &Path) -> Result<Source, String> {
    let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase();
    let bytes = std::fs::read(path).map_err(|e| format!("Dosya okunamadı: {e}"))?;
    if is_heif(&bytes) {
        heif(&bytes)
    } else if is_standard(&bytes, &ext) {
        standard(bytes)
    } else {
        raw(&bytes)
    }
}

/// Küçük resim için hızlı yol; yoksa veya yeterince büyük değilse None.
pub fn preview(path: &Path) -> Option<image::DynamicImage> {
    let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase();
    let bytes = std::fs::read(path).ok()?;
    if is_heif(&bytes) {
        return None;
    }
    if is_standard(&bytes, &ext) {
        let dec = image::ImageReader::new(std::io::Cursor::new(bytes)).with_guessed_format().ok()?;
        let mut dec = dec.into_decoder().ok()?;
        let turn = dec.orientation().ok()?;
        // Geniş gamutlu dosyalarda renkler doğru çıksın diye tam yoldan git.
        if dec.icc_profile().ok()?.is_some_and(|p| !is_srgb(&p)) {
            return None;
        }
        let mut img = image::DynamicImage::from_decoder(dec).ok()?.thumbnail(1024, 1024);
        img.apply_orientation(turn);
        return Some(img);
    }
    let mut t: NgThumb = unsafe { std::mem::zeroed() };
    if unsafe { ng_raw_thumb(bytes.as_ptr(), bytes.len(), &mut t) } != 0 {
        return None;
    }
    let data = unsafe { std::slice::from_raw_parts(t.data, t.len) }.to_vec();
    unsafe { ng_raw_thumb_free(&mut t) };
    let img = if t.width > 0 {
        image::RgbImage::from_raw(t.width as u32, t.height as u32, data)?.into()
    } else {
        image::load_from_memory_with_format(&data, image::ImageFormat::Jpeg).ok()?
    };
    if img.width().max(img.height()) < 300 {
        return None;
    }
    let img = img.thumbnail(1024, 1024);
    Some(match t.flip {
        3 => img.rotate180(),
        5 => img.rotate270(),
        6 => img.rotate90(),
        _ => img,
    })
}

/// Profilin açıklamasında sRGB geçiyor mu (ASCII veya UTF-16)?
fn is_srgb(icc: &[u8]) -> bool {
    icc.windows(4).any(|w| w == b"sRGB") || icc.windows(8).any(|w| w == b"\0s\0R\0G\0B")
}

/// HEIC/AVIF. CR3 de aynı kapsayıcıyı kullanır ama markası "crx "dır.
fn is_heif(bytes: &[u8]) -> bool {
    bytes.get(4..8) == Some(b"ftyp") && bytes.get(8..12).is_some_and(|b| b != b"crx ")
}

/// Kırpma, döndürme ve renk profili (iPhone'da Display P3) çözücüde uygulanır.
fn heif(bytes: &[u8]) -> Result<Source, String> {
    let img = heifer::decode_srgb(bytes).map_err(|e| format!("HEIC/AVIF açılamadı: {e}"))?;
    let max = (1u32 << img.bit_depth) - 1;
    let px = |v: u16| ((v as u32 * 65535 + max / 2) / max).min(65535) as u16;
    let data = img
        .data
        .chunks_exact(4)
        .flat_map(|p| [px(p[0]), px(p[1]), px(p[2])])
        .collect();
    let rgb = image::ImageBuffer::from_raw(img.width, img.height, data).ok_or("HEIC/AVIF verisi eksik")?;
    let exif = heifer::read_metadata(bytes).ok().and_then(|m| m.exif).map(|e| e.to_vec());
    Ok(from_srgb(rgb, exif))
}

fn mat(m: &[f32; 9]) -> Mat3 {
    std::array::from_fn(|i| std::array::from_fn(|j| m[i * 3 + j] as f64))
}

fn raw(bytes: &[u8]) -> Result<Source, String> {
    let mut r: NgRaw = unsafe { std::mem::zeroed() };
    let e = unsafe { ng_raw_decode(bytes.as_ptr(), bytes.len(), &mut r) };
    if e != 0 {
        let msg = unsafe { CStr::from_ptr(ng_raw_error(e)) }.to_string_lossy();
        return Err(format!("RAW açılamadı: {msg}"));
    }
    let n = r.width as usize * r.height as usize * 3;
    let data = unsafe { std::slice::from_raw_parts(r.data, n) }.to_vec();
    unsafe { ng_raw_free(&mut r) };

    let rgb_cam = mat(&r.rgb_cam);
    let mut cam_xyz = mat(&r.cam_xyz);
    let mut mul = r.mul.map(|x| x as f64);
    let min = mul.iter().cloned().fold(f64::MAX, f64::min);
    let gain = if min > 0.0 { (mul.iter().cloned().fold(0.0, f64::max) / min).min(8.0) } else { 1.0 };
    if color::invert(&cam_xyz).is_none() || min <= 0.0 {
        // Kamera profili bilinmiyor: çekim ışığını D65 varsay.
        cam_xyz = color::invert(&rgb_cam)
            .map(|i| color::mul(&i, &color::XYZ_TO_SRGB))
            .unwrap_or(color::XYZ_TO_SRGB);
        mul = [1.0; 3];
    }
    let s = |c: &[c_char]| unsafe { CStr::from_ptr(c.as_ptr()) }.to_string_lossy().trim().to_string();
    Ok(Source {
        width: r.width as u32,
        height: r.height as u32,
        data,
        gain,
        cam_xyz,
        rgb_cam,
        mul,
        is_raw: true,
        damaged: r.damaged != 0,
        make: s(&r.make),
        model: s(&r.model),
        lens: s(&r.lens),
        date: s(&r.date),
        exif: None,
        iso: r.iso,
        shutter: r.shutter,
        aperture: r.aperture,
        focal: r.focal,
        lens_spec: r.lens_spec.map(|v| if v.is_finite() { v } else { 0.0 }),
    })
}

fn standard(bytes: Vec<u8>) -> Result<Source, String> {
    let err = |e: image::ImageError| format!("Görüntü açılamadı: {e}");
    let reader = image::ImageReader::new(std::io::Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|e| e.to_string())?;
    let mut dec = reader.into_decoder().map_err(err)?;
    let orientation = dec.orientation().map_err(err)?;
    let icc = dec.icc_profile().ok().flatten();
    let exif = dec.exif_metadata().ok().flatten();
    let mut img = image::DynamicImage::from_decoder(dec).map_err(err)?;
    img.apply_orientation(orientation);
    let mut rgb = img.into_rgb16();
    if let Some(icc) = icc {
        to_srgb(&mut rgb, &icc);
    }
    Ok(from_srgb(rgb, exif))
}

#[cfg(test)]
pub fn blank(w: u32, h: u32) -> Source {
    let mut s = from_srgb(image::ImageBuffer::new(1, 1), None);
    (s.width, s.height) = (w, h);
    s
}

fn from_srgb(rgb: image::ImageBuffer<image::Rgb<u16>, Vec<u16>>, exif: Option<Vec<u8>>) -> Source {
    let lut: Vec<u16> = (0..=65535u32)
        .map(|i| {
            let v = i as f64 / 65535.0;
            let l = if v <= 0.04045 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) };
            (l * 65535.0).round() as u16
        })
        .collect();
    let shot = exif.as_deref().and_then(exif::read).unwrap_or_default();
    let (width, height) = rgb.dimensions();
    let mut data = rgb.into_raw();
    data.par_iter_mut().for_each(|v| *v = lut[*v as usize]);
    Source {
        width,
        height,
        data,
        gain: 1.0,
        cam_xyz: color::XYZ_TO_SRGB,
        rgb_cam: color::IDENTITY,
        mul: [1.0; 3],
        is_raw: false,
        damaged: false,
        make: shot.make,
        model: shot.model,
        lens: shot.lens,
        date: String::new(),
        exif,
        iso: shot.iso,
        shutter: shot.shutter,
        aperture: shot.aperture,
        focal: shot.focal,
        lens_spec: shot.lens_spec,
    }
}

/// Gömülü renk profili (ör. Display P3) varsa sRGB'ye çevirir; bozuk profil yok sayılır.
fn to_srgb(img: &mut image::ImageBuffer<image::Rgb<u16>, Vec<u16>>, icc: &[u8]) {
    let Ok(profile) = moxcms::ColorProfile::new_from_slice(icc) else { return };
    let Ok(t) = profile.create_transform_16bit(
        moxcms::Layout::Rgb,
        &moxcms::ColorProfile::new_srgb(),
        moxcms::Layout::Rgb,
        moxcms::TransformOptions::default(),
    ) else {
        return;
    };
    let mut out = vec![0u16; img.len()];
    if t.transform(img.as_raw(), &mut out).is_ok() {
        img.copy_from_slice(&out);
    }
}

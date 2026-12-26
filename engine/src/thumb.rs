//! Galeri için küçük resimler.
use crate::{Photo, Settings, View, decode, save_atomic};
use std::path::Path;

/// Uzun kenar (piksel).
pub const SIZE: u32 = 480;

fn write(img: &image::RgbImage, to: &Path) -> Result<(), String> {
    let mut buf = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut buf, 82).encode_image(img).map_err(|e| e.to_string())?;
    save_atomic(to, &buf)
}

/// Düzenlenmemiş dosyanın küçük resmi. RAW'da kameranın gömdüğü önizleme
/// kullanılır; yoksa dosya baştan işlenir.
pub fn from_file(path: &Path, to: &Path) -> Result<(), String> {
    match decode::preview(path) {
        Some(img) => write(&img.thumbnail(SIZE, SIZE).into_rgb8(), to),
        None => Photo::open(path)?.save_thumbnail(&Settings::default(), to),
    }
}

impl Photo {
    /// Düzenlenmiş hâlin küçük resmi.
    pub fn save_thumbnail(&self, settings: &Settings, to: &Path) -> Result<(), String> {
        let (w, h) = self.output_size(settings);
        let k = (SIZE as f64 / w.max(h) as f64).min(1.0);
        let px = |v: u32| ((v as f64 * k).round() as u32).max(1);
        let view = View {
            x: 0.0,
            y: 0.0,
            width: w as f64,
            height: h as f64,
            out_width: px(w),
            out_height: px(h),
            uncropped: false,
            show_mask: None,
        };
        let mut buf = vec![0; (view.out_width * view.out_height * 4) as usize];
        self.render(settings, &view, &mut buf)?;
        let img = image::RgbaImage::from_raw(view.out_width, view.out_height, buf).unwrap();
        write(&image::DynamicImage::from(img).into_rgb8(), to)
    }
}

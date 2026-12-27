//! Flutter'ın çağırdığı C arayüzü. Hata olursa ayrıntı `ng_last_error`'da.
use crate::{Photo, Settings, View, curve, geometry, thumb};
use std::cell::RefCell;
use std::ffi::{CStr, CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;

thread_local!(static ERROR: RefCell<CString> = RefCell::default());

fn guard<T>(f: impl FnOnce() -> Result<T, String>) -> Option<T> {
    let e = match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Ok(v)) => return Some(v),
        Ok(Err(e)) => e,
        Err(p) => {
            let m = p.downcast_ref::<String>().map(String::as_str).or(p.downcast_ref::<&str>().copied());
            format!("Beklenmeyen hata: {}", m.unwrap_or("bilinmiyor"))
        }
    };
    ERROR.with(|c| *c.borrow_mut() = CString::new(e.replace('\0', " ")).unwrap());
    None
}

unsafe fn text<'a>(p: *const c_char) -> Result<&'a str, String> {
    unsafe { CStr::from_ptr(p) }.to_str().map_err(|e| e.to_string())
}
unsafe fn settings(p: *const c_char) -> Result<Settings, String> {
    serde_json::from_str(unsafe { text(p)? }).map_err(|e| format!("Ayarlar okunamadı: {e}"))
}

/// Aynı iş parçacığında bir sonraki hataya kadar geçerlidir.
#[unsafe(no_mangle)]
pub extern "C" fn ng_last_error() -> *const c_char {
    ERROR.with(|c| c.borrow().as_ptr())
}

/// # Safety
/// `path` geçerli bir UTF-8 C dizgisi olmalı. Sonuç `ng_close` ile kapatılır.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_open(path: *const c_char) -> *mut Photo {
    guard(|| Photo::open(Path::new(unsafe { text(path)? })))
        .map_or(std::ptr::null_mut(), |p| Box::into_raw(Box::new(p)))
}

/// # Safety
/// `photo`, `ng_open` sonucu olmalı ve başka bir çağrıda kullanılmıyor olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_close(photo: *mut Photo) {
    if !photo.is_null() {
        guard(|| {
            drop(unsafe { Box::from_raw(photo) });
            Ok(())
        });
    }
}

/// Fotoğraf bilgisi (JSON). `ng_free_string` ile bırakılır.
/// # Safety
/// `photo` açık olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_info(photo: *const Photo) -> *mut c_char {
    guard(|| {
        let s = serde_json::to_string(&unsafe { &*photo }.info()).map_err(|e| e.to_string())?;
        CString::new(s).map_err(|e| e.to_string())
    })
    .map_or(std::ptr::null_mut(), CString::into_raw)
}

/// Fotoğraf için seçilebilecek lensler (JSON). `ng_free_string` ile bırakılır.
/// # Safety
/// `photo` açık olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_lenses(photo: *const Photo) -> *mut c_char {
    guard(|| {
        let s = serde_json::to_string(unsafe { &*photo }.lenses()).map_err(|e| e.to_string())?;
        CString::new(s).map_err(|e| e.to_string())
    })
    .map_or(std::ptr::null_mut(), CString::into_raw)
}

/// Her lekenin kapatıldığı dokunun uzaklığı (JSON). `ng_free_string` ile bırakılır.
/// # Safety
/// `photo` açık olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_heal_sources(photo: *const Photo, json: *const c_char) -> *mut c_char {
    guard(|| {
        let v = unsafe { &*photo }.heal_sources(&unsafe { settings(json)? });
        let s = serde_json::to_string(&v).map_err(|e| e.to_string())?;
        CString::new(s).map_err(|e| e.to_string())
    })
    .map_or(std::ptr::null_mut(), CString::into_raw)
}

/// Aranan şeyin (`kind`: "sky", "person") fotoğrafta kapladığı yer, 0..1; hatada -1.
/// # Safety
/// `photo` açık olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_find(photo: *const Photo, json: *const c_char, kind: *const c_char) -> f64 {
    guard(|| {
        let kind = serde_json::from_value(unsafe { text(kind)? }.into()).map_err(|e| e.to_string())?;
        let turn = unsafe { settings(json)? }.rotate;
        Ok(unsafe { &*photo }.selection(kind, turn)?.coverage())
    })
    .unwrap_or(-1.0)
}

/// Çıktı pikseli -> ham fotoğraftaki yer (0..1) ya da tersi, yerinde.
/// # Safety
/// `photo` açık, `points` 2*n adet f64 olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_locate(photo: *const Photo, json: *const c_char, points: *mut f64, n: usize, to_source: bool) -> bool {
    guard(|| {
        let p = unsafe { std::slice::from_raw_parts_mut(points.cast::<[f64; 2]>(), n) };
        unsafe { &*photo }.locate(&unsafe { settings(json)? }, p, to_source);
        Ok(())
    })
    .is_some()
}

/// # Safety
/// `s`, metin döndüren bir ng_ işlevinin sonucu olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_free_string(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

/// # Safety
/// `out` `len` bayt, `hist` 768 adet u32 yazılabilir olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_render(
    photo: *const Photo,
    json: *const c_char,
    view: *const c_char,
    out: *mut u8,
    len: usize,
    hist: *mut u32,
) -> bool {
    guard(|| {
        let out = unsafe { std::slice::from_raw_parts_mut(out, len) };
        let view: View = serde_json::from_str(unsafe { text(view)? }).map_err(|e| e.to_string())?;
        let h = unsafe { &*photo }.render(&unsafe { settings(json)? }, &view, out)?;
        unsafe { std::ptr::copy_nonoverlapping(h.as_ptr(), hist, h.len()) };
        Ok(())
    })
    .is_some()
}

/// # Safety
/// `photo` açık, dizgiler geçerli olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_export_jpeg(
    photo: *const Photo,
    json: *const c_char,
    path: *const c_char,
    options: *const c_char,
) -> bool {
    guard(|| {
        let s = unsafe { settings(json)? };
        let opts = serde_json::from_str(unsafe { text(options)? }).map_err(|e| e.to_string())?;
        unsafe { &*photo }.export_jpeg(&s, Path::new(unsafe { text(path)? }), &opts)
    })
    .is_some()
}

/// Dosyanın küçük resmini `out` yoluna JPEG olarak yazar.
/// # Safety
/// Dizgiler geçerli olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_thumbnail(path: *const c_char, out: *const c_char) -> bool {
    guard(|| thumb::from_file(Path::new(unsafe { text(path)? }), Path::new(unsafe { text(out)? }))).is_some()
}

/// Açık fotoğrafın düzenlenmiş küçük resmini yazar.
/// # Safety
/// `photo` açık, dizgiler geçerli olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_save_thumbnail(photo: *const Photo, json: *const c_char, out: *const c_char) -> bool {
    guard(|| {
        let s = unsafe { settings(json)? };
        unsafe { &*photo }.save_thumbnail(&s, Path::new(unsafe { text(out)? }))
    })
    .is_some()
}

/// Kırpmayı (x, y, genişlik, yükseklik; 0..1) ufuk açısına sığdırır; yerinde değiştirir.
/// # Safety
/// `rect` 4 adet f64 olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_fit_crop(width: f64, height: f64, angle: f64, rect: *mut f64) {
    let r = unsafe { &mut *rect.cast::<geometry::Rect>() };
    *r = geometry::fit(width, height, angle, *r);
}

/// Çıktının boyutu ve çıktı pikseli -> kaynak pikseli dönüşümü.
/// # Safety
/// `json` geçerli, `out` 8 adet f64 olmalı: genişlik, yükseklik, a, b, tx, c, d, ty.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_geometry(width: u32, height: u32, json: *const c_char, out: *mut f64) -> bool {
    guard(|| {
        let g = geometry::Geometry::new(width, height, &unsafe { settings(json)? }, false);
        let [a, b] = g.map;
        let v = [g.width as f64, g.height as f64, a[0], a[1], a[2], b[0], b[1], b[2]];
        unsafe { std::ptr::copy_nonoverlapping(v.as_ptr(), out, v.len()) };
        Ok(())
    })
    .is_some()
}

/// Ton eğrisini arayüzde çizmek için örnekler.
/// # Safety
/// `points` 2*n adet f64, `out` 256 adet f32 olmalı.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ng_curve(points: *const f64, n: usize, out: *mut f32) {
    let p = unsafe { std::slice::from_raw_parts(points.cast::<[f64; 2]>(), n) };
    let c = curve::sample(p);
    unsafe { std::ptr::copy_nonoverlapping(c.as_ptr(), out, c.len()) };
}

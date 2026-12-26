//! Dışa aktarılan JPEG'e çekim bilgilerini taşır.
use crate::decode::Source;

/// JPEG'in APP1 bölümüne sığan en büyük veri.
const LIMIT: usize = 65_000;

/// Özgün EXIF'i yeni dosyaya uygun hale getirir: yön düzeltilmiş olduğundan 1
/// yapılır, artık geçersiz olan küçük resim çıkarılır.
pub fn adapt(mut e: Vec<u8>, strip_location: bool) -> Option<Vec<u8>> {
    let le = match e.get(..4)? {
        b"II*\0" => true,
        b"MM\0*" => false,
        _ => return None,
    };
    let u16_at = |e: &[u8], o: usize| -> Option<u16> {
        let b = e.get(o..o + 2)?.try_into().ok()?;
        Some(if le { u16::from_le_bytes(b) } else { u16::from_be_bytes(b) })
    };
    let b = e.get(4..8)?.try_into().ok()?;
    let ifd = if le { u32::from_le_bytes(b) } else { u32::from_be_bytes(b) } as usize;
    let count = u16_at(&e, ifd)? as usize;
    for i in 0..count {
        let o = ifd + 2 + i * 12;
        if u16_at(&e, o)? == 0x0112 {
            let one = if le { 1u16.to_le_bytes() } else { 1u16.to_be_bytes() };
            e.get_mut(o + 8..o + 10)?.copy_from_slice(&one);
        }
    }
    if strip_location {
        strip_gps(&mut e, le, ifd, count)?;
    }
    let count = u16_at(&e, ifd)? as usize;
    let next = ifd + 2 + count * 12;
    e.get_mut(next..next + 4)?.fill(0);
    (e.len() <= LIMIT).then_some(e)
}

/// Konum bölümünü (IFD 0x8825) verileriyle birlikte sıfırlar. Bir şey
/// anlaşılmazsa None: konum sızdırmaktansa EXIF hiç yazılmaz.
fn strip_gps(e: &mut [u8], le: bool, ifd: usize, count: usize) -> Option<()> {
    let num = |e: &[u8], o: usize, n: usize| -> Option<usize> {
        let b = e.get(o..o.checked_add(n)?)?;
        let add = |a: usize, v: &u8| a << 8 | *v as usize;
        Some(if le { b.iter().rev().fold(0, add) } else { b.iter().fold(0, add) })
    };
    for i in 0..count {
        let o = ifd + 2 + i * 12;
        if num(e, o, 2)? != 0x8825 {
            continue;
        }
        let gps = num(e, o + 8, 4)?;
        let n = num(e, gps, 2)?;
        for j in 0..n {
            let g = gps + 2 + j * 12;
            let size = match num(e, g + 2, 2)? {
                1 | 2 | 6 | 7 => 1,
                3 | 8 => 2,
                4 | 9 | 11 => 4,
                5 | 10 | 12 => 8,
                _ => return None,
            };
            let len = num(e, g + 4, 4)?.checked_mul(size)?;
            if len > 4 {
                let at = num(e, g + 8, 4)?;
                e.get_mut(at..at.checked_add(len)?)?.fill(0);
            }
            e.get_mut(g..g + 12)?.fill(0);
        }
        e.get_mut(gps..gps + 2)?.fill(0);
        // Girişi listeden çıkar: sonrakiler (ve sonraki IFD adresi) bir öne kayar.
        let end = ifd + 2 + count * 12 + 4;
        e.get(end - 1)?;
        e.copy_within(o + 12..end, o);
        let less = (count - 1) as u16;
        e.get_mut(ifd..ifd + 2)?.copy_from_slice(&if le { less.to_le_bytes() } else { less.to_be_bytes() });
        return Some(());
    }
    Some(())
}

enum Value<'a> {
    Text(&'a str),
    Short(u16),
    Rational(f64),
}

/// RAW için temel çekim bilgilerinden EXIF üretir.
pub fn build(s: &Source) -> Vec<u8> {
    use Value::*;
    let mut main: Vec<(u16, Value)> = Vec::new();
    let mut shot: Vec<(u16, Value)> = Vec::new();
    if !s.make.is_empty() {
        main.push((0x010F, Text(&s.make)));
    }
    if !s.model.is_empty() {
        main.push((0x0110, Text(&s.model)));
    }
    main.push((0x0112, Short(1)));
    main.push((0x0131, Text("Kanko DarkRoom")));
    if s.shutter > 0.0 {
        shot.push((0x829A, Rational(s.shutter as f64)));
    }
    if s.aperture > 0.0 {
        shot.push((0x829D, Rational(s.aperture as f64)));
    }
    if s.iso > 0.0 {
        shot.push((0x8827, Short(s.iso.min(65535.0) as u16)));
    }
    if !s.date.is_empty() {
        main.push((0x0132, Text(&s.date)));
        shot.push((0x9003, Text(&s.date)));
    }
    if s.focal > 0.0 {
        shot.push((0x920A, Rational(s.focal as f64)));
    }
    if !s.lens.is_empty() {
        shot.push((0xA434, Text(&s.lens)));
    }

    // Bir IFD yazar; sığmayan değerler hemen arkasına gelir.
    fn ifd(out: &mut Vec<u8>, entries: &[(u16, Value)], link: bool) {
        let n = entries.len() + link as usize;
        let start = out.len();
        let mut extra = Vec::new();
        let extra_at = start + 2 + n * 12 + 4;
        out.extend((n as u16).to_le_bytes());
        let mut entry = |extra: &mut Vec<u8>, tag: u16, kind: u16, count: u32, bytes: Vec<u8>| {
            out.extend(tag.to_le_bytes());
            out.extend(kind.to_le_bytes());
            out.extend(count.to_le_bytes());
            if bytes.len() <= 4 {
                let mut b = bytes;
                b.resize(4, 0);
                out.extend(b);
            } else {
                out.extend(((extra_at + extra.len()) as u32).to_le_bytes());
                extra.extend(&bytes);
                if extra.len() % 2 == 1 {
                    extra.push(0);
                }
            }
        };
        for (tag, v) in entries {
            match v {
                Text(t) => {
                    let mut b = t.as_bytes().to_vec();
                    b.push(0);
                    entry(&mut extra, *tag, 2, b.len() as u32, b);
                }
                Short(v) => entry(&mut extra, *tag, 3, 1, v.to_le_bytes().to_vec()),
                Rational(v) => {
                    // Kısa enstantaneler 1/x olarak yazılır.
                    let (a, b) = if *v < 0.4 { (1, (1.0 / v).round() as u32) } else { ((v * 100.0).round() as u32, 100) };
                    entry(&mut extra, *tag, 5, 1, [a.to_le_bytes(), b.to_le_bytes()].concat());
                }
            }
        }
        if link {
            // Exif alt bölümü, bu bölümün hemen arkasında.
            let at = (extra_at + extra.len()) as u32;
            entry(&mut extra, 0x8769, 4, 1, at.to_le_bytes().to_vec());
        }
        out.extend(0u32.to_le_bytes());
        out.extend(extra);
    }
    main.sort_by_key(|e| e.0);
    shot.sort_by_key(|e| e.0);
    let mut out = b"II*\0\x08\0\0\0".to_vec();
    ifd(&mut out, &main, true);
    ifd(&mut out, &shot, false);
    out
}

/// Dosyadaki çekim bilgileri; bulunmayanlar boş veya 0.
#[derive(Debug, Default, PartialEq)]
pub struct Shot {
    pub make: String,
    pub model: String,
    pub lens: String,
    pub iso: f32,
    pub shutter: f32,
    pub aperture: f32,
    pub focal: f32,
    pub lens_spec: [f32; 4],
}

/// TIFF düzenindeki bir veri bloğu.
#[derive(Clone, Copy)]
struct Tiff<'a> {
    data: &'a [u8],
    le: bool,
}

impl<'a> Tiff<'a> {
    fn new(data: &'a [u8]) -> Option<(Tiff<'a>, usize)> {
        let le = match data.get(..4)? {
            b"II*\0" => true,
            b"MM\0*" => false,
            _ => return None,
        };
        let t = Tiff { data, le };
        Some((t, t.num(4, 4)? as usize))
    }
    fn num(&self, at: usize, n: usize) -> Option<u32> {
        let b = self.data.get(at..at.checked_add(n)?)?;
        let add = |a: u32, v: &u8| a << 8 | *v as u32;
        Some(if self.le { b.iter().rev().fold(0, add) } else { b.iter().fold(0, add) })
    }
    /// Etiketin türü, eleman sayısı ve verisinin yeri.
    fn find(&self, ifd: usize, tag: u32) -> Option<(u32, usize, usize)> {
        let n = self.num(ifd, 2)? as usize;
        let o = (0..n).map(|i| ifd + 2 + i * 12).find(|o| self.num(*o, 2) == Some(tag))?;
        let (kind, count) = (self.num(o + 2, 2)?, self.num(o + 4, 4)? as usize);
        let size = match kind {
            3 | 8 => 2,
            4 | 9 => 4,
            5 | 10 => 8,
            _ => 1,
        };
        let inline = count.checked_mul(size)? <= 4;
        Some((kind, count, if inline { o + 8 } else { self.num(o + 8, 4)? as usize }))
    }
    fn text(&self, ifd: usize, tag: u32) -> Option<String> {
        let (_, n, at) = self.find(ifd, tag)?;
        let b = self.data.get(at..at.checked_add(n)?)?;
        let end = b.iter().position(|c| *c == 0).unwrap_or(n);
        Some(String::from_utf8_lossy(&b[..end]).trim().to_string())
    }
    fn value(&self, ifd: usize, tag: u32, i: usize) -> Option<f32> {
        let (kind, n, at) = self.find(ifd, tag)?;
        if i >= n {
            return None;
        }
        let v = match kind {
            3 => self.num(at + i * 2, 2)? as f32,
            4 => self.num(at + i * 4, 4)? as f32,
            5 => self.num(at + i * 8, 4)? as f32 / self.num(at + i * 8 + 4, 4)? as f32,
            _ => return None,
        };
        v.is_finite().then_some(v)
    }
    fn spec(&self, ifd: usize, tag: u32) -> Option<[f32; 4]> {
        let mut v = [0.0; 4];
        for (i, v) in v.iter_mut().enumerate() {
            *v = self.value(ifd, tag, i).unwrap_or(0.0);
        }
        (v[0] > 0.0).then_some(v)
    }
}

pub fn read(e: &[u8]) -> Option<Shot> {
    let (t, main) = Tiff::new(e)?;
    let mut s = Shot {
        make: t.text(main, 0x010F).unwrap_or_default(),
        model: t.text(main, 0x0110).unwrap_or_default(),
        ..Default::default()
    };
    let Some(sub) = t.find(main, 0x8769).and_then(|f| t.num(f.2, 4)) else { return Some(s) };
    let sub = sub as usize;
    let v = |tag| t.value(sub, tag, 0).unwrap_or(0.0);
    (s.iso, s.shutter, s.aperture, s.focal) = (v(0x8827), v(0x829A), v(0x829D), v(0x920A));
    s.lens = t.text(sub, 0xA434).unwrap_or_default();
    s.lens_spec = t
        .spec(sub, 0xA432)
        .or_else(|| {
            // Eski Nikon'lar lensi yalnızca kendi bölümüne yazar.
            let (_, n, at) = t.find(sub, 0x927C)?;
            let note = e.get(at..at.checked_add(n)?)?;
            let (t, ifd) = Tiff::new(note.strip_prefix(b"Nikon\0")?.get(4..)?)?;
            t.spec(ifd, 0x84)
        })
        .unwrap_or_default();
    Some(s)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_back_what_it_writes() {
        let mut s = crate::decode::blank(4, 4);
        (s.make, s.model, s.lens) = ("Nikon".into(), "D90".into(), "18-105mm f/3.5-5.6".into());
        (s.iso, s.shutter, s.aperture, s.focal) = (400.0, 0.004, 5.6, 35.0);
        let r = read(&build(&s)).unwrap();
        assert_eq!((&r.make[..], &r.model[..], &r.lens[..]), ("Nikon", "D90", "18-105mm f/3.5-5.6"));
        assert_eq!([r.iso, r.shutter, r.aperture, r.focal], [400.0, 0.004, 5.6, 35.0]);
        assert_eq!(r.lens_spec, [0.0; 4]);
    }

    #[test]
    fn finds_lens_in_nikon_section() {
        // Büyük uçlu; Exif bölümü yalnızca üretici notu içeriyor.
        let entry = |tag: u16, kind: u16, n: u32, v: u32| {
            [&tag.to_be_bytes()[..], &kind.to_be_bytes(), &n.to_be_bytes(), &v.to_be_bytes()].concat()
        };
        let ifd = |e: Vec<u8>| [&[0, 1][..], &e, &[0; 4]].concat();
        let mut note = b"Nikon\0\x02\x10\0\0MM\0*\0\0\0\x08".to_vec();
        note.extend(ifd(entry(0x84, 5, 4, 26)));
        for v in [180u32, 1050, 35, 56] {
            note.extend(v.to_be_bytes());
            note.extend(10u32.to_be_bytes());
        }
        let mut e = b"MM\0*\0\0\0\x08".to_vec();
        e.extend(ifd(entry(0x8769, 4, 1, 26)));
        e.extend(ifd(entry(0x927C, 7, note.len() as u32, 44)));
        e.extend(&note);
        assert_eq!(read(&e).unwrap().lens_spec, [18.0, 105.0, 3.5, 5.6]);
        // Yarım veya bozuk veri çökertmez.
        for i in 0..e.len() {
            read(&e[..i]);
            let mut b = e.clone();
            b[i] = 0xFF;
            read(&b);
        }
    }
}

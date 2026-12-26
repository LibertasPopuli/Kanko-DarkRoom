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

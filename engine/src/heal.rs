//! Leke silme: bölgeyi fotoğrafın başka bir yerindeki dokuyla kapatır.
//!
//! Doku olduğu gibi alınır, parlaklığı ve rengi ise bölgenin sınırında ölçülen
//! farkın içeriye doğru yumuşakça yayılmasıyla ("membrane") yerine uydurulur.
//! Konumlar ham fotoğrafa göredir (lens düzeltmesinden önce), böylece sensör
//! tozu gibi lekeler sonradan değişen ayarlarda da kapalı kalır.
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Spot {
    /// x0, y0, x1, y1, … (0..1); tek nokta dairedir.
    pub points: Vec<f64>,
    /// Uzun kenara göre.
    pub radius: f64,
    /// Dokunun alındığı yerin uzaklığı (0..1); yoksa en uygunu bulunur.
    pub source: Option<[f64; 2]>,
}

/// Fotoğrafın bir düzeyi (tam boy ya da yarı yarıya küçültülmüşü).
#[derive(Clone, Copy)]
pub struct Plane<'a> {
    pub width: usize,
    pub height: usize,
    pub data: &'a [u16],
}

const B: usize = 64;
type Block = Arc<Vec<u16>>;

/// Değişen bölgeler; fotoğrafın kendisi kopyalanmaz.
#[derive(Clone, Default)]
pub struct Overlay {
    blocks: HashMap<(usize, usize, usize), Block>,
}

impl Overlay {
    /// Satırın `x`ten başlayan `out.len() / 3` pikselini okur; hepsi fotoğrafın içinde olmalı.
    pub fn read(&self, plane: Plane, level: usize, x: usize, y: usize, out: &mut [u16]) {
        let o = (y * plane.width + x) * 3;
        out.copy_from_slice(&plane.data[o..o + out.len()]);
        if self.blocks.is_empty() {
            return;
        }
        let end = x + out.len() / 3;
        for bx in x / B..=(end - 1) / B {
            if let Some(b) = self.blocks.get(&(level, bx, y / B)) {
                let (a, z) = (x.max(bx * B), end.min((bx + 1) * B));
                let from = (y % B * B + a - bx * B) * 3;
                out[(a - x) * 3..(z - x) * 3].copy_from_slice(&b[from..from + (z - a) * 3]);
            }
        }
    }

    fn block(&mut self, plane: Plane, level: usize, bx: usize, by: usize) -> &mut Vec<u16> {
        let b = self.blocks.entry((level, bx, by)).or_insert_with(|| {
            let mut v = vec![0; B * B * 3];
            let w = B.min(plane.width - bx * B) * 3;
            for y in 0..B.min(plane.height - by * B) {
                let o = ((by * B + y) * plane.width + bx * B) * 3;
                v[y * B * 3..][..w].copy_from_slice(&plane.data[o..o + w]);
            }
            Arc::new(v)
        });
        Arc::make_mut(b)
    }

    fn write(&mut self, plane: Plane, x: usize, y: usize, row: &[Option<[u16; 3]>]) {
        let mut i = 0;
        while i < row.len() {
            let bx = (x + i) / B;
            let n = ((bx + 1) * B - x - i).min(row.len() - i);
            if row[i..i + n].iter().any(Option::is_some) {
                let b = self.block(plane, 0, bx, y / B);
                for (k, p) in row[i..i + n].iter().enumerate() {
                    if let Some(p) = p {
                        b[(y % B * B + x + i + k - bx * B) * 3..][..3].copy_from_slice(p);
                    }
                }
            }
            i += n;
        }
    }

    /// Küçültülmüş düzeyleri tam boydaki değişikliklere uydurur (lib.rs'teki halve ile aynı).
    fn shrink(&mut self, planes: &[Plane]) {
        for level in 1..planes.len() {
            let (from, to) = (planes[level - 1], planes[level]);
            let dirty: HashSet<(usize, usize)> =
                self.blocks.keys().filter(|k| k.0 == level - 1).map(|k| (k.1 / 2, k.2 / 2)).collect();
            let made: Vec<_> = dirty
                .into_par_iter()
                .map(|(bx, by)| {
                    let mut v = vec![0u16; B * B * 3];
                    let w = B.min(to.width - bx * B);
                    let x0 = bx * B * 2;
                    let mut rows = [vec![0u16; w * 6], vec![0u16; w * 6]];
                    for y in 0..B.min(to.height - by * B) {
                        for (j, r) in rows.iter_mut().enumerate() {
                            let sy = ((by * B + y) * 2 + j).min(from.height - 1);
                            let n = (from.width - x0).min(w * 2);
                            self.read(from, level - 1, x0, sy, &mut r[..n * 3]);
                            if n < w * 2 {
                                r.copy_within((n - 1) * 3..n * 3, n * 3);
                            }
                        }
                        for x in 0..w {
                            for c in 0..3 {
                                let s: u32 = rows.iter().map(|r| r[x * 6 + c] as u32 + r[x * 6 + 3 + c] as u32).sum();
                                v[(y * B + x) * 3 + c] = ((s + 2) / 4) as u16;
                            }
                        }
                    }
                    ((level, bx, by), Arc::new(v))
                })
                .collect();
            self.blocks.extend(made);
        }
    }
}

/// Son kullanılan lekelerin hesaplanmış hâli.
#[derive(Default)]
pub struct Heals {
    spots: Vec<Spot>,
    /// Her lekeden sonraki durum; sonuncusu değişince öncekiler yeniden hesaplanmaz.
    steps: Vec<Overlay>,
    /// Dokunun alındığı uzaklıklar.
    pub sources: Vec<[f64; 2]>,
    pub done: Arc<Overlay>,
    /// Sonuç her değiştiğinde artar.
    pub version: u64,
}

impl Heals {
    pub fn update(&mut self, planes: &[Plane], spots: &[Spot]) {
        if self.spots == spots {
            return;
        }
        let same = self.spots.iter().zip(spots).take_while(|(a, b)| a == b).count();
        self.steps.truncate(same);
        self.sources.truncate(same);
        for s in &spots[same..] {
            let mut o = self.steps.last().cloned().unwrap_or_default();
            self.sources.push(heal(planes, &mut o, s));
            self.steps.push(o);
        }
        self.spots = spots.to_vec();
        let mut done = self.steps.last().cloned().unwrap_or_default();
        done.shrink(planes);
        self.done = Arc::new(done);
        self.version += 1;
    }
}

/// Bölgenin orta çizgisi, piksel.
struct Trail(Vec<[f32; 2]>);

impl Trail {
    fn new(s: &Spot, w: f64, h: f64) -> Option<Trail> {
        let p: Vec<[f32; 2]> = s
            .points
            .as_chunks::<2>()
            .0
            .iter()
            .filter(|p| p.iter().all(|v| v.is_finite()))
            .map(|p| [(p[0].clamp(-1.0, 2.0) * w) as f32, (p[1].clamp(-1.0, 2.0) * h) as f32])
            .collect();
        (!p.is_empty()).then_some(Trail(p))
    }

    fn distance(&self, x: f32, y: f32) -> f32 {
        let one = |a: [f32; 2], b: [f32; 2]| {
            let (dx, dy, px, py) = (b[0] - a[0], b[1] - a[1], x - a[0], y - a[1]);
            let t = ((px * dx + py * dy) / (dx * dx + dy * dy).max(1e-6)).clamp(0.0, 1.0);
            (px - t * dx).powi(2) + (py - t * dy).powi(2)
        };
        match &self.0[..] {
            [a] => one(*a, *a),
            p => p.windows(2).map(|s| one(s[0], s[1])).fold(f32::MAX, f32::min),
        }
        .sqrt()
    }

    /// x0, y0, x1, y1
    fn bounds(&self, pad: f32) -> [f32; 4] {
        self.0.iter().fold([f32::MAX, f32::MAX, f32::MIN, f32::MIN], |b, p| {
            [b[0].min(p[0] - pad), b[1].min(p[1] - pad), b[2].max(p[0] + pad), b[3].max(p[1] + pad)]
        })
    }
}

fn root(v: u16) -> f32 {
    (v as f32 / 65535.0).sqrt()
}

/// Lekeyi kapatır, dokunun alındığı uzaklığı döndürür.
fn heal(planes: &[Plane], over: &mut Overlay, spot: &Spot) -> [f64; 2] {
    let p = planes[0];
    let size = [p.width as f64, p.height as f64];
    let r = (spot.radius.clamp(0.0, 0.25) * size[0].max(size[1])).max(1.5) as f32;
    let Some(trail) = Trail::new(spot, size[0], size[1]) else { return [0.0; 2] };
    let shift: [i64; 2] = match spot.source.filter(|s| s.iter().all(|v| v.is_finite())) {
        Some(s) => std::array::from_fn(|i| (s[i].clamp(-1.0, 1.0) * size[i]).round() as i64),
        None => search(planes, spot, r),
    };
    let result = std::array::from_fn(|i| shift[i] as f64 / size[i]);
    if shift == [0, 0] {
        return result;
    }

    // Işık farkı kaba ızgarada çözülür: leke çevresinde iki sıra göz bilinir.
    let cell = ((r / 8.0) as i64).max(1);
    let b = trail.bounds(r + 2.5 * cell as f32);
    let (x0, y0) = (b[0].floor() as i64, b[1].floor() as i64);
    let cw = ((b[2].ceil() as i64 - x0) / cell + 1) as usize;
    let ch = ((b[3].ceil() as i64 - y0) / cell + 1) as usize;
    let inside = |x: i64, y: i64| x >= 0 && y >= 0 && x < p.width as i64 && y < p.height as i64;
    // Bölgenin [ax, ax+w) satırı, karekök ölçeğinde; dışarıda kalan kenar pikseliyle dolar.
    let fetch = |over: &Overlay, ax: i64, y: i64, w: usize| -> Vec<[f32; 3]> {
        let y = y.clamp(0, p.height as i64 - 1) as usize;
        let a = ax.clamp(0, p.width as i64 - 1);
        let z = (ax + w as i64 - 1).clamp(0, p.width as i64 - 1);
        let mut raw = vec![0u16; (z - a + 1) as usize * 3];
        over.read(p, 0, a as usize, y, &mut raw);
        (0..w as i64)
            .map(|i| {
                let o = ((ax + i).clamp(a, z) - a) as usize * 3;
                std::array::from_fn(|c| root(raw[o + c]))
            })
            .collect()
    };
    let w = cw * cell as usize;
    let base = &*over;
    // Göz başına ortalama fark ve bilinip bilinmediği.
    let mut diff: Vec<([f32; 3], bool)> = (0..ch)
        .into_par_iter()
        .flat_map_iter(|j| {
            let mut sum = vec![([0f32; 3], 0u32); cw];
            for k in 0..cell {
                let y = y0 + j as i64 * cell + k;
                let (d, s) = (fetch(base, x0, y, w), fetch(base, x0 + shift[0], y + shift[1], w));
                for i in 0..w {
                    let x = x0 + i as i64;
                    if inside(x, y) && inside(x + shift[0], y + shift[1]) {
                        let c = &mut sum[i / cell as usize];
                        c.1 += 1;
                        for n in 0..3 {
                            c.0[n] += d[i][n] - s[i][n];
                        }
                    }
                }
            }
            let trail = &trail;
            sum.into_iter().enumerate().map(move |(i, (v, n))| {
                let half = cell as f32 / 2.0;
                let (cx, cy) = ((x0 + i as i64 * cell) as f32 + half, (y0 + j as i64 * cell) as f32 + half);
                let known = n * 2 > (cell * cell) as u32 && trail.distance(cx, cy) > r + half * 1.42;
                (v.map(|v| v / n.max(1) as f32), known)
            })
        })
        .collect();
    spread(&mut diff, cw, ch);

    let soft = (r * 0.25).max(1.0);
    let rows: Vec<(i64, Vec<Option<[u16; 3]>>)> = (0..ch as i64 * cell)
        .into_par_iter()
        .filter(|k| (0..p.height as i64).contains(&(y0 + k)))
        .map(|k| {
            let y = y0 + k;
            let (d, s) = (fetch(base, x0, y, w), fetch(base, x0 + shift[0], y + shift[1], w));
            let gy = ((k as f32 + 0.5) / cell as f32 - 0.5).clamp(0.0, ch as f32 - 1.0);
            let j = (gy as usize).min(ch.saturating_sub(2));
            let row = (0..w)
                .map(|i| {
                    let x = x0 + i as i64;
                    let a = ((r - trail.distance(x as f32 + 0.5, y as f32 + 0.5)) / soft).clamp(0.0, 1.0);
                    if a == 0.0 || !inside(x, y) {
                        return None;
                    }
                    let a = a * a * (3.0 - 2.0 * a);
                    let gx = ((i as f32 + 0.5) / cell as f32 - 0.5).clamp(0.0, cw as f32 - 1.0);
                    let q = (gx as usize).min(cw.saturating_sub(2));
                    let (fx, fy) = (gx - q as f32, gy - j as f32);
                    let at = |i: usize, j: usize| diff[j * cw + i].0;
                    let (m, n, o, t) = (at(q, j), at(q + 1, j), at(q, j + 1), at(q + 1, j + 1));
                    Some(std::array::from_fn(|c| {
                        let top = m[c] + (n[c] - m[c]) * fx;
                        let low = o[c] + (t[c] - o[c]) * fx;
                        let new = (s[i][c] + top + (low - top) * fy).clamp(0.0, 1.0);
                        let v = d[i][c] + (new - d[i][c]) * a;
                        (v * v * 65535.0).round() as u16
                    }))
                })
                .collect();
            (y, row)
        })
        .collect();
    // Fotoğrafın solundan taşan kısım zaten boştur.
    let skip = (-x0).max(0) as usize;
    for (y, row) in rows {
        if skip < row.len() {
            let n = row.len().min((p.width as i64 - x0).max(0) as usize);
            over.write(p, (x0 + skip as i64) as usize, y as usize, &row[skip..n.max(skip)]);
        }
    }
    result
}

/// Bilinen gözlerdeki farkı bilinmeyenlere yayar (Laplace denklemi).
fn spread(v: &mut [([f32; 3], bool)], w: usize, h: usize) {
    // Bilinenleri birbirleriyle yumuşat: tek tek gürültülü pikseller iz bırakmasın.
    let old = v.to_vec();
    let mut mean = [0f32; 3];
    let mut count = 0f32;
    for i in 0..v.len() {
        if !old[i].1 {
            continue;
        }
        let (x, y) = (i % w, i / w);
        let (mut sum, mut n) = ([0f32; 3], 0f32);
        for yy in y.saturating_sub(1)..=(y + 1).min(h - 1) {
            for xx in x.saturating_sub(1)..=(x + 1).min(w - 1) {
                let q = &old[yy * w + xx];
                if q.1 {
                    n += 1.0;
                    (0..3).for_each(|c| sum[c] += q.0[c]);
                }
            }
        }
        v[i].0 = sum.map(|s| s / n);
        (0..3).for_each(|c| mean[c] += v[i].0[c]);
        count += 1.0;
    }
    let mean = mean.map(|m| m / count.max(1.0));
    let todo: Vec<usize> = (0..v.len()).filter(|i| !v[*i].1).collect();
    todo.iter().for_each(|i| v[*i].0 = mean);
    for _ in 0..200 {
        let mut moved = 0f32;
        for &i in &todo {
            let (x, y) = (i % w, i / w);
            let mut sum = [0f32; 3];
            let mut n = 0f32;
            let mut add = |j: usize| {
                n += 1.0;
                (0..3).for_each(|c| sum[c] += v[j].0[c]);
            };
            if x > 0 { add(i - 1) }
            if x + 1 < w { add(i + 1) }
            if y > 0 { add(i - w) }
            if y + 1 < h { add(i + w) }
            for c in 0..3 {
                let d = (sum[c] / n.max(1.0) - v[i].0[c]) * 1.7;
                v[i].0[c] += d;
                moved = moved.max(d.abs());
            }
        }
        if moved < 1e-5 {
            break;
        }
    }
}

/// Çevresi lekenin çevresine en çok benzeyen, içi de lekesiz yeri arar.
/// Leke 8 pikselden küçük kalacak kadar küçültülmüş düzeyde çalışır.
fn search(planes: &[Plane], spot: &Spot, r: f32) -> [i64; 2] {
    let level = ((r / 8.0).max(1.0).log2().ceil() as usize).min(planes.len() - 1);
    let p = planes[level];
    let f = (1u32 << level) as f32;
    let r = r / f;
    let full = planes[0];
    let Some(trail) = Trail::new(spot, full.width as f64 / f as f64, full.height as f64 / f as f64) else {
        return [0, 0];
    };
    let (w, h) = (p.width as i32, p.height as i32);
    let wide = r * 1.6 + 2.5;
    let b = trail.bounds(wide).map(|v| v as i32);
    let (mut ring, mut core) = (Vec::new(), Vec::new());
    let mut mask = HashSet::new();
    for y in b[1].max(0)..=b[3].min(h - 1) {
        for x in b[0].max(0)..=b[2].min(w - 1) {
            let d = trail.distance(x as f32 + 0.5, y as f32 + 0.5);
            if d < r + 1.0 {
                mask.insert((x, y));
                core.push((x, y));
            } else if d < wide {
                ring.push((x, y));
            }
        }
    }
    let thin = |v: Vec<(i32, i32)>| -> Vec<(i32, i32)> {
        // Asal adım: örnekler aynı sütunlara dizilmesin.
        let step = [1, 3, 7, 13, 31, 61, 127, 251].into_iter().find(|s| v.len() / s <= 400).unwrap_or(509);
        v.into_iter().step_by(step).collect()
    };
    let (ring, core) = (thin(ring), thin(core));
    if ring.is_empty() || core.is_empty() {
        return [0, 0];
    }
    let at = |x: i32, y: i32| -> [f32; 3] {
        let o = (y * w + x) as usize * 3;
        std::array::from_fn(|c| root(p.data[o + c]))
    };
    let around: Vec<[f32; 3]> = ring.iter().map(|q| at(q.0, q.1)).collect();
    let spreadof = |v: &mut dyn Iterator<Item = [f32; 3]>| {
        let (mut s, mut q, mut n) = ([0f32; 3], [0f32; 3], 0f32);
        for p in v {
            n += 1.0;
            (0..3).for_each(|c| { s[c] += p[c]; q[c] += p[c] * p[c] });
        }
        let mean = s.map(|v| v / n);
        let var: f32 = (0..3).map(|c| (q[c] / n - mean[c] * mean[c]).max(0.0)).sum();
        (mean, var)
    };
    let (_, here) = spreadof(&mut around.iter().copied());
    let score = |dx: i32, dy: i32| -> f32 {
        let free = |q: &(i32, i32)| {
            let (x, y) = (q.0 + dx, q.1 + dy);
            x >= 0 && y >= 0 && x < w && y < h && !mask.contains(&(x, y))
        };
        // Halkanın bir kısmı lekenin kendisine denk gelebilir, içi gelmemeli.
        if !core.iter().all(free) {
            return f32::MAX;
        }
        let there: Vec<Option<[f32; 3]>> = ring.iter().map(|q| free(q).then(|| at(q.0 + dx, q.1 + dy))).collect();
        let seen = there.iter().flatten().count();
        if seen * 4 < ring.len() * 3 {
            return f32::MAX;
        }
        let pairs = || around.iter().zip(&there).filter_map(|(a, b)| b.map(|b| std::array::from_fn(|c| a[c] - b[c])));
        let (shift, rough) = spreadof(&mut pairs());
        let (edge, _) = spreadof(&mut there.iter().flatten().copied());
        let (mid, busy) = spreadof(&mut core.iter().map(|q| at(q.0 + dx, q.1 + dy)));
        let sq = |a: [f32; 3]| a.iter().map(|v| v * v).sum::<f32>();
        // Alınacak yerin içi kendi çevresinden farklıysa orada da bir şey vardır.
        let odd = sq(std::array::from_fn(|c| mid[c] - edge[c])) + (busy - here).max(0.0) + 0.3 * (here - busy).max(0.0);
        let far = ((dx * dx + dy * dy) as f32).sqrt() / (r * 8.0 + 6.0);
        (rough + 0.25 * sq(shift) + 2.0 * odd + 1e-6) * (1.0 + 0.3 * far)
    };
    let mut reach = (r * 8.0 + 6.0) as i32;
    loop {
        // Geniş aramada seyrek bak; sonra en iyinin çevresini tara.
        let step = (reach / 60).max(1);
        let n = reach / step;
        let best = (-n..=n)
            .into_par_iter()
            .flat_map_iter(|j| (-n..=n).map(move |i| (i * step, j * step)))
            .map(|(x, y)| (score(x, y), x, y))
            .min_by(|a, b| a.0.total_cmp(&b.0).then((a.1, a.2).cmp(&(b.1, b.2))))
            .unwrap();
        if best.0 < f32::MAX {
            let (_, x, y) = (-step..=step)
                .flat_map(|j| (-step..=step).map(move |i| (i, j)))
                .map(|(i, j)| (score(best.1 + i, best.2 + j), best.1 + i, best.2 + j))
                .min_by(|a, b| a.0.total_cmp(&b.0))
                .unwrap();
            return [x as i64 * f as i64, y as i64 * f as i64];
        }
        if reach >= w.max(h) {
            return [0, 0];
        }
        reach = (reach * 3).min(w.max(h));
    }
}

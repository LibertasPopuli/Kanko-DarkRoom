// Negatif "banyo" shader'ı. Girdi: detail.wgsl çıktısı, karekök ölçeğinde kamera RGB'si.
struct Mask {
    shape: vec4f,  // tür (0 fırça, 1 doğrusal, 2 dairesel), ters mi, yumuşaklık, parlaklık aralığı var mı
    geo: vec4f,    // doğrusal: a, b; dairesel: merkez, yarıçap
    more: vec4f,   // dairesel: cos, sin; parlaklık aralığı: alt, üst
    tone: vec4f,   // pozlama, kontrast, açık bölgeler, gölgeler
    look: vec4f,   // doygunluk, berraklık, pus, fırça katmanı (-1 yok)
    gain: vec4f,   // beyaz dengesi çarpanları (kamera uzayı)
}
struct Params {
    m0: vec4f, m1: vec4f, m2: vec4f,
    tone: vec4f,   // contrast, highlights, shadows, base_curve
    range: vec4f,  // siyah, beyaz, saturation, vibrance
    flags: vec4f,  // hsl, eğri, renk tonlama, yerel ışık haritası
    mx: vec4f, my: vec4f, // çıktı pikseli -> doku pikseli; mx.w: kübik örnekleme
    bounds: vec4f,
    guide: vec4f,  // doku pikseli -> harita pikseli: ölçek, kayma
    view: vec4f,   // hedef pikseli -> çıktı pikseli: ölçek, kayma
    size: vec4f,   // çıktı boyutu, tane boyu (çıktı pikseli), tane miktarı
    local: vec4f,  // clarity, dehaze, vinyet miktarı, vinyet orta noktası
    luma: vec4f,   // haritanın parlaklık katsayıları (kamera uzayı); w: vinyet yumuşaklığı
    haze: vec4f,
    grade: array<vec4f, 4>, // gölge, orta, ışık, genel: OKLab a, b, parlaklık
    blend: vec4f,  // geçiş genişliği, denge
    place: vec4f,  // doku pikseli -> maske konumu (uzun kenar = 1): ölçek, kayma x, y; maske sayısı
    show: vec4f,   // gösterilen maske (-1 yok), fırça katmanının uzun kenarı
    center: vec4f, // lens.rs'teki Warp; merkez, yarım köşegen (doku pikseli), ölçek
    tilt: vec4f,   // perspektif x, y; konum değişiyor mu, renk saçağı var mı
    bend: vec4f,
    red: vec4f,
    blue: vec4f,
    shade: vec4f,
    masks: array<Mask, 8>,
    hsl: array<vec4f, 8>,
    curve: array<vec4f, 256>,
}
@group(0) @binding(0) var src: texture_2d<f32>;
@group(0) @binding(1) var<uniform> p: Params;
@group(0) @binding(2) var guide: texture_2d<f32>;
@group(0) @binding(3) var brush: texture_2d_array<f32>;

const LUMA = vec3f(0.2627, 0.6780, 0.0593); // Rec.2020
const GREY = 0.18;

@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    // Tüm hedefi kaplayan tek üçgen.
    return vec4f(f32(i32(i & 1u) * 4 - 1), f32(i32(i >> 1u) * 4 - 1), 0.0, 1.0);
}

// Orta griyi sabit tutan film benzeri eğri; WHITE değerini 1'e eşler.
fn base_curve(x: vec3f) -> vec3f {
    let c = 1.6;
    let white = 4.0;
    let wc = pow(white, c);
    let gc = pow(GREY, c);
    // f(x) = x^c (wc + k) / (wc (x^c + k)), f(GREY) = GREY koşulundan k:
    let k = gc * wc * (1.0 - GREY) / (GREY * wc - gc);
    let xc = pow(max(x, vec3f(0.0)), vec3f(c));
    return xc * (wc + k) / (wc * (xc + k));
}

fn srgb_encode(v: vec3f) -> vec3f {
    let lo = v * 12.92;
    let hi = 1.055 * pow(max(v, vec3f(0.0031308)), vec3f(1.0 / 2.4)) - 0.055;
    return select(hi, lo, v <= vec3f(0.0031308));
}

fn texel(p: vec2i) -> vec3f {
    let q = clamp(p, vec2i(0), vec2i(textureDimensions(src)) - 1);
    let v = textureLoad(src, q, 0).rgb;
    return v * v;
}

// guide.rs'teki katsayılar; harita küçük olduğundan elle ara değerlenir.
fn guide_at(s: vec2f) -> vec4f {
    let g = s * p.guide.xy + p.guide.zw - 0.5;
    let hi = vec2i(textureDimensions(guide)) - 1;
    let b = floor(g);
    let f = g - b;
    let i = vec2i(b);
    let z = vec2i(0);
    return mix(
        mix(textureLoad(guide, clamp(i, z, hi), 0), textureLoad(guide, clamp(i + vec2i(1, 0), z, hi), 0), f.x),
        mix(textureLoad(guide, clamp(i + vec2i(0, 1), z, hi), 0), textureLoad(guide, clamp(i + vec2i(1, 1), z, hi), 0), f.x),
        f.y,
    );
}

fn bilinear(s: vec2f) -> vec3f {
    let b = floor(s - 0.5);
    let f = s - 0.5 - b;
    let i = vec2i(b);
    return mix(
        mix(texel(i), texel(i + vec2i(1, 0)), f.x),
        mix(texel(i + vec2i(0, 1)), texel(i + vec2i(1, 1)), f.x),
        f.y,
    );
}

fn catmull(t: f32) -> vec4f {
    let t2 = t * t;
    let t3 = t2 * t;
    return 0.5 * vec4f(-t3 + 2.0 * t2 - t, 3.0 * t3 - 5.0 * t2 + 2.0, -3.0 * t3 + 4.0 * t2 + t, t3 - t2);
}

fn bicubic(s: vec2f) -> vec3f {
    let b = floor(s - 0.5);
    let f = s - 0.5 - b;
    let i = vec2i(b);
    let wx = catmull(f.x);
    let wy = catmull(f.y);
    var sum = vec3f(0.0);
    for (var y = 0; y < 4; y++) {
        for (var x = 0; x < 4; x++) {
            sum += texel(i + vec2i(x - 1, y - 1)) * wx[x] * wy[y];
        }
    }
    return clamp(sum, vec3f(0.0), vec3f(1.0));
}

fn brush_at(q: vec2f, layer: i32) -> vec2f {
    let g = q * p.show.y - 0.5;
    let hi = vec2i(textureDimensions(brush)) - 1;
    let b = floor(g);
    let f = g - b;
    let i = vec2i(b);
    let z = vec2i(0);
    return mix(
        mix(textureLoad(brush, clamp(i, z, hi), layer, 0).rg, textureLoad(brush, clamp(i + vec2i(1, 0), z, hi), layer, 0).rg, f.x),
        mix(textureLoad(brush, clamp(i + vec2i(0, 1), z, hi), layer, 0).rg, textureLoad(brush, clamp(i + vec2i(1, 1), z, hi), layer, 0).rg, f.x),
        f.y,
    );
}

// Maskenin q noktasındaki etkisi, 0..1. light: pikselin algısal parlaklığı.
fn mask_at(n: i32, q: vec2f, light: f32) -> f32 {
    let k = p.masks[n];
    var m = 0.0;
    if (k.shape.x == 1.0) {
        let d = k.geo.zw - k.geo.xy;
        m = 1.0 - smoothstep(0.0, 1.0, dot(q - k.geo.xy, d) / max(dot(d, d), 1e-9));
    } else if (k.shape.x == 2.0) {
        let d = q - k.geo.xy;
        let e = vec2f(d.x * k.more.x + d.y * k.more.y, d.y * k.more.x - d.x * k.more.y) / k.geo.zw;
        m = 1.0 - smoothstep(1.0 - k.shape.z, 1.0, length(e));
    }
    let layer = i32(k.look.w);
    if (layer >= 0) {
        let b = brush_at(q, layer);
        m = m * b.x + b.y;
    }
    if (k.shape.y > 0.5) { m = 1.0 - m; }
    if (k.shape.w > 0.5) {
        m *= smoothstep(k.more.z - 0.08, k.more.z, light + 1e-4) * (1.0 - smoothstep(k.more.w, k.more.w + 0.08, light - 1e-4));
    }
    return clamp(m, 0.0, 1.0);
}

// OKLab: renk tonu, doygunluk ve parlaklığı algıya uygun ayırır.
fn cbrt3(v: vec3f) -> vec3f { return sign(v) * pow(abs(v), vec3f(1.0 / 3.0)); }

fn to_oklab(c: vec3f) -> vec3f {
    let lms = cbrt3(vec3f(
        dot(vec3f(0.4122214708, 0.5363325363, 0.0514459929), c),
        dot(vec3f(0.2119034982, 0.6806995451, 0.1073969566), c),
        dot(vec3f(0.0883024619, 0.2817188376, 0.6299787005), c),
    ));
    return vec3f(
        dot(vec3f(0.2104542553, 0.7936177850, -0.0040720468), lms),
        dot(vec3f(1.9779984951, -2.4285922050, 0.4505937099), lms),
        dot(vec3f(0.0259040371, 0.7827717662, -0.8086757660), lms),
    );
}

fn from_oklab(v: vec3f) -> vec3f {
    let q = vec3f(
        dot(vec3f(1.0, 0.3963377774, 0.2158037573), v),
        dot(vec3f(1.0, -0.1055613458, -0.0638541728), v),
        dot(vec3f(1.0, -0.0894841775, -1.2914855480), v),
    );
    let lms = q * q * q;
    return vec3f(
        dot(vec3f(4.0767416621, -3.3077115913, 0.2309699292), lms),
        dot(vec3f(-1.2684380046, 2.6097574011, -0.3413193965), lms),
        dot(vec3f(-0.0041960863, -0.7034186147, 1.7076147010), lms),
    );
}

const TAU = 6.283185307;

fn apply_hsl(rgb: vec3f) -> vec3f {
    // Renklerin OKLab ton açıları (derece); son değer kırmızının bir tur sonrası.
    var center = array<f32, 9>(29.0, 55.0, 105.0, 142.0, 195.0, 260.0, 300.0, 340.0, 389.0);
    let lab = to_oklab(rgb);
    let chroma = length(lab.yz);
    if (chroma < 1e-5) { return rgb; }
    let h = atan2(lab.z, lab.y);
    var deg = h * 360.0 / TAU;
    if (deg < center[0]) { deg += 360.0; }
    // Komşu iki renk arasında yumuşak geçiş; ağırlıkların toplamı hep 1.
    var adj = vec3f(0.0);
    for (var i = 0; i < 8; i++) {
        if (deg >= center[i] && deg < center[i + 1]) {
            let t = smoothstep(center[i], center[i + 1], deg);
            adj = mix(p.hsl[i].xyz, p.hsl[(i + 1) % 8].xyz, t);
        }
    }
    // Griye yakın pikseller etkilenmez; yoksa gürültü renk lekelerine dönüşür.
    adj *= smoothstep(0.01, 0.06, chroma);
    let h2 = h + adj.x * 30.0 * TAU / 360.0;
    let c2 = chroma * (1.0 + adj.y);
    let l2 = lab.x * (1.0 + 0.35 * adj.z);
    return from_oklab(vec3f(l2, c2 * cos(h2), c2 * sin(h2)));
}

// Gölge, orta ton ve ışıklara ayrı renk.
fn apply_grade(rgb: vec3f) -> vec3f {
    var lab = to_oklab(max(rgb, vec3f(0.0)));
    let mid = 0.5 - 0.25 * p.blend.y;
    let wide = 0.08 + 0.42 * p.blend.x;
    let t = clamp(lab.x, 0.0, 1.0);
    let sh = 1.0 - smoothstep(mid - 0.2 - wide * 0.5, mid - 0.2 + wide, t);
    let hi = smoothstep(mid + 0.2 - wide, mid + 0.2 + wide * 0.5, t);
    let md = (1.0 - sh) * (1.0 - hi);
    let g = p.grade[0] * sh + p.grade[1] * md + p.grade[2] * hi + p.grade[3];
    // Tam siyah ve tam beyaz uçlarda renk azalır.
    let tint = g.xy * mix(0.35, 1.0, smoothstep(0.0, 0.25, t)) * (1.0 - 0.6 * smoothstep(0.9, 1.0, t));
    let l = clamp(lab.x + g.z * 0.2 * (0.3 + 0.7 * t), 0.0, 1.0);
    return from_oklab(vec3f(l, lab.yz + tint));
}

fn hash(q: vec2i) -> f32 {
    var h = u32(q.x) * 0x9E3779B1u ^ u32(q.y) * 0x85EBCA77u;
    h = (h ^ (h >> 15u)) * 0x2C1B3C6Du;
    h = (h ^ (h >> 12u)) * 0x297A2D39u;
    return f32((h ^ (h >> 15u)) >> 8u) / 8388607.5 - 1.0;
}

fn value_noise(q: vec2f) -> f32 {
    let b = floor(q);
    let f = q - b;
    let u = f * f * (3.0 - 2.0 * f);
    let i = vec2i(b);
    return mix(
        mix(hash(i), hash(i + vec2i(1, 0)), u.x),
        mix(hash(i + vec2i(0, 1)), hash(i + vec2i(1, 1)), u.x),
        u.y,
    );
}

fn apply_curve(v: vec3f) -> vec3f {
    let f = clamp(v, vec3f(0.0), vec3f(1.0)) * 255.0;
    let i = min(vec3u(f), vec3u(254u));
    let t = f - vec3f(i);
    return vec3f(
        mix(p.curve[i.x].x, p.curve[i.x + 1u].x, t.x),
        mix(p.curve[i.y].y, p.curve[i.y + 1u].y, t.y),
        mix(p.curve[i.z].z, p.curve[i.z + 1u].z, t.z),
    );
}

fn sample(s: vec2f) -> vec3f {
    if (p.mx.w > 0.5) { return bicubic(s); }
    return bilinear(s);
}

// Düzeltilmiş konum -> kaynaktaki konum, merkeze göre (Warp::map).
fn warp(d: vec2f) -> vec2f {
    let q = d * p.center.w / max(1.0 + p.center.w * dot(p.tilt.xy, d), 0.05);
    let r = length(q);
    return q * (1.0 + r * (p.bend.x + r * (p.bend.y + r * (p.bend.z + r * p.bend.w))));
}

@fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    let o = vec3f(pos.xy, 1.0);
    let s = vec2f(dot(p.mx.xyz, o), dot(p.my.xyz, o));
    if (any(s < p.bounds.xy) || any(s > p.bounds.zw)) { return vec4f(0.0, 0.0, 0.0, 1.0); }
    var at = s; // kaynaktaki yeri; maskeler düzeltilmiş kareye (s) göredir
    var d = (s - p.center.xy) / p.center.z;
    if (p.tilt.z > 0.5) {
        d = warp(d);
        at = p.center.xy + d * p.center.z;
    }
    var cam = sample(at);
    let r = length(d);
    if (p.tilt.w > 0.5) {
        cam.r = sample(p.center.xy + d * (p.red.x + r * (p.red.y + r * p.red.z)) * p.center.z).r;
        cam.b = sample(p.center.xy + d * (p.blue.x + r * (p.blue.y + r * p.blue.z)) * p.center.z).b;
    }
    let r2 = r * r;
    let lift = p.shade.w * r2 - log2(max(1.0 + r2 * (p.shade.x + r2 * (p.shade.y + r2 * p.shade.z)), 0.1));
    let l0 = log2(max(dot(p.luma.xyz, cam), 1e-5));
    // Genel ayarların üzerine bu noktadaki maskelerinki eklenir.
    var tone = p.tone.xyz;
    var look = vec3f(p.range.z, p.local.x, p.local.y); // doygunluk, berraklık, pus
    var ev_mask = lift;
    var shown = 0.0;
    if (p.place.w > 0.0) {
        let q = s * p.place.x + p.place.yz;
        let light = pow(clamp(exp2(l0 + lift) * p.haze.w, 0.0, 1.0), 1.0 / 2.2);
        var wb = vec3f(1.0);
        for (var n = 0; n < i32(p.place.w); n++) {
            let m = mask_at(n, q, light);
            if (n == i32(p.show.x)) { shown = m; }
            ev_mask += p.masks[n].tone.x * m;
            tone += p.masks[n].tone.yzw * m;
            look += p.masks[n].look.xyz * m;
            wb *= mix(vec3f(1.0), p.masks[n].gain.xyz, m);
        }
        tone = clamp(tone, vec3f(-1.0), vec3f(1.0));
        look = clamp(look, vec3f(-1.0), vec3f(1.0));
        cam *= wb;
    }
    var over = 0.0; // pikselin çevresinden kaç EV parlak olduğu
    if (p.flags.w > 0.5) {
        let g = guide_at(at);
        over = l0 - (g.x * l0 + g.y);
        let ratio = cam / p.haze.rgb;
        // Pikselin kendisinden fazlası pus olamaz; yoksa koyu bölgeler siyaha ezilir.
        let veil = clamp(g.z * l0 + g.w, 0.0, 0.7 * min(ratio.r, min(ratio.g, ratio.b)));
        let k = look.z;
        if (k > 0.0) {
            let t = max(1.0 - k * veil, 0.15);
            cam = max((cam - p.haze.rgb) / t + p.haze.rgb, vec3f(0.0));
        } else if (k < 0.0) {
            cam = mix(cam, p.haze.rgb, -k * (0.15 + 0.5 * veil));
        }
    }
    var c = vec3f(dot(p.m0.xyz, cam), dot(p.m1.xyz, cam), dot(p.m2.xyz, cam)) * exp2(ev_mask);

    // Açık/koyu bölgeler: çevrenin parlaklığına bağlı pozlama. Komşu piksellerin
    // hepsi aynı oranda değiştiği için yerel kontrast ve detay korunur.
    let y = max(dot(c, LUMA), 1e-6);
    let ev = log2(y / GREY) - over;
    let hi = smoothstep(-1.0, 2.5, ev);
    let sh = 1.0 - smoothstep(-5.0, 0.5, ev);
    var gain = tone.y * 1.5 * hi + tone.z * 2.0 * sh;
    // Clarity: orta tonlarda yerel kontrast.
    let midtone = smoothstep(-7.0, -3.0, ev) * (1.0 - smoothstep(1.0, 3.0, ev));
    gain += look.y * 1.15 * midtone * over / (1.0 + 0.6 * abs(over));
    // Vinyet, kırpılmış karenin kenarlarına göre.
    let out = pos.xy * p.view.xy + p.view.zw;
    if (p.local.z != 0.0) {
        let q = (out / p.size.xy * 2.0 - 1.0) / 1.41421356;
        let start = p.local.w;
        let soft = 0.05 + p.luma.w;
        gain += p.local.z * 2.5 * smoothstep(start - soft, start + soft, length(q));
    }
    c *= exp2(gain);

    // Doygunluk; vibrance zaten doygun renklere daha az dokunur.
    let l = dot(c, LUMA);
    let mx = max(c.r, max(c.g, c.b));
    let mn = min(c.r, min(c.g, c.b));
    let sat = clamp((mx - mn) / max(mx, 1e-6), 0.0, 1.0);
    c = max(vec3f(l) + (c - l) * (1.0 + look.x) * (1.0 + p.range.w * (1.0 - sat)), vec3f(0.0));

    if (p.tone.w > 0.5) { c = base_curve(c); }

    // Algısal ölçekte uç noktalar ve kontrast. Ayarlar sıfırsa birebir geçiş.
    var v = pow(clamp(c, vec3f(0.0), vec3f(1.0)), vec3f(1.0 / 2.2));
    v = clamp((v - p.range.x) / (p.range.y - p.range.x), vec3f(0.0), vec3f(1.0));
    v = mix(v, v * v * (3.0 - 2.0 * v), tone.x * 0.8);
    if (p.flags.y > 0.5) { v = apply_curve(v); }
    if (p.size.w > 0.0) {
        // Uzaktan bakınca taneler birbirine karışır; küçültülmüş görünümde azalt.
        let n = value_noise(out / p.size.z) + 0.5 * value_noise(out / p.size.z * 2.3 + 71.0);
        let l = dot(v, LUMA);
        v += n * p.size.w * min(p.size.z / p.view.x, 1.0) * (0.3 + 0.7 * smoothstep(0.0, 0.3, l)) * (1.0 - 0.7 * smoothstep(0.6, 1.0, l));
    }
    c = pow(clamp(v, vec3f(0.0), vec3f(1.0)), vec3f(2.2));

    // Rec.2020 -> sRGB
    var rgb = vec3f(
        dot(vec3f(1.6604910, -0.5876411, -0.0728499), c),
        dot(vec3f(-0.1245505, 1.1328999, -0.0083494), c),
        dot(vec3f(-0.0181508, -0.1005789, 1.1187297), c),
    );
    if (p.flags.x > 0.5) { rgb = apply_hsl(rgb); }
    if (p.flags.z > 0.5) { rgb = apply_grade(rgb); }
    var o8 = srgb_encode(clamp(rgb, vec3f(0.0), vec3f(1.0)));
    o8 = mix(o8, vec3f(0.95, 0.15, 0.12), shown * 0.55);
    return vec4f(o8, 1.0);
}

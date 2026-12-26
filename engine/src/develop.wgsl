// Negatif "banyo" shader'ı. Girdi: kamera uzayında doğrusal RGB.
struct Params {
    m0: vec4f, m1: vec4f, m2: vec4f,
    tone: vec4f,   // contrast, highlights, shadows, base_curve
    range: vec4f,  // siyah, beyaz, saturation, vibrance
    flags: vec4f,  // hsl, eğri
    mx: vec4f, my: vec4f, // çıktı pikseli -> doku pikseli; mx.w: kübik örnekleme
    bounds: vec4f,
    hsl: array<vec4f, 8>,
    curve: array<vec4f, 256>,
}
@group(0) @binding(0) var src: texture_2d<u32>;
@group(0) @binding(1) var<uniform> p: Params;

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
    return vec3f(textureLoad(src, q, 0).rgb) / 65535.0;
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

@fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    let o = vec3f(pos.xy, 1.0);
    let s = vec2f(dot(p.mx.xyz, o), dot(p.my.xyz, o));
    if (any(s < p.bounds.xy) || any(s > p.bounds.zw)) { return vec4f(0.0, 0.0, 0.0, 1.0); }
    var cam: vec3f;
    if (p.mx.w > 0.5) { cam = bicubic(s); } else { cam = bilinear(s); }
    var c = vec3f(dot(p.m0.xyz, cam), dot(p.m1.xyz, cam), dot(p.m2.xyz, cam));

    // Açık/koyu bölgeler: parlaklığa bağlı pozlama. Eğimler ton sırası
    // hiçbir ayarda tersine dönmeyecek kadar küçük seçildi.
    let y = max(dot(c, LUMA), 1e-6);
    let ev = log2(y / GREY);
    let hi = smoothstep(-1.0, 2.5, ev);
    let sh = 1.0 - smoothstep(-5.0, 0.5, ev);
    c *= exp2(p.tone.y * 1.5 * hi + p.tone.z * 2.0 * sh);

    // Doygunluk; vibrance zaten doygun renklere daha az dokunur.
    let l = dot(c, LUMA);
    let mx = max(c.r, max(c.g, c.b));
    let mn = min(c.r, min(c.g, c.b));
    let sat = clamp((mx - mn) / max(mx, 1e-6), 0.0, 1.0);
    c = max(vec3f(l) + (c - l) * (1.0 + p.range.z) * (1.0 + p.range.w * (1.0 - sat)), vec3f(0.0));

    if (p.tone.w > 0.5) { c = base_curve(c); }

    // Algısal ölçekte uç noktalar ve kontrast. Ayarlar sıfırsa birebir geçiş.
    var v = pow(clamp(c, vec3f(0.0), vec3f(1.0)), vec3f(1.0 / 2.2));
    v = clamp((v - p.range.x) / (p.range.y - p.range.x), vec3f(0.0), vec3f(1.0));
    v = mix(v, v * v * (3.0 - 2.0 * v), p.tone.x * 0.8);
    if (p.flags.y > 0.5) { v = apply_curve(v); }
    c = pow(clamp(v, vec3f(0.0), vec3f(1.0)), vec3f(2.2));

    // Rec.2020 -> sRGB
    var rgb = vec3f(
        dot(vec3f(1.6604910, -0.5876411, -0.0728499), c),
        dot(vec3f(-0.1245505, 1.1328999, -0.0083494), c),
        dot(vec3f(-0.0181508, -0.1005789, 1.1187297), c),
    );
    if (p.flags.x > 0.5) { rgb = apply_hsl(rgb); }
    return vec4f(srgb_encode(clamp(rgb, vec3f(0.0), vec3f(1.0))), 1.0);
}

// Negatif "banyo" shader'ı. Girdi: kamera uzayında doğrusal RGB.
struct Params {
    m0: vec4f, m1: vec4f, m2: vec4f,
    tone: vec4f,   // contrast, highlights, shadows, base_curve
    range: vec4f,  // siyah, beyaz, saturation, vibrance
}
@group(0) @binding(0) var src: texture_2d<f32>;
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

@fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    let cam = textureLoad(src, vec2i(pos.xy), 0).rgb;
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
    c = pow(clamp(v, vec3f(0.0), vec3f(1.0)), vec3f(2.2));

    // Rec.2020 -> sRGB
    let rgb = vec3f(
        dot(vec3f(1.6604910, -0.5876411, -0.0728499), c),
        dot(vec3f(-0.1245505, 1.1328999, -0.0083494), c),
        dot(vec3f(-0.0181508, -0.1005789, 1.1187297), c),
    );
    return vec4f(srgb_encode(clamp(rgb, vec3f(0.0), vec3f(1.0))), 1.0);
}

// Kaynak pikselleri üzerindeki komşuluk işlemleri: gürültü azaltma, doku ve
// keskinleştirme. Çalışma biçimi karekök ölçeğinde (Y, R-B, G-(R+B)/2, w).
struct Step {
    a: vec4f, // adım (piksel); smooth: parlaklık, renk eşiği, renk için parlaklık eşiği
    b: vec4f, // finish: doku, keskinlik, yarıçap, maske
    c: vec4f, // finish: gürültü düzeyi
}
@group(0) @binding(0) var raw: texture_2d<u32>;
@group(0) @binding(1) var tex: texture_2d<f32>;
@group(0) @binding(2) var<uniform> s: Step;

@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    return vec4f(f32(i32(i & 1u) * 4 - 1), f32(i32(i >> 1u) * 4 - 1), 0.0, 1.0);
}

fn at(p: vec2i) -> vec4f {
    return textureLoad(tex, clamp(p, vec2i(0), vec2i(textureDimensions(tex)) - 1), 0);
}

@fragment fn prepare(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    let c = sqrt(vec3f(textureLoad(raw, vec2i(pos.xy), 0).rgb) / 65535.0);
    let y = (c.r + 2.0 * c.g + c.b) / 4.0;
    return vec4f(y, c.r - c.b, c.g - (c.r + c.b) / 2.0, y);
}

const KERNEL = vec3f(0.375, 0.25, 0.0625);

// Kenar gözeten "à trous" yumuşatma; her geçişte aralık iki katına çıkar.
@fragment fn denoise(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    let p = vec2i(pos.xy);
    let m = at(p);
    var y = vec2f(0.0);
    var c = vec3f(0.0);
    for (var j = -2; j <= 2; j++) {
        for (var i = -2; i <= 2; i++) {
            let v = at(p + vec2i(i, j) * i32(s.a.x));
            let k = KERNEL[abs(i)] * KERNEL[abs(j)];
            let d = v - m;
            let dy = d.x / s.a.y;
            let wy = k * exp(-dy * dy);
            y += vec2f(v.x, 1.0) * wy;
            let dc = d.yz / s.a.z;
            let de = d.x / s.a.w;
            let wc = k * exp(-dot(dc, dc) - de * de);
            c += vec3f(v.yz, 1.0) * wc;
        }
    }
    let o = y.x / y.y;
    return vec4f(o, c.xy / c.z, o);
}

// Yalnızca w'yi yumuşatır: dokunun altında kalan yüzey.
@fragment fn smooth_w(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    let p = vec2i(pos.xy);
    let m = at(p);
    var sum = vec2f(0.0);
    for (var j = -2; j <= 2; j++) {
        for (var i = -2; i <= 2; i++) {
            let v = at(p + vec2i(i, j) * i32(s.a.x)).w;
            let d = (v - m.w) / (0.02 + 0.25 * m.w);
            let k = KERNEL[abs(i)] * KERNEL[abs(j)] * exp(-d * d);
            sum += vec2f(v, 1.0) * k;
        }
    }
    return vec4f(m.xyz, sum.x / sum.y);
}

// Doku ve keskinlik ekler; çıktı karekök ölçeğinde kamera RGB'si.
@fragment fn finish(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    let p = vec2i(pos.xy);
    let m = at(p);
    var y = m.x;
    let noise = s.c.x;
    if (s.b.x != 0.0) {
        let d = m.x - m.w;
        y += d * s.b.x * smoothstep(0.0, 2.0 * noise, abs(d));
    }
    if (s.b.y > 0.0) {
        let r = i32(min(ceil(s.b.z * 2.0), 4.0));
        var sum = vec3f(0.0);
        for (var j = -r; j <= r; j++) {
            for (var i = -r; i <= r; i++) {
                let v = at(p + vec2i(i, j)).x;
                sum += vec3f(v, v * v, 1.0) * exp(-f32(i * i + j * j) / (2.0 * s.b.z * s.b.z));
            }
        }
        let mean = sum.x / sum.z;
        let dev = sqrt(max(sum.y / sum.z - mean * mean, 0.0));
        let d = m.x - mean;
        // Gürültü kadar küçük farkları büyütme; maske düz alanları tümden korur.
        let core = smoothstep(0.5 * noise, 3.0 * noise, dev);
        let mask = mix(1.0, smoothstep(0.02 * s.b.w, 0.06 * s.b.w + 1e-4, dev), step(1e-4, s.b.w));
        // Sert kenarlarda hale oluşmasın.
        let add = d * s.b.y * core * mask;
        let lim = 0.04 + 0.15 * m.x;
        y += add / (1.0 + abs(add) / lim);
    }
    let g = m.x + m.z / 2.0;
    let rb = m.x - m.z / 2.0;
    let rgb = max(vec3f(rb + m.y / 2.0, g, rb - m.y / 2.0), vec3f(0.0));
    let k = clamp(y / max(m.x, 1e-4), 0.4, 2.5);
    return vec4f(rgb * k, 1.0);
}

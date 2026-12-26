#!/usr/bin/env python3
"""Lensfun veritabanını (CC BY-SA 3.0) motorun okuduğu küçük JSON'a çevirir.

    git clone --depth 1 https://github.com/lensfun/lensfun
    python3 tools/lensfun.py lensfun/data/db data/lenses.json
"""
import glob
import json
import re
import sys
import xml.etree.ElementTree as ET

NUM = r"(\d+(?:\.\d+)?)"


def num(v):
    f = round(float(v), 7)
    return int(f) if f == int(f) else f


def names(e):
    m = [x.text.strip() for x in e.findall("model")]
    return list(dict.fromkeys(m))


def pair(text, pattern):
    m = re.search(pattern, text, re.I)
    return [num(m[1]), num(m[2] or m[1])] if m else None


def lens(e, mounts):
    model = names(e)
    text = model[0].replace("–", "-")
    d, k, v = [], [], {}
    for c in e.findall("calibration"):
        for x in c.findall("distortion"):
            g = lambda n: float(x.get(n, 0))
            # İlk değer c0 - 1: rd = r (c0 + c1 r + c2 r² + c3 r³ + c4 r⁴)
            t = {
                "ptlens": [-g("a") - g("b") - g("c"), g("c"), g("b"), g("a"), 0],
                "poly3": [-g("k1"), 0, g("k1"), 0, 0],
                "poly5": [0, 0, g("k1"), 0, g("k2")],
            }[x.get("model")]
            d.append([num(n) for n in [x.get("focal"), *t]])
        for x in c.findall("tca"):
            g = lambda n, z=0: float(x.get(n, z))
            t = (
                [g("kr", 1), 0, 0, g("kb", 1), 0, 0]
                if x.get("model") == "linear"
                else [g("vr", 1), g("cr"), g("br"), g("vb", 1), g("cb"), g("bb")]
            )
            k.append([num(n) for n in [x.get("focal"), *t]])
        for x in c.findall("vignetting"):
            # Netleme uzaklığı bilinmediğinden yalnızca en uzaktaki ölçüm.
            key = (num(x.get("focal")), num(x.get("aperture")))
            far = float(x.get("distance"))
            if key not in v or v[key][0] < far:
                v[key] = (far, [num(x.get(n, 0)) for n in ("k1", "k2", "k3")])
    if not (d or k or v):
        return None
    f = pair(text, NUM + r"(?:\s*-\s*" + NUM + r")?\s*mm")
    tag = e.find("focal")
    if tag is not None:
        f = [num(tag.get("min", tag.get("value"))), num(tag.get("max", tag.get("value")))]
    if not f:
        at = [r[0] for r in d + k] + [key[0] for key in v]
        f = [min(at), max(at)]
    aspect = e.findtext("aspect-ratio") or "1.5"
    a, _, b = aspect.partition(":")
    return {
        "maker": (e.findtext("maker") or "").strip(),
        "names": model,
        "mounts": [m.text.strip() for m in e.findall("mount")],
        "crop": num(e.findtext("cropfactor")),
        "aspect": num(float(a) / float(b or 1)),
        "focal": f,
        "aperture": pair(text, r"f\s*/?\s*" + NUM + r"(?:\s*-\s*" + NUM + ")?"),
        "distortion": sorted(d),
        "tca": sorted(k),
        "vignetting": [[*key, *t] for key, (_, t) in sorted(v.items())],
    }


out = {"mounts": {}, "cameras": [], "lenses": []}
for path in sorted(glob.glob(sys.argv[1] + "/*.xml")):
    root = ET.parse(path).getroot()
    for m in root.findall("mount"):
        out["mounts"][m.findtext("name").strip()] = [c.text.strip() for c in m.findall("compat")]
    for c in root.findall("camera"):
        out["cameras"].append([c.findtext("maker").strip(), names(c), c.findtext("mount").strip(), num(c.findtext("cropfactor"))])
    out["lenses"] += filter(None, (lens(x, out["mounts"]) for x in root.findall("lens")))
with open(sys.argv[2], "w", encoding="utf-8") as f:
    f.write('{"mounts":' + json.dumps(out["mounts"], ensure_ascii=False, separators=(",", ":")))
    for key in ("cameras", "lenses"):
        rows = ",\n".join(json.dumps(r, ensure_ascii=False, separators=(",", ":")) for r in out[key])
        f.write(f',"{key}":[\n{rows}\n]')
    f.write("}\n")
print(len(out["cameras"]), "kamera,", len(out["lenses"]), "lens")

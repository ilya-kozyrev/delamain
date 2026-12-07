#!/usr/bin/env python3
"""Pixel parity of Metal frames against WebGL references (METAL-PORT.md, sections 5.3 and 5.4).

For each PNG name present in both directories: PSNR, mean absolute error, p99 of the absolute error, the share of
pixels with max(|dR|,|dG|,|dB|) > 16 raw and with a +-1 px shift tolerance (the minimum over 9 shifts), a heatmap
|d| x 4, and a contact sheet (rows: views; columns: WebGL | Metal | heatmap). Thresholds are fixed by the spec and are
not options: static >= 38 dB, <= 0.5 %, MAE <= 0.30 and the largest 128 px tile MAE <= 2.5; painter and live >= 32 dB
and <= 1 %. The two MAE limits of static were added after the S2 review: PSNR and the share missed a 5 % tone shift,
a weaker glow or reflections and a missing dither (METAL-PORT.md, section 5.3). The painter test card adds limits on the
painter's contribution (chosen in S3, metal-s3-r-REPORT.md): |(Metal - Metal static) - (WebGL - WebGL static)|, where the
static frames are the same views without the painter (--base); the static city's own error cancels there, so a softer
falloff, a wrong blend or a 5 % alpha shows: contribution MAE <= 0.03 and its largest 128 px tile MAE <= 0.5. PSNR and
the share alone passed seven of seven painter mutations.

Usage: compare.py <ref dir> <metal dir> <out dir> [--kind static|painter|live|live-scene] [--sheet <png>]
                  [--base <ref static dir> <metal static dir>]   (required by painter)
Exit 0 when every pair passes, 1 when one fails, 2 on missing input.
"""
import argparse
import json
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFont

THRESHOLDS = {   # psnr_min dB, over16_tol_pct_max % of pixels; mae_max and tile_mae_max (0...255 levels) where set
    "static": {"psnr_min": 38.0, "over16_tol_pct_max": 0.5, "mae_max": 0.30, "tile_mae_max": 2.5},
    "painter": {"psnr_min": 32.0, "over16_tol_pct_max": 1.0, "contrib_mae_max": 0.03, "contrib_tile_mae_max": 0.5},
    "live": {"psnr_min": 32.0, "over16_tol_pct_max": 1.0},
    # S8's whole live scenes: live plus a tile MAE limit picked on S8_MUTATE evidence (s8-live): clean scenes reach 1.55 at most
    # (metal-s8-3), a base-state window buffer gives 6.3-28, no district work 9-17 and missing hub lights 54-135 in scenes the
    # live limits pass; 3.0 keeps x2 to both sides (review-metal-s8 F5, D-METAL-014; it was 6.0)
    "live-scene": {"psnr_min": 32.0, "over16_tol_pct_max": 1.0, "tile_mae_max": 3.0},
}
DELTA = 16
TILE = 128


def load(path):
    return np.asarray(Image.open(path).convert("RGB"), dtype=np.int16)


def metrics(ref, metal):
    if ref.shape != metal.shape:
        raise ValueError(f"size {metal.shape[1]}x{metal.shape[0]} differs from the reference {ref.shape[1]}x{ref.shape[0]}")
    diff = np.abs(ref - metal)
    mse = float(np.mean(diff.astype(np.float64) ** 2))
    psnr = float("inf") if mse == 0 else 10 * np.log10(255.0 ** 2 / mse)
    peak = diff.max(axis=2)
    # +-1 px: the smallest per-pixel difference over the 9 shifts of the Metal frame (edge rows repeat)
    pad = np.pad(metal, ((1, 1), (1, 1), (0, 0)), mode="edge")
    h, w = ref.shape[:2]
    best = None
    for dy in (0, 1, 2):
        for dx in (0, 1, 2):
            d = np.abs(ref - pad[dy:dy + h, dx:dx + w]).max(axis=2)
            best = d if best is None else np.minimum(best, d)
    # the mean error per 128 px tile (the last row and column of tiles may be partial): a local error the global MAE dilutes
    tiles = [float(diff[y:y + TILE, x:x + TILE].mean()) for y in range(0, h, TILE) for x in range(0, w, TILE)]
    return {
        "psnr": round(float(psnr), 3),
        "mae": round(float(diff.mean()), 4),
        "tile_mae_max": round(max(tiles), 4),
        "p99": int(np.percentile(peak, 99)),
        "over16_raw_pct": round(float((peak > DELTA).mean() * 100), 4),
        "over16_tol_pct": round(float((best > DELTA).mean() * 100), 4),
        "max": int(peak.max()),
    }, peak


def contribution(ref, metal, ref_base, metal_base):
    """MAE and the largest 128 px tile MAE of |(metal - metal_base) - (ref - ref_base)|: the error of what was drawn over the base."""
    if not (ref.shape == metal.shape == ref_base.shape == metal_base.shape):
        raise ValueError("a static base frame differs in size")
    d = np.abs((metal.astype(np.int32) - metal_base) - (ref.astype(np.int32) - ref_base))
    h, w = d.shape[:2]
    tiles = [float(d[y:y + TILE, x:x + TILE].mean()) for y in range(0, h, TILE) for x in range(0, w, TILE)]
    return {"contrib_mae": round(float(d.mean()), 4), "contrib_tile_mae_max": round(max(tiles), 4)}


def passes(m, t):
    return bool(m["psnr"] >= t["psnr_min"] and m["over16_tol_pct"] <= t["over16_tol_pct_max"]   # numpy bools break json
                and m["mae"] <= t.get("mae_max", float("inf")) and m["tile_mae_max"] <= t.get("tile_mae_max", float("inf"))
                and m.get("contrib_mae", 0) <= t.get("contrib_mae_max", float("inf"))
                and m.get("contrib_tile_mae_max", 0) <= t.get("contrib_tile_mae_max", float("inf")))


def limits(t):
    s = f"PSNR >= {t['psnr_min']} dB, >16 (+-1 px) <= {t['over16_tol_pct_max']} %"
    if "mae_max" in t: s += f", MAE <= {t['mae_max']}"
    if "tile_mae_max" in t: s += f", tile MAE <= {t['tile_mae_max']}"
    if "contrib_mae_max" in t: s += f", contribution MAE <= {t['contrib_mae_max']}, tile <= {t['contrib_tile_mae_max']}"
    return s


def heatmap(peak):
    v = np.clip(peak.astype(np.int32) * 4, 0, 255).astype(np.uint8)
    rgb = np.stack([v, np.clip(v.astype(np.int32) * 2 - 255, 0, 255).astype(np.uint8), np.zeros_like(v)], axis=2)
    rgb[peak > DELTA] = (255, 255, 255)   # over the threshold: white
    return Image.fromarray(rgb)


def font(size):
    for f in ("/System/Library/Fonts/Supplemental/Arial.ttf", "/System/Library/Fonts/Helvetica.ttc"):
        if os.path.exists(f):
            return ImageFont.truetype(f, size)
    return ImageFont.load_default()


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("ref"); ap.add_argument("metal"); ap.add_argument("out")
    ap.add_argument("--kind", default="static", choices=sorted(THRESHOLDS))
    ap.add_argument("--sheet")
    ap.add_argument("--base", nargs=2, metavar=("REF_STATIC", "METAL_STATIC"))
    a = ap.parse_args()
    t = THRESHOLDS[a.kind]
    if "contrib_mae_max" in t and not a.base:
        print(f"--kind {a.kind} needs --base <ref static dir> <metal static dir>", file=sys.stderr); return 2
    names = sorted(n for n in os.listdir(a.ref) if n.endswith(".png") and os.path.exists(os.path.join(a.metal, n)))
    if not names:
        print("no PNG pairs", file=sys.stderr); return 2
    os.makedirs(a.out, exist_ok=True)
    rows, results, failed = [], [], 0
    for n in names:
        ref, metal = load(os.path.join(a.ref, n)), load(os.path.join(a.metal, n))
        m, peak = metrics(ref, metal)
        if a.base:
            paths = [os.path.join(b, n) for b in a.base]
            if not all(os.path.exists(p) for p in paths):
                print(f"no static base for {n}", file=sys.stderr); return 2
            m.update(contribution(ref, metal, *(load(p) for p in paths)))
        ok = passes(m, t)
        failed += not ok
        heat = heatmap(peak)
        heat.save(os.path.join(a.out, n.replace(".png", "-heat.png")))
        m.update(name=n, kind=a.kind, pass_=ok, thresholds=t)
        results.append(m)
        print(f"{'PASS' if ok else 'FAIL'} {n}: PSNR {m['psnr']:.2f} dB, MAE {m['mae']:.3f}, tile MAE {m['tile_mae_max']:.3f}, p99 {m['p99']}, "
              f">16 raw {m['over16_raw_pct']:.3f} %, >16 +-1px {m['over16_tol_pct']:.3f} %, max {m['max']}"
              + (f", contribution MAE {m['contrib_mae']:.4f}, tile {m['contrib_tile_mae_max']:.3f}" if a.base else ""))
        rows.append((n, m, ok, Image.fromarray(ref.astype(np.uint8)), Image.fromarray(metal.astype(np.uint8)), heat))
    with open(os.path.join(a.out, "compare.json"), "w") as f:
        json.dump(results, f, indent=1)
    if a.sheet:
        w = 864; h = round(w * rows[0][3].height / rows[0][3].width); cap = 54
        sheet = Image.new("RGB", (w * 3, (h + cap) * len(rows) + 40), (12, 12, 18))
        d = ImageDraw.Draw(sheet)
        d.text((8, 8), f"WebGL (Chrome)  |  Metal (metal-frame)  |  |d| x 4, white = d > {DELTA}; {a.kind}: {limits(t)}", fill=(230, 230, 230), font=font(20))
        for i, (n, m, ok, r, mt, ht) in enumerate(rows):
            y = 40 + i * (h + cap)
            for j, im in enumerate((r, mt, ht)):
                sheet.paste(im.resize((w, h), Image.LANCZOS), (j * w, y + cap))
            d.text((8, y + 10), f"{n[:-4]}   PSNR {m['psnr']:.2f} dB   >16 raw {m['over16_raw_pct']:.3f} %   "
                                f">16 +-1px {m['over16_tol_pct']:.3f} %   MAE {m['mae']:.3f}   "
                                f"tile {m['tile_mae_max']:.2f}   "
                                + (f"contrib {m['contrib_mae']:.3f}/{m['contrib_tile_mae_max']:.2f}   " if a.base else "")
                                + ('PASS' if ok else 'FAIL'),
                   fill=(120, 230, 140) if ok else (255, 110, 110), font=font(22))
        sheet.save(a.sheet)
        print("sheet", a.sheet)
    print(f"{len(names) - failed}/{len(names)} pass ({a.kind})")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

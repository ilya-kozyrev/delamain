#!/usr/bin/env python3
"""Hub crop check for the S8 live scenes (METAL-PORT.md 5.3: PSNR >= 45 dB on the raised hubs; s6-crop.py's idea). Whole-frame
thresholds let a wrong hub height pass, so this compares each open hub's raised box (page-facts.json `hubBoxes`, device px, written
by live-ref.cjs from the page's own hubs.geometry and camera). Boxes clipped by the view edge to less than 48 px a side are skipped.
Floor: 40 dB for these live scenes (hub decision D-METAL-013 Q-B; S6's frozen frames keep 45). Evidence in the hub's
coordinator/work/metal-s8-2-REPORT.md §5: with a fractional, moving camera 45 dB is the live-frame noise level (control boxes of
the same sizes away from the hubs: median 43.94 dB, 20 of 30 below 45; clean hub boxes min 40.86), while lift x0.93 drops the
lifted hubs to 35.6-39.7 dB.
Usage: s8-crop.py <ref dir> <metal dir> [--floor dB]. Prints one line per box; exit 0 when every box reaches the floor, 1 otherwise."""
import argparse, json, math, os
import numpy as np
from PIL import Image

def main():
    ap = argparse.ArgumentParser(); ap.add_argument("ref"); ap.add_argument("metal"); ap.add_argument("--floor", type=float, default=40.0)
    a = ap.parse_args()
    facts = json.load(open(os.path.join(a.ref, "page-facts.json")))["facts"]
    bad = checked = 0
    for f in facts:
        r = np.asarray(Image.open(os.path.join(a.ref, f["name"] + ".png")).convert("RGB")).astype(float)
        m = np.asarray(Image.open(os.path.join(a.metal, f["name"] + ".png")).convert("RGB")).astype(float)
        H, W = r.shape[:2]
        for hub, x0, y0, x1, y1 in f.get("hubBoxes") or []:
            x0, y0, x1, y1 = max(0, int(x0)), max(0, int(y0)), min(W, math.ceil(x1)), min(H, math.ceil(y1))
            if x1 - x0 < 48 or y1 - y0 < 48: continue
            mse = ((r[y0:y1, x0:x1] - m[y0:y1, x0:x1]) ** 2).mean()
            psnr = 99.0 if mse == 0 else 10 * math.log10(255 ** 2 / mse)
            ok = psnr >= a.floor; bad += not ok; checked += 1
            print(f"{'PASS' if ok else 'FAIL'} {f['name']} hub {hub} box {x0},{y0}-{x1},{y1}: PSNR {psnr:.2f} dB")
    if not checked: print("FAIL no hub box inside any view"); return 1
    print(f"{checked - bad}/{checked} hub crops at or above {a.floor} dB")
    return 1 if bad else 0

if __name__ == "__main__":
    raise SystemExit(main())

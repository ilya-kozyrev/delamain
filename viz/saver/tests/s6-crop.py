#!/usr/bin/env python3
"""Hub crop check for the S6 frozen frames. METAL-PORT.md 5.3 compares whole frames, where a hub is a small part, so a wrong hub height
still passes it (reviewer mutations: factor 1.9 instead of 2.0, lift x 0.93). This compares, per frame, the hub's raised bounding box
plus a margin (spec.json `views[].crop`, device px, written by s6-capture-ref.cjs after it checked the box lies inside the view).
Usage: s6-crop.py <ref dir> <metal dir> [--floor dB (default 45)] [--expect-fail name,name,...]
Without --expect-fail every frame must be at or above the floor. With it, exactly the frames of the named views must fall below the
floor and every other frame must reach it (a negative control: "some frame fails" is not enough, a view that shows no hub would hide).
Exit 0 when the expectation holds, 1 otherwise."""
import argparse, glob, json, os
import numpy as np
from PIL import Image

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("ref"); ap.add_argument("metal")
    ap.add_argument("--floor", type=float, default=45.0)
    ap.add_argument("--expect-fail", default=None)
    a = ap.parse_args()
    views = {v["name"]: v["crop"] for v in json.load(open(os.path.join(a.ref, "spec.json")))["views"]}
    must_fail = set(a.expect_fail.split(",")) if a.expect_fail else set()
    unknown = must_fail - set(views)
    if unknown: print("FAIL --expect-fail names unknown views:", ", ".join(sorted(unknown))); return 1
    names = sorted(os.path.basename(p) for p in glob.glob(os.path.join(a.ref, "*.png")) if os.path.basename(p).rsplit("-", 1)[0] in views)
    if not names: print("FAIL no hub frames in", a.ref); return 1
    bad = 0
    for n in names:
        view = n.rsplit("-", 1)[0]
        x0, y0, x1, y1 = views[view]
        r = np.asarray(Image.open(os.path.join(a.ref, n)).convert("RGB")).astype(float)[y0:y1, x0:x1]
        m = np.asarray(Image.open(os.path.join(a.metal, n)).convert("RGB")).astype(float)[y0:y1, x0:x1]
        mse = ((r - m) ** 2).mean()
        psnr = 99.0 if mse == 0 else 10 * np.log10(255 ** 2 / mse)
        below = psnr < a.floor
        ok = below == (view in must_fail)
        bad += not ok
        want = "must fail" if view in must_fail else "must pass"
        print(f"{'PASS' if ok else 'FAIL'} {n}: hub crop {x1 - x0}x{y1 - y0} PSNR {psnr:.2f} dB (floor {a.floor:g}, {want}), MAE {np.abs(r - m).mean():.3f}")
    return 1 if bad else 0

raise SystemExit(main())

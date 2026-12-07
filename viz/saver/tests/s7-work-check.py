#!/usr/bin/env python3
"""S7 frozen frame: the working district's own light, WebGL vs Metal (METAL-PORT.md, section 4.2 S7).

Reads work-L0..L3.png from both directories (s7-capture-ref.cjs, s7-frame.swift). The district's windows and halos cover
a small share of a 3456x2234 frame, so the whole-frame and even a cropped section 5.3 comparison cannot tell level 3 from
level 0. This adds two things:
  1. crops of every level to the box of pixels the reference changes between level 0 and levels 1-3 (+16 px), written to
     <out>/ref and <out>/metal for compare.py --kind live;
  2. the work layer itself, Lk - L0 on each side (with --steps also Lk - L(k-1) for k = 2, 3, so that level 2 and level 3
     are told apart): the reference must change >= 500 pixels by more than 4 ("layer not engaged" otherwise); the mask of
     those pixels on each side (recall and precision with a +-1 px tolerance, each >= 0.95); the summed |delta|, Metal over
     WebGL, within 0.95 ... 1.05, and per channel R, G, B within 0.93 ... 1.07 (thresholds: review-metal-s7, section 3).
Usage: s7-work-check.py <ref dir> <metal dir> <out dir> [--steps]; exit 1 when a layer fails.
"""
import os
import sys

import numpy as np
from PIL import Image

MASK, MIN_PX, RECALL, ENERGY, CHANNEL = 4, 500, 0.95, (0.95, 1.05), (0.93, 1.07)


def load(d, level):
    return np.asarray(Image.open(os.path.join(d, f"work-L{level}.png")).convert("RGB")).astype(np.int32)


def grow(m):
    out = m.copy()
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            out |= np.roll(np.roll(m, dy, 0), dx, 1)
    return out


def ratio(m, r):
    return m / r if r else (1.0 if m == 0 else float("inf"))


def layer(name, dr, dm):
    mr, mm = np.abs(dr).max(axis=2) > MASK, np.abs(dm).max(axis=2) > MASK
    if mr.sum() < MIN_PX:
        print(f"FAIL work layer {name}: layer not engaged, the reference changes {int(mr.sum())} px (< {MIN_PX})")
        return False
    recall = (mr & grow(mm)).sum() / max(1, mr.sum())
    precision = (mm & grow(mr)).sum() / max(1, mm.sum())
    total = ratio(int(np.abs(dm).sum()), int(np.abs(dr).sum()))
    channels = [ratio(int(np.abs(dm[..., c]).sum()), int(np.abs(dr[..., c]).sum())) for c in range(3)]
    ok = recall >= RECALL and precision >= RECALL and ENERGY[0] <= total <= ENERGY[1] and all(CHANNEL[0] <= c <= CHANNEL[1] for c in channels)
    print(f"{'PASS' if ok else 'FAIL'} work layer {name}: changed px WebGL {int(mr.sum())} Metal {int(mm.sum())}, "
          f"recall {recall:.3f} precision {precision:.3f} (>= {RECALL}), energy Metal/WebGL {total:.3f} ({ENERGY[0]} ... {ENERGY[1]}), "
          f"R {channels[0]:.3f} G {channels[1]:.3f} B {channels[2]:.3f} ({CHANNEL[0]} ... {CHANNEL[1]})")
    return ok


def main():
    ref, metal, out = sys.argv[1:4]
    steps = "--steps" in sys.argv[4:]
    r, m = [load(ref, k) for k in range(4)], [load(metal, k) for k in range(4)]
    changed = np.zeros(r[0].shape[:2], bool)
    for level in (1, 2, 3):
        changed |= np.abs(r[level] - r[0]).max(axis=2) > MASK
    if not changed.any():
        print("FAIL work layer: the reference does not change between levels (the district is off screen?)")
        return 1
    ys, xs = np.nonzero(changed)
    box = (max(0, xs.min() - 16), max(0, ys.min() - 16), min(r[0].shape[1], xs.max() + 17), min(r[0].shape[0], ys.max() + 17))
    for side, d in (("ref", ref), ("metal", metal)):
        os.makedirs(os.path.join(out, side), exist_ok=True)
        for level in range(4):
            Image.open(os.path.join(d, f"work-L{level}.png")).crop(box).save(os.path.join(out, side, f"work-L{level}.png"))
    print(f"district box {tuple(int(v) for v in box)}")
    ok = all([layer(f"L{k}-L0", r[k] - r[0], m[k] - m[0]) for k in (1, 2, 3)])
    if steps:
        ok = all([layer(f"L{k}-L{k - 1}", r[k] - r[k - 1], m[k] - m[k - 1]) for k in (2, 3)]) and ok
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())

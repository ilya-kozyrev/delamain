# S2 check: the static city on your screen

S2 draws the baked static city (buildings, roads, windows, ads, reflections, fog, hologram, glow) with Metal inside
the screen saver. It is opt-in: the setting `scene` = `static` of `dev.delamain.saver` picks it, and without it the Metal
path still shows the S1 test card. `s2-verify.sh` sets it for one run and puts everything back afterwards.

## Before you start

- Run `viz/build.sh` (needs `go`, `swiftc` and `node` 18 or newer).
- Quit System Settings.
- Optional, for screenshots: allow Terminal to record the screen (System Settings → Privacy & Security → Screen
  Recording). Without it, the frames Metal drew are still saved.

## Steps

1. In Terminal, run `viz/saver/tests/s2-verify.sh` from the repository root and press Enter when it asks.
2. Leave the mouse and keyboard alone while the city shows on every screen (a little over a minute).
3. When you hear a chime and a voice saying "Move the mouse now" (twice), **move the mouse** once; unlock with Touch ID if
   the Mac asks. The banner, notification and dialog with the same words may stay hidden under the screen saver.
4. The script puts your previous screen saver and settings back (the S1 test card) and prints a short table.
5. Send the table and the run directory path (`~/agent-hub/city-saver-metal/coordinator/work/runs/s2-…`, or
   `viz/build/runs/` without the hub) to the hub.

## What you should see

The night city as in the browser's live page, filling each screen: dark blocks with lit windows, orange road lights,
pink and cyan ad screens in the centre, reflections in the water, the fish hologram over the plaza, a soft glow. Nothing
moves on the streets yet (taxis, cars and effects come in later slices); ads change and the water shimmers. A small
label in the top-left corner reads `DELAMAIN METAL  static city`.

The table judges fps (at least 29) and GPU time per frame (at most 6 ms) from the saver's own reports; CPU, the drawable
wait and the host's CPU by `ps` are recorded. If something went wrong mid-run, `s2-verify.sh --restore <run dir>` puts the
previous saver back by hand.

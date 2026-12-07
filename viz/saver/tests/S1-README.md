# S1: does Metal work inside the screen saver host?

Slice S1 of [METAL-PORT.md](../METAL-PORT.md) is a gate: nothing else of the port makes sense if a `CAMetalLayer` does not
reach the screen inside `legacyScreenSaver`. Only a run on the real screen can answer that, so this part is yours.
It takes about four minutes and needs you twice.

## What the run changes

- Replaces `~/Library/Screen Savers/DelamainLive.saver` with the new build, keeping a copy of the old one in the run directory.
- Restarts `legacyScreenSaver` and `ScreenSaverEngine`, and starts the screen saver several times.
- Writes the settings `renderer`, `diagnostics`, `server`, `testBreakShader`, `ignoreOcclusion` of `dev.delamain.saver`, and puts
  them back when it ends, including after Ctrl-C.
- Starts its own `hub-viz -v` on port 18765 with an empty home. Your running `hub-viz` servers are not touched.

The new bundle stays installed afterwards. With `renderer` unset it is the old saver. To go back to the previous bundle:
`viz/saver/tests/s1-verify.sh --restore <run directory>`.

## Steps

1. Allow Terminal to record the screen: System Settings > Privacy & Security > Screen & System Audio Recording.
   Without it the screenshots show no saver, and item 1 needs a photo instead (see below).
2. In System Settings > Screen Saver, choose **Delamain Live**, then quit System Settings.
3. From this worktree, run:

   ```bash
   viz/saver/tests/s1-verify.sh
   ```

   Press Enter to start. macOS may ask whether Terminal can access data from other apps: allow it, because the frame dumps
   are in the screen saver's container.
4. Leave the mouse and keyboard alone. The card shows for a little over a minute.
5. When you hear a chime and a voice saying "Move the mouse now" (twice), **move the mouse** once. The banner in the
   terminal, the notification and the dialog say the same but may stay hidden under the screen saver. The run then needs no input for about 50 seconds.
6. When it asks, open System Settings > Screen Saver and click Delamain Live. Watch the thumbnail for 10 seconds, quit
   System Settings, then answer `y` if the card moved or `n` if it did not.
7. Send the table the script prints and the run directory path (`~/agent-hub/city-saver-metal/coordinator/work/runs/s1-…`, or `viz/build/runs/` without the hub) to the hub.

## What you should see

A violet-blue gradient with a thin grid, a pink frame on the very edge of the screen, a bright cyan square moving around, a
large eight-digit yellow counter in the middle, and small text in the top-left corner repeating that counter.

## Reading the table

| Item | Meaning |
|---|---|
| 1 visible on screen | The counter decoded from the screenshot equals the counter in a frame dump, and the square moved between screenshots |
| 2 PNG dumps | Two dumps from inside the host show the card and the overlay text, and they differ |
| 3 telemetry | 60 s of `fps` at 29 or more, GPU and CPU time, `nextDrawable` wait, visibility of each view, process CPU |
| 4 preview | The System Settings thumbnail worked and no crash report appeared |
| 5 silent after the exit | After you moved the mouse: no more reports, host CPU near zero |
| 6 shader time | The shader clock starts near zero, not at the machine's uptime |
| 7 legacy and fallback | `renderer=legacy` runs the old saver; a deliberately broken shader falls back to it |

`pass`, `fail` and `not-run` are the only verdicts. If item 1 is `not-run` because the screenshots show no saver, photograph the
screen during a run, with the counter readable, and send the photo with the run directory.

A line starting with `NOTE` means the host never reported the view as visible, so the run was repeated with occlusion
ignored. The card may still work, but the rule "draw only visible views" (section 3.1 of the spec) needs another way to tell.

If item 1 fails, stop there: per section 4.3 of the spec the port does not go on until you decide what to do.

## What runs without you

`viz/saver/tests/s1-offscreen.sh` builds everything and checks the shaders, the renderer at 3456x2234 on a layer no window shows,
the real bundle in a stand-in host, the fallback and the diagnostics. It installs nothing and uses no real settings or servers. It
cannot prove the picture reaches the screen.

The test settings are `testBreakShader` (appends a line that does not compile, to exercise the fallback) and `ignoreOcclusion`
(draws even when the host says the view is hidden).

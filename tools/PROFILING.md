# Profiling

To see whether a change made some kind of design slower to draw, run `mise bench`
([tests/bench](../tests/bench/README.md)), or `mise bench:canvas` for panning, zooming and editing. This page is about finding out why.

The quick way, about 10 s once built (a build after a change in `src` adds about 17 s):

```sh
tools/profile.nu run idle "open:Port: Logs workspace" "page:medium frames stress test" fit idle x4 \
  wheel:900,500|2|3 x60 idle x2 cmdwheel:860,560|3 x25 idle x2
```

`PROFILE_HIDDEN=1` keeps the window hidden; the app draws offscreen, and `DESIGNOBO_HZ` sets the rate.

Then read `report.md`. Pass each step as its own argument: `STEP xN` repeats a step N times in
all, and a single argument holding several steps (`$steps` in zsh does not split) is refused.

`tools/profile.nu` (or `mise profile ...`) profiles the app. Results land in
`~/Library/Caches/designobo/profile/<kind>-<time>/` (`PROFILE_ROOT` to change it), linked from
`build/profile`. They live outside `~/Documents` because a binary that xctrace launches is its own
responsible process for macOS privacy: touching `~/Documents` would ask for folder access on every
rebuild. For the same reason `live` starts the app from the shell and attaches xctrace to it.
Runs delete their copy of the database when they end, and each new run keeps only the newest 30
runs (`PROFILE_KEEP` to change it). Runs take turns: one waits while another builds or records, so
parallel agents don't skew each other's numbers.

The dev database is about 3 GB, so copies fill the disk fast. When you need one outside
`tools/profile.nu`, for example in a scratchpad, make it with `cp -c` (an APFS clone that shares
blocks with the original) and delete it, with its `.views`, `-wal` and `-shm` files, as soon as
you are done. Point `SMOOTH_STATE` at a shared folder instead of building fixtures per session.

Start with `run`: it runs the steps once under the Time Profiler and writes `report.md`, the
source of truth for that run. Repeated steps (60 `wheel:`) are grouped. For each group it gives the
wall time, the frame times (p50, p95, max, split into the script step and the draw), the instances
and nodes drawn, the footprint before and after, the main thread's CPU by function, and a
screenshot in `shots/`. Its first lines say which checkout, commit and build it profiled. The app
saves shots as uncompressed `.tif` (`shot:path.tif`, a few ms) and they become PNGs while the CPU
samples export. The app writes `trace.tsv` (a line per step and per frame, wall-clock ms)
when `DESIGNOBO_TRACE` is set in a build with `-define:DESIGNOBO_TRACE=true` (`mise build:trace`;
`profile.nu` builds its own), and the report lines it up with the CPU samples.

```sh
tools/profile.nu run idle "open:Port: Logs workspace" page:Workspace fit idle wheel:900,500|2|3 ...
tools/profile.nu cpu idle "open:Port: Logs workspace" page:Workspace fit idle wheel:900,500|2|3 ...
tools/profile.nu mem idle "open:Port: Logs workspace" page:Workspace fit idle
tools/profile.nu live                                              # use the app by hand, quit to get the report
tools/profile.nu live-mem                                          # use the app, press Enter for the memory report
tools/profile.nu tree build/profile/cpu-... designobo::tick 5000   # call tree under a function, after 5 s
tools/profile.nu lines build/profile/cpu-... 5000                   # hottest source lines
```

- `mem.txt` starts with the `memory` step's table, which any script can also run: GPU memory by
  what we allocated (buffers, render target, atlases, images) next to Metal's own total for the
  process, frame data by array next to what the frame arenas hold, and the renderer's big buffers.
- `cpu` and `mem` run the `DESIGNOBO_DO`/`ctl` steps from `src/script.odin` on a copy of
  `tmp/dev.db` (`PROFILE_DB` to change it) in a 1728x1080 window, then quit. `live` and
  `live-mem` open `tmp/dev.db` itself and close a dev app already open.
- `cpu`: xctrace Time Profiler. `cpu.txt` has CPU per thread, self and inclusive time per function
  and a timeline in 500 ms buckets (find where loading ends there). `cpu.trace` opens in Instruments.
- `mem`: runs with `MallocStackLogging=1`, then `malloc_history` lists every memory map with its
  stack. Odin arenas grow by mapping blocks, so `mem.txt` ranks the lines that grew an arena: a
  proxy for who allocates, not exact bytes. `footprint.txt` is the footprint by region.
- `build`: Odin's optimized build omits frame pointers, so stacks would stop at the first Odin
  function. The binary is built from Odin's `-o:speed` LLVM IR, split with `llvm-split` and
  compiled by parallel `llc -frame-pointer=non-leaf` (Homebrew `llvm@21`). Builds live in
  `bin/<opt>-<hash of src>/` and are shared by every checkout with the same sources (the newest 8
  are kept, `PROFILE_KEEP_BUILDS`). Each run keeps a clone of its binary and dSYM in `bin/`, which
  `lines` reads.

## The smoothness gate

`tools/profile.nu smooth` runs scripted scenarios on private copies of a fixture database and prints
PASS or FAIL per criterion. Reports land in `$PROFILE_ROOT/smooth-<time>/` (`summary.md`,
`summary.json`, and a `trace.tsv` per run). Fixtures live in `db/` beside `PROFILE_ROOT`
(`SMOOTH_STATE` to change it); `tools/profile.nu smooth-fixture path/to/dev.db` creates them.

```sh
tools/profile.nu smooth                                    # quick: medium page, warm, one repeat
tools/profile.nu smooth --pages big --cache cold --scenarios pan,zoom --repeat 2
tools/profile.nu smooth --full --out DIR                   # every page and cache, 3 repeats, quality
tools/profile.nu smooth --write-reference DIR              # settled screenshots to compare against
tools/profile.nu smooth --pages small --reference DIR      # also compare screenshots with DIR
tools/profile.nu smooth --hz 60                            # as on a 60 Hz display (DESIGNOBO_HZ)
```

- Scenarios: `open` (always runs), `idle`, `pan`, `zoom`, `revisit`, `session`, each on the small,
  medium and big stress pages with a `warm` or `cold` view cache, and `first`: the project opened
  cold, with no cards, straight onto the stress page. `session` replays a user's session: every page,
  then "v2 styles" and "Themes" of the Designobo app at 3%, 18%, 31% and 100%, back to the page at
  the same zooms, select all, then escape.
- Criteria: `work_ms` p99 under 8 ms, no frame over 8 ms in `pan`, `zoom` and `revisit` (at
  60 Hz the budget is the period less 0.67 ms), `flat_regressed` 0, at most 3 frames drawn in 3 s once
  settled, the full canvas within 2 frames of opening, a first frame within 2 refresh periods, and
  centre-first loading (Spearman at least 0.8, at most 10% of first pictures with more than 8
  unpictured screens clearly closer to the centre).
- Idle check, in every scenario: each `idle:N` step settles before N seconds, and whenever the app
  would sleep every visible screen is final, a sharp picture or live (no soft, flat or regressed
  screen; screens too small for a picture are drawn as dots and count as final). In `session`,
  select all takes no frame over 50 ms.
- `--fixture realistic` (on `smooth` and `smooth-fixture`) uses `realistic/real.db` beside `db/`
  instead: the "Realistic bench" project with varied screens, images and fonts on pages of about
  120, 720 and 5000 screens. Its generator lives in `realistic/`; run `tools/profile.nu smooth-fixture
  --fixture realistic` once to build its `warm.views`, and keep its references in
  `realistic/reference`. Reports land in `smooth-realistic-<time>/`.
- Quality: a pixel differs when it is more than 16 away per channel from the reference and from the
  reference's 4 neighbours. A shot fails over 0.5% differing pixels. Diff images are saved next to
  the shots.

`DESIGNOBO_TRACE` lines, tab separated, times in wall-clock ms:

- `tick`: one per drawn loop iteration: `t work_ms wait_ms total_ms step_ms frame_ms load_ms
  trace_ms visible sharp soft flat_never flat_regressed dots pictured screens more_frames quiet
  zooming moving scene_builds instances footprint sched_spent sched_busy layer_moves`. `work_ms` is
  the iteration without vsync, GPU fence waits and the trace's own time. `quiet` says the loop would
  have slept without a script. `layer_moves` counts scene draws that moved the last frame's pixels
  and drew only the strips that came into view (`src/render/layer.odin`).
- `gpu`: one per tick: `t gpu_ms`, the GPU time of the frames that finished since the last tick, so a
  tick's own cost shows a tick or two later (Metal only). The GPU clocks down between spaced-out
  frames and the same work then takes 2 to 3 times as long: compare runs of the same steps, and use
  `coast:` to pan on every frame.
- `cpu`: one per tick: `ms`, the main thread's CPU time since the tick before, without the trace's
  own. Unlike `work_ms`, other processes don't add to it: compare this on a busy machine.
- `first`: a screen's first picture this page visit: `t visit id dist rank closer waiting kind`.
  `rank` counts unpictured visible screens nearer the centre, `closer` those nearer than 80% of
  `dist`, and `waiting` all of them.
- `lost`: a screen that had a picture is drawn flat again: `t visit id dist`.
- `visit`: a page was opened: `t visit page screens`.
- `shotrect`: where each visible screen was in a screenshot.
- `meta`: `refresh_hz width height density`.
- `mag`: one per tick in the editor: `t zoom max_s max_m live over`. `max_s` is the largest scale a
  visible live screen is drawn at against the zoom it was recorded at, `max_m` that times the most
  its recording had to stretch a raster it was short of (glyph cells, svgs), `live` the visible live
  screens and `over` those with `m` over 1.1 or a raster left out.
- `unit`: one deferrable unit of work of the tick line above: `kind ms weight`.
- `zone`: the main thread's zones of 0.3 ms or more of the tick line above, written when it has over
  7.5 ms of work: `name ms`. `tools/profile.nu trace STEP...` records them with CPU
  samples and `spikes.txt` ranks the functions in those frames.

## Blur after a fast zoom

```sh
tools/zoom-blur.nu               # every case in one launch: to5 to7 to10 to15 flick slow
tools/zoom-blur.nu to7 --video   # also a real-time video, each frame labelled sharp or soft
tools/zoom-blur.nu --trace build/zoom-blur/<run>/trace.tsv   # measure a run again, no launch
```

It zooms in fast from 2% on the big stress page and prints, per case, how long screens stay soft
(stretched pictures) after the wheel stops. PASS is 50 ms or less. It shows a window, so ask first.
A run whose frames weren't paced by the display (the window was covered) is INVALID.

`record-real:path.mp4` in any script records every frame on the real clock; `path.log` gets each
frame's wall-clock time, which lines up with `DESIGNOBO_TRACE`.

## Recording what happens by hand

In `mise dev`, `mise dev:fast` and an app installed with `mise dev:install` (builds with
`-define:DESIGNOBO_DEV=true`), ⌃⌘R starts a perf trace and a red "Recording perf" pill shows top
right; ⌃⌘R again saves it into `/tmp/designobo/perf-traces/<date>_<time>/` (`latest` links to the
newest). Start with its
`report.md`. Its summary counts the frames that came late while you were doing something, each with
its likely cause, and says how much of the GPU this app used and how much other processes did. Then:
the latest frames, each split into the main thread's time between frames, its work and its wait on
the GPU, with the GPU share of this app and others, the zones and a still; the frames with the most
main-thread work; GPU time by process (the GPU driver's per-process counters); zones by total time,
CPU per thread, memory, the inputs, and the functions `sample` caught on top of the stack. Beside it:

- `video.mp4`: the window at 1x, 30 fps on the trace's clock, the mouse drawn as a dot (red while
  pressed); `sheet.png` is 12 frames of it.
- `frames.tsv` (a line per frame: interval since the frame before, whether input arrived or the
  camera moved, and the renderer's counters), `inputs.tsv`, `resources.tsv` (footprint, CPU, Metal,
  GPU utilization and GPU ms of this app and others every 50 ms), `threads.tsv` (CPU per thread),
  `memory.txt` (the `memory` table at the start and the end).
- `trace.json`: the zones per thread with counters and inputs, for https://ui.perfetto.dev.
- `sample.txt`: `/usr/bin/sample` of the whole process every 1 ms. The optimized build stops its
  stacks at the first Odin function; the dev build has whole stacks.

Zones are `prof.zone("name")` (`src/prof`) at the top of a scope; add one wherever a frame needs
splitting. Off, a zone costs a thread-local store. The process measurements (footprint, Metal,
IOKit GPU stats, mach threads, `sample`) live in `src/prof/process.odin`. While recording the main
thread spends about 0.3 ms per captured frame on the video (shown as `video capture` and
`video copy`); encoding and sampling run on their own threads and in ffmpeg and `sample`.

Gotchas: xctrace's Allocations template hangs at launch on this
app; use `mem`. Short scenarios with one action make the whole trace about it.

# Profiling

`tools/profile` (or `mise run profile -- ...`) profiles the app. Results land in
`~/Library/Caches/designobo/profile/<kind>-<time>/` (`PROFILE_ROOT` to change it), linked from
`build/profile`. They live outside `~/Documents` because a binary that xctrace launches is its own
responsible process for macOS privacy: touching `~/Documents` would ask for folder access on every
rebuild. For the same reason `live` starts the app from the shell and attaches xctrace to it.

Start with `run`: it runs the steps once under the Time Profiler and writes `report.md`, the
source of truth for that run. Repeated steps (60 `wheel:`) are grouped. For each group it gives the
wall time, the frame times (p50, p95, max, split into the script step and the draw), the instances
and nodes drawn, the footprint before and after, the main thread's CPU by function, and a
screenshot in `shots/`. The app writes `trace.tsv` (a line per step and per frame, wall-clock ms)
when `DESIGNOBO_TRACE` is set, and the report lines it up with the CPU samples.

```sh
tools/profile run idle "open:Port: Logs workspace" page:Workspace fit idle wheel:3,2,900,500 ...
tools/profile cpu idle "open:Port: Logs workspace" page:Workspace fit idle wheel:3,2,900,500 ...
tools/profile mem idle "open:Port: Logs workspace" page:Workspace fit idle
tools/profile live                                              # use the app by hand, quit to get the report
tools/profile live-mem                                          # use the app, press Enter for the memory report
tools/profile tree build/profile/cpu-... designobo::frame 5000   # call tree under a function, after 5 s
tools/profile lines build/profile/cpu-... 5000                   # hottest source lines
```

- `mem.txt` starts with the `memory` step's table, which any script can also run: GPU memory by
  what we allocated (buffers, render target, atlases, images) next to Metal's own total for the
  process, frame data by array next to what the frame arenas hold, and the renderer's big buffers.
- `cpu` and `mem` run the `DESIGNOBO_DO`/`ctl` steps from `src/script.odin` on a copy of
  `build/dev.db` (`PROFILE_DB` to change it) in a 1728x1080 window, then quit. `live` and
  `live-mem` open `build/dev.db` itself and close a dev app already open.
- `cpu`: xctrace Time Profiler. `cpu.txt` has CPU per thread, self and inclusive time per function
  and a timeline in 500 ms buckets (find where loading ends there). `cpu.trace` opens in Instruments.
- `mem`: runs with `MallocStackLogging=1`, then `malloc_history` lists every memory map with its
  stack. Odin arenas grow by mapping blocks, so `mem.txt` ranks the lines that grew an arena: a
  proxy for who allocates, not exact bytes. `footprint.txt` is the footprint by region.
- `build`: Odin's optimized build omits frame pointers, so stacks would stop at the first Odin
  function. `build/profile/designobo-prof` is built from Odin's LLVM IR with
  `llc -frame-pointer=non-leaf` (Homebrew `llvm@21`), and rebuilt when `src` changes.

Gotchas: xctrace's Allocations template hangs at launch on this
app; use `mem`. Short scenarios with one action make the whole trace about it.

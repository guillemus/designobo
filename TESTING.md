# Testing

There's no CI. Nothing gets tested unless you run it.

## When to run what

- **While working:** `check`, `test`, and the `test:app` cases for your change.
- **Before merging into main:** `check`, `test`, and `test:app`.
- **Before a release:** everything above, plus `test:css` and `test:ffi`.

Builds go through `blood build`, which skips packages whose sources haven't changed.

| Command | What it checks | Also run after changing |
|---|---|---|
| `mise run check` | `blood check --all-errors`, `blood lint`, live macOS ObjC selectors (`tools/check-objc.py`), Nu scripts, and the schema map | |
| `mise run test [args...]` | Blood's native test runner (`BLOOD_JOBS=4 blood test`) across all `*_tests.blood` files; accepts package names or `blood test` flags (`-k`, `--tag`, etc.) | |
| `mise run test:app [cases...]` | Real app headless cases (UI, CLI, board, e2e, undo, notes, video), visible-window startup smoke test (`visible-smoke`), and that the shipped build links | |
| `mise run test:css [prefix...]` | Curated CSS renderer fixtures against Chrome | The renderer or CSS |
| `mise run test:ffi` | `blood test --asan` and `blood test --tsan` scoped to FFI/C/ObjC packages (`db`, `text`, `media`, `gfx`, `shell`, `prof`, `movie`, `library`, `settings`; TSan skips `shell` due to macOS Metal driver callbacks) | C/ObjC FFI or shared thread state |
| `mise run fuzz [budget]` | `blood test design/fuzz_tests.blood --fuzz` on the Blood VM | HTML/CSS parser or design edits |

`test:app` and `test:css` take a lock in `tmp/locks` so two runs in the same checkout don't overwrite each other's outputs. `test:app` also locks its control/notify port blocks across checkouts (`HEADLESS_PORT`, default `47600`).

To measure performance, use `mise run bench` or `mise run bench:canvas` (see [tests/bench](tests/bench/README.md)), or Blood's built-in `blood bench` and `blood profile`.

## The GPU

Too many processes drawing at once freeze the Mac, so GPU-using tests cap concurrency: `mise run test` sets `BLOOD_JOBS=4`, and `test:app` / `test:css` share up to 5 GPU slots (locks in the user's temporary folder, configured in `drive/testing.blood` and `tools/lib.nu`). Don't raise them.

## App tests (`test:app`)

Each file in `tests/headless/cases` is one test. To run only some, pass name prefixes (or `visible-smoke` for the visible-window startup check):

```sh
mise run test:app                 # all cases + visible-smoke
mise run test:app undo            # names starting with "undo"
mise run test:app board-cli e2e-  # board CLI and e2e cases
mise run test:app visible-smoke   # just the visible-window startup smoke test
```

How they run (`tests/headless/run.nu`, `tests/headless/lib.nu`):

- Time is virtual: the app's clock jumps over waits and animations. Use `settles` (checked automatically at the end of each case) or `frames-over` to verify the app comes to rest; `wait-real` waits in real time.
- Cases that take no `shot:`, export nothing, and play no video run with `--null-gpu` for speed. The rest, plus `visible-smoke`, `test`, and `test:css`, exercise the real Metal pipelines.
- Every case runs `designobo doctor` and reopens the app at the end (`finish`).
- Results land in `build/test/headless/<name>` (`failures`, `steps.log`, `app.log`, screenshots).
- `HEADLESS_JOBS` sets concurrency (defaults to CPU count).

To add a test, create `tests/headless/cases/<area>-<what>.nu`. Helpers are in `tests/headless/lib.nu`, and `drive/script.blood` lists the steps you can send to the app. If the app asks for a file, answer with `pick-file`.

## CSS tests (`test:css`)

```sh
mise run test:css paint/    # only fixtures starting with "paint/"
mise run test:css -keep     # save images for passing fixtures too
mise run test:css -update   # save the current results as the new baseline
mise run test:css hunt      # optional larger bug-hunt fixture set
```

Needs Google Chrome. A fixture fails if it's new or does worse than `tests/css/baseline.json`. Before running `-update`, inspect the images in `build/css/out` (ours, Chrome's, and the diff).

A fixture in `tests/css/instances` starts with its components and places them, which Chrome draws as plain divs:

```html
<!-- 300x100 -->
<template data-component="Item" style="width: 100px; height: 40px"><p>Text</p></template>
<Item data-name="a" style="flex-shrink: 0"/>
```

## Instance tests

`css/instances_tests.blood` (part of `mise run test`) draws every CSS property on a component instance, on the same div, and on the instance once detached, and fails when they differ. A new property needs a case in `PROP_CASES`, or a reason in `NO_CASE`.

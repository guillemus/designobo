# Testing

There's no CI. Nothing gets tested unless you run it.

## When to run what

- **While working:** `check`, `test`, and the headless tests for your change.
- **Before merging into main:** `check`, `test`, and all the headless tests, once.
- **Before a release:** everything above, plus `test:css`, `test:css-generated`, `test:board`, `test:e2e` and `test:e2e-asan`.

The full headless suite takes about 10 seconds of the whole Mac, 16 when the app has to be built. Don't run it after every edit.

Builds are skipped when nothing they read changed (`tools/build.nu`). `BUILD_FORCE=1` builds anyway.

| Command | What it checks | Also run after changing |
|---|---|---|
| `mise run check` | Type errors in the app, test tools and Nu scripts | |
| `mise run test` | Design engine, database, renderer and the test scripts, without opening the app | |
| `mise run test:headless` | The real app, hidden: UI, CLI, undo, notes, video. Also that the shipped app links | |
| `mise run test:css` | Our renderer against Chrome | The renderer or CSS |
| `mise run test:css-generated` | The same on 94,000 generated cases of every CSS property | The renderer or CSS |
| `mise run test:board` | Board commands: flows, notes, pointers | The board |
| `mise run test:e2e` | A long scripted run, then reopens the app to check what was saved | |
| `mise run test:e2e-asan` | The same run, looking for memory bugs. Needs Homebrew's `llvm@22` | |
| `mise run test:tsan` | Data races in the renderer and headless tests. Takes minutes | What threads share |
| `mise run test:cursor` | The pointer's shape while hovering and dragging | The cursor |

`test:e2e`, `test:board`, `test:headless` and the CSS tests clear their last results as they start, so each takes a lock
in the checkout's `tmp/locks` and a second run stops at once with "already locked" (`take-locks` in `tools/lib.nu`).
`test:css` and `test:css-generated` share one, and so do `test:e2e` and `test:e2e-asan`. `test:headless` has one per
results folder (`HEADLESS_ROOT`), and also locks its apps' ports in blocks of 200, over every checkout: one per case from
`HEADLESS_PORT` (47600 unless set), to drive it, and 16 per case from 2600 below that, on which it's told of writes. Two
runs at once need both a folder and ports of their own: `HEADLESS_PORT=44800` has none in common with the default.
`test:tsan` runs the headless tests on the default ports.

`tests/harness.nu` and `tests/css/judge.test.mjs`, part of `mise run test`, check that the test scripts fail when they
should.

`test:cursor` moves your real pointer and `test:tsan` slows the whole Mac. If someone's using it, ask first.

To measure performance, use `mise run bench` or `mise run bench:canvas`. See [tests/bench](tests/bench/README.md).

## The GPU

Too many processes drawing at once freeze the Mac, so tests wait for one of 6 slots: locks in the user's temporary
folder, the same for every checkout and shell. 5 are for anything that draws; the sixth is only for CLI commands, whose
app may hold one of the 5. After 3 minutes without a slot a test fails and says who to look for.

- **Covered:** the apps and CLI commands of `test:headless`, `test:board`, `test:e2e` and `test:tsan`; the renderer's
  and instances' tests in `test`; each Chrome and `css-test` of `test:css` and `test:css-generated`.
- **Not covered:** `bench`, `test:cursor`, `tools/`, and `build/css-test` or `build/designobo-fast` run by hand.

To run something else that draws, put `tools/gpu-slot.nu` before it, and in Nu use `with-gpu-slot-for`, which ends what
hangs before it keeps the slot from the others. The numbers are in `src/testing.odin` and
`tools/lib.nu`. Don't raise them.

## Headless tests

Each file in `tests/headless/cases` is one test. To run only some, give the start of their names:

```sh
mise run test:headless                 # all of them
mise run test:headless undo            # names starting with "undo"
mise run test:headless note-write svg  # note-write, and names starting with "svg"
```

How they run (`tests/lib.nu`, `tests/headless/lib.nu`):

- Time is virtual: the app's clock jumps over its waits and animations, so how long `idle` took says nothing. To see
  that the app comes to rest use `settles`, which every case ends with, or `frames-over`. `wait-real` waits for real;
  use it only for what really takes time, like a video.
- A case whose app takes no `shot:`, exports nothing and plays no video runs the app without a GPU (`needs-gpu`). That
  doesn't exercise the real Metal pipelines. The other cases, the CLI's `screenshot` and `board`, `test`, `test:css`
  and `test:e2e` do.
- The database never waits for the disk, and each test's app listens on its own ports.
- `HEADLESS_JOBS` is how many cases run at once in all: one per core unless set.

Tests run in parallel, each with its own app and database. Results are in `build/test/headless/<name>`:

- `failures`
- `steps.log`: each step and the app's answer
- `app.log`
- screenshots

To add a test, create `tests/headless/cases/<area>-<what>.nu`. Helpers are in `tests/headless/lib.nu`, and
`src/script.odin` lists the steps you can send to the app.

If the app asks for a file, answer with `pick-file`. Closing a real file dialog makes your hidden Dock pop up.

## CSS tests

```sh
mise run test:css paint/    # only fixtures starting with "paint/"
mise run test:css -keep     # save images for passing fixtures too
mise run test:css -update   # save the current results as the new baseline
```

Needs Google Chrome. It draws in 4 parts at once. A fixture fails if it's new or does worse than in `tests/css/baseline.json`. Before you run
`-update`, check the images in `build/css/out`: ours, Chrome's and the difference.

`tests/css/hunt` holds 1,413 more, found while hunting for bugs. They take a few minutes, so they only run when you ask
for them, with `mise run test:css hunt`. Do it before a release and after layout changes.

A fixture in `tests/css/instances` starts with its components and places them, which Chrome draws as plain divs:

```html
<!-- 300x100 -->
<template data-component="Item" style="width: 100px; height: 40px"><p>Text</p></template>
<Item data-name="a" style="flex-shrink: 0"/>
```

### Generated cases

`mise run test:css-generated` tries every CSS property we support with every kind of value, in every kind of parent, on
every kind of element, and on components, styled in their root and where they're placed. Then it adds random mixes.

```sh
mise run test:css-generated               # all of them: about a minute, 5 when Chrome has to redraw them
mise run test:css-generated matrix-flex/  # one group
mise run test:css-generated -update       # save the cases that differ now as known
```

It fails when a case that isn't in `tests/css/generated-known.json` differs from Chrome, and prints which. It also fails
when a sheet couldn't be measured, and `-update` then records nothing. To see one, run
`./build/css-test <sheet> -keep` and look in `build/css/out`.

When you support a new property or value, add it to the tables in `tests/css/generate.mjs`.

## Instance tests

`tests/instances`, part of `mise run test`, draws every CSS property on a component instance, on the same div and on the
instance once detached, and fails when they differ. A new property needs a case in `PROP_CASES`, or a reason in `NO_CASE`.

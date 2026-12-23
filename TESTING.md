# Testing

No CI runs these tests, so they only run when you start them.

## When to run what

- **While working:** `mise run check`, `mise run test`, and the headless tests that cover your change, by name.
- **Before merging into main:** `mise run check`, `mise run test` and the whole `mise run test:headless`, once. Add the
  others below when your change touches what they check.
- **Before a release:** all of that, plus `mise run test:css`, `mise run test:board`, `mise run test:e2e` and
  `mise run test:e2e-asan`.

Don't run the whole headless suite after every edit: it starts the app several times per test.

| Command | What it checks | When |
|---|---|---|
| `mise run check` | Types, in the app, the test tools and the Nu scripts | Every change |
| `mise run test` | Design engine, database and renderer code, without opening the app | Every change |
| `mise run test:headless` | The real app, hidden: UI, CLI, undo, notes, video | By name while working, all of it before merging |
| `mise run test:css` | Our renderer against Chrome | After renderer or CSS changes |
| `mise run test:board` | The board commands: flows, notes, pointers | After board changes |
| `mise run test:e2e` | One long session, then reopening to check what was saved | Before a release |
| `mise run test:e2e-asan` | The same session, looking for memory bugs | Before a release |
| `mise run test:tsan` | Data races, in the renderer's tests and the headless ones; takes minutes | After changing what threads share |
| `mise run test:cursor` | The pointer's shape while hovering and dragging | After cursor changes |

For speed there are `mise run bench` and `mise run bench:canvas`, see [tests/bench](tests/bench/README.md).

## Tests that disturb the Mac

Ask before running these while someone is using it:

- `test:cursor` shows the app's window and moves the real pointer for a few seconds.
- `test:headless` makes a hidden Dock pop up, because of `video-files`: it closes a real file dialog, and SDL then
  activates the Dock. Any run that includes `video-files` does it, so `test:tsan` does too.
- `test:tsan` is heavy on the machine.

## Headless tests

Each file in `tests/headless/cases` is one test. Pass the start of one or more names to run only those:

```sh
mise run test:headless                 # all of them
mise run test:headless undo            # the ones starting with "undo"
mise run test:headless note-write svg  # note-write, and the ones starting with "svg"
```

Each test gets its own app and database, so they run in parallel. What one did is in `build/test/headless/<name>`:
`failures`, `steps.log` with every step and its answer, `app.log`, and its screenshots.

To add one, put a `.nu` file in `cases`, named after the area it covers. Its helpers are in `tests/headless/lib.nu`, and
the steps it can send to the app are in `src/script.odin`.

## CSS tests

```sh
mise run test:css paint/    # only the fixtures starting with this
mise run test:css -keep     # save every fixture's images, not only the failures'
mise run test:css -update   # record the current results as the baseline
```

It needs Google Chrome. A fixture fails when it gets worse than `tests/css/baseline.json`, or is new. Look at the images
in `build/css/out` (ours, Chrome's and the difference) before using `-update`.

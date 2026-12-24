# Testing

There's no CI. Nothing gets tested unless you run it.

## When to run what

- **While working:** `check`, `test`, and the headless tests for your change.
- **Before merging into main:** `check`, `test`, and all the headless tests, once.
- **Before a release:** everything above, plus `test:css`, `test:board`, `test:e2e` and `test:e2e-asan`.

The full headless suite is slow. Don't run it after every edit.

| Command | What it checks | Also run after changing |
|---|---|---|
| `mise run check` | Type errors in the app, test tools and Nu scripts | |
| `mise run test` | Design engine, database and renderer, without opening the app | |
| `mise run test:headless` | The real app, hidden: UI, CLI, undo, notes, video. Also that the shipped app links | |
| `mise run test:css` | Our renderer against Chrome | The renderer or CSS |
| `mise run test:board` | Board commands: flows, notes, pointers | The board |
| `mise run test:e2e` | A long scripted run, then reopens the app to check what was saved | |
| `mise run test:e2e-asan` | The same run, looking for memory bugs. Needs Homebrew's `llvm@22` | |
| `mise run test:tsan` | Data races in the renderer and headless tests. Takes minutes | What threads share |
| `mise run test:cursor` | The pointer's shape while hovering and dragging | The cursor |

`test:cursor` moves your real pointer and `test:tsan` slows the whole Mac. If someone's using it, ask first.

To measure performance, use `mise run bench` or `mise run bench:canvas`. See [tests/bench](tests/bench/README.md).

## Headless tests

Each file in `tests/headless/cases` is one test. To run only some, give the start of their names:

```sh
mise run test:headless                 # all of them
mise run test:headless undo            # names starting with "undo"
mise run test:headless note-write svg  # note-write, and names starting with "svg"
```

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

Needs Google Chrome. A fixture fails if it's new or does worse than in `tests/css/baseline.json`. Before you run
`-update`, check the images in `build/css/out`: ours, Chrome's and the difference.

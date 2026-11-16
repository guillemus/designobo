# Designobo Desktop

A native macOS design app in Odin: a dashboard of projects and an infinite canvas editor with
pages, layers and an inspector. It draws with the same renderer as the web app (`src/render`, a
copy of `renderer/src` on the SDL GPU API over Metal) and keeps everything in one SQLite file.

## Run it

```sh
mise run dev     # debug build (~0.5 s), seeds build/dev.db from the fixtures, opens the app
```

Like systemv2 it links Homebrew's SDL3 (`brew install sdl3`), and mise brings Odin and naga.
The first build also compiles the renderer's native libraries, resvg among them, so it needs
cargo (rustup). `mise run run` opens your real library (`~/Library/Application Support/Designobo/library.db`).

| Task | What it does |
| --- | --- |
| `build` | Optimized app into `build/designobo`, which is also the agent CLI |
| `dev` | Build and run on `build/dev.db`, seeded when empty |
| `check` | Type-check (`-vet-unused -strict-style`), check `gpu.metal` matches `gpu.wgsl` |
| `test` | The design engine's tests (`src/design`); `UPDATE_GOLDEN=1` rewrites `src/design/testdata` |
| `link` | Development, macOS: link `~/.local/bin/designobo` to `build/designobo` |
| `e2e` | Scripted session on a fresh library, with assertions; shots and video in `build/test/e2e` |
| `control` | The app hidden, for `build/designobo ctl` to drive |
| `session` | A recorded session to drive and watch afterwards (`tools/session`, below) |
| `msl` | Regenerate `src/render/gpu.metal` after changing `gpu.wgsl` |

## Using it

- Dashboard: click a card to open it, right-click it or use its "…" button to rename, duplicate
  or delete it, ⌘N for a new project. The star adds it to Favorites, and so does dragging any card into them (drag to reorder, drag out to remove, Esc cancels).
  The sort button orders by last edited or name.
- ⌘K (or Search, or ⌘F on the dashboard) jumps to any project, page or frame by a few of its
  letters, and runs the main commands; a frame opens selected and in view.
- The mouse's back and forward buttons, or ⌘[ and ⌘], go back and forward between the places
  you've jumped to (projects, pages, the dashboard, ⌘K results), with their camera and selection.
- Canvas: scroll pans, ⌘-scroll or pinch zooms, space-drag or the Hand tool (H) pans.
- Click selects a frame, double-click goes one level deeper, Esc goes back up, Enter goes into the
  children (or edits text). ⌘-click picks the deepest layer, shift-click adds to the selection.
- A, R and T draw frames, rectangles and text; V is the move tool, C leaves a comment, F
  switches between Focus and Full.
- ⌘Z / ⇧⌘Z undo and redo, ⌘D duplicates, Delete removes, arrows nudge (shift for 10).
- ⇧1 or ⌘0 fits everything, ⇧2 zooms to the selection, ⌘= / ⌘- zoom in and out.
- Pages: + adds one, double-click renames, right-click deletes. Layers: click selects, the
  triangle expands. The inspector edits name, position, size, fill, radius, gap and padding, text
  size, weight, color and opacity.

Every change is saved as it happens. The camera of each page and the last open project come back
on the next launch.

## Agents: the CLI

This is a tool for agents to design with, and the CLI is how they do it: `designobo COMMAND`
runs it, before any window opens, and exits. It reads and writes the same library with the design
engine in `src/design` (a port of the web app's `internal/design`), so frames are HTML with inline
CSS, and every frame is a component other frames place by name. The open app
picks up its writes within half a second, and comments you pin in the app are what it reads.

```sh
designobo projects                         # ids, names
designobo ls 3                             # pages, frames, states, open comments
designobo comments 3                       # what you asked for
designobo tree 103 -depth 2                # layers with node ids
designobo new-frame 6 "Card" -w 360 -h 200
echo '<div style="padding:24px"><Badge/></div>' | designobo write 375
designobo styles 375 375-1 '{"gap":"12px"}'
designobo screenshot 375 -o card.png       # the app draws it hidden, alone, at 2x
designobo resolve 1 "Bigger headline"
```

`designobo help` lists every command; `mise run link` puts `designobo` on your PATH. Frames
placing components keep their design in `frames.source` (the canvas draws `doc`, expanded);
editing such a frame by hand in the app flattens it, so the CLI then sees plain layers.
Screenshots run the app itself, hidden.

## Driving it without a person

The app can be driven end to end without taking over the screen: it runs with a hidden window,
takes input from a script and renders shots and video from its own GPU target.

The quickest way to show or check something is a recorded session:

```sh
tools/session start                       # hidden app, fresh test designs, recording
tools/session do snapshot                 # what's on screen: e6 project "Fidelity loop" 1256,215 …
tools/session do "click:@Fidelity loop" idle "click:@frame:Landing" "click:@layer:Hero"
tools/session cli styles 103 1594-21 '{"font-size":"92px"}'   # an agent's edit, noted in the log
tools/session stop                        # prints the video, contact sheet and logs
```

It leaves `build/sessions/NAME/` with `video.mp4`, `video-sheet.png` (12 frames, to look the video
over without playing it), `video.log` (each step and what it said, at its time in the video) and
`app.log`. The video cuts the idle time between commands and records faster than it plays, a
ticker at the bottom shows the last steps (`ticker:off` for a clean demo, `caption:` for titles),
and a step aiming at nothing fails the command with `error: …`.

```sh
DESIGNOBO_DB=build/test/t.db DESIGNOBO_SEED=1 DESIGNOBO_HOME=1 \
DESIGNOBO_DO="open:Fidelity loop;idle;click:950,450;shot:build/test/a.png;state" ./build/designobo
```

Or keep one running and send it steps:

```sh
mise run control &
build/designobo ctl "open:Lumen" idle "shot:build/test/lumen.png" state
build/designobo ctl "record:build/test/pan.mp4" "pan:300,0,800" "zoom:80,700,450" stop
build/designobo ctl quit
```

Steps. A point P is `x,y` in window points (1440x900 by default) or `@target` from a snapshot:
`@e12` (its ref), `@Comments` (a label: exact, then its start, then anywhere in it),
`@layer:Hero` (with a role), `@Nav item#2` (the second match). Steps aiming at a target wait for
the screen to settle first.

| Step | |
| --- | --- |
| `snapshot` | List the buttons, fields, rows, layers, frames and nodes on screen, with refs and centers |
| `expect:@T` `expect:!@T` | Fail unless T is on screen (or isn't) |
| `shot:path.png` | Save the next frame |
| `glide:P[,ms]` `hover:P` | Move the pointer there smoothly |
| `caption:text` | Show a caption over the recording (empty clears it); recordings also show the pointer |
| `note:text` `log:text` `ticker:off\|on` | A line in the recording's log (a note shows in the ticker too); the ticker of recent steps |
| `bare:ID[=state]` | Draw frame ID alone, filling the window, remembering nothing (for `designobo screenshot`) |
| `record:path.mp4` / `stop` | Record a video (30 fps of app time, idle time cut), `path.log` and `path-sheet.png` |
| `click:P` `dbl:P` `rclick:P` `move:P` `down:x,y` `up:x,y` | Pointer input; while recording the pointer travels to P first |
| `back` `forward` | The mouse's side buttons |
| `drag:P,P[,ms]` | Press, glide there, release |
| `type:text` `key:cmd+z` | Keyboard (`enter esc tab backspace delete left … a-z 0-9 = -`, with `cmd+ shift+ alt+ ctrl+`) |
| `wheel:dx,dy[,x,y]` `zoom:dy,x,y` `pinch:scale,x,y` `pan:dx,dy,ms` | Scrolling and zooming |
| `notch:n[,x,y[,1]]` | A mouse wheel's notches, which glide (1: with ⌘, zooming) |
| `home` `open:name` `page:name` `select:id,…` `tool:move\|frame\|rect\|text\|hand` `fit` `size:WxH` | Shortcuts |
| `wait[:ms]` `idle` | Wait, or wait until images and fonts are in and nothing animates |
| `state` `layers` `quit` | Print where the app is and what is selected, print the layer tree, quit |

Environment: `DESIGNOBO_DB` (library file), `DESIGNOBO_SEED=1` (seed an empty library from
`DESIGNOBO_FIXTURES`, default `tests/fixtures`), `DESIGNOBO_HOME=1` (start on the dashboard),
`DESIGNOBO_SIZE=WxH`, `DESIGNOBO_SHOW=1` (show the window while scripted),
`DESIGNOBO_CONTROL=1` (listen on 127.0.0.1:47431 for `ctl`).

## Seed designs

`tests/fixtures` holds ten projects from the dev database (373 frames, instances expanded) and the
images they show, shrunk to 1600 px. They are static: the tool that exported them lived in the
web app's repo.

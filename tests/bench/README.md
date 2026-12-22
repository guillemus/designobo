# Render benchmark

How long the renderer takes per kind of design, offscreen on Metal at 2x, and whether that got worse.

```sh
mise bench                     # compare with baseline.json
mise bench --against main      # compare with another commit, both measured now
mise bench table glass         # only the cases that start with these
mise bench --update            # record the results as baseline.json
mise bench --shots             # save what each case draws, to check it by eye
```

It exits with 1 when something got worse. Use `--against` to judge a change: it alternates the two
builds, so a busy or warm machine slows both. The baseline catches drift; its times only compare on
the machine that recorded them, its counts on any.

- `open_ms`: load, lay out and draw until final, in a new process: cold fonts, glyphs and images.
  The fastest of the runs; the other times are medians.
- `load_ms`: parse the stored HTML and expand its components.
- `layout_ms`: lay it all out again, with its text already shaped.
- `draw_ms`: CPU time to record the design's draw commands again.
- `zoom_ms`: CPU time per frame while zooming from 1x to 2x.
- `gpu_ms`: GPU time of a frame.
- `nodes`, `instances`, `draw_calls`: what is drawn. They don't vary between runs, so any growth fails.

The cases are the files in `designs/`, one per kind of content, some real screens of the seed
(`seed_cases` in `run.nu`), and `board`, all of them on one page. To add one, put an HTML file in
`designs/` starting with its size, `<!-- 1280x900 -->`, and run `--update`.

Not measured here: the app around the renderer (below), or its own UI (`tools/ui-bench.nu`). Fonts are
the bundled ones; other families draw as Inter.

## The canvas

`mise bench:canvas` runs the whole app, its window hidden, on three generated pages and times what you
do on them. It takes the same options.

```sh
mise bench:canvas                     # compare with canvas/baseline.json
mise bench:canvas --against main      # compare with another commit
mise bench:canvas big                 # only one page
```

- `screens`: 120 of the seed's screens.
- `board`: the same, with arrows, notes and sections. What it takes over `screens` is their cost.
- `big`: 600 screens with all of that. From 500 the renderer draws cached pictures.

Opening a page:

- `first_ms`: until its first frame.
- `open_ms`: until every screen in view is drawn, sharp or not.
- `rest_ms`: CPU time in one second with nothing happening. The script's own waiting is about 95 of it;
  a lot more means the page never settles.
- `memory_mb`: the app's memory footprint then.

Each action has the CPU time of its frames on the main thread, `typical_ms` (the median), `p95_ms` and
`worst_ms`, and `gpu_ms`, the average GPU time of a frame. At 120 Hz a frame has 8.3 ms.

- `pan-far`, `pan`: with many screens in view, and at 50%.
- `zoom`: in from the whole page and back.
- `drag`: a frame. `type`: in a text. `hover`, `select-all`.
- `rewrite`: another process rewrites a screen in view, as an agent does. `shown_ms` is how long until
  it's drawn; up to 50 of it is the app's wait between looks at the database.
- `add`, `rename`, `delete`: another process does that to a screen in view. One screen in seven here has
  tags such as `<num>`, which could name a component, so these are drawn again too, in the background.

For `hover`, `select-all`, `type` and another process's writes a frame is the slowest one after each
step. `drag` and `type` fail when the frame didn't move or the text didn't change.

`canvas/board.sql` makes the pages; `actions` and `steps` in `canvas.nu` are what runs on them.

# home

The screens outside the editor, and what opens over any screen: the dashboard (`board`), the welcome
and the setup of agents (`onboarding`), the rules (`rules`) and the dialogs that ask (`dialogs`).
[SCREENS.md](../SCREENS.md) says how a screen's package works in general.

## What the window's loop does

- `start` once, when the window's size is known: it opens the welcome the first time, else the last
  project or the dashboard.
- `leading` is how much of the window's left the traffic lights take.
- `tick` once a turn, before the canvas is drawn. After it, `jobs_take` gives work for a thread
  (`job_run`), whose results go to `job_done`, and `page_delete_take` a page for `panels.delete_page`.
- `key` gets the keys nothing took.
- `draw_with` draws the screen. `top` is at the right of the dashboard's top bar, as wide as
  `top_room` at most, and `banner` is under its tabs. `draw_over` draws the menus and the dialogs.

## Covers

Only the renderer can draw projects and themes, so they're on the canvas's texture, which shows
nothing else on the dashboard. `sheet_fill` gives each card in sight, and in a row above and below,
a cell of it. The loop then:

1. Makes the texture as big as `sheet_size` says, or as the window without one.
2. Clears it with nothing (`kit.CLEAR`) on the dashboard, as the covers' corners are round.
3. Calls `canvas_paint` instead of drawing the page.
4. Waits for the frame if `sheet_moved` says that cells hold other cards.
5. Puts the parts that `sheet_parts` says (`Shell.part`) in `covers`.

The cards show them as any image, so they scroll and clip with the rest. A cell is a whole number of
pixels and a fixed part of the texture, as the shell keeps a limited number of parts.

A favourite being dragged has a place of its own under the cells (`ghost_paint`): `ui` can't turn
anything on the Mac, so the renderer draws the card tilted, with its shadow and its words.

The welcome's animation and the setup's backdrop are drawn on the same texture, as big as the window.

## Setting up agents

`library.setup_run` waits for other programs, so it's a `Job`. Test it only with a scratch HOME.

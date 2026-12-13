---
name: design-loop
description: Run the eval-loop skill on Designobo screens. Use when the user says "eval loop" or "design loop" on a Designobo project, page or frame.
---

# Design loop

Follow the eval-loop skill. This only adds how to work on Designobo screens. Run designobo as the designobo skill says; for the installed app from this repo, `env -u DESIGNOBO_DB designobo`.

## Copies

Fix copies, never the user's frames or components. The copies go on one new page.

1. `designobo pages new PROJECT "Eval loop · NAME"`.
2. Copy each frame: `nu SKILL_DIR/copy-frame.nu FRAME PAGE "NAME · loop" -x X -y 0`. It keeps root styles and components; a component that no longer exists becomes a pink "Missing component" box, as the app draws it.
3. Copy the components the screens place (`designobo html COPY` lists their tags) the same way as "NAME loop", then point the copies at them: `nu SKILL_DIR/swap-component.nu COPY EditorPanel EditorPanelLoop`. Screenshot before and after: `magick compare -metric AE` must be 0.

Run the .nu helpers from outside the designobo repo: there, mise's `nu` sets `DESIGNOBO_DB` to the dev database.

## Loop

- Judges see screenshots of the same frames every round, in the screenshot folder: `designobo screenshot ID -o DIR/NAME.png`. Add a frame only when a fix made a new state.
- Screenshot the reference frames there too.
- Off limits by default: layout structure, brand, content.
- Fix the copies with `write`, `styles` and `text`.
- Tell judges to measure in the screenshots (px, colour, size), cropping and zooming with magick.

Finish with `[Open in Designobo](designobo://projects/PROJECT_ID?frames=IDS)` (numeric ids). In T3 Code, link `https://designobo.com/open/projects/PROJECT_ID?frames=IDS` instead.

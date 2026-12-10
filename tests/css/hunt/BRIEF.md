# Bug-hunt fixtures

Designobo is a design app that draws HTML/CSS with its own layout engine. A test draws each
fixture in Designobo and in Chrome and compares the box of every `data-name` element. We want
fixtures where Designobo gets layout WRONG. Example of a real bug found this way: with
`justify-content: center`, content wider than its box spilled only to the right in Designobo,
evenly to both sides in Chrome.

Your job: write small, adversarial fixtures for your area. Push edge conditions: overflow,
zero or negative free space, min/max clamps, conflicting constraints, nesting, combinations of
properties. Each fixture checks one idea. Don't run anything; only write files.

## Format (follow exactly)

- Path: `/Users/guillem/projects/designobo/.claude/worktrees/spill-bug/tests/css/hunt/<area>-<nn>-<slug>.html`
  (`nn` is 01, 02, ...; slug is a few lowercase words with dashes).
- First line: the frame size as `<!-- 360x240 -->` (at most 480x360).
- Then plain HTML with inline `style` only. No `<style>`, scripts, images, classes, or external URLs.
- The frame is the root: Chrome wraps your HTML in a box of that size with `display: flex;
  flex-direction: column`, `box-sizing: border-box` on everything, and margin and padding reset
  to 0 on every element. Set margins and padding explicitly when you want them.
- Put `data-name="..."` on every element whose position or size matters. Names are unique within
  the file, lowercase with dashes.
- Give boxes solid hex backgrounds (`background: #3b82f6`) so they are visible.
- Use px sizes (percentages only where your area is about them).
- Avoid text unless your area is about text. When you need text use `<p style="margin: 0;
  font: 400 14px/20px Inter">Short words</p>`, and keep it short.
- Use only common CSS: display flex/grid/block, flex-*, gap, justify-*, align-*, grid-template-*,
  grid-column/row, width/height/min-/max-, padding, margin, border, border-radius, position
  absolute/relative with insets, overflow, box-sizing, aspect-ratio, calc(). No floats, tables,
  transforms, or reverse directions.

## Example

```html
<!-- 360x120 -->
<div data-name="box" style="display: flex; justify-content: center; width: 120px; height: 40px; margin: 20px 0 0 120px; background: #e2e8f0">
  <div data-name="wide" style="width: 200px; height: 24px; flex-shrink: 0; background: #3b82f6"></div>
</div>
```

## Report

When done, reply with only the list of files you wrote, one line each: file name, then what
it tests in a few words.

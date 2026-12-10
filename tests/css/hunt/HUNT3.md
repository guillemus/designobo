# Bug hunt, wave 3: write fixtures, run them, find root causes

Designobo draws HTML/CSS with its own layout engine (`src/render/layout.odin`, `src/render/grid.odin`,
`src/render/text.odin`; CSS is parsed into nodes in `src/design/`, mainly `compute.odin` and `build.odin`).
A test draws each fixture in Designobo and in Chrome and compares the box of every `data-name`
element. Chrome is right by definition.

Repo (a git worktree; stay inside it): `/Users/guillem/projects/designobo/.claude/worktrees/spill-bug`

Your job: find NEW layout bugs in your area, ones not in the known list below.

## 1. Write fixtures

Follow `tests/css/hunt/BRIEF.md` for the format, except the file name is
`tests/css/hunt/w3<letter>-<nn>-<slug>.html` (your letter is in your prompt). Write 25-35 small,
adversarial fixtures, each checking one idea. Look at the existing fixtures in `tests/css/hunt/` for
your area first so you don't repeat them.

## 2. Run them

From the repo root:

```
node tests/css/chrome.mjs hunt/w3<letter>
./build/css-test-scout hunt/w3<letter>
```

Use `./build/css-test-scout`, never `./build/css-test` and never build anything: another agent is
changing and rebuilding the source. Every fixture says FAIL "not in baseline.json"; ignore that. What
matters are the `. box <name>: chrome x .. y .. w .. h .., canvas ...` lines (boxes that differ) and
`. write_html:` lines (Designobo warned that it doesn't support something). To rerun one fixture:
`./build/css-test-scout hunt/<name>`.

## 3. Triage

For every fixture with box differences decide: **bug** (no warning, different layout), **unsupported**
(explained by a `write_html:` warning), or **noise** (under ~2px from text metrics). Skip fixtures fully
explained by a known cause (below). For new bugs, find the root cause: the smallest repro (write it as
`tests/css/hunt/min-w3<letter>-<slug>.html` and run it), and the place in the code that is wrong. Many
fixtures share a cause; group them. If a fixture finds nothing, that's fine: try a different angle and
write more fixtures. Aim for real bugs, not count.

Don't edit anything except your own new files in `tests/css/hunt/`.

## Known causes (don't report these again)

1. justify-content center/end clamped negative free space (fixed).
2. Flex columns never apply flex-shrink.
3. Flex column items have no automatic min-height (min-height: auto = content height).
4. `box-sizing: content-box` silently ignored.
5. Absolute child % width/height uses the parent's border box, not padding box.
6. Absolute child % insets use the parent's content box, not padding box.
7. Absolute child with no insets ignores parent padding and flex/grid alignment (static position).
8. Fractional borders not snapped to whole px.
9. A flex-grow item's own width is dropped when its parent hugs (measures 0).
10. flex-grow sum below 1 still shares all free space.
11. aspect-ratio derives the other side before min/max clamps.
12. aspect-ratio item with definite height shrinks below it in a flex row.
13. Wrapping row max-content width is the widest item instead of the sum.
14. % height under a stretched flex item (definite cross size) resolves to 0.
15. Block margins never collapse.
16. Wrapped flex lines never stretch to fill a definite container height.
17. px line-height stored as a rounded ratio: baseline rows 1px off.
18. Grid rows never shrink below content, even for overflow:hidden or min-height:0 items.
19. `overflow: clip` treated as `hidden` (loses automatic minimum size).
20. A content-sized child of a column/block is clamped to the container width, ignoring its min-content.
21. A stretched flex item with aspect-ratio and one fixed side keeps the ratio instead of stretching.
Also known as unsupported: align-content on wrapping rows, different row/column gaps on wrapping rows,
fit-content() tracks, grid-auto-columns/flow column/dense, max-height %, negative calc widths,
absolute children with grid-area, semibold Inter measuring 0.65% wider.

## Report (your whole reply)

For each NEW root cause:
- **Title**: one line, what Designobo gets wrong.
- **Repro**: the min- fixture name plus its HTML inline (a few lines).
- **Chrome vs Designobo**: the numbers for one box.
- **Code**: file:line and why it's wrong ("not found" if you couldn't pin it).
- **Fixtures**: which of yours show it.
- **Confidence**: high / medium / low.

Then one line each for warnings you saw that look wrong or too broad. Keep it short.

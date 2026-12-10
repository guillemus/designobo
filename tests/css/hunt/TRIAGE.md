# Triage of bug-hunt failures

Designobo draws HTML/CSS with its own layout engine (`src/render/layout.odin`, `src/render/grid.odin`;
CSS is parsed into nodes in `src/design/`). A test draws each fixture in Designobo and in Chrome
and compares the box of every `data-name` element. Chrome is right by definition.

Repo (a git worktree; stay inside it): `/Users/guillem/projects/designobo/.claude/worktrees/spill-bug`

- Fixtures: `tests/css/hunt/<name>.html` (first line is the frame size).
- Results of the last run: `build/css/hunt.log`. Each fixture has a header line
  `[n/N ...] FAIL hunt/<name> ...` followed by lines like
  `. box <data-name>: chrome x .. y .. w .. h .., canvas x .. y .. w .. h ..` and
  `. write_html: <warning>` when Designobo said it doesn't support something.
- Re-run one fixture: `./build/css-test hunt/<name>` (prints the same lines).
- Make a smaller repro: write `tests/css/hunt/min-<group>-<slug>.html`, then run
  `node tests/css/chrome.mjs hunt/min-<group>-<slug>` followed by `./build/css-test hunt/min-<group>-<slug>`.
  Use your group letter in the file name so you don't clash with other agents.
- Don't edit anything else: no source code, no other fixtures, no builds.

## For each fixture in your list

1. Read the fixture and its log lines.
2. Decide which it is:
   - **bug**: Designobo accepts the CSS without a warning and lays it out differently from Chrome.
   - **unsupported**: the difference comes from something Designobo warned about (`write_html:` line).
   - **noise**: sub-pixel or text-metric differences that don't matter (under ~2px from font rounding).
3. For bugs, find the root cause: the smallest CSS that shows it (make a min- repro when the
   fixture is busy), and the place in the code that is wrong (file:line and the reason).

Many fixtures share one root cause. Group them.

## Report (your whole reply)

For each root cause:
- **Title**: one line, what Designobo gets wrong, in plain words.
- **Repro**: the smallest HTML (inline in the reply, a few lines) or the min- fixture name.
- **Chrome vs Designobo**: the numbers for one box.
- **Code**: file:line and why it's wrong. Say "not found" if you couldn't pin it.
- **Fixtures**: every fixture from your list with this cause.
- **Confidence**: high / medium / low.

Then list the fixtures you judged unsupported or noise, one line each with the reason.

## Root causes already known (skip a fixture when one of these fully explains it; say which)

1. justify-content center/end clamp negative free space (fixed in this worktree).
2. Flex columns never apply flex-shrink (layout.odin column branch of `place`).
3. Flex column items have no automatic min-height (min-height: auto = content height).
4. `box-sizing: content-box` silently ignored (compute.odin IGNORED_PROPS).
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
15. Block margins never collapse (siblings, negatives, parent/child, empty blocks).
16. Wrapped flex lines never stretch to fill a definite container height (align-content normal).
17. px line-height stored as a rounded ratio: baseline rows 1px off.

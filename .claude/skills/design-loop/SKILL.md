---
name: design-loop
description: Improve existing Designobo screens with a judge-and-fix loop. Fresh Opus judges score frozen questions from 0 to 10 and run a blind A/B against the last round; you fix copies of the frames; repeat until the stop rule. Use when the user says "use design loop", "design loop" or "designloop" on a Designobo project, page or frame, or asks for subagents to judge and iterate on Designobo screens. Not for designing a new screen from scratch or a single small fix.
---

# Design loop

Adapted from [designloop](https://github.com/mubarakmarafa/designloop) (MIT). Each round: capture the same screens, let fresh judges score them from 0 to 10 against fixed questions, fix what scores low, repeat.

Run designobo commands as the designobo skill says (`designobo help design`, `help present`). For the user's installed app from the designobo repo, run `env -u DESIGNOBO_DB designobo`.

## Rules

- Judges never fix and the fixer never judges. You are the fixer; judges are subagents.
- Judges are fresh each round: a new subagent that gets the files, not the conversation.
- The capture set is fixed: the same frames every round. Add one only when a fix made a new state.
- Never edit the user's frames or components. Work on copies on a loop page.
- The questions are frozen after the user approves them. Changing them resets the loop.

## 1. Brief

Ask in one AskUserQuestion call only what the user's message didn't answer:

- **Goal and mode:** polish (tighten what's there; the look stays) or art direction (move toward the references; bigger change). Polish by default.
- **Off limits:** what must not change. Default: layout structure, brand, content.
- **References:** frames or images to compare against, and what they like in each.
- **Stop:** target score (default 9) and round cap (default 3), and the user's own score out of 10 for today's screens.

## 2. Set up

1. Make a working folder in the scratchpad with `BRIEF.md` (the answers above), `refs/` and `round-0/`.
2. `designobo pages new PROJECT "Design loop · NAME"`. Everything goes on this page.
3. Copy each frame in scope with `nu SKILL_DIR/copy-frame.nu FRAME PAGE "NAME · loop" -x X -y 0`. It keeps the root styles and components; a component that no longer exists becomes a pink "Missing component" box, as the app draws it.
4. Screenshot every reference: `designobo screenshot ID -o refs/NAME.png`. Note in `refs/README.md` what the user likes about each. Pick 4–8 that show the same kinds of screens, not all of them.
5. Copy the components the screens place (`designobo html COPY` lists their tags) with copy-frame.nu as "NAME loop", then point the copies at them: `nu SKILL_DIR/swap-component.nu COPY EditorPanel EditorPanelLoop`. Screenshot before and after: `magick compare -metric AE` should be 0. Never write to the original components.

Run the .nu helpers from the working folder, not from inside the designobo repo: there, mise's `nu` sets `DESIGNOBO_DB` to the dev database.

## 3. Questions

Spawn one Opus subagent (Agent tool, `model: opus`) to write the questions. Give it BRIEF.md, the round-0 screenshots and refs/. It writes `QUESTIONS.md`: 3–4 groups of 4–6 questions, for example layout and spacing, type and colour, clarity for a first-time user, and against the references. Each question:

- names one thing a judge can check in a screenshot ("Do the right panel's section titles share one size and weight?"), not a vibe;
- is specific to these screens, not a generic checklist;
- is worded so 10 means nothing to fix.

Judges score each question on this scale, which goes at the top of QUESTIONS.md:

- **10** nothing to fix; as good as the best reference
- **8** one small nit only a designer would notice
- **6** a flaw a user would notice
- **4** several flaws, or one that looks broken
- **2** wrong almost everywhere
- **0** missing or broken

Odd numbers fall between. A group's score is the mean of its questions; the round's score is the mean of the groups.

Put them on the loop page with `designobo note PAGE '...'`. The user approves or edits them, then they are frozen.

## 4. Round 0

1. **Planted flaw.** Copy one screen and break one thing a careful designer would catch (shift a panel 12px, drop text contrast, mismatch one radius). In `round-0/` the judges get this copy in place of its screen, so they can't spot it by diffing; keep the clean shot in `round-0-clean/` for the A/B. If no judge flags it, the questions or the brief are too loose: fix them before round 1. Delete the planted copy after.
2. **Judge.** One Opus subagent per question group, all at once, with the judge brief below. Each writes `round-0/judge-GROUP.md`.
3. **Score.** Compare the round's score with the user's number. If the judges say 8 while the user says 6, the questions or the anchors are too soft: tighten them before round 1.
4. **Findings.** Put every question below 8 on the page with `designobo new-findings PAGE FILE` (`COPY-LAYER | what breaks | detail | fix`, worst first). Add each round's screenshots with `add-image` so the page shows the history.
5. The user strikes what they disagree with (deletes the finding, or says so). Fix only what's left.

## 5. Loop

Each round N:

1. **Fix** the remaining findings on the copies with `write`, `styles` and `text`. Keep within the brief's off limits. Screenshot and look at each fix yourself.
2. **Capture** the same frames into `round-N/`.
3. **Judge** with fresh judges (same brief, plus last round's verdicts so they name regressions). Skip a group that scored 9 or more on every question when nothing it checks changed; keep its scores.
4. **A/B.** One fresh Opus judge sees round N-1 and round N of each screen, unlabelled, as A and B, and says which is better and why. Run it twice with the order swapped. Round N wins only if it wins both.
5. **Findings** on the page again, and the user strikes.
6. **Stop** when every group reaches the target and round N wins the A/B; or two rounds in a row gained less than 0.2; or at the cap. Otherwise go again.

Regressions come first in the next round. A score that moves 2 or more without a change on the screen is judge noise, not progress or a regression: don't count it, and re-ask that question with a new judge only if it blocks the stop rule.

## Judge brief

```
You are a design judge. You did not make these screens and you won't fix them.
Read BRIEF.md and refs/README.md. Look at every PNG in round-N/ (the screens) and refs/
(the references). Answer only the questions in group GROUP of QUESTIONS.md.
For each question: a score from 0 to 10 on the scale in QUESTIONS.md, the screen, and the
evidence (where, what you measured: px, colour, size). Below 10, say what is missing and
what 10 looks like in concrete terms. Use the anchors: 10 is rare, and a flaw a user would
notice is 6 at most. Measure, don't guess: crop and zoom with magick when needed.
End with the group's mean score.
[Round > 0: last round's verdict is in round-(N-1)/judge-GROUP.md. Keep its scale: raise a
score only for a fix you can point to, and list regressions.]
Also list up to 3 problems no question covers. Write round-N/judge-GROUP.md. Edit nothing.
```

## A/B brief

```
Two versions of the same screens: A/ and B/. Read BRIEF.md and refs/README.md.
Which is the better design for the goal, screen by screen and overall? Give the 3 biggest
differences and which side each favours. Answer A or B overall; no ties.
```

Copy the two rounds into `ab-1/A` and `ab-1/B`, then the swap into `ab-2/A` and `ab-2/B`, with file names that don't show the round.

## Finish

Tell the user briefly: the score per group and round (`5.8 → 7.4 → 8.9`), A/B results, what changed, what was left and why, and the link `[Open in Designobo](https://designobo.com/app/open?project=PROJECT&frames=IDS)`. The originals are untouched; applying the changes to them is the user's call.

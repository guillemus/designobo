# Agent benchmark

Runs headless Claude agents (`claude -p`) on small design tasks against a build of the CLI, then
scores whether they built from components or hard-coded copies.

    tools/agent-bench/build.nu HEAD base          # or a folder: build.nu ../my-worktree A
    tools/agent-bench/run.nu -n 5 base A          # 5 runs of each task per variant

Options: `-t "reuse extract"` picks tasks, `-j` sets parallel runs, `-o DIR` the output folder.
`BENCH_MODEL=sonnet` changes the model (Haiku by default, about $0.01 a run).

Each run gets its own copy of a starting project (`fixtures.nu`) and a `designobo` on its PATH
that logs every call. The skill (`assets/skill/SKILL.md`) is the same in every run; only the
binary changes.

`run.nu` ends with `score.py`: a table per variant and task, why each run failed, and a contact
sheet of the screens. Per run, the output folder has `calls.log`, `transcript.jsonl`,
`canvas.db` and `shots/`.

Tasks (`tasks/NAME.txt`: the starting project, then the prompt):

- **reuse**, **handoff**: use the components already in the project.
- **extract**, **team**: make a component for what repeats.
- **holdout**: left out of `run.nu` by default; run it at the end to check you didn't tune to
  the others.

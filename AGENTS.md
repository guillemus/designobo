# designobo

This is a port in odin from the web version at `../designobo.com`.

To find what's slow or what uses memory, see `tools/PROFILING.md`.

The development library (`tmp/dev.db`) is about 3 GB. Don't leave copies of it behind: clone it with
`cp -c` and delete the copy, with its `.views`, `-wal` and `-shm` files, before you finish.

Assume no backward compatibility, this project is very very new.

`tmp/` is a git-ignored local folder. It holds every library the app and the tools use, each named for what it's for: `dev.db` for development, `control.db` for `mise run control`, `e2e*.db` and `test-*.db` for the tests, `session-NAME.db` for `tools/session`, `onboarding.db` for `tools/onboarding.sh`. The user also keeps benchmark data and other loose files there: leave anything that isn't one of these libraries alone unless the user points you to it.

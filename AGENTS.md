# designobo

This is a port in odin from the web version at `../designobo.com`.

To find what's slow or what uses memory, see `tools/PROFILING.md`.

The library database (`build/dev.db`) is about 3 GB. Don't leave copies of it behind: clone it with
`cp -c` and delete the copy, with its `.views`, `-wal` and `-shm` files, before you finish.

Assume no backward compatibility, this project is very very new.

`tmp/` is a git-ignored local folder where the user keeps benchmark data and other loose files. Ignore it: don't read, search, write or clean it unless the user points you to something in it.

# designobo

- This is a port in odin from the web version at `../designobo.com`.
- Assume no backward compatibility, this project is very very new.
- To find what's slow or what uses memory, see `tools/PROFILING.md`.
- run `mise format` to format code.

There are two designobos:

- **Dev designobo**: this checkout, on `tmp/dev.db`.
- **Main designobo**: the installed app, on `main.db` in `~/Library/Application Support/Designobo`. To use it from here, run
  `env -u DESIGNOBO_DB designobo ...`, or it edits `tmp/dev.db`.

- `tmp/` holds the app's databases and the user's own files; leave what you didn't make alone. `tmp/dev.db` is about 3 GB: copy it with `cp -c`, and delete the copy (and its `-wal`, `-shm` and `.views` files) before you finish.

- Linux: `mise build:linux` builds an AppImage in Docker (`tools/linux`). `odin check src -target:linux_amd64` type-checks it from macOS. Code only macOS has goes in `*_darwin.odin`, with a `*_other.odin` beside it.

- When you add or remove a library or font that ships in the app, update `src/credits.odin` and put its license text in `lib/licenses/` (fonts: `assets/fonts/`).

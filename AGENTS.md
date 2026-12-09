# designobo

- This is a port in odin from the web version at `../designobo.com`.
- Assume no backward compatibility, this project is very very new.
- To find what's slow or what uses memory, see `tools/PROFILING.md`.
- run `mise format` to format code.

There are two designobos:

- **Main**, the installed app (`~/Library/Application Support/Designobo/main.db`). Use it by default: reports, artifacts and designs for the user go here. mise sets `DESIGNOBO_DB` to `tmp/dev.db` in this checkout, so run the CLI with `DESIGNOBO_DB="$HOME/Library/Application Support/Designobo/main.db" designobo …`.
- **Dev**, `tmp/dev.db`, for tests and development only.

- `tmp/` holds the app's databases and the user's own files; leave what you didn't make alone. `tmp/dev.db` is about 3 GB: copy it with `cp -c`, and delete the copy (and its `-wal`, `-shm` and `.views` files) before you finish.

- Scripted runs (`DESIGNOBO_DO`) of the dev build need `DESIGNOBO_HZ=60`. On a 120 Hz display it has no
  frame time left for text and pictures, so they never draw and `idle` gives up after 60 s.

- Don't edit `libs/` without asking first. dui and dsql changes go in their repos (`~/projects/dui`, `~/projects/dsql`); then run `mise libs:sync` to copy them into `libs/`.
- Import with collections, never relative paths: `libs:` is `libs/`, `app:` is `src/` (`import "libs:dui"`, `import "app:render"`).

- When you add or remove a library or font that ships in the app, update `src/credits.odin` and put its license text in `licenses/` (fonts: `assets/fonts/`).

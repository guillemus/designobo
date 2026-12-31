# designobo

- Run `mise run format` to format code. It formats the JavaScript files with prettier; Blood has no formatter yet.
- Run `mise run check` (type-check, lint, ObjC selectors, Nu scripts, schema) and `mise run test` while working.
- Read [TESTING.md](TESTING.md) before running or adding tests: it says which to run while working, before merging and before a release.

There are two designobos:

- **Main**, the installed app (`~/Library/Application Support/Designobo/main.db`). Use it by default: reports, artifacts and designs for the user go here. mise sets `DESIGNOBO_DB` to `tmp/dev.db` in this checkout, so run the CLI with `DESIGNOBO_DB="$HOME/Library/Application Support/Designobo/main.db" designobo …`.
- **Dev**, `tmp/dev.db`, for tests and development only.

Designobo is a Blood workspace at the repository root (`workspace.blood`), with its packages in the folders beside it. SQLite (`db/c/sqlite3.c`) is compiled directly by Blood via `db/package.blood`; the native libraries (FreeType, HarfBuzz, SheenBidi, libunibreak and resvg) are built from source by `deps/build.nu` during `mise run build:native`.

# designobo

- Run `mise run format` to format code.
- Read [TESTING.md](TESTING.md) before running or adding tests: it says which to run while working, before merging and before a release.

There are two designobos:

- **Main**, the installed app (`~/Library/Application Support/Designobo/main.db`). Use it by default: reports, artifacts and designs for the user go here. mise sets `DESIGNOBO_DB` to `tmp/dev.db` in this checkout, so run the CLI with `DESIGNOBO_DB="$HOME/Library/Application Support/Designobo/main.db" designobo …`.
- **Dev**, `tmp/dev.db`, for tests and development only.

- do not change libs/ code directly, ask permission first, because changes will be overwritten on next library version pull.

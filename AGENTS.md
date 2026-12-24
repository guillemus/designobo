# designobo

- Run `mise run format` to format code.
- Read [TESTING.md](TESTING.md) before running or adding tests: it says which to run while working, before merging and before a release.

There are two designobos:

- **Main**, the installed app (`~/Library/Application Support/Designobo/main.db`). Use it by default: reports, artifacts and designs for the user go here. mise sets `DESIGNOBO_DB` to `tmp/dev.db` in this checkout, so run the CLI with `DESIGNOBO_DB="$HOME/Library/Application Support/Designobo/main.db" designobo …`.
- **Dev**, `tmp/dev.db`, for tests and development only.

- This app mostly exists to exercise dui. You can change `libs/dui` or `libs/dsql` here to try things out. To keep a change, port it to `~/projects/dui` or `~/projects/dsql`, commit it there, then run `mise run libs:sync`. A sync overwrites anything that only exists here.

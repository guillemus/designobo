# designobo

- Run `mise run format` to format code.

There are two designobos:

- **Main**, the installed app (`~/Library/Application Support/Designobo/main.db`). Use it by default: reports, artifacts and designs for the user go here. mise sets `DESIGNOBO_DB` to `tmp/dev.db` in this checkout, so run the CLI with `DESIGNOBO_DB="$HOME/Library/Application Support/Designobo/main.db" designobo …`.
- **Dev**, `tmp/dev.db`, for tests and development only.

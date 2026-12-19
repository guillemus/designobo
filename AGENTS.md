# designobo

- Assume no backward compatibility, this project is very very new.
- To find what's slow or what uses memory, see `tools/PROFILING.md`.
- run `mise format` to format code.
- Before changing anything in `src/db`, read `src/db/AGENTS.md`.
- When you add or change a screen, menu or state, update its row in `tools/screens.nu` and run `mise run screens`. It shoots the app and updates the App screens page in Main.

There are two designobos:

- **Main**, the installed app (`~/Library/Application Support/Designobo/main.db`). Use it by default: reports, artifacts and designs for the user go here. mise sets `DESIGNOBO_DB` to `tmp/dev.db` in this checkout, so run the CLI with `DESIGNOBO_DB="$HOME/Library/Application Support/Designobo/main.db" designobo …`.
- **Dev**, `tmp/dev.db`, for tests and development only.

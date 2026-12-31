# Designobo

The local-first design canvas. A fast, open-source Mac app to design anything, by hand or with your favorite coding agent.

Free for personal use. Development is funded by [licenses](https://designobo.com/#pricing).

![Designobo's canvas with a website, a poster, a dashboard and two app screens](https://designobo.com/images/studio.webp)

## Install

[Download Designobo for macOS](https://github.com/guillemus/designobo/releases/latest/download/Designobo.dmg). It needs a Mac with Apple silicon and macOS 15 or later.

## Features

- **Design anything.** Apps, websites, presentations, posters and diagrams, all on one infinite canvas.
- **Bring your own agent.** Claude Code, Codex, Cursor, OpenCode, Gemini CLI or any agent that runs terminal commands can edit the canvas with the built-in CLI. No MCP setup.
- **Local-first.** Your projects live on your Mac and work offline. No account.
- **Fast.** Native code, no Electron.

## Build from source

You need a Mac with Apple silicon, Xcode's command line tools, [mise](https://mise.jdx.dev), [Nushell](https://www.nushell.sh), [Rust](https://rustup.rs) (pinned by `deps/resvg_ffi/rust-toolchain.toml`) and [Blood](https://github.com/anomalyco/blood/releases) 0.0.28 (the `toolchain` in `workspace.blood`).

```sh
git clone https://github.com/guillemus/designobo
cd designobo
mise trust
mise run build:app
open build/Designobo.app
```

## Contributing

Report bugs and share ideas in [issues](https://github.com/guillemus/designobo/issues), or open a pull request. See [`CONTRIBUTING.md`](CONTRIBUTING.md).

## License

The source is licensed under the [MIT License](LICENSE) and can be built and used for free, for both personal and commercial use.

The official signed app you download follows the [terms](https://designobo.com/terms): free for personal use, and $89/year for work after a 30-day trial.

The licenses of the bundled third-party libraries are in [`licenses`](licenses).

---
name: release
description: Release a new version of Designobo (picking the version number, running pre-release checks, and publishing with `mise run release`). Use only when the user explicitly asks to release.
---

# Release

## Picking the version

Check the latest stable tag: `git tag --list 'v*' --sort=-v:refname | head -n 1`.

- **3rd number (`X.Y.Z`, default):** Bug fixes, polish, toolchain/dependency updates, and small improvements. Always pick this unless told otherwise.
- **2nd number (`X.Y.0`):** A notable new user-facing feature or milestone (resets the 3rd number to `0`). Ask first if unsure.
- **1st number (`X.0.0`):** Only when the user explicitly asks for it (e.g. `1.0.0` launch; resets the 2nd and 3rd numbers to `0`).
- **Nightly:** Use `nightly` when the user asks for a nightly build.

## Steps

1. Be on `main` with a clean working tree (commit changes first if asked).
2. Run the pre-release suite from `TESTING.md`:
   - `mise run check`
   - `mise run test`
   - `mise run test:app`
   - `mise run test:css`
   - `mise run test:ffi`
3. Publish with `mise run release <version>` (optionally `--notes "<summary>"`).

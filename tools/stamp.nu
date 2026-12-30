#!/usr/bin/env nu
use lib.nu repo

# What every build carries. Only tools/release.nu sets APP_VERSION: a version, or "nightly".
export def build-stamp [] {
  cd $repo
  let version = $env.APP_VERSION? | default "dev"
  let dirty = (^git status --porcelain --untracked-files=no | str trim) != ""
  {
    version: $version
    build: (^git rev-list --count HEAD | str trim | into int)
    commit: ((^git rev-parse --short HEAD | str trim) + (if $dirty { "-dirty" } else { "" }))
    channel: (if $version in [dev nightly] { "nightly" } else { "stable" })
    released: ($env.APP_VERSION? != null)
  }
}

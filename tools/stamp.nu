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

# Prints the -define flags for odin build.
def main [] {
  let stamp = build-stamp
  # The g keeps Odin from reading an all-digit hash as a number; the app drops it.
  [
    $"-define:APP_VERSION=($stamp.version)"
    $"-define:APP_BUILD=($stamp.build)"
    $"-define:APP_COMMIT=g($stamp.commit)"
    $"-define:APP_CHANNEL=($stamp.channel)"
    $"-define:APP_RELEASED=($stamp.released)"
  ] | str join " "
}

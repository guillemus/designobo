#!/usr/bin/env nu
use lib.nu repo

# What every build carries. APP_VERSION is set by tools/release.nu only, which makes the build stable.
export def build-stamp [] {
  cd $repo
  let version = $env.APP_VERSION? | default "dev"
  let dirty = (^git status --porcelain --untracked-files=no | str trim) != ""
  {
    version: $version
    build: (^git rev-list --count HEAD | str trim | into int)
    commit: ((^git rev-parse --short HEAD | str trim) + (if $dirty { "-dirty" } else { "" }))
    channel: (if $version == "dev" { "dev" } else { "stable" })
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
  ] | str join " "
}

#!/usr/bin/env nu
use lib.nu repo

const identity = "Developer ID Application: Guillem Garcia Sans (4M58KVWA8M)"
const github = "guillemus/designobo"

# Builds a clean checkout of HEAD, signs and notarizes Designobo.dmg, then publishes it as the
# GitHub release the app updates from. The build number is HEAD's commit count.
# A version like 0.0.3 is a stable release. "dev" makes a dev-BUILD release and points the dev
# release, which the Dev update channel reads, at it.
def main [version: string, --notes: string = "Alpha release."] {
  cd $repo
  let dev = $version == "dev"
  let build = ^git rev-list --count HEAD | str trim | into int
  let tag = if $dev { $"dev-($build)" } else { $"v($version)" }
  if not $dev and ($version | parse -r '^\d+\.\d+\.\d+$' | is-empty) { error make {msg: $"version must look like 1.2.3 or be dev, not ($version)"} }
  if (^git status --porcelain --untracked-files=no | str trim) != "" { error make {msg: "commit or stash your changes first"} }
  if (^git branch --show-current | str trim) != "main" { error make {msg: "release from main"} }
  if (^git tag --list $tag | str trim) != "" or (^git ls-remote --tags origin $tag | str trim) != "" {
    error make {msg: $"($tag) already exists"}
  }
  ^git fetch origin main
  if (^git merge-base --is-ancestor origin/main HEAD | complete).exit_code != 0 {
    error make {msg: "main is behind origin/main, pull first"}
  }

  let tree = ^mktemp -d -t designobo-release | str trim
  ^git worktree add --detach $tree HEAD
  # Built from ~/projects/dui by libs:sync, not in git.
  cp libs/dui/libdui.a $"($tree)/libs/dui/libdui.a"
  mkdir $"($tree)/build"
  try {
    with-env {APP_VERSION: $version} {
      cd $tree
      ^mise run build
      ^nu tools/bundle.nu --release
    }
  } catch {|err|
    ^git worktree remove --force $tree
    error make {msg: $err.msg}
  }

  let dmg = $"($repo)/build/Designobo.dmg"
  let staging = $"($tree)/build/dmg"
  rm -rf $staging $dmg
  mkdir $staging
  ^ditto $"($tree)/build/Designobo.app" $"($staging)/Designobo.app"
  ^ln -s /Applications $"($staging)/Applications"
  ^hdiutil create -volname Designobo -srcfolder $staging -ov -format UDZO $dmg
  ^git worktree remove --force $tree
  ^codesign --sign $identity --timestamp $dmg

  print "notarizing, this takes a few minutes"
  let result = ^xcrun notarytool submit $dmg --keychain-profile notary --wait --output-format json | from json
  if $result.status != "Accepted" {
    ^xcrun notarytool log $result.id --keychain-profile notary
    error make {msg: $"notarization ($result.status)"}
  }
  ^xcrun stapler staple $dmg
  ^spctl --assess --type open --context context:primary-signature --verbose $dmg

  let latest = $"($repo)/build/latest.json"
  let sha = open --raw $dmg | hash sha256
  {version: $version, build: $build, sha256: $sha, tag: $tag} | to json | save -f $latest

  if $dev {
    ^git push origin main
    let head = ^git rev-parse HEAD | str trim
    ^gh release create $tag $dmg --prerelease --target $head --repo $github --title $"Dev build ($build)" --notes $notes
    # The dev release only points the Dev channel at the newest build. Its dmg copy is for apps
    # from before latest.json named the release.
    let channel = "Dev channel"
    let about = "The Dev update channel reads latest.json here. Each dev build is its own dev-BUILD release."
    if (^gh release view dev --repo $github | complete).exit_code != 0 {
      ^gh release create dev $dmg $latest --prerelease --target $head --repo $github --title $channel --notes $about
    } else {
      # latest.json last, so it never describes a dmg that isn't up yet.
      ^gh release upload dev $dmg --clobber --repo $github
      ^gh release upload dev $latest --clobber --repo $github
      ^git push --force origin HEAD:refs/tags/dev
      ^gh release edit dev --repo $github --title $channel --notes $about
    }
  } else {
    ^git tag $tag
    ^git push origin main $tag
    # A draft until both files are up, so releases/latest never lacks them.
    ^gh release create $tag $dmg $latest --draft --repo $github --title $"Designobo ($version)" --notes $notes
    ^gh release edit $tag --draft=false --latest --repo $github
  }

  print $"released ($version), build ($build): https://github.com/($github)/releases/tag/($tag)"
}

#!/usr/bin/env nu
use lib.nu repo

const identity = "Developer ID Application: Guillem Garcia Sans (4M58KVWA8M)"
const github = "guillemus/designobo"

# Builds, signs and notarizes Designobo.dmg, then publishes it as a GitHub release the app updates from.
def main [version: string, --notes: string = "Alpha release."] {
  cd $repo
  if ($version | parse -r '^\d+\.\d+\.\d+$' | is-empty) { error make {msg: $"version must look like 1.2.3, not ($version)"} }
  if (^git status --porcelain | str trim) != "" { error make {msg: "commit or stash your changes first"} }
  if (^git branch --show-current | str trim) != "main" { error make {msg: "release from main"} }

  let plist = "assets/Info.plist"
  let build = (^plutil -extract CFBundleVersion raw $plist | into int) + 1
  ^plutil -replace CFBundleShortVersionString -string $version $plist
  ^plutil -replace CFBundleVersion -string $"($build)" $plist

  ^mise run build
  ^nu tools/bundle.nu --release

  let dmg = "build/Designobo.dmg"
  let staging = "build/dmg"
  rm -rf $staging $dmg
  mkdir $staging
  ^ditto build/Designobo.app $"($staging)/Designobo.app"
  ^ln -s /Applications $"($staging)/Applications"
  ^hdiutil create -volname Designobo -srcfolder $staging -ov -format UDZO $dmg
  rm -rf $staging
  ^codesign --sign $identity --timestamp $dmg

  print "notarizing, this takes a few minutes"
  let result = ^xcrun notarytool submit $dmg --keychain-profile notary --wait --output-format json | from json
  if $result.status != "Accepted" {
    ^xcrun notarytool log $result.id --keychain-profile notary
    error make {msg: $"notarization ($result.status)"}
  }
  ^xcrun stapler staple $dmg
  ^spctl --assess --type open --context context:primary-signature --verbose $dmg

  let sha = open --raw $dmg | hash sha256
  {version: $version, sha256: $sha} | to json | save -f build/latest.json

  ^git commit -m $"Release ($version)" $plist
  ^git tag $"v($version)"
  ^git push origin main $"v($version)"
  ^gh release create $"v($version)" $dmg build/latest.json --repo $github --title $"Designobo ($version)" --notes $notes

  print $"released ($version): https://github.com/($github)/releases/tag/v($version)"
}

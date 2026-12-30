#!/usr/bin/env nu
use lib.nu repo
use stamp.nu build-stamp

const identity = "Developer ID Application: Guillem Garcia Sans (4M58KVWA8M)"

# --release signs with Developer ID and the hardened runtime, for notarizing; else ad-hoc.
def main [binary = "build/designobo", --release] {
  cd $repo
  let bundle = "build/Designobo.app"
  let contents = $"($bundle)/Contents"

  rm -rf $bundle
  mkdir $"($contents)/MacOS" $"($contents)/Resources"
  cp assets/Info.plist $"($contents)/Info.plist"
  let stamp = build-stamp
  let version = if $stamp.version in [dev nightly] { "0.0.0" } else { $stamp.version }
  ^plutil -replace CFBundleShortVersionString -string $version $"($contents)/Info.plist"
  ^plutil -replace CFBundleVersion -string $"($stamp.build)" $"($contents)/Info.plist"
  ^plutil -replace DesignoboVersion -string $stamp.version $"($contents)/Info.plist"
  ^plutil -replace DesignoboCommit -string $stamp.commit $"($contents)/Info.plist"
  ^plutil -replace DesignoboChannel -string $stamp.channel $"($contents)/Info.plist"
  ^plutil -replace DesignoboReleased -string (if $stamp.released { "1" } else { "0" }) $"($contents)/Info.plist"
  cp assets/icon.icns $"($contents)/Resources/Designobo.icns"
  cp -r licenses $"($contents)/Resources/licenses"
  cp LICENSE $"($contents)/Resources/licenses/Designobo-LICENSE.txt"
  cp libs/dui/LICENSE $"($contents)/Resources/licenses/dui-LICENSE.txt"
  for license in [Inter-LICENSE.txt FunnelDisplay-OFL.txt Noto-Emoji-LICENSE.txt] {
    cp $"assets/fonts/($license)" $"($contents)/Resources/licenses/($license)"
  }
  cp $binary $"($contents)/MacOS/designobo"

  if $release {
    ^codesign --force --options runtime --timestamp --sign $identity $bundle
  } else {
    ^codesign --force --sign - $bundle
  }
  ^codesign --verify --strict $bundle

  print $"bundled ($bundle)"
}

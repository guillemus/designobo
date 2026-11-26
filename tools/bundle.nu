#!/usr/bin/env nu
use lib.nu repo

cd $repo
let bundle = "build/Designobo.app"
let contents = $"($bundle)/Contents"

rm -rf $bundle
mkdir $"($contents)/MacOS" $"($contents)/Resources"
cp assets/Info.plist $"($contents)/Info.plist"
cp assets/icon.icns $"($contents)/Resources/Designobo.icns"
cp -r licenses $"($contents)/Resources/licenses"
cp build/designobo $"($contents)/MacOS/designobo"

^codesign --force --sign - $bundle
^codesign --verify --strict $bundle

print $"bundled ($bundle)"

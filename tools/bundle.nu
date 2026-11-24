#!/usr/bin/env nu
use lib.nu repo

cd $repo
let sdl = "/opt/homebrew/opt/sdl3/lib/libSDL3.0.dylib"
let bundle = "build/Designobo.app"
let contents = $"($bundle)/Contents"
let exe = $"($contents)/MacOS/designobo"
let lib = $"($contents)/Frameworks/libSDL3.0.dylib"

rm -rf $bundle
mkdir $"($contents)/MacOS" $"($contents)/Frameworks" $"($contents)/Resources"
cp assets/Info.plist $"($contents)/Info.plist"
cp assets/icon.icns $"($contents)/Resources/Designobo.icns"
cp build/designobo $exe
^cp -L $sdl $lib
^chmod u+w $lib

^install_name_tool -id @rpath/libSDL3.0.dylib $lib
^install_name_tool -change $sdl @rpath/libSDL3.0.dylib -rpath /opt/homebrew/opt/sdl3/lib @executable_path/../Frameworks $exe

^codesign --force --sign - $lib
^codesign --force --sign - $bundle
^codesign --verify --strict $bundle

print $"bundled ($bundle)"

#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

apps=${INSTALL_APPS:-/Applications}
bin=${INSTALL_BIN:-$HOME/.local/bin}
sdl=/opt/homebrew/opt/sdl3/lib/libSDL3.0.dylib
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

bundle=build/Designobo.app
contents=$bundle/Contents
exe=$contents/MacOS/designobo
lib=$contents/Frameworks/libSDL3.0.dylib

rm -rf "$bundle"
mkdir -p "$contents/MacOS" "$contents/Frameworks" "$contents/Resources"
cp assets/Info.plist "$contents/Info.plist"
cp assets/icon.icns "$contents/Resources/Designobo.icns"
cp build/designobo "$exe"
cp -L "$sdl" "$lib"
chmod u+w "$lib"

install_name_tool -id @rpath/libSDL3.0.dylib "$lib"
install_name_tool \
	-change "$sdl" @rpath/libSDL3.0.dylib \
	-rpath /opt/homebrew/opt/sdl3/lib @executable_path/../Frameworks \
	"$exe"

codesign --force --sign - "$lib"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"

mkdir -p "$apps" "$bin"
target=$apps/Designobo.app
staged=$apps/.Designobo.app.new
old=$apps/.Designobo.app.old
rm -rf "$staged" "$old"
ditto "$bundle" "$staged"
[ ! -e "$target" ] || mv "$target" "$old"
mv "$staged" "$target"
rm -rf "$old"

ln -sfn "$target/Contents/MacOS/designobo" "$bin/designobo"
"$lsregister" -f "$target"

echo "installed $target"
echo "linked $bin/designobo"
case ":$PATH:" in *":$bin:"*) ;; *) echo "add $bin to your PATH" ;; esac

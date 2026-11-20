#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

apps=${INSTALL_APPS:-/Applications}
bin=${INSTALL_BIN:-$HOME/.local/bin}
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
bundle=build/Designobo.app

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

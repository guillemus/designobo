#!/usr/bin/env nu
use lib.nu repo

cd $repo
let apps = $env.INSTALL_APPS? | default /Applications
let bin = $env.INSTALL_BIN? | default $"($env.HOME)/.local/bin"
let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

mkdir $apps $bin
let target = $"($apps)/Designobo.app"
let staged = $"($apps)/.Designobo.app.new"
let old = $"($apps)/.Designobo.app.old"

rm -rf $staged $old
^ditto build/Designobo.app $staged
if ($target | path exists) { mv $target $old }

mv $staged $target
rm -rf $old

^ln -sfn $"($target)/Contents/MacOS/designobo" $"($bin)/designobo"
^$lsregister -f $target

print $"installed ($target)"
print $"linked ($bin)/designobo"
if $bin not-in $env.PATH { print $"add ($bin) to your PATH" }

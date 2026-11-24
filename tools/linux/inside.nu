#!/usr/bin/env nu
cd /src
^lib/build.nu | ignore

let sqlite = "build/lib/libsqlite3.a"
if not ($sqlite | path exists) or (ls vendor/sqlite/sqlite3.c).0.modified > (ls $sqlite).0.modified {
    (^cc -O2 -fPIC -c vendor/sqlite/sqlite3.c -o build/sqlite3.o -DSQLITE_THREADSAFE=2 -DSQLITE_DQS=0
        -DSQLITE_DEFAULT_MEMSTATUS=0 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_OMIT_DEPRECATED -DSQLITE_OMIT_SHARED_CACHE)
    rm -f $sqlite
    ^ar rcs $sqlite build/sqlite3.o
    rm build/sqlite3.o
}

^odin build src -out:build/designobo -o:speed -use-separate-modules "-extra-linker-flags:-lstdc++ -lm"

let app = "build/AppDir"
let icons = $"($app)/usr/share/icons/hicolor/256x256/apps"
rm -rf $app
mkdir $"($app)/usr/share/applications" $icons
^rsvg-convert -w 256 -h 256 assets/icon.svg -o $"($icons)/designobo.png"
"[Desktop Entry]
Type=Application
Name=Designobo
Exec=designobo
Icon=designobo
Categories=Graphics;
" | save --force $"($app)/usr/share/applications/designobo.desktop"

cd build
glob Designobo-*.AppImage | each { rm $in } | ignore
let arch = ^uname -m | str trim
let deploy = with-env {ARCH: $arch, LDAI_OUTPUT: $"Designobo-($arch).AppImage"} {
    (^linuxdeploy --appdir AppDir -e designobo -d AppDir/usr/share/applications/designobo.desktop
        -i AppDir/usr/share/icons/hicolor/256x256/apps/designobo.png --output appimage o+e>| complete)
}
$deploy.stdout | save --force linuxdeploy.log
if $deploy.exit_code != 0 {
    print $deploy.stdout
    exit 1
}
^ls -lh $"Designobo-($arch).AppImage"

#!/usr/bin/env bash
set -euo pipefail
cd /src

lib/build.sh >/dev/null

if [ ! -f build/lib/libsqlite3.a ] || [ vendor/sqlite/sqlite3.c -nt build/lib/libsqlite3.a ]; then
	cc -O2 -fPIC -c vendor/sqlite/sqlite3.c -o build/sqlite3.o -DSQLITE_THREADSAFE=2 -DSQLITE_DQS=0 \
		-DSQLITE_DEFAULT_MEMSTATUS=0 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_OMIT_DEPRECATED -DSQLITE_OMIT_SHARED_CACHE
	rm -f build/lib/libsqlite3.a
	ar rcs build/lib/libsqlite3.a build/sqlite3.o
	rm build/sqlite3.o
fi

odin build src -out:build/designobo -o:speed -use-separate-modules -extra-linker-flags:"-lstdc++ -lm"

app=build/AppDir
rm -rf "$app"
mkdir -p "$app/usr/share/applications" "$app/usr/share/icons/hicolor/256x256/apps"
rsvg-convert -w 256 -h 256 assets/icon.svg -o "$app/usr/share/icons/hicolor/256x256/apps/designobo.png"
cat >"$app/usr/share/applications/designobo.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Designobo
Exec=designobo
Icon=designobo
Categories=Graphics;
DESKTOP

cd build
rm -f Designobo-*.AppImage
ARCH=$(uname -m) LDAI_OUTPUT=Designobo-$(uname -m).AppImage linuxdeploy --appdir AppDir -e designobo \
	-d AppDir/usr/share/applications/designobo.desktop \
	-i AppDir/usr/share/icons/hicolor/256x256/apps/designobo.png --output appimage >linuxdeploy.log 2>&1 || {
	cat linuxdeploy.log
	exit 1
}
ls -lh Designobo-*.AppImage

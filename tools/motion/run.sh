#!/bin/sh
cd "$(dirname "$0")/../.."
[ "$1" = "" ] && [ $# -gt 0 ] && shift
build() {
	odin build tools/motion -out:build/motion -o:none -debug -vet-unused "$LINK"
}
build || exit 1
[ $# -gt 0 ] && exec ./build/motion "$@"
while :; do
	./build/motion
	code=$?
	[ "$code" -eq 75 ] || exit "$code"
	echo "motion: rebuilding"
	until build; do
		echo "motion: fix the build, then press Enter"
		read -r _
	done
done

#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."

arch=${1:-x86_64}
case $arch in
x86_64) platform=linux/amd64 ;;
aarch64) platform=linux/arm64 ;;
*)
	echo "usage: $0 [x86_64|aarch64]" >&2
	exit 1
	;;
esac

src/render/spv.sh --check
docker build --platform "$platform" -q -t "designobo-linux:$arch" tools/linux >/dev/null
out=build/linux/$arch
mkdir -p "$out/.libcache"
docker run --rm --platform "$platform" \
	-v "$PWD:/src" -v "$PWD/$out:/src/build" -v "$PWD/$out/.libcache:/src/lib/.cache" \
	-v "designobo-cargo-$arch:/root/.cargo/registry" \
	"designobo-linux:$arch" tools/linux/inside.sh

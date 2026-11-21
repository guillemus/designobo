#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
perl -pe '
	s/\@group\(0\) \@binding\(0\) (var<uniform> viewport)/\@group(1) \@binding(0) $1/;
	s/\@group\(0\) \@binding\(1\) (var smp)/\@group(2) \@binding(4242) $1/;
	s/\@group\(0\) \@binding\((\d+)\)/"\@group(2) \@binding(" . ($1 - 2) . ")"/e;
' gpu.wgsl >"$tmp/gpu.wgsl"
naga --keep-coordinate-space "$tmp/gpu.wgsl" "$tmp/gpu.spv"
perl -0777 -i -pe '
	my $n = s/\x47\x00\x04\x00(....)\x21\x00\x00\x00\x92\x10\x00\x00/\x47\x00\x04\x00$1\x21\x00\x00\x00\x00\x00\x00\x00/gs;
	die "sampler binding not found\n" unless $n == 1;
' "$tmp/gpu.spv"

if [ "${1:-}" = "--check" ]; then
	cmp -s "$tmp/gpu.spv" gpu.spv || {
		echo "src/render/gpu.spv is stale: run src/render/spv.sh" >&2
		exit 1
	}
else
	cp "$tmp/gpu.spv" gpu.spv
fi

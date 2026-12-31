#!/usr/bin/env nu
# Builds the native libraries Designobo links on macOS arm64: HarfBuzz (shaping), FreeType (fonts,
# outlines, rasteriser), SheenBidi (bidi, script runs), libunibreak (line and grapheme breaks) and
# resvg (resvg_ffi/, SVG). Sources are pinned tarballs, downloaded once into deps/.cache and checked
# against their SHA-256; resvg needs the Rust toolchain resvg_ffi/rust-toolchain.toml pins. Finished
# archives are kept by input hash in /tmp/designobo/libs (LIBS_CACHE to change it); `deps/build.nu
# stamp` prints the hash.

const sources = [
	[name url sum];
	[harfbuzz-15.1.0 https://github.com/harfbuzz/harfbuzz/releases/download/15.1.0/harfbuzz-15.1.0.tar.xz 0fc7c565443a5f4be7da65ac5ee5bd737d9b158dc908708b7689a0a5796b0c8d]
	[freetype-2.15.0 https://download.savannah.gnu.org/releases/freetype/freetype-2.15.0.tar.xz 93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5]
	[SheenBidi-3.0.0 https://github.com/Tehreer/SheenBidi/archive/refs/tags/v3.0.0.tar.gz 86c56014034739ba39a24c23eb00323b0bf6f737354f665786015fca842af786]
	[libunibreak-8.0 https://github.com/adah1972/libunibreak/releases/download/libunibreak_8_0/libunibreak-8.0.tar.gz 9c4fad6e517338a098373acc9f35579ae2c325e6446666fb9ac2666ba15ceba4]
]
const outputs = [text_deps resvg_ffi]

def lib-file [dir: string, name: string] {
	$"($dir)/lib($name).a"
}

def archive [out: string, name: string, objs: list<string>] {
	let lib = lib-file $out $name
	rm -f $lib
	^ar rcs $lib ...$objs
}

# Runs a command and shows its output only if it fails.
def --wrapped quiet [cmd: string, ...args: string] {
	let res = run-external $cmd ...$args | complete
	if $res.exit_code != 0 {
		print -e $res.stdout $res.stderr
		error make {msg: $"($cmd) exited with ($res.exit_code)"}
	}
}

# The hash of what the libraries are built from, which names their cache.
def stamp [] {
	let inputs = ["build.nu" ...(glob config/* | sort) ...(glob resvg_ffi/** --no-dir --exclude [target/**] | sort)]
	let cc_version = ^cc --version | lines | first
	let rust_version = do {
		cd resvg_ffi
		^rustc --version | lines | first
	}
	let contents = $inputs | each {|input| open --raw $input | into binary }
	let versions = $"($cc_version)\n($rust_version)\n" | into binary
	[...$contents $versions] | bytes collect | hash sha256
}

def "main stamp" [] {
	cd $env.FILE_PWD

	stamp
}

def main [] {
	cd $env.FILE_PWD
	let out = $env.PWD | path join ../build/deps | path expand

	if (which cargo | is-empty) { error make {msg: "cargo not found (install rustup: https://rustup.rs)"} }

	let stamp = stamp
	let cache_dir = $env.LIBS_CACHE? | default "/tmp/designobo/libs"
	let shared = $cache_dir | path join $stamp

	let complete = $outputs | all {|lib| lib-file $out $lib | path exists }
	let cached = $outputs | all {|lib| lib-file $shared $lib | path exists }
	let built = ($"($out)/stamp" | path exists) and (open --raw $"($out)/stamp" | decode utf-8 | str trim) == $stamp
	if $complete and $built {
		if not $cached {
			mkdir $shared
			for lib in $outputs {
				let file = lib-file $out $lib | path basename
				cp $"($out)/($file)" $"($shared)/($file).($nu.pid)"
				mv -f $"($shared)/($file).($nu.pid)" $"($shared)/($file)"
			}
		}
		return
	}
	if $cached {
		mkdir $out
		for lib in $outputs { cp (lib-file $shared $lib) $"($out)/" }
		$stamp | save -f $"($out)/stamp"
		return
	}

	let cache = $env.PWD | path join .cache
	mkdir ($cache | path join src)
	for source in $sources {
		if ($"($cache)/src/($source.name)" | path exists) { continue }

		let file = $"($cache)/($source.url | path basename)"
		if not ($file | path exists) or (open --raw $file | hash sha256) != $source.sum {
			print $"fetching ($source.url)"
			^curl -fsSL --retry 3 --retry-all-errors -o $"($file).part" $source.url
			mv -f $"($file).part" $file
		}
		let got = open --raw $file | hash sha256
		if $got != $source.sum { error make {msg: $"($file): sha256 ($got), want ($source.sum)"} }
		^tar -xf $file -C $"($cache)/src"
	}
	let src = $cache | path join src
	let config = $env.PWD | path join config

	let obj = $cache | path join obj
	rm -rf $obj
	mkdir $obj $out
	let lib_out = $cache | path join lib
	rm -rf $lib_out
	mkdir $lib_out
	let cflags = [-c -O2 -DNDEBUG -w -Wno-everything -mmacosx-version-min=13.0]
	let cxx = [-x c++ -std=c++17 -fno-exceptions -fno-rtti]

	# HarfBuzz as its amalgamation, single threaded; FreeType draws the outlines, so no hb draw/paint.
	let hb_flags = [-DHB_NO_MT -DHB_NO_SETLOCALE -DHB_NO_GETENV -DHB_NO_OPEN -DHB_NO_MMAP -DHB_NO_ATEXIT
		-DHB_DISABLE_DEPRECATED -DHB_NO_BUFFER_MESSAGE -DHB_NO_BUFFER_SERIALIZE -DHB_NO_BUFFER_VERIFY
		-DHB_NO_DRAW -DHB_NO_PAINT -DHB_NO_FACE_COLLECT_UNICODES -DHB_NO_LAYOUT_COLLECT_GLYPHS
		-DHB_NO_LAYOUT_UNUSED -DHB_NO_MATH -DHB_NO_META -DHB_NO_NAME -DHB_NO_OT_FONT_GLYPH_NAMES -DHB_NO_STYLE
		-DHB_NO_VERTICAL -DHB_NO_SUBSET_DEPEND]
	let hb_args = [...$cxx ...$hb_flags $"($src)/harfbuzz-15.1.0/src/harfbuzz.cc"]
	mut units = [[name args]; [hb_harfbuzz $hb_args]]

	# FreeType: TrueType, CFF/CFF2 and variations, unhinted (config/ft_options.h), memory streams only.
	let ft = $"($src)/freetype-2.15.0"
	let ft_modules = [base/ftsystem base/ftinit base/ftdebug base/ftbase base/ftbitmap base/ftmm truetype/truetype cff/cff psaux/psaux psnames/psnames sfnt/sfnt smooth/smooth]
	for module in $ft_modules {
		let args = [
			-DFT2_BUILD_LIBRARY
			'-DFT_CONFIG_OPTIONS_H=<ft_options.h>'
			'-DFT_CONFIG_MODULES_H=<ft_modules.h>'
			$"-I($config)"
			$"-I($ft)/include"
			$"($ft)/src/($module).c"
		]
		$units = $units | append {name: $"ft_($module | path basename)", args: $args}
	}

	let sb = $"($src)/SheenBidi-3.0.0"
	$units = $units | append {name: sb_sheenbidi, args: [-DSB_CONFIG_UNITY $"-I($sb)/Headers" $"-I($sb)/Source" $"($sb)/Source/SheenBidi.c"]}

	let ub_modules = [unibreakbase unibreakdef linebreak linebreakdata linebreakdef eastasianwidthdef emojidef graphemebreak wordbreak]
	for module in $ub_modules {
		$units = $units | append {name: $"ub_($module)", args: [$"($src)/libunibreak-8.0/src/($module).c"]}
	}

	let resvg_ffi_target = $cache | path join resvg_ffi
	let jobs = [
		{||
			cd resvg_ffi
			with-env {MACOSX_DEPLOYMENT_TARGET: "13.0", CARGO_TARGET_DIR: $resvg_ffi_target} {
				^cargo build --quiet --release --locked
			}
		}
	] ++ ($units | each {|unit|
		let o = $"($obj)/($unit.name).o"
		{|| quiet cc ...$cflags ...$unit.args -o $o }
	})
	$jobs
		| par-each --threads ($jobs | length) {|job| do $job }
		| ignore

	let names = $units | get name
	let objs = {|prefix|
		$names
			| where ($it | str starts-with $prefix)
			| each {|name| $"($obj)/($name).o" }
			| sort
	}
	archive $lib_out harfbuzz (do $objs hb_)
	archive $lib_out freetype (do $objs ft_)
	archive $lib_out sheenbidi (do $objs sb_)
	archive $lib_out unibreak (do $objs ub_)

	# Merge the text libraries into one archive.
	let text_tmp = $"($out)/libtext_deps.a.($nu.pid)"
	let text_archives = [harfbuzz freetype sheenbidi unibreak] | each {|lib| lib-file $lib_out $lib }
	^libtool -static -no_warning_for_no_symbols -o $text_tmp ...$text_archives e> /dev/null
	mv -f $text_tmp (lib-file $out text_deps)

	# resvg's copy of Rust's std would clash with other Rust libraries, so only its entry points stay global.
	let objs_dir = $"($resvg_ffi_target)/objs"
	rm -rf $objs_dir
	mkdir $objs_dir
	do {
		cd $objs_dir
		^ar x $"($resvg_ffi_target)/release/libresvg_ffi.a"
	}
	# -S: without it the debug map points dsymutil at objs/, which warns once the cache moves.
	(^ld -r -S -platform_version macos 13.0 13.0 -o $"($resvg_ffi_target)/resvg_ffi.o" -exported_symbol _resvg_ffi_parse
		-exported_symbol _resvg_ffi_render -exported_symbol _resvg_ffi_free ...(glob $"($objs_dir)/*.o" | sort))
	archive $out resvg_ffi [$"($resvg_ffi_target)/resvg_ffi.o"]

	$stamp | save -f $"($out)/stamp"
	mkdir $shared
	for lib in $outputs {
		let file = lib-file $out $lib | path basename
		cp $"($out)/($file)" $"($shared)/($file).($nu.pid)"
		mv -f $"($shared)/($file).($nu.pid)" $"($shared)/($file)"
	}
	$outputs
		| each {|lib| ls (lib-file $out $lib) }
		| flatten
		| select name size
		| print
}

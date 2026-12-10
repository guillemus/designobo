package dui

@(private = "file")
LIBDUI :: "libdui_darwin_" + ODIN_ARCH_STRING + ".a"

when ODIN_ARCH != .arm64 {
	#panic("dui: on macOS, dui is built for arm64 only")
} else when !#exists(LIBDUI) {
	#panic(
		"dui: " +
		LIBDUI +
		" is missing: use a release zip with macOS, or run mise run deps in the dui repo",
	)
}

@(require, extra_linker_flags = "-Wl,-no_warn_duplicate_libraries")
foreign import libdui {LIBDUI}

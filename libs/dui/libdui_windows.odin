package dui

@(private = "file")
LIBDUI :: "libdui_windows_" + ODIN_ARCH_STRING + ".lib"

when ODIN_ARCH != .amd64 {
	#panic("dui: on Windows, dui is built for x64 only")
} else when !#exists(LIBDUI) {
	#panic(
		"dui: " +
		LIBDUI +
		" is missing: use a release zip with Windows, or run deps/build.nu on Windows (tests/windows in the dui repo)",
	)
}

// Rust's std (resvg, AccessKit) wants these, as cargo's native-static-libs lists them. The C and
// C++ runtimes come from the objects' own default libraries, all built against the static runtime
// Odin links. SDL loads Direct3D itself.
@(require) foreign import libdui {LIBDUI, "system:kernel32.lib", "system:ntdll.lib", "system:userenv.lib", "system:ws2_32.lib", "system:dbghelp.lib"}

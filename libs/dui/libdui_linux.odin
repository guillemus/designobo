package dui

@(private = "file")
LIBDUI :: "libdui_linux_" + ODIN_ARCH_STRING + ".a"

when ODIN_ARCH != .amd64 && ODIN_ARCH != .arm64 {
	#panic("dui: on Linux, dui is built for x86_64 and arm64 only")
} else when !#exists(LIBDUI) {
	#panic(
		"dui: " +
		LIBDUI +
		" is missing: use a release zip with Linux " +
		ODIN_ARCH_STRING +
		", or run deps/build.nu on Linux (tests/linux/linux.nu in the dui repo)",
	)
}

// HarfBuzz is C++; Rust's std (resvg, AccessKit) wants the rest. SDL loads X11, Wayland and
// Vulkan itself when it runs.
@(require) foreign import libdui {LIBDUI, "system:stdc++", "system:gcc_s", "system:m", "system:dl", "system:pthread", "system:rt", "system:util"}

package dui

// HarfBuzz is C++; Rust's std (resvg, AccessKit) wants the rest. SDL loads X11, Wayland and
// Vulkan itself when it runs.
@(require) foreign import libdui {"libdui_linux.a", "system:stdc++", "system:gcc_s", "system:m", "system:dl", "system:pthread", "system:rt", "system:util"}

when !#exists("libdui_linux.a") {
	#panic("dui: libdui_linux.a is missing; run deps/build.nu in the Linux image (tests/linux)")
}

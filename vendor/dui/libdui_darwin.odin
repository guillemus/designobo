package dui

@(require, extra_linker_flags = "-Wl,-no_warn_duplicate_libraries")
foreign import libdui "libdui.a"

when !#exists("libdui.a") {
	#panic("dui: libdui.a is missing; run mise run deps")
}

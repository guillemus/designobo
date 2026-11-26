package doui

@(require, extra_linker_flags = "-Wl,-no_warn_duplicate_libraries")
foreign import libdoui "libdoui.a"

when !#exists("libdoui.a") {
	#panic("doui: libdoui.a is missing; run mise run deps")
}

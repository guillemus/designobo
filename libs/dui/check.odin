package dui

// Checks on dui's own state, on in debug, unoptimized and test builds. Bad app input is handled, not checked.
DUI_ASSERTS :: #config(
	DUI_ASSERTS,
	ODIN_DEBUG || ODIN_TEST || ODIN_OPTIMIZATION_MODE == .None || #config(DUI_TEST, false),
)

@(private, disabled = !DUI_ASSERTS)
invariant :: proc(ok: bool, message: string, loc := #caller_location) {
	if !ok do panic(message, loc)
}

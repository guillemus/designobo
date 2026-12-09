#+build !darwin
#+build !js
#+private
package dui

// Script steps that drive or read the OS through AppKit and the macOS Accessibility API: AX
// queries and notifications, trackpad pinches and drags from other apps.

ax_attach :: proc(host: ^Sdl_Host) -> string {
	return "macOS only"
}

ax_watch :: proc(host: ^Sdl_Host, name: string) -> string {
	return "macOS only"
}

ax_values :: proc(host: ^Sdl_Host, target, name: string) -> ([]string, string) {
	return nil, "macOS only"
}

ax_query :: proc(
	host: ^Sdl_Host,
	node: A11y_Node,
	name: string,
) -> (
	got: string,
	ok: bool,
	err: string,
) {
	return "", false, "macOS only"
}

ax_watching :: proc(name: string) -> bool {
	return false
}

ax_peek :: proc(name, detail: string) -> int {
	return 0
}

ax_take :: proc(name, detail: string) -> int {
	return 0
}

ax_targets :: proc(name: string) -> []Id {
	return nil
}

script_magnify :: proc(host: ^Sdl_Host, phase: i64, magnification: f64 = 0) -> bool {
	return false
}

script_drag_over :: proc(host: ^Sdl_Host, kind: string, pos: [2]f32) {
	report(host, false, "drag-over", "macOS only")
}

script_drag_leave :: proc(host: ^Sdl_Host) {}

script_drag_expect :: proc(host: ^Sdl_Host, command, arg: string) {
	report(host, false, command, "macOS only")
}

script_drop_cursor :: proc(host: ^Sdl_Host, want: string) {
	report(host, false, "expect-drop-cursor", "macOS only")
}

package doui_testing

import doui ".."
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"

App :: proc(ui: ^doui.Context, data: rawptr)

Harness :: struct {
	ui:     doui.Context,
	clip:   [dynamic]u8,
	time:   f64,
	size:   doui.Vec2,
	app:    App,
	data:   rawptr,
	out:    ^doui.Output,
	frames: int,
	runs:   int,
	images: map[string]doui.Vec2,
}

MAX_RERUNS :: 6
TICK_SECONDS :: 0.016
CLICK_GAP_SECONDS :: 0.6
FAKE_GLYPH_WIDTH :: 0.6
FAKE_ASCENT :: 0.8
FAKE_DESCENT :: 0.2
PRESS_DRAG_STEPS :: 8

@(private)
fake_shape :: proc(user: rawptr, font: doui.Font, size: f32, text: string, rtl: bool, out: ^doui.Shaped) {
	glyph_width := size * FAKE_GLYPH_WIDTH

	pen_x: f32
	for _, byte_offset in text {
		cluster := doui.Cluster {
			offset = i32(byte_offset),
			x      = pen_x,
			w      = glyph_width,
		}
		append(&out.clusters, cluster)
		pen_x += glyph_width
	}
	if rtl {
		for &cluster in out.clusters {
			cluster.x = pen_x - cluster.x - glyph_width
		}
	}

	out.width = pen_x
	out.ascent = size * FAKE_ASCENT
	out.descent = size * FAKE_DESCENT
}

@(private)
fake_clip_get :: proc(user: rawptr, allocator: mem.Allocator) -> string {
	harness := (^Harness)(user)
	return strings.clone(string(harness.clip[:]), allocator)
}

@(private)
fake_clip_set :: proc(user: rawptr, text: string) {
	harness := (^Harness)(user)
	clear(&harness.clip)
	append(&harness.clip, text)
}

@(private)
fake_image :: proc(user: rawptr, src: string) -> doui.Image_Info {
	harness := (^Harness)(user)
	size, ok := harness.images[src]
	if !ok {
		return {state = .Loading}
	}
	return {state = .Ready, size = size}
}

start :: proc(
	harness: ^Harness,
	app: App,
	data: rawptr = nil,
	size := doui.Vec2{800, 600},
	platform := doui.Platform.Mac,
) {
	harness.app = app
	harness.data = data
	harness.size = size
	harness.time = 1

	host := doui.Host {
		user          = harness,
		platform      = platform,
		shape         = fake_shape,
		clipboard_get = fake_clip_get,
		clipboard_set = fake_clip_set,
		image         = fake_image,
	}
	doui.context_init(&harness.ui, host)
	harness.ui.styles.motion = 0

	frame(harness)
}

stop :: proc(harness: ^Harness) {
	doui.context_destroy(&harness.ui)
	delete(harness.clip)
	delete(harness.images)
}

frame :: proc(harness: ^Harness) {
	for _ in 0 ..< MAX_RERUNS {
		doui.frame_begin(&harness.ui, harness.size, harness.time)
		harness.app(&harness.ui, harness.data)
		harness.out = doui.frame_end(&harness.ui)
		harness.runs += 1

		if !harness.out.rerun do break
	}
	harness.frames += 1
}

advance :: proc(harness: ^Harness, seconds: f64) {
	end_time := harness.time + seconds

	for {
		wake_at := harness.out.wake_at
		wakes_in_window := wake_at > harness.time && wake_at <= end_time
		if !wakes_in_window do break

		harness.time = wake_at
		frame(harness)
	}

	harness.time = end_time
	frame(harness)
}

tick :: proc(harness: ^Harness) {
	harness.time += TICK_SECONDS
}

move :: proc(harness: ^Harness, pos: doui.Vec2) {
	tick(harness)
	doui.input_pointer_move(&harness.ui, pos)
	frame(harness)
}

press :: proc(harness: ^Harness, pos: doui.Vec2, button := doui.Mouse_Button.Left) {
	tick(harness)
	doui.input_pointer_button(&harness.ui, button, true, pos)
	frame(harness)
}

release :: proc(harness: ^Harness, pos: doui.Vec2, button := doui.Mouse_Button.Left) {
	tick(harness)
	doui.input_pointer_button(&harness.ui, button, false, pos)
	frame(harness)
}

click :: proc(harness: ^Harness, pos: doui.Vec2, button := doui.Mouse_Button.Left) {
	harness.time += CLICK_GAP_SECONDS
	move(harness, pos)
	press(harness, pos, button)
	release(harness, pos, button)
}

double_click :: proc(harness: ^Harness, pos: doui.Vec2) {
	click(harness, pos)
	press(harness, pos)
	release(harness, pos)
}

triple_click :: proc(harness: ^Harness, pos: doui.Vec2) {
	double_click(harness, pos)
	press(harness, pos)
	release(harness, pos)
}

drag :: proc(harness: ^Harness, from, to: doui.Vec2, steps := 6) {
	harness.time += CLICK_GAP_SECONDS
	move(harness, from)
	press(harness, from)

	for step in 1 ..= steps {
		progress := f32(step) / f32(steps)
		move(harness, from + (to - from) * progress)
	}

	release(harness, to)
}

wheel :: proc(harness: ^Harness, pos: doui.Vec2, delta: doui.Vec2) {
	tick(harness)
	doui.input_wheel(&harness.ui, delta, pos)
	frame(harness)
}

zoom :: proc(harness: ^Harness, pos: doui.Vec2, scale: f32) {
	tick(harness)
	doui.input_zoom(&harness.ui, scale, pos)
	frame(harness)
}

key :: proc(harness: ^Harness, key: doui.Key, mods: doui.Mods = {}) {
	tick(harness)
	doui.input_key(&harness.ui, key, mods)
	frame(harness)
}

type :: proc(harness: ^Harness, text: string) {
	for r in text {
		tick(harness)
		encoded, byte_count := utf8.encode_rune(r)
		doui.input_text(&harness.ui, string(encoded[:byte_count]))
		frame(harness)
	}
}

paste_text :: proc(harness: ^Harness, text: string) {
	tick(harness)
	doui.input_text(&harness.ui, text)
	frame(harness)
}

compose :: proc(harness: ^Harness, text: string, cursor: int) {
	tick(harness)
	doui.input_compose(&harness.ui, text, cursor)
	frame(harness)
}

a11y :: proc(harness: ^Harness, target: doui.Id, action: doui.A11y_Action, text := "") {
	tick(harness)
	doui.input_a11y(&harness.ui, target, action, text)
	frame(harness)
}

find :: proc {
	find_role,
	find_named,
}

find_role :: proc(harness: ^Harness, role: doui.Role, label: string, loc := #caller_location) -> doui.A11y_Node {
	node, ok := doui.a11y_find(harness.out.a11y, role, label)
	if !ok {
		fmt.eprintfln("%v: no %v %q in tree:\n%s", loc, role, label, dump(harness))
		panic("doui_testing: node not found", loc)
	}
	return node
}

find_named :: proc(harness: ^Harness, role: string, label: string, loc := #caller_location) -> doui.A11y_Node {
	node, ok := doui.a11y_find(harness.out.a11y, role, label)
	if !ok {
		fmt.eprintfln("%v: no %s %q in tree:\n%s", loc, role, label, dump(harness))
		panic("doui_testing: node not found", loc)
	}
	return node
}

has :: proc {
	has_role,
	has_named,
}

has_role :: proc(harness: ^Harness, role: doui.Role, label: string) -> bool {
	_, ok := doui.a11y_find(harness.out.a11y, role, label)
	return ok
}

has_named :: proc(harness: ^Harness, role: string, label: string) -> bool {
	_, ok := doui.a11y_find(harness.out.a11y, role, label)
	return ok
}

center :: proc(node: doui.A11y_Node) -> doui.Vec2 {
	return {node.rect.x + node.rect.w / 2, node.rect.y + node.rect.h / 2}
}

click_on :: proc {
	click_on_role,
	click_on_named,
}

click_on_role :: proc(harness: ^Harness, role: doui.Role, label: string, loc := #caller_location) {
	click(harness, center(find(harness, role, label, loc)))
}

click_on_named :: proc(harness: ^Harness, role: string, label: string, loc := #caller_location) {
	click(harness, center(find(harness, role, label, loc)))
}

hover_on :: proc {
	hover_on_role,
	hover_on_named,
}

hover_on_role :: proc(harness: ^Harness, role: doui.Role, label: string, loc := #caller_location) {
	move(harness, center(find(harness, role, label, loc)))
}

hover_on_named :: proc(harness: ^Harness, role: string, label: string, loc := #caller_location) {
	move(harness, center(find(harness, role, label, loc)))
}

focused :: proc(harness: ^Harness) -> doui.A11y_Node {
	for node in harness.out.a11y {
		if .Focused in node.states {
			return node
		}
	}
	return {}
}

dump :: proc(harness: ^Harness) -> string {
	return doui.a11y_dump(harness.out.a11y, context.temp_allocator)
}

clipboard :: proc(harness: ^Harness) -> string {
	return string(harness.clip[:])
}

set_clipboard :: proc(harness: ^Harness, text: string) {
	clear(&harness.clip)
	append(&harness.clip, text)
}

@(private)
index_of :: proc(harness: ^Harness, id: doui.Id) -> int {
	for node, node_idx in harness.out.a11y {
		if node.id == id {
			return node_idx
		}
	}
	return -1
}

@(private)
under :: proc(harness: ^Harness, node_idx, root_idx: int) -> bool {
	ancestor_idx := node_idx
	for ancestor_idx >= 0 {
		if ancestor_idx == root_idx {
			return true
		}
		ancestor_idx = int(harness.out.a11y[ancestor_idx].parent)
	}
	return false
}

find_in :: proc(
	harness: ^Harness,
	within: doui.A11y_Node,
	role: doui.Role,
	label: string,
	loc := #caller_location,
) -> doui.A11y_Node {
	node, ok := lookup_in(harness, within, role, label)
	if !ok {
		fmt.eprintfln("%v: no %v %q under %q in tree:\n%s", loc, role, label, within.label, dump(harness))
		panic("doui_testing: node not found", loc)
	}
	return node
}

lookup_in :: proc(
	harness: ^Harness,
	within: doui.A11y_Node,
	role: doui.Role,
	label: string,
) -> (
	doui.A11y_Node,
	bool,
) {
	root_idx := index_of(harness, within.id)
	if root_idx < 0 {
		return {}, false
	}

	for node, node_idx in harness.out.a11y {
		matches := node.role == role && node.label == label
		if matches && under(harness, node_idx, root_idx) {
			return node, true
		}
	}
	return {}, false
}

has_in :: proc(
	harness: ^Harness,
	within_role: doui.Role,
	within_label: string,
	role: doui.Role,
	label: string,
) -> bool {
	within, within_found := doui.a11y_find(harness.out.a11y, within_role, within_label)
	if !within_found {
		return false
	}

	_, found := lookup_in(harness, within, role, label)
	return found
}

click_in :: proc(
	harness: ^Harness,
	within_role: doui.Role,
	within_label: string,
	role: doui.Role,
	label: string,
	loc := #caller_location,
) {
	within := find(harness, within_role, within_label, loc)
	node := find_in(harness, within, role, label, loc)
	click(harness, center(node))
}

h_press_drag :: proc(harness: ^Harness, from, to: doui.Vec2, check: proc(harness: ^Harness) -> bool) -> bool {
	harness.time += CLICK_GAP_SECONDS
	move(harness, from)
	press(harness, from)

	seen := false
	for step in 1 ..= PRESS_DRAG_STEPS {
		progress := f32(step) / PRESS_DRAG_STEPS
		move(harness, from + (to - from) * progress)

		if check != nil && check(harness) {
			seen = true
		}
	}

	release(harness, to)
	return seen
}

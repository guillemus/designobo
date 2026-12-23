package dui_testing

import dui ".."
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"

App :: proc(ui: ^dui.UI, data: rawptr)

Harness :: struct {
	ui:            dui.UI,
	clip:          [dynamic]u8,
	time:          f64,
	size:          dui.Vec2,
	app:           App,
	data:          rawptr,
	out:           ^dui.Output,
	frames:        int,
	runs:          int,
	// The images that are loaded, by size, and those that won't load. Any other is still loading.
	images:        map[string]dui.Vec2,
	images_failed: map[string]bool,
	// The file panel on screen, until file_panel_close. Its strings last only as long as the app's.
	panel:         dui.File_Panel,
	panel_open:    bool,
	panels_shown:  int,
}

MAX_RERUNS :: 6
TICK_SECONDS :: 0.016
CLICK_GAP_SECONDS :: 0.6
FAKE_GLYPH_WIDTH :: 0.6
FAKE_ASCENT :: 0.8
FAKE_DESCENT :: 0.2
PRESS_DRAG_STEPS :: 8

@(private)
fake_shape :: proc(
	user: rawptr,
	font: dui.Font,
	size: f32,
	text: string,
	rtl: bool,
	out: ^dui.Shaped,
) {
	glyph_width := size * FAKE_GLYPH_WIDTH

	pen_x: f32
	for _, byte_offset in text {
		cluster := dui.Cluster {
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
fake_image :: proc(user: rawptr, src: string) -> dui.Image_Info {
	harness := (^Harness)(user)
	if harness.images_failed[src] do return {state = .Failed}

	size, ok := harness.images[src]
	if !ok do return {state = .Loading}

	return {state = .Ready, size = size}
}

@(private)
fake_file_panel :: proc(user: rawptr, panel: dui.File_Panel) {
	harness := (^Harness)(user)
	harness.panel = panel
	harness.panel_open = true
	harness.panels_shown += 1
}

// Answers the open panel, as the user picking paths, cancelling (no paths) or the OS refusing.
file_panel_close :: proc(harness: ^Harness, paths: []string, error := "") {
	harness.panel_open = false
	dui.input_file_panel(&harness.ui, paths, error)
}

start :: proc(
	harness: ^Harness,
	app: App,
	data: rawptr = nil,
	size := dui.Vec2{800, 600},
	platform := dui.Platform.Mac,
) {
	harness.app = app
	harness.data = data
	harness.size = size
	harness.time = 1

	host := dui.Host {
		user          = harness,
		platform      = platform,
		shape         = fake_shape,
		clipboard_get = fake_clip_get,
		clipboard_set = fake_clip_set,
		image         = fake_image,
		file_panel    = fake_file_panel,
	}
	dui.ui_init(&harness.ui, host)
	harness.ui.styles.motion = 0

	frame(harness)
}

stop :: proc(harness: ^Harness) {
	dui.ui_destroy(&harness.ui)
	delete(harness.clip)
	delete(harness.images)
	delete(harness.images_failed)
}

frame :: proc(harness: ^Harness) {
	for _ in 0 ..< MAX_RERUNS {
		dui.frame_begin(&harness.ui, harness.size, harness.time)
		harness.app(&harness.ui, harness.data)
		harness.out = dui.frame_end(&harness.ui)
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

// Every move also checks pointer_move_unseen: the frame of a move it says needs none must show
// what the frame before it did.
move :: proc(harness: ^Harness, pos: dui.Vec2) {
	tick(harness)
	dui.input_pointer_move(&harness.ui, pos)
	out := harness.out
	due := out.wake_at > 0 && harness.time >= out.wake_at
	unseen := !due && dui.pointer_move_unseen(&harness.ui)
	hash := harness.ui.last_hash
	cursor := out.cursor
	wake_at := out.wake_at
	runs := harness.runs
	frame(harness)
	if !unseen do return

	out = harness.out
	wakes_sooner := out.wake_at != 0 && (wake_at == 0 || out.wake_at < wake_at - 1e-6)
	if dui.wakes_to_remeasure(&harness.ui) do wakes_sooner = false
	what: string
	switch {
	case harness.runs - runs > 1:
		what = "it built twice"
	case harness.ui.last_hash != hash:
		what = "the paint changed"
	case out.a11y_changed:
		what = "the accessibility tree changed"
	case out.cursor != cursor:
		what = "the cursor changed"
	case out.next_frame:
		what = "it asked for another frame"
	case wakes_sooner:
		what = "it asked to wake sooner"
	case len(out.announce) > 0:
		what = "it announced something"
	case:
		return
	}
	fmt.panicf("a pointer move to %v would have run no frame, but %s", pos, what)
}

press :: proc(harness: ^Harness, pos: dui.Vec2, button := dui.Mouse_Button.Left) {
	tick(harness)
	dui.input_pointer_button(&harness.ui, button, true, pos)
	frame(harness)
}

release :: proc(harness: ^Harness, pos: dui.Vec2, button := dui.Mouse_Button.Left) {
	tick(harness)
	dui.input_pointer_button(&harness.ui, button, false, pos)
	frame(harness)
}

click :: proc(harness: ^Harness, pos: dui.Vec2, button := dui.Mouse_Button.Left) {
	harness.time += CLICK_GAP_SECONDS
	move(harness, pos)
	press(harness, pos, button)
	release(harness, pos, button)
}

double_click :: proc(harness: ^Harness, pos: dui.Vec2) {
	click(harness, pos)
	press(harness, pos)
	release(harness, pos)
}

triple_click :: proc(harness: ^Harness, pos: dui.Vec2) {
	double_click(harness, pos)
	press(harness, pos)
	release(harness, pos)
}

drag :: proc(harness: ^Harness, from, to: dui.Vec2, steps := 6) {
	harness.time += CLICK_GAP_SECONDS
	move(harness, from)
	press(harness, from)

	for step in 1 ..= steps {
		progress := f32(step) / f32(steps)
		move(harness, from + (to - from) * progress)
	}

	release(harness, to)
}

wheel :: proc(harness: ^Harness, pos: dui.Vec2, delta: dui.Vec2) {
	tick(harness)
	dui.input_wheel(&harness.ui, delta, pos)
	frame(harness)
}

zoom :: proc(harness: ^Harness, pos: dui.Vec2, scale: f32) {
	tick(harness)
	dui.input_zoom(&harness.ui, scale, pos)
	frame(harness)
}

key :: proc(harness: ^Harness, key: dui.Key, mods: dui.Mods = {}) {
	tick(harness)
	dui.input_key(&harness.ui, key, mods)
	dui.input_key(&harness.ui, key, mods, down = false)
	frame(harness)
}

type :: proc(harness: ^Harness, text: string) {
	for r in text {
		tick(harness)
		encoded, byte_count := utf8.encode_rune(r)
		dui.input_text(&harness.ui, string(encoded[:byte_count]))
		frame(harness)
	}
}

paste_text :: proc(harness: ^Harness, text: string) {
	tick(harness)
	dui.input_text(&harness.ui, text)
	frame(harness)
}

compose :: proc(harness: ^Harness, text: string, cursor: int) {
	tick(harness)
	dui.input_compose(&harness.ui, text, cursor)
	frame(harness)
}

a11y :: proc(harness: ^Harness, target: dui.Id, action: dui.A11y_Action, text := "") {
	tick(harness)
	dui.input_a11y(&harness.ui, target, action, text)
	frame(harness)
}

find :: proc {
	find_role,
	find_named,
}

find_role :: proc(
	harness: ^Harness,
	role: dui.Role,
	label: string,
	loc := #caller_location,
) -> dui.A11y_Node {
	node, ok := dui.a11y_find(harness.out.a11y, role, label)
	if !ok {
		fmt.eprintfln("%v: no %v %q in tree:\n%s", loc, role, label, dump(harness))
		panic("dui_testing: node not found", loc)
	}

	return node
}

find_named :: proc(
	harness: ^Harness,
	role: string,
	label: string,
	loc := #caller_location,
) -> dui.A11y_Node {
	node, ok := dui.a11y_find(harness.out.a11y, role, label)
	if !ok {
		fmt.eprintfln("%v: no %s %q in tree:\n%s", loc, role, label, dump(harness))
		panic("dui_testing: node not found", loc)
	}

	return node
}

has :: proc {
	has_role,
	has_named,
}

has_role :: proc(harness: ^Harness, role: dui.Role, label: string) -> bool {
	_, ok := dui.a11y_find(harness.out.a11y, role, label)
	return ok
}

has_named :: proc(harness: ^Harness, role: string, label: string) -> bool {
	_, ok := dui.a11y_find(harness.out.a11y, role, label)
	return ok
}

// A drawn node of the role whose text is the label, whether or not AT can see it.
drawn :: proc(harness: ^Harness, role: dui.Role, label: string) -> (dui.Rect, bool) {
	ui := &harness.ui
	nodes := ui.nodes[:]
	for node in nodes {
		node_role := ui.node_a11ys[node.a11y_idx].role if node.a11y_idx >= 0 else node.role
		if node_role != role do continue

		node_label: string
		if node.a11y_idx >= 0 {
			node_label = ui.node_a11ys[node.a11y_idx].label
		} else if node.kind == .Text && node.text_idx >= 0 {
			node_label = ui.node_texts[node.text_idx].text
		} else if .Has_Label in node.bits {
			node_label = ui.node_extras[node.extra_idx].label
		}
		if node_label == label {
			return {node.x, node.y, node.w, node.h}, true
		}
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := nodes[child_idx]
			if child.kind == .Text &&
			   child.text_idx >= 0 &&
			   ui.node_texts[child.text_idx].text == label {
				return {node.x, node.y, node.w, node.h}, true
			}
		}
	}

	return {}, false
}

center :: proc(node: dui.A11y_Node) -> dui.Vec2 {
	return {node.rect.x + node.rect.w / 2, node.rect.y + node.rect.h / 2}
}

click_on :: proc {
	click_on_role,
	click_on_named,
}

click_on_role :: proc(harness: ^Harness, role: dui.Role, label: string, loc := #caller_location) {
	node := find(harness, role, label, loc)
	click(harness, center(node))
}

click_on_named :: proc(harness: ^Harness, role: string, label: string, loc := #caller_location) {
	node := find(harness, role, label, loc)
	click(harness, center(node))
}

hover_on :: proc {
	hover_on_role,
	hover_on_named,
}

hover_on_role :: proc(harness: ^Harness, role: dui.Role, label: string, loc := #caller_location) {
	node := find(harness, role, label, loc)
	move(harness, center(node))
}

hover_on_named :: proc(harness: ^Harness, role: string, label: string, loc := #caller_location) {
	node := find(harness, role, label, loc)
	move(harness, center(node))
}

focused :: proc(harness: ^Harness) -> dui.A11y_Node {
	for node in harness.out.a11y {
		if .Focused in node.states do return node
	}

	return {}
}

dump :: proc(harness: ^Harness) -> string {
	return dui.a11y_dump(harness.out.a11y, context.temp_allocator)
}

clipboard :: proc(harness: ^Harness) -> string {
	return string(harness.clip[:])
}

set_clipboard :: proc(harness: ^Harness, text: string) {
	clear(&harness.clip)
	append(&harness.clip, text)
}

@(private)
index_of :: proc(harness: ^Harness, id: dui.Id) -> int {
	for node, node_idx in harness.out.a11y {
		if node.id == id do return node_idx
	}

	return -1
}

@(private)
under :: proc(harness: ^Harness, node_idx, root_idx: int) -> bool {
	ancestor_idx := node_idx
	for ancestor_idx >= 0 {
		if ancestor_idx == root_idx do return true

		ancestor_idx = int(harness.out.a11y[ancestor_idx].parent)
	}

	return false
}

find_in :: proc(
	harness: ^Harness,
	within: dui.A11y_Node,
	role: dui.Role,
	label: string,
	loc := #caller_location,
) -> dui.A11y_Node {
	node, ok := lookup_in(harness, within, role, label)
	if !ok {
		fmt.eprintfln(
			"%v: no %v %q under %q in tree:\n%s",
			loc,
			role,
			label,
			within.label,
			dump(harness),
		)
		panic("dui_testing: node not found", loc)
	}

	return node
}

lookup_in :: proc(
	harness: ^Harness,
	within: dui.A11y_Node,
	role: dui.Role,
	label: string,
) -> (
	dui.A11y_Node,
	bool,
) {
	root_idx := index_of(harness, within.id)
	if root_idx < 0 do return {}, false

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
	within_role: dui.Role,
	within_label: string,
	role: dui.Role,
	label: string,
) -> bool {
	within, within_found := dui.a11y_find(harness.out.a11y, within_role, within_label)
	if !within_found do return false

	_, found := lookup_in(harness, within, role, label)
	return found
}

click_in :: proc(
	harness: ^Harness,
	within_role: dui.Role,
	within_label: string,
	role: dui.Role,
	label: string,
	loc := #caller_location,
) {
	within := find(harness, within_role, within_label, loc)
	node := find_in(harness, within, role, label, loc)
	click(harness, center(node))
}

h_press_drag :: proc(
	harness: ^Harness,
	from, to: dui.Vec2,
	check: proc(harness: ^Harness) -> bool,
) -> bool {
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

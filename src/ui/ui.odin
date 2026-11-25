package ui

import "../platform"
import "../render"
import "../theme"
import "base:runtime"
import "core:hash"
import "core:slice"
import "core:strings"
import sdl "vendor:sdl3"

Rect :: platform.Rect
Color :: render.Color
Cursor :: platform.Cursor
Mods :: platform.Mods

contains :: platform.contains
tick_alloc :: platform.tick_alloc
clipboard_set :: platform.clipboard_set
clipboard_get :: platform.clipboard_get

Dir :: enum u8 {
	Column,
	Row,
}

Align :: enum u8 {
	Start,
	Center,
	End,
}

Justify :: enum u8 {
	Start,
	Center,
	End,
	Between,
}

Size_Kind :: enum u8 {
	Fit,
	Grow,
	Fixed,
	Percent,
}

Size :: struct {
	kind:     Size_Kind,
	value:    f32,
	min, max: f32,
}

fit :: proc(min_size: f32 = 0, max_size: f32 = 0) -> Size {
	return {.Fit, 0, min_size, max_size}
}

grow :: proc(min_size: f32 = 0, max_size: f32 = 0) -> Size {
	return {.Grow, 0, min_size, max_size}
}

fixed :: proc(size: f32) -> Size {
	return {.Fixed, size, size, size}
}

percent :: proc(fraction: f32) -> Size {
	return {.Percent, fraction, 0, 0}
}

Pad :: struct {
	x, y:                     f32,
	left, top, right, bottom: f32,
}

all :: proc(padding: f32) -> Pad {
	return {x = padding, y = padding}
}

Surface :: enum u8 {
	None,
	Card,
	Popover,
	Dialog,
	Well,
	Panel,
	Toast,
	Tip,
	Input,
}

Surface_Style :: struct {
	fill, line: Color,
	radius:     f32,
	shadow:     theme.Shadow,
}

surface_style :: proc(surface: Surface) -> Surface_Style {
	switch surface {
	case .None:
	case .Card:
		return {theme.CANVAS, theme.LINE, theme.RADIUS_XL, theme.SHADOW_CARD}
	case .Popover:
		return {theme.SURFACE_RAISED, theme.LINE, theme.RADIUS_LG, theme.SHADOW_POPOVER}
	case .Dialog:
		return {theme.SURFACE_RAISED, theme.LINE, theme.RADIUS_LG, theme.SHADOW_DIALOG}
	case .Well:
		return {theme.SURFACE, theme.LINE, theme.RADIUS_LG, {}}
	case .Panel:
		return {theme.CANVAS, {}, 0, {}}
	case .Toast:
		return {theme.SURFACE_RAISED, theme.LINE, 9, theme.SHADOW_TOAST}
	case .Tip:
		return {theme.BACKDROP, {}, theme.RADIUS_MD, theme.SHADOW_TIP}
	case .Input:
		return {theme.SURFACE, theme.LINE, theme.RADIUS_MD, {}}
	}
	return {}
}

Anchor :: enum u8 {
	Top_Left,
	Top,
	Top_Right,
	Left,
	Center,
	Right,
	Bottom_Left,
	Bottom,
	Bottom_Right,
}

Float_To :: enum u8 {
	None,
	Window,
	Rect,
	Parent,
	Element,
}

Float :: struct {
	to:     Float_To,
	rect:   Rect,
	id:     u64,
	self:   Anchor,
	on:     Anchor,
	offset: [2]f32,
	z:      i32,
	clamp:  bool,
	clip:   bool,
}

Edge :: enum u8 {
	Left,
	Top,
	Right,
	Bottom,
}

Edges :: bit_set[Edge]

Element :: struct {
	dir:             Dir,
	width:           Size,
	height:          Size,
	padding:         Pad,
	gap:             f32,
	line_gap:        f32,
	align:           Align,
	justify:         Justify,
	wrap:            bool,
	surface:         Surface,
	fill:            Color,
	line:            Color,
	line_w:          f32,
	edges:           Edges,
	dividers:        Color,
	radius:          f32,
	shadow:          theme.Shadow,
	dashed:          bool,
	clip:            bool,
	scroll:          bool,
	float:           Float,
	offset:          [2]f32,
	key:             int,
	name:            string,
	role:            string,
	label:           string,
	cursor:          Cursor,
	block:           bool,
	drag_window:     bool,
	passive:         bool,
	background:      proc(a: Rect, data: rawptr),
	background_data: rawptr,
}

Node_Kind :: enum u8 {
	Box,
	Text,
	Icon,
	Custom,
}

Flag :: enum u8 {
	Capture,
	Clickable,
	Selectable,
	Scroll,
	Float,
}

Flags :: bit_set[Flag]

Node :: struct {
	el:          Element,
	kind:        Node_Kind,
	flags:       Flags,
	id:          u64,
	parent:      i32,
	first, last: i32,
	next:        i32,
	count:       i32,
	x, y, w, h:  f32,
	min_w:       f32,
	min_h:       f32,
	content_h:   f32,
	preferred_w: f32,
	text:        string,
	style:       Style,
	wrap:        bool,
	ellipsis:    bool,
	max_lines:   int,
	align:       Align,
	first_line:  i32,
	line_count:  i32,
	icon:        Icon,
	color:       Color,
	draw:        proc(a: Rect, data: rawptr),
	data:        rawptr,
}

Hit :: struct {
	id:     u64,
	parent: i32,
	rect:   Rect,
	flags:  Flags,
	cursor: Cursor,
}

Target :: struct {
	id:    u64,
	rect:  Rect,
	role:  string,
	label: string,
	layer: int,
	hit:   i32,
}

Deferred :: struct {
	node: i32,
	z:    i32,
}

Tick :: struct {
	nodes:        [dynamic]Node,
	stack:        [dynamic]i32,
	lines:        [dynamic]Line,
	floats:       [dynamic]i32,
	deferred:     [dynamic]Deferred,
	seen:         map[u64]u32,
	hits:         [dynamic]Hit,
	hits_prev:    [dynamic]Hit,
	hit_of:       map[u64]i32,
	rects:        map[u64]Rect,
	rects_prev:   map[u64]Rect,
	text_current: map[u64]Text_Info,
	text_prev:    map[u64]Text_Info,
	text_mem:     platform.Swap,
	targets:      [dynamic]Target,
	labels:       platform.Swap,
	chain:        [dynamic]u64,
}

tick: Tick

time: f64
dt: f64
busy: bool
wake_at: f64
focus: u64
caret_time: f64
over: bool
hot: u64
active: u64
hot_scroll: u64
hot_text: u64
last_id: u64
press_taken: bool
press_at: [2]f32
tick_count: u64
want_cursor: Cursor

@(private)
top_hit: i32

@(private)
inited: bool

@(private)
menu_state: struct {
	id:     u64,
	float:  Float,
	opened: bool,
	seen:   bool,
}

@(private)
tip_state: struct {
	id:           u64,
	since:        f64,
	requested_id: u64,
	text:         string,
	above:        bool,
}

@(private)
FNV64_OFFSET :: 0xcbf29ce484222325

@(private)
FNV64_PRIME :: 0x100000001b3

@(private)
ID_KEY_SPREAD :: 0x9E3779B97F4A7C15

@(private)
TIP_DELAY :: 0.45

begin :: proc() {
	if !inited {
		inited = true
		heap := runtime.heap_allocator()
		tick.nodes = make([dynamic]Node, 0, 1024, heap)
		tick.stack = make([dynamic]i32, 0, 64, heap)
		tick.lines = make([dynamic]Line, 0, 1024, heap)
		tick.floats = make([dynamic]i32, 0, 32, heap)
		tick.deferred = make([dynamic]Deferred, 0, 32, heap)
		tick.seen = make(map[u64]u32, 1024, heap)
		tick.hits = make([dynamic]Hit, 0, 1024, heap)
		tick.hits_prev = make([dynamic]Hit, 0, 1024, heap)
		tick.hit_of = make(map[u64]i32, 1024, heap)
		tick.rects = make(map[u64]Rect, 1024, heap)
		tick.rects_prev = make(map[u64]Rect, 1024, heap)
		tick.text_current = make(map[u64]Text_Info, 64, heap)
		tick.text_prev = make(map[u64]Text_Info, 64, heap)
		tick.targets = make([dynamic]Target, 0, 256, heap)
		tick.chain = make([dynamic]u64, 0, 32, heap)
		selection.text = make([dynamic]u8, 0, 256, heap)
		field_buf = make([dynamic]u8, 0, 256, heap)
		scrolls = make(map[u64]Scroll, 32, heap)
	}

	tick_count += 1
	now := platform.now()
	dt = clamp(now - time, 0, 0.1)
	time = now
	busy = false
	press_taken = false
	want_cursor = .Default
	selection.live = false
	tip_state.requested_id = 0
	menu_state.seen = false
	last_id = 0

	tick.hits, tick.hits_prev = tick.hits_prev, tick.hits
	clear(&tick.hits)
	tick.rects, tick.rects_prev = tick.rects_prev, tick.rects
	clear(&tick.rects)
	tick.text_current, tick.text_prev = tick.text_prev, tick.text_current
	clear(&tick.text_current)
	_ = platform.swap(&tick.text_mem)
	clear(&tick.targets)
	_ = platform.swap(&tick.labels)
	clear(&tick.nodes)
	clear(&tick.stack)
	clear(&tick.lines)
	clear(&tick.floats)
	clear(&tick.deferred)
	clear(&tick.seen)
	platform.state.drag = {}
	platform.state.no_drag = {}

	resolve_hover()
	scroll_begin()

	if platform.state.pressed || platform.state.right_pressed {
		if menu_state.id != 0 && !in_chain(menu_state.id) {
			menu_state.id = 0
			if platform.state.pressed {
				platform.state.pressed = false
				platform.state.clicks = 0
			}
		}
	}

	if platform.state.pressed {
		press_at = platform.state.mouse
		if active == 0 {
			active = hot
		}
	}
}

@(private)
resolve_hover :: proc() {
	clear(&tick.chain)
	clear(&tick.hit_of)
	for hit, i in tick.hits_prev {
		tick.hit_of[hit.id] = i32(i)
	}

	hot = 0
	hot_scroll = 0
	hot_text = 0
	top_hit = -1

	mouse := platform.state.mouse
	hits := tick.hits_prev[:]
	for i := len(hits) - 1; i >= 0; i -= 1 {
		hit := hits[i]
		if .Capture in hit.flags && contains(hit.rect, mouse) {
			top_hit = i32(i)
			break
		}
	}

	over = top_hit >= 0
	if top_hit < 0 {
		return
	}

	topmost := hits[top_hit]
	if .Selectable in topmost.flags {
		hot_text = topmost.id
	}

	hit_idx := top_hit
	for hit_idx >= 0 {
		hit := hits[hit_idx]
		if hit_idx == top_hit || contains(hit.rect, mouse) {
			append(&tick.chain, hit.id)
			if hot == 0 && .Clickable in hit.flags {
				hot = hit.id
			}
			if hot_scroll == 0 && .Scroll in hit.flags {
				hot_scroll = hit.id
			}
		}

		if .Float in hit.flags {
			break
		}
		hit_idx = hit.parent
	}
}

in_chain :: proc(id: u64) -> bool {
	for chain_id in tick.chain {
		if chain_id == id {
			return true
		}
	}
	return false
}

end :: proc() {
	by_z :: proc(a, b: Deferred) -> bool {
		return a.z < b.z
	}
	slice.stable_sort_by(tick.deferred[:], by_z)
	for deferred_draw in tick.deferred {
		draw_tree(deferred_draw.node, NO_CLIP, -1)
	}
	clear(&tick.deferred)

	draw_tip()

	menu_was_dropped := menu_state.id != 0 && !menu_state.seen && !menu_state.opened
	if menu_was_dropped {
		menu_state.id = 0
	}
	menu_state.opened = false

	if !selection.live {
		selection.id = 0
	}
	if platform.state.released {
		active = 0
	}

	cursor := want_cursor
	if cursor == .Default && top_hit >= 0 {
		hits := tick.hits_prev[:]
		hit_idx := top_hit
		for hit_idx >= 0 && cursor == .Default {
			hit := hits[hit_idx]
			if hit.cursor != .Default {
				cursor = hit.cursor
			} else if hit.id == hot {
				cursor = .Pointer
			}

			if .Float in hit.flags {
				break
			}
			hit_idx = hit.parent
		}

		if cursor == .Default && hot_text != 0 {
			cursor = .Text
		}
	}
	if cursor != .Default && platform.state.cursor_want == .Default {
		platform.state.cursor_want = cursor
	}

	no_drag_count := 0
	for hit in tick.hits {
		if .Clickable not_in hit.flags || no_drag_count >= len(platform.state.no_drag) {
			continue
		}

		for drag_rect in platform.state.drag {
			overlap := intersect(drag_rect, hit.rect)
			if drag_rect.w > 0 && overlap.w > 0 && overlap.h > 0 {
				platform.state.no_drag[no_drag_count] = hit.rect
				no_drag_count += 1
				break
			}
		}
	}
}

key :: proc(keycode: sdl.Keycode, mods: Mods = {}) -> bool {
	for &event in platform.state.events {
		is_match := event.kind == .Key && !event.used && event.key == keycode && event.mods == mods
		if is_match {
			event.used = true
			return true
		}
	}
	return false
}

wake_in :: proc(seconds: f64) {
	wake_time := time + seconds
	if wake_at == 0 || wake_time < wake_at {
		wake_at = wake_time
	}
}

take_press :: proc() {
	press_taken = true
	if platform.state.pressed {
		active = 0
	}
}

id :: proc(name: string, element_key: int = 0) -> u64 {
	name_hash := hash.fnv64a(transmute([]u8)name)
	return name_hash ~ (u64(element_key) * ID_KEY_SPREAD) | 1
}

@(private)
hash_mix :: #force_inline proc(h, v: u64) -> u64 {
	mixed := (h ~ v) * FNV64_PRIME
	return mixed ~ (mixed >> 29)
}

@(private)
make_id :: proc(el: ^Element, loc: runtime.Source_Code_Location) -> u64 {
	if el.name != "" {
		return id(el.name, el.key)
	}

	id_hash: u64 = FNV64_OFFSET
	if len(tick.stack) > 0 {
		parent_idx := tick.stack[len(tick.stack) - 1]
		id_hash = tick.nodes[parent_idx].id
	}

	id_hash = hash_mix(id_hash, u64(uintptr(raw_data(loc.file_path))))
	id_hash = hash_mix(id_hash, u64(loc.line) << 20 | u64(loc.column))
	id_hash = hash_mix(id_hash, u64(el.key))

	repeat_count := tick.seen[id_hash]
	tick.seen[id_hash] = repeat_count + 1
	if repeat_count > 0 {
		id_hash = hash_mix(id_hash, u64(repeat_count))
	}

	return id_hash | 1
}

@(private)
add_node :: proc(el: ^Element, loc: runtime.Source_Code_Location, kind: Node_Kind) -> i32 {
	new_node_idx := i32(len(tick.nodes))

	parent: i32 = -1
	if len(tick.stack) > 0 {
		parent = tick.stack[len(tick.stack) - 1]
	}

	el.label = strings.clone(el.label, platform.tick_alloc())
	new_node_id := make_id(el, loc)

	new_node := Node {
		el     = el^,
		kind   = kind,
		id     = new_node_id,
		parent = parent,
		first  = -1,
		last   = -1,
		next   = -1,
	}
	append(&tick.nodes, new_node)

	if parent >= 0 {
		parent_node := &tick.nodes[parent]
		if parent_node.last >= 0 {
			tick.nodes[parent_node.last].next = new_node_idx
		} else {
			parent_node.first = new_node_idx
		}

		parent_node.last = new_node_idx
	}

	if el.float.to != .None && parent >= 0 {
		append(&tick.floats, new_node_idx)
	}

	return new_node_idx
}

@(deferred_out = close)
open :: proc(el: Element, loc := #caller_location) -> bool {
	enter(el, loc)
	return true
}

close :: proc(ok: bool) {
	if ok {
		leave()
	}
}

enter :: proc(el: Element, loc := #caller_location) -> u64 {
	el := el
	node_idx := add_node(&el, loc, .Box)
	append(&tick.stack, node_idx)
	return tick.nodes[node_idx].id
}

leave :: proc() {
	node_idx := pop(&tick.stack)
	close_node(node_idx)
}

@(private)
current_node :: #force_inline proc() -> ^Node {
	current_idx := tick.stack[len(tick.stack) - 1]
	return &tick.nodes[current_idx]
}

current :: proc() -> u64 {
	if len(tick.stack) > 0 {
		return current_node().id
	}
	return 0
}

parent_dir :: proc() -> Dir {
	if len(tick.stack) > 0 {
		return current_node().el.dir
	}
	return .Column
}

@(private)
close_leaf :: proc(node_idx: i32) {
	node := &tick.nodes[node_idx]
	node.w, node.min_w = size_axis(node.el.width, node.w, node.min_w)
	node.h, node.min_h = size_axis(node.el.height, node.h, node.min_h)

	last_id = node.id
	if node.parent < 0 {
		process_root(node_idx)
	}
}

@(private)
close_node :: proc(node_idx: i32) {
	fit_box(node_idx)

	node := &tick.nodes[node_idx]
	last_id = node.id
	if node.parent < 0 {
		process_root(node_idx)
	}
}

@(private)
mark :: proc(flags: Flags) -> ^Node {
	node := current_node()
	node.flags += flags
	return node
}

hovered :: proc() -> bool {
	node := mark({.Capture})
	return in_chain(node.id)
}

clicked :: proc() -> bool {
	node := mark({.Capture, .Clickable})
	return platform.state.released && active == node.id && in_chain(node.id)
}

pressed :: proc() -> bool {
	node := mark({.Capture, .Clickable})
	return platform.state.pressed && !press_taken && active == node.id
}

held :: proc() -> bool {
	node := mark({.Capture, .Clickable})
	return active == node.id && platform.state.down
}

rclicked :: proc() -> bool {
	node := mark({.Capture, .Clickable})
	return platform.state.right_pressed && hot == node.id
}

is_hot :: proc() -> bool {
	node := mark({.Capture, .Clickable})
	return hot == node.id
}

clickable :: proc() {
	mark({.Capture, .Clickable})
}

is_hovered :: proc(id: u64) -> bool {
	return in_chain(id)
}

is_active :: proc(id: u64) -> bool {
	return active == id
}

fill :: proc(color: Color) {
	current_node().el.fill = color
}

line :: proc(color: Color) {
	current_node().el.line = color
}

set_cursor :: proc(cursor: Cursor) {
	current_node().el.cursor = cursor
}

rect :: proc() -> Rect {
	node := current_node()
	return tick.rects_prev[node.id]
}

rect_of :: proc(id: u64) -> (Rect, bool) {
	if current_rect, ok := tick.rects[id]; ok {
		return current_rect, true
	}

	prev_rect, ok := tick.rects_prev[id]
	return prev_rect, ok
}

last_rect :: proc() -> Rect {
	last, _ := rect_of(last_id)
	return last
}

@(private)
inside_clickable :: proc() -> bool {
	for node_idx in tick.stack {
		node := &tick.nodes[node_idx]
		if .Clickable in node.flags {
			return true
		}

		hit_idx, was_hit := tick.hit_of[node.id]
		if was_hit && .Clickable in tick.hits_prev[hit_idx].flags {
			return true
		}
	}
	return false
}

over_id :: proc() -> u64 {
	if top_hit >= 0 {
		return tick.hits_prev[top_hit].id
	}
	return 0
}

targets :: proc() -> []Target {
	return tick.targets[:]
}

top_at :: proc(point: [2]f32) -> i32 {
	for i := len(tick.hits) - 1; i >= 0; i -= 1 {
		hit := tick.hits[i]
		if .Capture in hit.flags && contains(hit.rect, point) {
			return i32(i)
		}
	}
	return -1
}

reachable :: proc(target: Target) -> bool {
	center := [2]f32{target.rect.x + target.rect.w / 2, target.rect.y + target.rect.h / 2}
	hit_idx := top_at(center)
	if hit_idx < 0 {
		return true
	}

	for hit_idx >= 0 {
		hit := tick.hits[hit_idx]
		if hit.id == target.id || hit_idx == target.hit {
			return true
		}
		if .Float in hit.flags {
			break
		}
		hit_idx = hit.parent
	}
	return false
}

covered :: proc(point: [2]f32) -> bool {
	return top_at(point) >= 0
}

spacer :: proc(loc := #caller_location) {
	el := Element{}
	if parent_dir() == .Row {
		el.width = grow()
	} else {
		el.height = grow()
	}

	enter(el, loc)
	leave()
}

gap :: proc(size: f32, loc := #caller_location) {
	el := Element{}
	if parent_dir() == .Row {
		el.width = fixed(size)
	} else {
		el.height = fixed(size)
	}

	enter(el, loc)
	leave()
}

box :: proc(el: Element, loc := #caller_location) {
	enter(el, loc)
	leave()
}

icon :: proc(icon_kind: Icon, color: Color = {}, size: f32 = 16, loc := #caller_location) {
	el := Element {
		width  = fixed(size),
		height = fixed(size),
	}
	node_idx := add_node(&el, loc, .Icon)

	icon_color: Color = theme.MUTED
	if color.a > 0 {
		icon_color = color
	}

	node := &tick.nodes[node_idx]
	node.icon = icon_kind
	node.color = icon_color
	node.w = size
	node.h = size
	node.min_w = size
	node.min_h = size
	close_leaf(node_idx)
}

custom :: proc(el: Element, draw: proc(a: Rect, data: rawptr), data: rawptr = nil, loc := #caller_location) {
	el := el
	node_idx := add_node(&el, loc, .Custom)

	node := &tick.nodes[node_idx]
	node.draw = draw
	node.data = data
	if el.width.kind == .Fixed {
		node.w = el.width.value
	}
	if el.height.kind == .Fixed {
		node.h = el.height.value
	}

	close_leaf(node_idx)
}

background :: proc(data: $T, draw: proc(a: Rect, data: ^T)) {
	node := current_node()
	node.el.background = transmute(proc(a: Rect, data: rawptr))draw
	node.el.background_data = new_clone(data, tick_alloc())
}

paint :: proc(el: Element, data: $T, draw: proc(a: Rect, data: ^T), loc := #caller_location) {
	data_copy := new_clone(data, tick_alloc())
	custom(el, transmute(proc(a: Rect, data: rawptr))draw, data_copy, loc)
}

@(private)
draw_tip :: proc() {
	if tip_state.requested_id == 0 {
		tip_state.id = 0
		return
	}

	if tip_state.id != tip_state.requested_id {
		tip_state.id = tip_state.requested_id
		tip_state.since = time
	}

	wait := TIP_DELAY - (time - tip_state.since)
	if wait > 0 {
		wake_in(wait + 0.01)
		return
	}

	anchor_rect, ok := rect_of(tip_state.requested_id)
	if !ok {
		return
	}

	tip_on := Anchor.Bottom
	tip_self := Anchor.Top
	tip_offset_y: f32 = 6
	if tip_state.above {
		tip_on = .Top
		tip_self = .Bottom
		tip_offset_y = -6
	}

	tip_float := Float {
		to     = .Rect,
		rect   = anchor_rect,
		on     = tip_on,
		self   = tip_self,
		offset = {0, tip_offset_y},
		clamp  = true,
	}
	tip_box := Element {
		float = tip_float,
		surface = .Tip,
		height = fixed(26),
		padding = {x = 8},
		dir = .Row,
		align = .Center,
	}
	if open(tip_box) {
		label(tip_state.text, {variant = .Label})
	}
}

tooltip :: proc(tip: string, above := false) {
	if tip == "" || len(tick.stack) == 0 {
		return
	}

	node := current_node()
	if !in_chain(node.id) {
		return
	}
	if active != 0 && active != node.id {
		return
	}

	tip_state.requested_id = node.id
	tip_state.text = strings.clone(tip, tick_alloc())
	tip_state.above = above
}

open_menu :: proc(name: string, right := false, up := false, anchor: u64 = 0) {
	from := anchor
	if from == 0 {
		from = last_id
		if active != 0 {
			from = active
		}
	}
	anchor_rect, _ := rect_of(from)

	on, self: Anchor
	switch {
	case !up && !right:
		on = .Bottom_Left
		self = .Top_Left
	case !up && right:
		on = .Bottom_Right
		self = .Top_Right
	case up && !right:
		on = .Top_Left
		self = .Bottom_Left
	case:
		on = .Top_Right
		self = .Bottom_Right
	}

	offset_y: f32 = 4
	if up {
		offset_y = -4
	}

	menu_float := Float {
		to     = .Rect,
		rect   = anchor_rect,
		on     = on,
		self   = self,
		offset = {0, offset_y},
		clamp  = true,
	}
	open_menu_float(name, menu_float)
}

open_menu_at :: proc(name: string, point: [2]f32) {
	menu_float := Float {
		to    = .Rect,
		rect  = {point.x, point.y, 0, 0},
		clamp = true,
	}
	open_menu_float(name, menu_float)
}

open_menu_float :: proc(name: string, menu_float: Float) {
	menu_float := menu_float
	if menu_float.z == 0 {
		menu_float.z = 100
	}

	menu_state.id = id(name)
	menu_state.float = menu_float
	menu_state.opened = true
}

toggle_menu :: proc(name: string, right := false, up := false, anchor: u64 = 0) {
	if menu_state.id == id(name) {
		menu_state.id = 0
	} else {
		open_menu(name, right, up, anchor)
	}
}

close_menu :: proc() {
	menu_state.id = 0
}

menu_open :: proc(name := "") -> bool {
	if name == "" {
		return menu_state.id != 0
	}
	return menu_state.id == id(name)
}

@(deferred_out = close)
menu :: proc(name: string, width: f32 = 200, loc := #caller_location) -> bool {
	return popup(name, width, {x = 4, y = 5}, loc)
}

@(deferred_out = close)
popover :: proc(
	name: string,
	width: f32 = 240,
	padding := Pad{x = 12, y = 12},
	gap: f32 = 8,
	loc := #caller_location,
) -> bool {
	ok := popup(name, width, padding, loc)
	if ok {
		current_node().el.gap = gap
	}
	return ok
}

@(private)
popup :: proc(name: string, width: f32, padding: Pad, loc: runtime.Source_Code_Location) -> bool {
	if menu_state.id != id(name) {
		return false
	}
	if !menu_state.opened && key(sdl.K_ESCAPE) {
		menu_state.id = 0
		return false
	}
	menu_state.seen = true

	popup_width := fit()
	if width > 0 {
		popup_width = fixed(width)
	}

	popup_box := Element {
		name    = name,
		width   = popup_width,
		surface = .Popover,
		padding = padding,
		float   = menu_state.float,
		block   = true,
	}
	enter(popup_box, loc)
	return true
}

item :: proc(
	text: string,
	item_icon: Icon = .None,
	danger := false,
	checked := false,
	keys := "",
	loc := #caller_location,
) -> bool {
	row := Element {
		dir = .Row,
		width = grow(),
		height = fixed(32),
		padding = {x = 8},
		gap = 10,
		align = .Center,
		radius = 6,
		role = "menuitem",
		label = text,
	}

	hit := false
	if open(row, loc) {
		hit = clicked()

		row_fill: Color
		if hovered() {
			row_fill = theme.FILL_STRONG
		}
		fill(row_fill)

		icon_color: Color = theme.MUTED
		text_tone := Tone.Ink
		if danger {
			icon_color = theme.DANGER
			text_tone = .Danger
		}

		if item_icon != .None {
			icon(item_icon, icon_color)
		}
		label(text, {tone = text_tone, width = grow()})
		if keys != "" {
			label(keys, {tone = .Muted, variant = .Label})
		}
		if checked {
			icon(.Check, theme.INK)
		}
	}

	if hit {
		menu_state.id = 0
	}
	return hit
}

separator :: proc(loc := #caller_location) {
	if open({width = grow(), padding = {y = 4}}, loc) {
		hairline := 1 / pixel_ratio()
		box({width = grow(), height = fixed(hairline), fill = theme.LINE})
	}
}

line_width :: proc(width: f32) {
	current_node().el.line_w = width
}

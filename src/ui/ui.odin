package ui

import "../platform"
import r "../render"
import "../theme"
import "base:runtime"
import "core:hash"
import "core:slice"
import "core:strings"
import sdl "vendor:sdl3"

Rect :: platform.Rect
Color :: r.Color
Cursor :: platform.Cursor
Mods :: platform.Mods

contains :: platform.contains
frame_alloc :: platform.frame_alloc
clipboard_set :: platform.clipboard_set
clipboard_get :: platform.clipboard_get

@(private)
plat: ^platform.Platform

@(init)
bind_platform :: proc "contextless" () {
	plat = &platform.plat
}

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

fit :: proc(lo: f32 = 0, hi: f32 = 0) -> Size {
	return {.Fit, 0, lo, hi}
}

grow :: proc(lo: f32 = 0, hi: f32 = 0) -> Size {
	return {.Grow, 0, lo, hi}
}

fixed :: proc(v: f32) -> Size {
	return {.Fixed, v, v, v}
}

percent :: proc(p: f32) -> Size {
	return {.Percent, p, 0, 0}
}

Pad :: struct {
	x, y:                     f32,
	left, top, right, bottom: f32,
}

all :: proc(v: f32) -> Pad {
	return {x = v, y = v}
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

surface_style :: proc(s: Surface) -> Surface_Style {
	switch s {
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
	dir:         Dir,
	width:       Size,
	height:      Size,
	padding:     Pad,
	gap:         f32,
	line_gap:    f32,
	align:       Align,
	justify:     Justify,
	wrap:        bool,
	surface:     Surface,
	fill:        Color,
	line:        Color,
	line_w:      f32,
	edges:       Edges,
	dividers:    Color,
	radius:      f32,
	shadow:      theme.Shadow,
	dashed:      bool,
	clip:        bool,
	scroll:      bool,
	float:       Float,
	offset:      [2]f32,
	key:         int,
	name:        string,
	role:        string,
	label:       string,
	cursor:      Cursor,
	block:       bool,
	drag_window: bool,
	passive:     bool,
	bg:          proc(a: Rect, data: rawptr),
	bg_data:     rawptr,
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
	e:           Element,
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
	pref:        f32,
	str:         string,
	style:       Style,
	wrap:        bool,
	ellipsis:    bool,
	max_lines:   int,
	align:       Align,
	line_lo:     i32,
	line_n:      i32,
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
	a:     Rect,
	role:  string,
	label: string,
	layer: int,
}

Deferred :: struct {
	node: i32,
	z:    i32,
}

Frame :: struct {
	nodes:      [dynamic]Node,
	stack:      [dynamic]i32,
	lines:      [dynamic]Line,
	floats:     [dynamic]i32,
	deferred:   [dynamic]Deferred,
	seen:       map[u64]u32,
	hits:       [dynamic]Hit,
	hits_prev:  [dynamic]Hit,
	hit_of:     map[u64]i32,
	rects:      map[u64]Rect,
	rects_prev: map[u64]Rect,
	text_cur:   map[u64]Text_Info,
	text_prev:  map[u64]Text_Info,
	text_mem:   platform.Swap,
	targets:    [dynamic]Target,
	labels:     platform.Swap,
	chain:      [dynamic]u64,
}

frame: Frame

t: f64
dt: f64
busy: bool
wake_at: f64
focus: u64
caret_t: f64
over: bool
hot: u64
active: u64
hot_scroll: u64
hot_text: u64
last_id: u64
press_taken: bool
press_at: [2]f32
frame_no: u64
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
	id:    u64,
	since: f64,
	cur:   u64,
	text:  string,
	above: bool,
}

begin :: proc() {
	if !inited {
		inited = true
		heap := runtime.heap_allocator()
		frame.nodes = make([dynamic]Node, 0, 1024, heap)
		frame.stack = make([dynamic]i32, 0, 64, heap)
		frame.lines = make([dynamic]Line, 0, 1024, heap)
		frame.floats = make([dynamic]i32, 0, 32, heap)
		frame.deferred = make([dynamic]Deferred, 0, 32, heap)
		frame.seen = make(map[u64]u32, 1024, heap)
		frame.hits = make([dynamic]Hit, 0, 1024, heap)
		frame.hits_prev = make([dynamic]Hit, 0, 1024, heap)
		frame.hit_of = make(map[u64]i32, 1024, heap)
		frame.rects = make(map[u64]Rect, 1024, heap)
		frame.rects_prev = make(map[u64]Rect, 1024, heap)
		frame.text_cur = make(map[u64]Text_Info, 64, heap)
		frame.text_prev = make(map[u64]Text_Info, 64, heap)
		frame.targets = make([dynamic]Target, 0, 256, heap)
		frame.chain = make([dynamic]u64, 0, 32, heap)
		sel.text = make([dynamic]u8, 0, 256, heap)
		field_buf = make([dynamic]u8, 0, 256, heap)
		scrolls = make(map[u64]Scroll, 32, heap)
	}

	frame_no += 1
	now := platform.now()
	dt = clamp(now - t, 0, 0.1)
	t = now
	busy = false
	press_taken = false
	want_cursor = .Default
	sel.live = false
	tip_state.cur = 0
	menu_state.seen = false
	last_id = 0

	frame.hits, frame.hits_prev = frame.hits_prev, frame.hits
	clear(&frame.hits)
	frame.rects, frame.rects_prev = frame.rects_prev, frame.rects
	clear(&frame.rects)
	frame.text_cur, frame.text_prev = frame.text_prev, frame.text_cur
	clear(&frame.text_cur)
	_ = platform.swap(&frame.text_mem)
	clear(&frame.targets)
	_ = platform.swap(&frame.labels)
	clear(&frame.nodes)
	clear(&frame.stack)
	clear(&frame.lines)
	clear(&frame.floats)
	clear(&frame.deferred)
	clear(&frame.seen)
	plat.drag, plat.no_drag = {}, {}

	resolve_hover()
	scroll_begin()

	if plat.pressed || plat.rpressed {
		if menu_state.id != 0 && !in_chain(menu_state.id) {
			menu_state.id = 0
			if plat.pressed {
				plat.pressed = false
				plat.clicks = 0
			}
		}
	}
	if plat.pressed {
		press_at = plat.mouse
		if active == 0 do active = hot
	}
}

@(private)
resolve_hover :: proc() {
	clear(&frame.chain)
	clear(&frame.hit_of)
	for h, i in frame.hits_prev do frame.hit_of[h.id] = i32(i)
	hot, hot_scroll, hot_text = 0, 0, 0
	top_hit = -1
	m := plat.mouse
	hits := frame.hits_prev[:]
	for i := len(hits) - 1; i >= 0; i -= 1 {
		if .Capture in hits[i].flags && contains(hits[i].rect, m) {
			top_hit = i32(i)
			break
		}
	}
	over = top_hit >= 0
	if top_hit < 0 do return

	if .Selectable in hits[top_hit].flags do hot_text = hits[top_hit].id
	i := top_hit
	for i >= 0 {
		h := hits[i]
		if i == top_hit || contains(h.rect, m) {
			append(&frame.chain, h.id)
			if hot == 0 && .Clickable in h.flags do hot = h.id
			if hot_scroll == 0 && .Scroll in h.flags do hot_scroll = h.id
		}
		if .Float in h.flags do break
		i = h.parent
	}
}

in_chain :: proc(id: u64) -> bool {
	for c in frame.chain do if c == id do return true
	return false
}

end :: proc() {
	slice.stable_sort_by(frame.deferred[:], proc(a, b: Deferred) -> bool {return a.z < b.z})
	for d in frame.deferred do draw_tree(d.node, NO_CLIP, -1)
	clear(&frame.deferred)

	draw_tip()

	if menu_state.id != 0 && !menu_state.seen && !menu_state.opened do menu_state.id = 0
	menu_state.opened = false

	if !sel.live do sel.id = 0
	if plat.released do active = 0

	cursor := want_cursor
	if cursor == .Default && top_hit >= 0 {
		hits := frame.hits_prev[:]
		i := top_hit
		for i >= 0 && cursor == .Default {
			h := hits[i]
			if h.cursor != .Default do cursor = h.cursor
			else if h.id == hot do cursor = .Pointer
			if .Float in h.flags do break
			i = h.parent
		}
		if cursor == .Default && hot_text != 0 do cursor = .Text
	}
	if cursor != .Default && plat.cursor_want == .Default do platform.set_cursor(cursor)

	nd := 0
	for h in frame.hits {
		if .Clickable not_in h.flags || nd >= len(plat.no_drag) do continue
		for d in plat.drag {
			if d.w > 0 && intersect(d, h.rect).w > 0 {
				plat.no_drag[nd] = h.rect
				nd += 1
				break
			}
		}
	}
}

key :: proc(k: sdl.Keycode, mods: Mods = {}) -> bool {
	for &e in plat.events {
		if e.kind == .Key && !e.used && e.key == k && e.mods == mods {
			e.used = true
			return true
		}
	}
	return false
}

wake_in :: proc(s: f64) {
	at := t + s
	if wake_at == 0 || at < wake_at do wake_at = at
}

take_press :: proc() {
	press_taken = true
	if plat.pressed do active = 0
}

id :: proc(name: string, n: int = 0) -> u64 {
	h := hash.fnv64a(transmute([]u8)name)
	return h ~ (u64(n) * 0x9E3779B97F4A7C15) | 1
}

@(private)
mix :: #force_inline proc(h, v: u64) -> u64 {
	x := (h ~ v) * 0x100000001b3
	return x ~ (x >> 29)
}

@(private)
make_id :: proc(e: ^Element, loc: runtime.Source_Code_Location) -> u64 {
	if e.name != "" do return id(e.name, e.key)
	h: u64 = 0xcbf29ce484222325
	if len(frame.stack) > 0 do h = frame.nodes[frame.stack[len(frame.stack) - 1]].id
	h = mix(h, u64(uintptr(raw_data(loc.file_path))))
	h = mix(h, u64(loc.line) << 20 | u64(loc.column))
	h = mix(h, u64(e.key))
	n := frame.seen[h]
	frame.seen[h] = n + 1
	if n > 0 do h = mix(h, u64(n))
	return h | 1
}

@(private)
add_node :: proc(e: ^Element, loc: runtime.Source_Code_Location, kind: Node_Kind) -> i32 {
	idx := i32(len(frame.nodes))
	parent: i32 = len(frame.stack) > 0 ? frame.stack[len(frame.stack) - 1] : -1
	nid := make_id(e, loc)
	e.label = strings.clone(e.label, platform.frame_alloc())
	append(&frame.nodes, Node{e = e^, kind = kind, id = nid, parent = parent, first = -1, last = -1, next = -1})
	if parent >= 0 {
		p := &frame.nodes[parent]
		if p.last >= 0 do frame.nodes[p.last].next = idx
		else do p.first = idx
		p.last = idx
	}
	if e.float.to != .None && parent >= 0 do append(&frame.floats, idx)
	return idx
}

@(deferred_out = close)
open :: proc(e: Element, loc := #caller_location) -> bool {
	enter(e, loc)
	return true
}

close :: proc(ok: bool) {
	if ok do leave()
}

enter :: proc(e: Element, loc := #caller_location) -> u64 {
	e := e
	i := add_node(&e, loc, .Box)
	append(&frame.stack, i)
	return frame.nodes[i].id
}

leave :: proc() {
	i := pop(&frame.stack)
	close_node(i)
}

@(private)
cur :: #force_inline proc() -> ^Node {
	return &frame.nodes[frame.stack[len(frame.stack) - 1]]
}

current :: proc() -> u64 {
	return len(frame.stack) > 0 ? cur().id : 0
}

parent_dir :: proc() -> Dir {
	return len(frame.stack) > 0 ? cur().e.dir : .Column
}

@(private)
close_leaf :: proc(i: i32) {
	n := &frame.nodes[i]
	n.w, n.min_w = size_axis(n.e.width, n.w, n.min_w)
	n.h, n.min_h = size_axis(n.e.height, n.h, n.min_h)
	last_id = n.id
	if n.parent < 0 do process_root(i)
}

@(private)
close_node :: proc(i: i32) {
	fit_box(i)
	last_id = frame.nodes[i].id
	if frame.nodes[i].parent < 0 do process_root(i)
}

@(private)
mark :: proc(f: Flags) -> ^Node {
	n := cur()
	n.flags += f
	return n
}

hovered :: proc() -> bool {
	return in_chain(mark({.Capture}).id)
}

clicked :: proc() -> bool {
	n := mark({.Capture, .Clickable})
	return plat.released && active == n.id && in_chain(n.id)
}

pressed :: proc() -> bool {
	n := mark({.Capture, .Clickable})
	return plat.pressed && !press_taken && active == n.id
}

held :: proc() -> bool {
	n := mark({.Capture, .Clickable})
	return active == n.id && plat.down
}

rclicked :: proc() -> bool {
	n := mark({.Capture, .Clickable})
	return plat.rpressed && hot == n.id
}

is_hot :: proc() -> bool {
	n := mark({.Capture, .Clickable})
	return hot == n.id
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

fill :: proc(c: Color) {
	cur().e.fill = c
}

line :: proc(c: Color) {
	cur().e.line = c
}

set_cursor :: proc(c: Cursor) {
	cur().e.cursor = c
}

rect :: proc() -> Rect {
	return frame.rects_prev[cur().id]
}

rect_of :: proc(id: u64) -> (Rect, bool) {
	if a, ok := frame.rects[id]; ok do return a, true
	a, ok := frame.rects_prev[id]
	return a, ok
}

last_rect :: proc() -> Rect {
	a, _ := rect_of(last_id)
	return a
}

@(private)
inside_clickable :: proc() -> bool {
	for i in frame.stack {
		n := &frame.nodes[i]
		if .Clickable in n.flags do return true
		if h, ok := frame.hit_of[n.id]; ok && .Clickable in frame.hits_prev[h].flags do return true
	}
	return false
}

over_ui :: proc() -> bool {
	return over
}

over_id :: proc() -> u64 {
	return top_hit >= 0 ? frame.hits_prev[top_hit].id : 0
}

targets :: proc() -> []Target {
	return frame.targets[:]
}

top_at :: proc(p: [2]f32) -> i32 {
	for i := len(frame.hits) - 1; i >= 0; i -= 1 {
		if .Capture in frame.hits[i].flags && contains(frame.hits[i].rect, p) do return i32(i)
	}
	return -1
}

reachable :: proc(tg: Target) -> bool {
	c := [2]f32{tg.a.x + tg.a.w / 2, tg.a.y + tg.a.h / 2}
	i := top_at(c)
	if i < 0 do return true
	for i >= 0 {
		h := frame.hits[i]
		if h.id == tg.id do return true
		if .Float in h.flags do break
		i = h.parent
	}
	return false
}

covered :: proc(p: [2]f32) -> bool {
	return top_at(p) >= 0
}

spacer :: proc(loc := #caller_location) {
	e := Element{}
	if parent_dir() == .Row do e.width = grow()
	else do e.height = grow()
	enter(e, loc)
	leave()
}

gap :: proc(v: f32, loc := #caller_location) {
	e := Element{}
	if parent_dir() == .Row do e.width = fixed(v)
	else do e.height = fixed(v)
	enter(e, loc)
	leave()
}

box :: proc(e: Element, loc := #caller_location) {
	enter(e, loc)
	leave()
}

icon :: proc(ic: Icon, color: Color = {}, size: f32 = 16, loc := #caller_location) {
	e := Element {
		width  = fixed(size),
		height = fixed(size),
	}
	i := add_node(&e, loc, .Icon)
	n := &frame.nodes[i]
	n.icon = ic
	n.color = color.a > 0 ? color : theme.MUTED
	n.w, n.h, n.min_w, n.min_h = size, size, size, size
	close_leaf(i)
}

custom :: proc(e: Element, draw: proc(a: Rect, data: rawptr), data: rawptr = nil, loc := #caller_location) {
	e := e
	i := add_node(&e, loc, .Custom)
	n := &frame.nodes[i]
	n.draw = draw
	n.data = data
	if e.width.kind == .Fixed do n.w = e.width.value
	if e.height.kind == .Fixed do n.h = e.height.value
	close_leaf(i)
}

bg :: proc(data: $T, draw: proc(a: Rect, data: ^T)) {
	n := cur()
	n.e.bg = transmute(proc(a: Rect, data: rawptr))draw
	n.e.bg_data = new_clone(data, frame_alloc())
}

paint :: proc(e: Element, data: $T, draw: proc(a: Rect, data: ^T), loc := #caller_location) {
	p := new_clone(data, frame_alloc())
	custom(e, transmute(proc(a: Rect, data: rawptr))draw, p, loc)
}

@(private)
draw_tip :: proc() {
	if tip_state.cur == 0 {
		tip_state.id = 0
		return
	}
	if tip_state.id != tip_state.cur {
		tip_state.id = tip_state.cur
		tip_state.since = t
	}
	wait := 0.45 - (t - tip_state.since)
	if wait > 0 {
		wake_in(wait + 0.01)
		return
	}
	a, ok := rect_of(tip_state.cur)
	if !ok do return
	fl := Float {
		to     = .Rect,
		rect   = a,
		on     = tip_state.above ? .Top : .Bottom,
		self   = tip_state.above ? .Bottom : .Top,
		offset = {0, tip_state.above ? -6 : 6},
		clamp  = true,
	}
	if open({float = fl, surface = .Tip, height = fixed(26), padding = {x = 8}, dir = .Row, align = .Center}) {
		label(tip_state.text, {variant = .Label})
	}
}

tooltip :: proc(tip: string, above := false) {
	if tip == "" || len(frame.stack) == 0 do return
	n := cur()
	if !in_chain(n.id) do return
	if active != 0 && active != n.id do return
	tip_state.cur = n.id
	tip_state.text = strings.clone(tip, frame_alloc())
	tip_state.above = above
}

open_menu :: proc(name: string, right := false, up := false, anchor: u64 = 0) {
	from := anchor
	if from == 0 do from = active != 0 ? active : last_id
	a, _ := rect_of(from)
	on, self: Anchor
	switch {
	case !up && !right:
		on, self = .Bottom_Left, .Top_Left
	case !up && right:
		on, self = .Bottom_Right, .Top_Right
	case up && !right:
		on, self = .Top_Left, .Bottom_Left
	case:
		on, self = .Top_Right, .Bottom_Right
	}
	open_menu_float(name, {to = .Rect, rect = a, on = on, self = self, offset = {0, up ? -4 : 4}, clamp = true})
}

open_menu_at :: proc(name: string, p: [2]f32) {
	open_menu_float(name, {to = .Rect, rect = {p.x, p.y, 0, 0}, clamp = true})
}

open_menu_float :: proc(name: string, f: Float) {
	f := f
	if f.z == 0 do f.z = 100
	menu_state.id = id(name)
	menu_state.float = f
	menu_state.opened = true
}

toggle_menu :: proc(name: string, right := false, up := false, anchor: u64 = 0) {
	if menu_state.id == id(name) do menu_state.id = 0
	else do open_menu(name, right, up, anchor)
}

close_menu :: proc() {
	menu_state.id = 0
}

menu_open :: proc(name := "") -> bool {
	if name == "" do return menu_state.id != 0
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
	if ok do cur().e.gap = gap
	return ok
}

@(private)
popup :: proc(name: string, width: f32, padding: Pad, loc: runtime.Source_Code_Location) -> bool {
	if menu_state.id != id(name) do return false
	if !menu_state.opened && key(sdl.K_ESCAPE) {
		menu_state.id = 0
		return false
	}
	menu_state.seen = true
	enter(
		{
			name = name,
			width = width > 0 ? fixed(width) : fit(),
			surface = .Popover,
			padding = padding,
			float = menu_state.float,
			block = true,
		},
		loc,
	)
	return true
}

item :: proc(
	text: string,
	ic: Icon = .None,
	danger := false,
	checked := false,
	keys := "",
	loc := #caller_location,
) -> bool {
	hit := false
	if open(
		{
			dir = .Row,
			width = grow(),
			height = fixed(32),
			padding = {x = 8},
			gap = 10,
			align = .Center,
			radius = 6,
			role = "menuitem",
			label = text,
		},
		loc,
	) {
		hit = clicked()
		fill(hovered() ? theme.FILL_STRONG : {})
		if ic != .None do icon(ic, danger ? theme.DANGER : theme.MUTED)
		label(text, {tone = danger ? .Danger : .Ink, width = grow()})
		if keys != "" do label(keys, {tone = .Muted, variant = .Label})
		if checked do icon(.Check, theme.INK)
	}
	if hit do menu_state.id = 0
	return hit
}

separator :: proc(loc := #caller_location) {
	if open({width = grow(), padding = {y = 4}}, loc) {
		box({width = grow(), height = fixed(1 / dpr()), fill = theme.LINE})
	}
}

line_width :: proc(w: f32) {
	cur().e.line_w = w
}

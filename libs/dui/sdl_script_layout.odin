#+build !js
#+private
package dui

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"

MOTION_SAMPLE_SECONDS :: 0.05
NEAR_PX :: 24
CENTRED_PX :: 2
MOVED_PX :: 2

Layout_Script :: struct {
	saved:       map[string]Rect,
	sample_step: int,
	sample_hash: u64,
}

layout_script: Layout_Script

script_layout :: proc(host: ^Sdl_Host, command, arg: string) -> bool {
	step := fmt.tprintf("%s:%s", command, arg)
	parts := strings.split(arg, "|", context.temp_allocator)

	switch command {
	case "expect-offset":
		check_offset(host, step, parts)
	case "expect-scroll":
		check_field_scroll(host, step, parts)
	case "expect-bar":
		check_bar(host, step, parts)
	case "remember":
		node, found := layout_find(host, arg)
		if !found {
			report(host, false, step, "not found")
			return true
		}

		rect := layout_rect(host, node)
		label := strings.clone(strings.trim_prefix(arg, "@"))
		layout_script.saved[label] = rect
	case "expect-moved", "expect-still":
		if command == "expect-still" && len(parts) == 1 {
			check_motion(host, step, arg, false)
		} else {
			check_moved(host, step, parts, command == "expect-moved")
		}
	case "expect-moving":
		check_motion(host, step, arg, true)
	case "expect-pos":
		check_pos(host, step, parts)
	case "expect-order":
		check_order(host, step, parts)
	case "expect-clear":
		check_clear(host, step, parts)
	case "expect-below":
		if len(parts) != 2 {
			report(host, false, step, "bad step")
			return true
		}
		a, b, ok := layout_pair(host, step, parts[0], parts[1])
		if !ok do return true

		b_bottom := b.y + b.h
		report(
			host,
			a.y >= b_bottom - 0.5,
			step,
			fmt.tprintf("top %.1f, bottom of b %.1f", a.y, b_bottom),
		)
	case "expect-near":
		check_near(host, step, parts)
	case "expect-at":
		check_at(host, step, parts)
	case "expect-size":
		check_size(host, step, parts)
	case "expect-view":
		if len(parts) != 2 || (parts[1] != "visible" && parts[1] != "hidden") {
			report(host, false, step, "bad step")
			return true
		}

		state := view_state(host, parts[0])
		report(host, (state == "visible") == (parts[1] == "visible"), step, state)
	case "expect-top":
		check_top(host, step, parts)
	case "rtl":
		if arg != "on" && arg != "off" {
			report(host, false, step, "bad step")
			return true
		}

		host.ui.rtl = arg == "on"
		host.ui.dirty = true
		wake_frame(host)
	case "expect-pixel-aligned":
		check_pixel_aligned(host, step, arg)
	case "expect-align":
		check_align(host, step, parts)
	case:
		return false
	}

	return true
}

layout_find :: proc(host: ^Sdl_Host, spec: string) -> (A11y_Node, bool) {
	node_idx := layout_find_index(host, spec)
	if node_idx < 0 do return {}, false

	return host.out.a11y[node_idx], true
}

layout_find_index :: proc(host: ^Sdl_Host, spec: string) -> int {
	label := strings.trim_prefix(spec, "@")
	want_role := ""
	if colon_idx := strings.index_byte(label, ':'); colon_idx > 0 {
		want_role = label[:colon_idx]
		label = label[colon_idx + 1:]
	}

	nodes := host.out.a11y
	for pass in 0 ..< 4 {
		need_drawn := pass % 2 == 0
		prefix := pass >= 2
		for node, node_idx in nodes {
			if need_drawn && (node.rect.w <= 0 || node.rect.h <= 0) {
				continue
			}
			if want_role != "" &&
			   role_name(node) != want_role &&
			   role_name(node.role) != want_role {
				continue
			}

			if node.label == label || prefix && strings.has_prefix(node.label, label) {
				return node_idx
			}
		}
	}

	return -1
}

ui_node_index :: proc(host: ^Sdl_Host, id: Id) -> i32 {
	for &node, node_idx in host.ui.nodes {
		if node.id == id do return i32(node_idx)
	}

	return -1
}

layout_rect :: proc(host: ^Sdl_Host, node: A11y_Node) -> Rect {
	if node_idx := ui_node_index(host, node.id); node_idx >= 0 {
		return node_rect(&host.ui.nodes[node_idx])
	}

	return node.rect
}

window_rect :: proc(host: ^Sdl_Host) -> Rect {
	return {0, 0, host.ui.size.x, host.ui.size.y}
}

layout_pair :: proc(host: ^Sdl_Host, step, spec_a, spec_b: string) -> (Rect, Rect, bool) {
	a, a_found := layout_find(host, spec_a)
	if !a_found {
		report(host, false, step, fmt.tprintf("%s not found", spec_a))
		return {}, {}, false
	}

	if spec_b == "window" {
		return layout_rect(host, a), window_rect(host), true
	}

	b, b_found := layout_find(host, spec_b)
	if !b_found {
		report(host, false, step, fmt.tprintf("%s not found", spec_b))
		return {}, {}, false
	}

	return layout_rect(host, a), layout_rect(host, b), true
}

match_value :: proc(raw: string, got: f32) -> (matched: bool, valid: bool) {
	spec := strings.trim_space(raw)
	if spec == "*" do return true, true

	if dots_idx := strings.index(spec, ".."); dots_idx >= 0 {
		low, low_ok := strconv.parse_f32(spec[:dots_idx])
		high, high_ok := strconv.parse_f32(spec[dots_idx + 2:])
		if !low_ok || !high_ok do return false, false

		return got >= low - 0.01 && got <= high + 0.01, true
	}

	want, ok := strconv.parse_f32(spec)
	if !ok do return false, false

	return abs(got - want) <= 0.5, true
}

match_pair :: proc(host: ^Sdl_Host, step, spec: string, got: Vec2) {
	axes := strings.split(spec, ",", context.temp_allocator)
	got_text := fmt.tprintf("%.1f,%.1f", got.x, got.y)
	if len(axes) != 2 {
		report(host, false, step, "bad step")
		return
	}

	x_ok, x_valid := match_value(axes[0], got.x)
	y_ok, y_valid := match_value(axes[1], got.y)
	if !x_valid || !y_valid {
		report(host, false, step, "bad step")
		return
	}

	report(host, x_ok && y_ok, step, got_text)
}

scroller_in_subtree :: proc(host: ^Sdl_Host, node_idx: i32) -> i32 {
	nodes := host.ui.nodes[:]
	for i in node_idx ..= nodes[node_idx].end {
		if nodes[i].flags & {.Scroll_X, .Scroll_Y} != {} {
			return i
		}
	}

	return -1
}

check_offset :: proc(host: ^Sdl_Host, step: string, parts: []string) {
	if len(parts) != 2 {
		report(host, false, step, "bad step")
		return
	}
	node, found := layout_find(host, parts[0])
	if !found {
		report(host, false, step, "not found")
		return
	}

	node_idx := ui_node_index(host, node.id)
	scroller_idx: i32 = -1
	if node_idx >= 0 do scroller_idx = scroller_in_subtree(host, node_idx)
	if scroller_idx < 0 {
		report(host, false, step, "not a scroll container")
		return
	}

	scroll_node := &host.ui.nodes[scroller_idx]
	offset: Vec2
	if ex := node_extra(&host.ui, scroll_node); ex != nil do offset = ex.scroll
	if scroll_state := scroll_state(&host.ui, scroll_node.id); scroll_state != nil {
		offset = scroll_state.offset
	}

	match_pair(host, step, parts[1], offset)
}

field_draw_of :: proc(host: ^Sdl_Host, id: Id) -> (^Field_Draw, Rect, bool) {
	text_id := sub_id(id, FIELD_TEXT_TAG)
	for &node in host.ui.nodes {
		is_field_node := node.id == id || node.id == text_id
		ex := node_extra(&host.ui, &node)
		if is_field_node && ex != nil && ex.draw == field_draw && ex.draw_data != nil {
			return (^Field_Draw)(ex.draw_data), node_rect(&node), true
		}
	}

	return nil, {}, false
}

field_inner :: proc(draw: ^Field_Draw, rect: Rect) -> Rect {
	padding := draw.padding
	return {
		rect.x + padding.left,
		rect.y + padding.top,
		rect.w - padding.left - padding.right,
		rect.h - padding.top - padding.bottom,
	}
}

check_field_scroll :: proc(host: ^Sdl_Host, step: string, parts: []string) {
	if len(parts) != 2 || (parts[1] != "start" && parts[1] != "middle" && parts[1] != "end") {
		report(host, false, step, "bad step")
		return
	}

	node, found := layout_find(host, parts[0])
	if !found {
		report(host, false, step, "not found")
		return
	}

	draw, rect, is_field := field_draw_of(host, node.id)
	if !is_field {
		report(host, false, step, "not a text field")
		return
	}

	inner := field_inner(draw, rect)
	offset := draw.scroll.x
	limit := draw.text_layout.width - inner.w
	if draw.multiline {
		offset = draw.scroll.y
		limit = draw.text_layout.height - inner.h
	}
	limit = max(0, limit)

	at_start := offset <= 1
	at_end := offset >= limit - 1
	got := "middle"
	switch {
	case at_start && at_end:
		got = "start and end"
	case at_start:
		got = "start"
	case at_end:
		got = "end"
	}

	ok := false
	switch parts[1] {
	case "start":
		ok = at_start
	case "end":
		ok = at_end
	case "middle":
		ok = !at_start && !at_end
	}

	report(host, ok, step, fmt.tprintf("%s (%.1f of %.1f)", got, offset, limit))
}

check_bar :: proc(host: ^Sdl_Host, step: string, parts: []string) {
	if len(parts) != 2 || (parts[1] != "shown" && parts[1] != "hidden") {
		report(host, false, step, "bad step")
		return
	}

	node, found := layout_find(host, parts[0])
	if !found {
		report(host, false, step, "not found")
		return
	}

	shown := false
	if draw, rect, is_field := field_draw_of(host, node.id); is_field {
		inner := field_inner(draw, rect)
		_, _, shown = area_bar(rect, inner.h, draw.text_layout.height, draw.scroll.y)
		shown = shown && draw.multiline
	} else {
		node_idx := ui_node_index(host, node.id)
		scroller_idx: i32 = -1
		if node_idx >= 0 do scroller_idx = scroller_in_subtree(host, node_idx)
		if scroller_idx < 0 {
			report(host, false, step, "not a scroll container")
			return
		}

		nodes := host.ui.nodes[:]
		scroll_id := nodes[scroller_idx].id
		thumbs := [2]Id{sub_id(scroll_id, 0x7b), sub_id(scroll_id, 0x7b + 0x100)}
		for i in scroller_idx ..= nodes[scroller_idx].end {
			if nodes[i].id == thumbs[0] || nodes[i].id == thumbs[1] {
				shown = true
			}
		}
	}

	got := "hidden"
	if shown do got = "shown"

	report(host, shown == (parts[1] == "shown"), step, got)
}

check_moved :: proc(host: ^Sdl_Host, step: string, parts: []string, moved: bool) {
	if len(parts) != 2 {
		report(host, false, step, "bad step")
		return
	}

	tolerance, tolerance_ok := strconv.parse_f32(parts[1])
	if !tolerance_ok {
		report(host, false, step, "bad step")
		return
	}

	label := strings.trim_prefix(parts[0], "@")
	saved, remembered := layout_script.saved[label]
	if !remembered {
		report(host, false, step, "no remember for this label")
		return
	}

	node, found := layout_find(host, parts[0])
	if !found {
		report(host, false, step, "not found")
		return
	}

	delta := layout_rect(host, node).y - saved.y
	ok := abs(delta) <= tolerance
	if moved {
		ok = abs(abs(delta) - tolerance) <= MOVED_PX
	}

	report(host, ok, step, fmt.tprintf("moved %.1f", delta))
}

subtree_hash :: proc(host: ^Sdl_Host, node: A11y_Node) -> u64 {
	node_idx := ui_node_index(host, node.id)
	if node_idx < 0 do return 0

	nodes := host.ui.nodes[:]
	hash := u64(nodes[node_idx].end - node_idx)
	for i in node_idx ..= nodes[node_idx].end {
		rect := node_rect(&nodes[i])
		position_bits := u64(transmute(u32)rect.x) | u64(transmute(u32)rect.y) << 32
		size_bits := u64(transmute(u32)rect.w) | u64(transmute(u32)rect.h) << 32
		hash = mix(hash, position_bits)
		hash = mix(hash, size_bits)
	}

	return hash
}

// Samples the node subtree twice, MOTION_SAMPLE_SECONDS apart, by running this step again.
check_motion :: proc(host: ^Sdl_Host, step, spec: string, want_moving: bool) {
	script := &host.script
	node, found := layout_find(host, spec)
	if !found {
		layout_script.sample_step = 0
		report(host, false, step, "not found")
		return
	}

	hash := subtree_hash(host, node)
	if layout_script.sample_step != script.at {
		layout_script.sample_step = script.at
		layout_script.sample_hash = hash
		script.at -= 1
		script.wait_until = now(host) + MOTION_SAMPLE_SECONDS
		wake_frame(host)
		return
	}

	layout_script.sample_step = 0
	moving := hash != layout_script.sample_hash
	got := "still"
	if moving do got = "moving"

	report(host, moving == want_moving, step, got)
}

check_pos :: proc(host: ^Sdl_Host, step: string, parts: []string) {
	if len(parts) != 3 {
		report(host, false, step, "bad step")
		return
	}

	subject, anchor, ok := layout_pair(host, step, parts[0], parts[1])
	if !ok do return

	subject_centre := rect_center(subject)
	anchor_centre := rect_center(anchor)
	got := fmt.tprintf(
		"%.1f,%.1f %.1fx%.1f vs %.1f,%.1f %.1fx%.1f",
		subject.x,
		subject.y,
		subject.w,
		subject.h,
		anchor.x,
		anchor.y,
		anchor.w,
		anchor.h,
	)

	centred_x := abs(subject_centre.x - anchor_centre.x) <= CENTRED_PX
	centred_y := abs(subject_centre.y - anchor_centre.y) <= CENTRED_PX

	pass := false
	switch parts[2] {
	case "above":
		pass = subject.y + subject.h <= anchor.y + 0.5 && centred_x
	case "below":
		pass = subject.y >= anchor.y + anchor.h - 0.5 && centred_x
	case "left":
		pass = subject.x + subject.w <= anchor.x + 0.5 && centred_y
	case "right":
		pass = subject.x >= anchor.x + anchor.w - 0.5 && centred_y
	case "apart":
		pass = !overlaps(subject, anchor)
	case "near":
		pass = rect_gap(subject, anchor) <= NEAR_PX
	case "inside":
		inside_x :=
			subject.x >= anchor.x - 0.5 && subject.x + subject.w <= anchor.x + anchor.w + 0.5
		inside_y :=
			subject.y >= anchor.y - 0.5 && subject.y + subject.h <= anchor.y + anchor.h + 0.5
		pass = inside_x && inside_y
	case "same-width":
		pass = abs(subject.w - anchor.w) <= 1
	case:
		report(host, false, step, "bad step")
		return
	}

	report(host, pass, step, got)
}

overlaps :: proc(a, b: Rect) -> bool {
	overlap := rect_intersect(a, b)
	return overlap.w > 0.5 && overlap.h > 0.5
}

rect_gap :: proc(a, b: Rect) -> f32 {
	left_gap := a.x - (b.x + b.w)
	right_gap := b.x - (a.x + a.w)
	dx := max(0, max(left_gap, right_gap))

	top_gap := a.y - (b.y + b.h)
	bottom_gap := b.y - (a.y + a.h)
	dy := max(0, max(top_gap, bottom_gap))

	return math.sqrt(dx * dx + dy * dy)
}

check_order :: proc(host: ^Sdl_Host, step: string, parts: []string) {
	if len(parts) != 2 {
		report(host, false, step, "bad step")
		return
	}

	a_idx := layout_find_index(host, parts[0])
	b_idx := layout_find_index(host, parts[1])
	if a_idx < 0 || b_idx < 0 {
		missing_spec := parts[1]
		if a_idx < 0 do missing_spec = parts[0]
		report(host, false, step, fmt.tprintf("%s not found", missing_spec))
		return
	}

	a := layout_rect(host, host.out.a11y[a_idx])
	b := layout_rect(host, host.out.a11y[b_idx])
	above := a.y + a.h <= b.y + 1
	left := a.x + a.w <= b.x + 1
	got := fmt.tprintf("tree %d,%d at %.0f,%.0f and %.0f,%.0f", a_idx, b_idx, a.x, a.y, b.x, b.y)
	report(host, a_idx < b_idx && (above || left), step, got)
}

check_clear :: proc(host: ^Sdl_Host, step: string, parts: []string) {
	if len(parts) != 2 {
		report(host, false, step, "bad step")
		return
	}

	a, a_found := layout_find(host, parts[0])
	b, b_found := layout_find(host, parts[1])
	if !a_found || !b_found {
		report(host, true, step, "absent")
		return
	}

	overlap := rect_intersect(a.rect, b.rect)
	report(
		host,
		!overlaps(a.rect, b.rect),
		step,
		fmt.tprintf("overlap %.1fx%.1f", overlap.w, overlap.h),
	)
}

check_near :: proc(host: ^Sdl_Host, step: string, parts: []string) {
	if len(parts) != 3 {
		report(host, false, step, "bad step")
		return
	}

	max_gap, max_gap_ok := strconv.parse_f32(parts[2])
	if !max_gap_ok {
		report(host, false, step, "bad step")
		return
	}

	if view_state(host, parts[0]) == "hidden" {
		report(host, true, step, "hidden")
		return
	}

	a, b, ok := layout_pair(host, step, parts[0], parts[1])
	if !ok do return

	gap := rect_gap(a, b)
	report(host, gap <= max_gap, step, fmt.tprintf("%.1f px away", gap))
}

check_at :: proc(host: ^Sdl_Host, step: string, parts: []string) {
	if len(parts) != 2 {
		report(host, false, step, "bad step")
		return
	}

	node, found := layout_find(host, parts[0])
	if !found {
		report(host, false, step, "not found")
		return
	}

	node_centre := rect_center(layout_rect(host, node))
	match_pair(host, step, parts[1], node_centre)
}

check_size :: proc(host: ^Sdl_Host, step: string, parts: []string) {
	if len(parts) != 2 {
		report(host, false, step, "bad step")
		return
	}

	exact := strings.has_prefix(parts[1], "=")
	dims := strings.split(strings.trim_prefix(parts[1], "="), ",", context.temp_allocator)
	if len(dims) != 2 {
		report(host, false, step, "bad step")
		return
	}

	want_w, w_ok := strconv.parse_f32(dims[0])
	want_h, h_ok := strconv.parse_f32(dims[1])
	if !w_ok || !h_ok {
		report(host, false, step, "bad step")
		return
	}

	node, found := layout_find(host, parts[0])
	if !found {
		report(host, false, step, "not found")
		return
	}

	size := Vec2{node.rect.w, node.rect.h}
	ok := size.x >= want_w - 0.5 && size.y >= want_h - 0.5
	if exact {
		ok = abs(size.x - want_w) <= 0.5 && abs(size.y - want_h) <= 0.5
	}

	report(host, ok, step, fmt.tprintf("%.1f,%.1f", size.x, size.y))
}

// The a11y rect is the layout rect clipped by every clipping ancestor and the window.
view_state :: proc(host: ^Sdl_Host, spec: string) -> string {
	node, found := layout_find(host, spec)
	if !found {
		node, found = find_behind_modal(host, strings.trim_prefix(spec, "@"))
	}
	if !found {
		app_node, on_screen := find_app_target(host, strings.trim_prefix(spec, "@"))
		if on_screen && app_node.rect.w >= 1 && app_node.rect.h >= 1 do return "visible"
	}
	if !found || node.rect.w < 1 || node.rect.h < 1 do return "hidden"

	full := layout_rect(host, node)
	drawn := node.rect
	if drawn.w >= full.w - 0.5 && drawn.h >= full.h - 0.5 do return "visible"

	return "partial"
}

check_top :: proc(host: ^Sdl_Host, step: string, parts: []string) {
	if len(parts) != 2 {
		report(host, false, step, "bad step")
		return
	}

	want, want_ok := strconv.parse_f32(parts[1])
	if !want_ok {
		report(host, false, step, "bad step")
		return
	}

	node, found := layout_find(host, parts[0])
	node_idx: i32 = -1
	if found do node_idx = ui_node_index(host, node.id)
	if node_idx < 0 {
		report(host, false, step, "not found")
		return
	}

	nodes := host.ui.nodes[:]
	scroller_idx := nodes[node_idx].parent
	for scroller_idx >= 0 && nodes[scroller_idx].flags & {.Scroll_X, .Scroll_Y} == {} {
		scroller_idx = nodes[scroller_idx].parent
	}
	if scroller_idx < 0 {
		report(host, false, step, "no scroll area ancestor")
		return
	}

	top := nodes[node_idx].y - nodes[scroller_idx].y
	report(host, abs(top - want) <= 2, step, fmt.tprintf("%.1f", top))
}

check_pixel_aligned :: proc(host: ^Sdl_Host, step, spec: string) {
	node, found := layout_find(host, spec)
	if !found {
		report(host, false, step, "not found")
		return
	}

	density := host.ui.density
	rect := layout_rect(host, node)
	edges := [4]f32{rect.x, rect.y, rect.x + rect.w, rect.y + rect.h} * density

	ok := true
	for edge in edges {
		if abs(edge - math.round(edge)) > 0.02 do ok = false
	}

	report(host, ok, step, fmt.tprintf("edges %v px at %.2fx", edges, density))
}

check_align :: proc(host: ^Sdl_Host, step: string, parts: []string) {
	if len(parts) != 2 || (parts[1] != "left" && parts[1] != "right") {
		report(host, false, step, "bad step")
		return
	}

	node, found := layout_find(host, parts[0])
	node_idx: i32 = -1
	if found do node_idx = ui_node_index(host, node.id)
	if node_idx < 0 {
		report(host, false, step, "not found")
		return
	}

	nodes := host.ui.nodes[:]
	text_node := &nodes[node_idx]
	nt := node_text(&host.ui, text_node)
	if nt == nil || nt.layout == nil {
		report(host, false, step, "no plain text layout")
		return
	}

	padding := text_node.pad
	box_left := text_node.x + padding.left
	box_right := text_node.x + text_node.w - padding.right

	lines_left := true
	lines_right := true
	line_count := 0
	for line in nt.layout.lines {
		if line.end <= line.start do continue

		line_count += 1
		left := box_left + line.x
		right := left + line.width
		if abs(left - box_left) > 0.5 do lines_left = false
		if abs(right - box_right) > 0.5 do lines_right = false
	}

	if line_count == 0 {
		report(host, false, step, "no text lines")
		return
	}

	// A box shrunk to its text touches both edges, so the parent's content edge decides.
	if lines_left && lines_right && text_node.parent >= 0 {
		parent := &nodes[text_node.parent]
		parent_left := parent.x + parent.pad.left
		parent_right := parent.x + parent.w - parent.pad.right
		lines_left = abs(box_left - parent_left) <= 0.5
		lines_right = abs(box_right - parent_right) <= 0.5
	}

	got := "neither edge"
	switch {
	case lines_left && lines_right:
		got = "both edges"
	case lines_left:
		got = "left"
	case lines_right:
		got = "right"
	}

	ok := lines_right && !lines_left
	if parts[1] == "left" do ok = lines_left && !lines_right

	report(host, ok, step, got)
}

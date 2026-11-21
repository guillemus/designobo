package designobo

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "db"
import "design"
import "platform"
import "render"

with_children :: proc(ids: []string) -> []string {
	result := make([dynamic]string, tick_alloc())
	seen := make(map[i64]bool, allocator = tick_alloc())
	queue := make([dynamic]i64, tick_alloc())

	for id in ids {
		frame_id := key_frame(id)
		if !strings.has_suffix(id, "-0") || frame_id == 0 {
			append(&result, id)
			continue
		}
		if seen[frame_id] {
			continue
		}

		seen[frame_id] = true
		append(&result, id)
		append(&queue, frame_id)
	}

	for i := 0; i < len(queue); i += 1 {
		parent_id := queue[i]
		for frame in app.frames {
			if frame.parent != parent_id || seen[frame.id] {
				continue
			}

			seen[frame.id] = true
			append(&queue, frame.id)
			append(&result, frame_key(frame.id))
		}
	}

	return result[:]
}

frame_rect :: proc(id: i64) -> ([4]f64, bool) {
	return render.node_world_rect(frame_key(id))
}

adopt_into_sections :: proc(ids: []string) {
	moved := make(map[i64]bool, allocator = tick_alloc())
	for id in ids {
		moved[key_frame(id)] = true
	}

	tx_begin()
	defer tx_commit()

	for id in ids {
		frame := find_design(app.designs, key_frame(id))
		if frame == nil || is_section(frame) || moved[frame.parent] {
			continue
		}

		parent := find_design(app.designs, frame.parent)
		if parent != nil && !is_section(parent) {
			continue
		}

		box := frame_rect(frame.id) or_continue
		centre_x := box[0] + box[2] / 2
		centre_y := box[1] + box[3] / 2

		into_section: i64
		for section_frame in app.frames {
			if !is_section(section_frame) || section_frame.id == frame.id {
				continue
			}

			section_box := frame_rect(section_frame.id) or_continue
			inside_x := centre_x >= section_box[0] && centre_x <= section_box[0] + section_box[2]
			inside_y := centre_y >= section_box[1] && centre_y <= section_box[1] + section_box[3]
			if inside_x && inside_y {
				into_section = section_frame.id
			}
		}

		if into_section != frame.parent {
			tx_touch(frame.id)
			frame.parent = into_section
		}
	}
}

Route :: struct {
	points:       [dynamic][2]f64,
	label_points: [][2]f64,
	label_at:     [2]f64,
	ok:           bool,
	has_dot:      bool,
}

arrow_color :: proc(name: string) -> render.Color {
	light := render.canvas_light()

	light_color := render.Color{0x2b, 0x2e, 0x34, 255}
	dark_color := render.Color{0xd5, 0xd8, 0xde, 255}
	switch name {
	case "blue":
		light_color = {0x1f, 0x6f, 0xd6, 255}
		dark_color = {0x5a, 0xae, 0xff, 255}
	case "gray":
		light_color = {0x80, 0x85, 0x8f, 255}
		dark_color = {0x8a, 0x90, 0x9b, 255}
	case "red":
		light_color = {0xd1, 0x36, 0x36, 255}
		dark_color = {0xff, 0x6b, 0x6b, 255}
	case "green":
		light_color = {0x1a, 0x8f, 0x5a, 255}
		dark_color = {0x4c, 0xc3, 0x8a, 255}
	case "amber":
		light_color = {0xb4, 0x6a, 0x00, 255}
		dark_color = {0xf5, 0xb0, 0x3c, 255}
	}

	if light {
		return light_color
	}
	return dark_color
}

@(private = "file")
side_point :: proc(box: [4]f64, side: string, along: f64) -> [2]f64 {
	switch side {
	case "left":
		return {box[0], along}
	case "top":
		return {along, box[1]}
	case "bottom":
		return {along, box[1] + box[3]}
	}
	return {box[0] + box[2], along}
}

@(private = "file")
side_dir :: proc(side: string) -> [2]f64 {
	switch side {
	case "left":
		return {-1, 0}
	case "top":
		return {0, -1}
	case "bottom":
		return {0, 1}
	}
	return {1, 0}
}

@(private = "file")
horizontal_side :: proc(side: string) -> bool {
	return side == "left" || side == "right"
}

@(private = "file")
has_caption :: proc(id: i64) -> bool {
	for frame in app.frames {
		if frame.parent == id && frame.kind == "note" {
			return true
		}
	}
	return false
}

ARROW_VERTICAL_MIN_GAP :: 160.0

route_arrow :: proc(arrow: db.Arrow) -> Route {
	route: Route
	route.points = make([dynamic][2]f64, tick_alloc())

	from_box, from_ok := frame_rect(arrow.from_frame)
	to_box, to_ok := frame_rect(arrow.to_frame)
	if !from_ok || !to_ok {
		return route
	}

	from_anchor := from_box
	to_anchor := to_box
	if arrow.from_node != "" {
		if node_box, ok := render.node_world_rect(arrow.from_node); ok {
			from_anchor = node_box
			route.has_dot = true
		}
	}
	if arrow.to_node != "" {
		if node_box, ok := render.node_world_rect(arrow.to_node); ok {
			to_anchor = node_box
		}
	}

	from_side := arrow.from_side
	to_side := arrow.to_side
	if from_side == "" || to_side == "" {
		from_bottom := from_box[1] + from_box[3]
		to_bottom := to_box[1] + to_box[3]
		to_is_right := to_box[0] >= from_box[0] + from_box[2]
		to_is_left := to_box[0] + to_box[2] <= from_box[0]
		to_is_below := to_box[1] >= from_bottom && to_box[1] - from_bottom >= ARROW_VERTICAL_MIN_GAP
		to_is_above := to_bottom <= from_box[1] && from_box[1] - to_bottom >= ARROW_VERTICAL_MIN_GAP

		auto_from := "right"
		auto_to := "left"
		switch {
		case to_is_right:
			auto_from = "right"
			auto_to = "left"
		case to_is_left:
			auto_from = "left"
			auto_to = "right"
		case to_is_below && !has_caption(arrow.from_frame) && !route.has_dot:
			auto_from = "bottom"
			auto_to = "top"
		case to_is_above && !has_caption(arrow.to_frame) && !route.has_dot:
			auto_from = "top"
			auto_to = "bottom"
		case:
			auto_from = "right"
			auto_to = "right"
		}

		if from_side == "" {
			from_side = auto_from
		}
		if to_side == "" {
			to_side = auto_to
		}
	}

	zoom := render.state.camera.zoom
	is_pointer := arrow.heads == "dot"

	from_along: f64
	to_along: f64
	shared_lo: f64
	shared_hi: f64
	if horizontal_side(from_side) {
		from_along = from_anchor[1] + from_anchor[3] / 2
		shared_lo = max(from_anchor[1], to_anchor[1])
		shared_hi = min(from_anchor[1] + from_anchor[3], to_anchor[1] + to_anchor[3])
		if !route.has_dot && shared_hi > shared_lo {
			from_along = (shared_lo + shared_hi) / 2
		}
		if !route.has_dot && shared_hi <= shared_lo && !is_pointer {
			direction: f64 = -1
			if to_anchor[1] > from_anchor[1] {
				direction = 1
			}
			from_along += direction * from_anchor[3] / 4
		}
		if is_pointer {
			from_along = from_anchor[1] + min(from_anchor[3] / 2, 64)
		}
	} else {
		from_along = from_anchor[0] + from_anchor[2] / 2
		shared_lo = max(from_anchor[0], to_anchor[0])
		shared_hi = min(from_anchor[0] + from_anchor[2], to_anchor[0] + to_anchor[2])

		lower_frame := arrow.from_frame
		if from_side == "bottom" {
			lower_frame = arrow.to_frame
		}
		lower_key := frame_key(lower_frame)
		label_span, label_ok := render.frame_label_span(lower_key)
		label_end := label_span.x1 + 24 / zoom
		if label_ok && label_end < shared_hi {
			shared_lo = max(shared_lo, label_end)
		}

		if shared_hi > shared_lo {
			from_along = (shared_lo + shared_hi) / 2
		}
	}

	sibling_index := 0
	sibling_count := 0
	for other in app.arrows {
		same_way := other.from_frame == arrow.from_frame && other.to_frame == arrow.to_frame
		other_way := other.from_frame == arrow.to_frame && other.to_frame == arrow.from_frame
		if !same_way && !other_way {
			continue
		}

		sibling_count += 1
		if other.id < arrow.id {
			sibling_index += 1
		}
	}

	offset := 0.0
	if sibling_count > 1 && !route.has_dot {
		spread := max(40, 56 / zoom)
		if shared_hi > shared_lo {
			spread = min(spread, (shared_hi - shared_lo) / f64(sibling_count))
		} else {
			side_length := from_anchor[2]
			if horizontal_side(from_side) {
				side_length = from_anchor[3]
			}
			spread = min(spread, side_length / 4 / f64(sibling_count))
		}

		offset = (f64(sibling_index) - f64(sibling_count - 1) / 2) * spread
		from_along += offset
	}

	if horizontal_side(to_side) {
		to_along = to_anchor[1] + to_anchor[3] / 2
		from_along_within := from_along >= to_anchor[1] && from_along <= to_anchor[1] + to_anchor[3]
		apart_vertically :=
			from_anchor[1] + from_anchor[3] <= to_anchor[1] || to_anchor[1] + to_anchor[3] <= from_anchor[1]
		if horizontal_side(from_side) && from_along_within {
			to_along = from_along
		} else if !is_pointer && apart_vertically {
			direction: f64 = -1
			if from_anchor[1] > to_anchor[1] {
				direction = 1
			}
			to_along += direction * to_anchor[3] / 4 + offset
		}
	} else {
		to_along = to_anchor[0] + to_anchor[2] / 2
		from_along_within := from_along >= to_anchor[0] && from_along <= to_anchor[0] + to_anchor[2]
		if !horizontal_side(from_side) && from_along_within {
			to_along = from_along
		}
	}

	start_point := side_point(from_anchor, from_side, from_along)
	end_point := side_point(to_anchor, to_side, to_along)

	rail := max(120, 40 / zoom)
	append(&route.points, start_point)

	goes_right := from_side == "right" && to_side == "left" && end_point.x > start_point.x
	goes_left := from_side == "left" && to_side == "right" && end_point.x < start_point.x
	goes_down := from_side == "bottom" && to_side == "top" && end_point.y > start_point.y
	goes_up := from_side == "top" && to_side == "bottom" && end_point.y < start_point.y

	switch {
	case goes_right, goes_left:
		if start_point.y != end_point.y {
			mid_x := (start_point.x + end_point.x) / 2
			if route.has_dot {
				if from_side == "right" {
					mid_x = (from_box[0] + from_box[2] + to_box[0]) / 2
				} else {
					mid_x = (from_box[0] + to_box[0] + to_box[2]) / 2
				}
			}

			same_slope := (end_point.y - start_point.y) * (end_point.x - start_point.x) > 0
			if same_slope {
				mid_x += -offset
			} else {
				mid_x += offset
			}

			if is_pointer {
				pointer_index := 0
				pointer_count := 0
				for other in app.arrows {
					if other.heads != "dot" || other.to_frame != arrow.to_frame {
						continue
					}

					pointer_count += 1
					other_box, ok := frame_rect(other.from_frame)
					comes_before := other_box[1] < from_box[1] || other_box[1] == from_box[1] && other.id < arrow.id
					if ok && comes_before {
						pointer_index += 1
					}
				}

				share := f64(pointer_index + 1) / f64(pointer_count + 1)
				if from_side == "left" {
					mid_x = to_box[0] + to_box[2] + (from_box[0] - to_box[0] - to_box[2]) * share
				} else {
					mid_x = from_box[0] + from_box[2] + (to_box[0] - from_box[0] - from_box[2]) * share
				}
			}

			append(&route.points, [2]f64{mid_x, start_point.y}, [2]f64{mid_x, end_point.y})
		}
	case goes_down, goes_up:
		if start_point.x != end_point.x {
			mid_y := (start_point.y + end_point.y) / 2
			append(&route.points, [2]f64{start_point.x, mid_y}, [2]f64{end_point.x, mid_y})
		}
	case from_side == to_side && horizontal_side(from_side):
		rail_x := min(from_box[0], to_box[0]) - rail
		if from_side == "right" {
			rail_x = max(from_box[0] + from_box[2], to_box[0] + to_box[2]) + rail
		}
		append(&route.points, [2]f64{rail_x, start_point.y}, [2]f64{rail_x, end_point.y})
	case from_side == to_side:
		rail_y := min(from_box[1], to_box[1]) - rail
		if from_side == "bottom" {
			rail_y = max(from_box[1] + from_box[3], to_box[1] + to_box[3]) + rail
		}
		append(&route.points, [2]f64{start_point.x, rail_y}, [2]f64{end_point.x, rail_y})
	case:
		stub := max(60, 24 / zoom)
		start_stub := start_point + side_dir(from_side) * stub
		end_stub := end_point + side_dir(to_side) * stub
		append(&route.points, start_stub)
		if horizontal_side(from_side) {
			append(&route.points, [2]f64{end_stub.x, start_stub.y})
		} else {
			append(&route.points, [2]f64{start_stub.x, end_stub.y})
		}
		append(&route.points, end_stub)
	}

	append(&route.points, end_point)

	label_t := 0.5
	if sibling_count > 1 {
		label_t = f64(sibling_index + 1) / f64(sibling_count + 1)
		if end_point.x < start_point.x || end_point.y < start_point.y {
			label_t = 1 - label_t
		}
	}

	route.label_points = route.points[:]
	if route.has_dot && len(route.points) >= 2 {
		label_points := slice.clone(route.points[:], tick_alloc())
		if horizontal_side(from_side) {
			label_points[0].x = from_box[0]
			if from_side == "right" {
				label_points[0].x = from_box[0] + from_box[2]
			}
		} else {
			label_points[0].y = from_box[1]
			if from_side == "bottom" {
				label_points[0].y = from_box[1] + from_box[3]
			}
		}
		route.label_points = label_points
	}

	route.label_at = path_middle(route.label_points, label_t)
	route.ok = true

	return route
}

label_fits :: proc(text: string, path: [][2]f64, position: [2]f64) -> bool {
	longest := -1.0
	longest_at := 0
	for i in 0 ..< len(path) - 1 {
		length := abs(path[i + 1].x - path[i].x) + abs(path[i + 1].y - path[i].y)
		if length > longest {
			longest = length
			longest_at = i
		}
	}

	segment_start := path[longest_at]
	segment_end := path[longest_at + 1]
	needed := render.arrow_label_w(text)
	if abs(segment_end.x - segment_start.x) < abs(segment_end.y - segment_start.y) {
		needed = render.arrow_label_h(text)
	}

	zoom := render.state.camera.zoom
	if longest * zoom < needed + 24 {
		return false
	}

	label_w := render.arrow_label_w(text) / zoom
	label_h := render.arrow_label_h(text) / zoom
	label_box := [4]f64{position.x - label_w / 2, position.y - label_h / 2, label_w, label_h}
	for frame in app.frames {
		if is_section(frame) {
			continue
		}

		frame_box := frame_rect(frame.id) or_continue
		overlap_w, overlap_h := overlap(label_box, frame_box)
		if overlap_w > 0 && overlap_h > 0 {
			return false
		}
	}

	return true
}

path_middle :: proc(path: [][2]f64, t := 0.5) -> [2]f64 {
	longest := -1.0
	longest_at := 0
	for i in 0 ..< len(path) - 1 {
		length := abs(path[i + 1].x - path[i].x) + abs(path[i + 1].y - path[i].y)
		if length > longest {
			longest = length
			longest_at = i
		}
	}

	segment_start := path[longest_at]
	segment_end := path[longest_at + 1]
	return segment_start + (segment_end - segment_start) * t
}

draw_board_arrows :: proc() {
	if app.screen != .Editor || len(app.arrows) == 0 {
		return
	}

	render.arrow_gaps_begin()
	labels := make([dynamic]Board_Label, context.temp_allocator)
	for arrow in app.arrows {
		if find_design(app.designs, arrow.from_frame) == nil {
			continue
		}
		if find_design(app.designs, arrow.to_frame) == nil {
			continue
		}

		route := route_arrow(arrow)
		if !route.ok {
			continue
		}

		color := arrow_color(arrow.color)
		arrow_draw := render.Arrow_Draw {
			points     = route.points[:],
			color      = color,
			dashed     = arrow.dashed,
			head_end   = arrow.heads == "end" || arrow.heads == "both" || arrow.heads == "",
			head_start = arrow.heads == "start" || arrow.heads == "both",
			dot_start  = route.has_dot,
			dot_end    = arrow.heads == "dot",
		}
		render.draw_arrow(arrow_draw)

		if arrow.label != "" && label_fits(arrow.label, route.label_points, route.label_at) {
			label := Board_Label{arrow.label, route.label_at, color}
			append(&labels, label)
		}
	}

	for label in labels {
		label_x := render.device_x(label.at.x)
		label_y := render.device_y(label.at.y)
		render.arrow_label(label.text, label_x, label_y, label.color)
	}
}

Board_Label :: struct {
	text:  string,
	at:    [2]f64,
	color: render.Color,
}

open_board :: proc(page: i64) -> bool {
	project := db.page_project(page) or_return

	app.bare = true
	app.board = true
	open_project(project, page)
	app.focus = true
	clear_selection()
	board_fit()

	return true
}

BOARD_FIT_MARGIN :: 48
BOARD_NAME_ROOM :: 24

board_fit :: proc(only := "") {
	render.state.css_w = platform.state.w
	render.state.css_h = platform.state.h
	render.state.dirty = true
	if only == "" {
		render.camera_fit_all(BOARD_FIT_MARGIN)
		return
	}

	keys := make([dynamic]string, tick_alloc())
	parts := strings.split(only, ",", tick_alloc())
	for part in parts {
		id_text := strings.trim_space(part)
		id := strconv.parse_i64(id_text) or_continue
		append(&keys, frame_key(id))
	}

	min_x := math.F64_MAX
	min_y := math.F64_MAX
	max_x := -math.F64_MAX
	max_y := -math.F64_MAX
	for key in with_children(keys[:]) {
		box := render.node_world_rect(key) or_continue
		min_x = min(min_x, box[0])
		min_y = min(min_y, box[1] - BOARD_NAME_ROOM)
		max_x = max(max_x, box[0] + box[2])
		max_y = max(max_y, box[1] + box[3])
	}

	if max_x < min_x {
		render.camera_fit_all(BOARD_FIT_MARGIN)
		return
	}

	render.camera_fit_box(min_x, min_y, max_x, max_y, BOARD_FIT_MARGIN)
}

board_boxes :: proc(arg: string) -> bool {
	out_path, _, extra_keys := strings.partition(arg, "@")
	builder := strings.builder_make(tick_alloc())

	for frame in app.frames {
		box := frame_rect(frame.id) or_continue

		head_height := 0.0
		if is_section(frame) && render.node_children(frame_key(frame.id)) > 0 {
			children_text := strings.clone(string(render.state.editor.out[:]), tick_alloc())
			child_keys := strings.split(children_text, "\n", tick_alloc())
			for child_key in child_keys {
				child_box := render.node_world_rect(child_key) or_continue
				head_height = max(head_height, child_box[1] + child_box[3] - box[1])
			}
		}

		kind := frame.kind
		if kind == "" {
			kind = "design"
		}
		fmt.sbprintf(
			&builder,
			"%d %s %.2f %.2f %.2f %.2f %.2f\n",
			frame.id,
			kind,
			box[0],
			box[1],
			box[2],
			box[3],
			head_height,
		)
	}

	for key in strings.split(extra_keys, ",", tick_alloc()) {
		if key == "" {
			continue
		}

		node_box := render.node_world_rect(key) or_continue
		fmt.sbprintf(
			&builder,
			"node %s %.2f %.2f %.2f %.2f\n",
			key,
			node_box[0],
			node_box[1],
			node_box[2],
			node_box[3],
		)
	}

	for arrow in app.arrows {
		for key in ([]string{arrow.from_node, arrow.to_node}) {
			if key == "" {
				continue
			}

			node_box := render.node_world_rect(key) or_continue
			fmt.sbprintf(
				&builder,
				"node %s %.2f %.2f %.2f %.2f\n",
				key,
				node_box[0],
				node_box[1],
				node_box[2],
				node_box[3],
			)
		}
	}

	report := strings.to_string(builder)
	return os.write_entire_file(out_path, transmute([]u8)report) == nil
}

Board_Item :: struct {
	frame: ^Design,
	box:   [4]f64,
}

@(private = "file")
overlap :: proc(a, b: [4]f64) -> (w, h: f64) {
	w = min(a[0] + a[2], b[0] + b[2]) - max(a[0], b[0])
	h = min(a[1] + a[3], b[1] + b[3]) - max(a[1], b[1])
	return max(w, 0), max(h, 0)
}

@(private = "file")
inside :: proc(a, b: [4]f64) -> bool {
	return(
		a[0] >= b[0] - 0.5 &&
		a[1] >= b[1] - 0.5 &&
		a[0] + a[2] <= b[0] + b[2] + 0.5 &&
		a[1] + a[3] <= b[1] + b[3] + 0.5 \
	)
}

@(private = "file")
segment_hits :: proc(p, q: [2]f64, box: [4]f64) -> bool {
	x0 := min(p.x, q.x)
	x1 := max(p.x, q.x)
	y0 := min(p.y, q.y)
	y1 := max(p.y, q.y)
	return x1 > box[0] + 1 && x0 < box[0] + box[2] - 1 && y1 > box[1] + 1 && y0 < box[1] + box[3] - 1
}

@(private = "file")
item_name :: proc(frame: ^Design) -> string {
	kind := frame.kind
	if kind == "" || kind == "design" {
		kind = "frame"
	}
	return tprintf("%s %d %q", kind, frame.id, frame.name)
}

@(private = "file")
related :: proc(a, b: ^Design) -> bool {
	for current := a; current != nil; current = find_design(app.designs, current.parent) {
		if current.parent == b.id {
			return true
		}
		if current.parent == 0 || current.parent == current.id {
			break
		}
	}

	for current := b; current != nil; current = find_design(app.designs, current.parent) {
		if current.parent == a.id {
			return true
		}
		if current.parent == 0 || current.parent == current.id {
			break
		}
	}

	return false
}

BOARD_GAP :: 120.0

move_hint :: proc(a, c: Board_Item, vertical: bool) -> string {
	first := a
	second := c
	c_comes_first := vertical && c.box[1] < a.box[1] || !vertical && c.box[0] < a.box[0]
	if c_comes_first {
		first = c
		second = a
	}

	direction := "-right-of"
	if vertical {
		direction = "-below"
	}

	return tprintf("move %d %s %d", second.frame.id, direction, first.frame.id)
}

Arrow_Run :: struct {
	name:   string,
	points: [][2]f64,
}

side_by_side :: proc(path_a, path_b: [][2]f64, near, long: f64) -> bool {
	for i in 0 ..< len(path_a) - 1 {
		for j in 0 ..< len(path_b) - 1 {
			a_start := path_a[i]
			a_end := path_a[i + 1]
			b_start := path_b[j]
			b_end := path_b[j + 1]
			for axis in 0 ..< 2 {
				other_axis := 1 - axis
				a_moves := abs(a_start[axis] - a_end[axis]) > 0.5
				b_moves := abs(b_start[axis] - b_end[axis]) > 0.5
				too_far := abs(a_start[axis] - b_start[axis]) >= near
				if a_moves || b_moves || too_far {
					continue
				}

				shared_lo := max(
					min(a_start[other_axis], a_end[other_axis]),
					min(b_start[other_axis], b_end[other_axis]),
				)
				shared_hi := min(
					max(a_start[other_axis], a_end[other_axis]),
					max(b_start[other_axis], b_end[other_axis]),
				)
				if shared_hi - shared_lo > long {
					return true
				}
			}
		}
	}

	return false
}

board_issues :: proc(out_path: string) -> bool {
	builder := strings.builder_make(tick_alloc())
	zoom := render.state.camera.zoom

	items := make([dynamic]Board_Item, tick_alloc())
	for frame in app.frames {
		box := frame_rect(frame.id) or_continue
		append(&items, Board_Item{frame, box})
	}

	min_x := math.F64_MAX
	min_y := math.F64_MAX
	max_x := -math.F64_MAX
	max_y := -math.F64_MAX
	for item in items {
		min_x = min(min_x, item.box[0])
		min_y = min(min_y, item.box[1])
		max_x = max(max_x, item.box[0] + item.box[2])
		max_y = max(max_y, item.box[1] + item.box[3])
	}

	if len(items) > 0 {
		fmt.sbprintf(
			&builder,
			"page: %d frames, %d arrows, %.0fx%.0f at %.0f,%.0f, seen at %.1f%% zoom\n",
			len(items),
			len(app.arrows),
			max_x - min_x,
			max_y - min_y,
			min_x,
			min_y,
			zoom * 100,
		)
	}

	issue_count := 0
	issue :: proc(builder: ^strings.Builder, count: ^int, format: string, args: ..any) {
		count^ += 1
		fmt.sbprintf(builder, "issue: ")
		fmt.sbprintf(builder, format, ..args)
		strings.write_byte(builder, '\n')
	}

	for first, i in items {
		for second in items[i + 1:] {
			if first.frame.parent == 0 && second.frame.parent == 0 {
				gap_x := max(
					second.box[0] - (first.box[0] + first.box[2]),
					first.box[0] - (second.box[0] + second.box[2]),
				)
				gap_y := max(
					second.box[1] - (first.box[1] + first.box[3]),
					first.box[1] - (second.box[1] + second.box[3]),
				)
				gap := max(gap_x, gap_y)
				if gap >= 0 && gap < BOARD_GAP {
					issue(
						&builder,
						&issue_count,
						"%s and %s are only %.0f apart: leave %.0f or more (%s)",
						item_name(first.frame),
						item_name(second.frame),
						gap,
						BOARD_GAP,
						move_hint(first, second, gap_y >= gap_x),
					)
				}
			}

			if is_section(first.frame) || is_section(second.frame) {
				section_item := first
				other_item := second
				if !is_section(section_item.frame) {
					section_item = second
					other_item = first
				}

				if is_section(other_item.frame) {
					overlap_w, overlap_h := overlap(section_item.box, other_item.box)
					if overlap_w > 0 && overlap_h > 0 {
						issue(
							&builder,
							&issue_count,
							"%s and %s overlap by %.0fx%.0f: arrange them apart",
							item_name(section_item.frame),
							item_name(other_item.frame),
							overlap_w,
							overlap_h,
						)
					}
					continue
				}

				in_section := related(other_item.frame, section_item.frame)
				overlap_w, overlap_h := overlap(section_item.box, other_item.box)
				if in_section && !inside(other_item.box, section_item.box) {
					issue(
						&builder,
						&issue_count,
						"%s sticks out of its %s: section %d fits it round its frames again",
						item_name(other_item.frame),
						item_name(section_item.frame),
						section_item.frame.id,
					)
				} else if !in_section && overlap_w > 0 && overlap_h > 0 {
					issue(
						&builder,
						&issue_count,
						"%s lies on %s but isn't in it: section %d -add %d puts it in, or move it off",
						item_name(other_item.frame),
						item_name(section_item.frame),
						section_item.frame.id,
						other_item.frame.id,
					)
				}
				continue
			}

			first_is_disc_on_second := first.frame.kind == "disc" && first.frame.parent == second.frame.id
			second_is_disc_on_first := second.frame.kind == "disc" && second.frame.parent == first.frame.id
			if first_is_disc_on_second || second_is_disc_on_first {
				continue
			}

			overlap_w, overlap_h := overlap(first.box, second.box)
			if overlap_w > 0 && overlap_h > 0 {
				issue(
					&builder,
					&issue_count,
					"%s and %s overlap by %.0fx%.0f: %s, or arrange them",
					item_name(first.frame),
					item_name(second.frame),
					overlap_w,
					overlap_h,
					move_hint(first, second, overlap_w >= overlap_h),
				)
			}
		}
	}

	for item in items {
		key := frame_key(item.frame.id)
		if is_design(item.frame) {
			width_at_fit := item.box[2] * zoom
			if width_at_fit < 80 {
				issue(
					&builder,
					&issue_count,
					"%s is %.0f px wide at fit, too small to show its name: make the board more compact",
					item_name(item.frame),
					width_at_fit,
				)
			} else if !render.frame_label_shown(key) {
				issue(
					&builder,
					&issue_count,
					"the name of %s is hidden: something covers the band above it, leave a gap of 40 or more over it",
					item_name(item.frame),
				)
			}

			top, bottom, height, cropped, ok := render.frame_content_extent(key)
			empty_below := height - bottom
			is_tall := height >= 900
			mostly_empty_below := empty_below > max(240, height * 0.3)
			content_at_top := top < height * 0.15
			if ok && !cropped && bottom > height + 2 {
				issue(
					&builder,
					&issue_count,
					"%s cuts off its content %.0f px past its bottom: fit %d",
					item_name(item.frame),
					bottom - height,
					item.frame.id,
				)
			} else if ok && is_tall && mostly_empty_below && content_at_top {
				issue(
					&builder,
					&issue_count,
					"%s has %.0f px of empty space under its content: fit %d",
					item_name(item.frame),
					empty_below,
					item.frame.id,
				)
			}
			continue
		}

		smallest_px, largest_px := render.frame_text_px(key)
		smallest_at_fit := smallest_px * f32(zoom)
		largest_at_fit := largest_px * f32(zoom)
		if largest_px > 0 && largest_at_fit < 7 {
			issue(
				&builder,
				&issue_count,
				"%s reads at %.1f px at fit, too small for anyone to read: give it a bigger role or arrange the board tighter",
				item_name(item.frame),
				largest_at_fit,
			)
		} else if smallest_px > 0 && smallest_at_fit < 4 && is_section(item.frame) {
			issue(
				&builder,
				&issue_count,
				"the description of %s is %.1f px at fit",
				item_name(item.frame),
				smallest_at_fit,
			)
		}

		if item.frame.kind == "note" && item.frame.parent != 0 {
			captioned := find_design(app.designs, item.frame.parent)
			if captioned != nil && !is_section(captioned) {
				captioned_box := frame_rect(captioned.id) or_continue
				captioned_bottom := captioned_box[1] + captioned_box[3]
				is_above_bottom := item.box[1] < captioned_bottom
				is_far_below := item.box[1] > captioned_bottom + 400
				if is_above_bottom || is_far_below {
					issue(
						&builder,
						&issue_count,
						"%s isn't under the frame it captions (%s): caption %d moves it back",
						item_name(item.frame),
						item_name(captioned),
						captioned.id,
					)
				}
			}
		}
	}

	scales := make(map[i64][dynamic]f64, tick_alloc())
	for item in items {
		scale := view_scale(item.frame) or_continue

		group := item.frame.parent
		group_frame := find_design(app.designs, group)
		if group_frame == nil || !is_section(group_frame) {
			group = 0
		}

		if group not_in scales {
			scales[group] = make([dynamic]f64, tick_alloc())
		}
		if !slice.contains(scales[group][:], scale) {
			append(&scales[group], scale)
		}
	}

	for group, group_scales in scales {
		if len(group_scales) < 2 {
			continue
		}

		slice.sort(group_scales[:])
		scale_names := make([dynamic]string, tick_alloc())
		for scale in group_scales {
			append(&scale_names, tprintf("%g×", scale))
		}

		place_name := "this page"
		if group_frame := find_design(app.designs, group); group_frame != nil {
			place_name = item_name(group_frame)
		}

		scale_list := strings.join(scale_names[:], ", ", tick_alloc())
		issue(
			&builder,
			&issue_count,
			"the views in %s show their screens at %s: give them one -scale, so the same text reads the same size",
			place_name,
			scale_list,
		)
	}

	label_boxes := make([dynamic][4]f64, tick_alloc())
	runs := make([dynamic]Arrow_Run, tick_alloc())
	for arrow in app.arrows {
		from_frame := find_design(app.designs, arrow.from_frame)
		to_frame := find_design(app.designs, arrow.to_frame)
		if from_frame == nil || to_frame == nil {
			issue(
				&builder,
				&issue_count,
				"arrow %d has lost an end (frame %d or %d is gone): delete-arrow %d",
				arrow.id,
				arrow.from_frame,
				arrow.to_frame,
				arrow.id,
			)
			continue
		}

		route := route_arrow(arrow)
		if !route.ok {
			continue
		}

		name: string
		if arrow.label != "" {
			name = tprintf("arrow %d %q", arrow.id, arrow.label)
		} else {
			name = tprintf("arrow %d", arrow.id)
		}

		if arrow.color != "amber" {
			for run in runs {
				if side_by_side(route.points[:], run.points, 16 / zoom, 48 / zoom) {
					issue(
						&builder,
						&issue_count,
						"%s runs alongside %s: give one of them sides (-from-side, -to-side)",
						name,
						run.name,
					)
					break
				}
			}
			append(&runs, Arrow_Run{name, route.points[:]})
		}

		for item in items {
			is_arrow_end := item.frame.id == arrow.from_frame || item.frame.id == arrow.to_frame
			if is_arrow_end || is_section(item.frame) {
				continue
			}
			if related(item.frame, from_frame) && item.frame.kind == "note" && item.frame.parent == from_frame.id {
				continue
			}

			for i in 0 ..< len(route.points) - 1 {
				if i == 0 && route.has_dot {
					continue
				}

				if segment_hits(route.points[i], route.points[i + 1], item.box) {
					issue(
						&builder,
						&issue_count,
						"%s crosses %s: move it out of the way or give the arrow sides (-from-side, -to-side)",
						name,
						item_name(item.frame),
					)
					break
				}
			}
		}

		if arrow.label != "" {
			label_w := render.arrow_label_w(arrow.label) / zoom
			label_h := render.arrow_label_h(arrow.label) / zoom
			label_box := [4]f64{route.label_at.x - label_w / 2, route.label_at.y - label_h / 2, label_w, label_h}
			if !label_fits(arrow.label, route.label_points, route.label_at) {
				issue(
					&builder,
					&issue_count,
					"%s's label doesn't show with the whole page on screen: shorten it to a word or two, or move its frames apart",
					name,
				)
				continue
			}

			for other_box in label_boxes {
				overlap_w, overlap_h := overlap(other_box, label_box)
				if overlap_w > 0 && overlap_h > 0 {
					issue(&builder, &issue_count, "%s's label lies on another arrow's", name)
				}
			}

			for item in items {
				if !is_design(item.frame) {
					continue
				}

				key := frame_key(item.frame.id)
				if !render.frame_label_shown(key) {
					continue
				}

				band := render.frame_label_span(key) or_continue
				band_box := [4]f64{band.x0, band.y0, band.x1 - band.x0, band.y1 - band.y0}
				overlap_w, overlap_h := overlap(label_box, band_box)
				if overlap_w > 0 && overlap_h > 0 {
					issue(
						&builder,
						&issue_count,
						"%s's label lies on the name of %s: leave a wider gap between the frames, or give the arrow sides (-from-side, -to-side)",
						name,
						item_name(item.frame),
					)
				}
			}

			append(&label_boxes, label_box)
		}
	}

	if issue_count == 0 {
		strings.write_string(&builder, "no issues\n")
	}

	report := strings.to_string(builder)
	return os.write_entire_file(out_path, transmute([]u8)report) == nil
}

@(private = "file")
view_scale :: proc(frame: ^Design) -> (f64, bool) {
	if !is_design(frame) || !read_design(app.designs, frame) {
		return 0, false
	}

	root := frame.doc.root
	if root == nil || len(root.children) != 1 {
		return 0, false
	}

	instance, ok := root.children[0].(^design.Instance)
	if !ok {
		return 0, false
	}

	for transform in instance.base.transforms {
		if transform.kind == .Scale {
			return math.round(transform.x.value * 100) / 100, true
		}
	}

	return 1, true
}

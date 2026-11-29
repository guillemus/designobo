package designobo

import "app:db"
import "app:design"
import "app:platform"
import "app:render"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"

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
	points:   [dynamic][2]f64,
	label_at: [2]f64,
	label_ok: bool,
	beside:   int,
	ok:       bool,
}

Arrow_Ink :: struct {
	line, text: render.Color,
}

arrow_ink :: proc(name: string) -> Arrow_Ink {
	light := render.canvas_light()
	switch name {
	case "red":
		if light {
			return {{0xd1, 0x36, 0x36, 255}, {0xc0, 0x2a, 0x2a, 255}}
		}
		return {{0xe5, 0x5b, 0x5b, 255}, {0xff, 0x7b, 0x7b, 255}}
	case "yellow":
		if light {
			return {{0xd4, 0x9a, 0x00, 255}, {0xa6, 0x76, 0x00, 255}}
		}
		return {{0xd9, 0xa7, 0x2b, 255}, {0xf2, 0xc2, 0x4b, 255}}
	}

	if light {
		return {{0x7d, 0x82, 0x8b, 255}, {0x2b, 0x2e, 0x34, 255}}
	}
	return {{0x8a, 0x90, 0x9a, 255}, {0xe4, 0xe6, 0xea, 255}}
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
ARROW_RAIL_PX :: 14.0
ARROW_RAIL_MIN :: 32.0

@(private = "file")
rail_nest :: proc(arrow: db.Arrow, from_box, to_box: [4]f64, side: string) -> (nest, count: int) {
	count = 1
	goes_down := to_box[1] > from_box[1]
	reach := abs(to_box[1] - from_box[1])
	for other in app.arrows {
		if other.id == arrow.id || other.from_frame != arrow.from_frame || other.heads == "dot" {
			continue
		}
		if other.from_side != "" && other.from_side != side {
			continue
		}

		other_box := frame_rect(other.to_frame) or_continue
		same_column :=
			other_box[0] < from_box[0] + from_box[2] && from_box[0] < other_box[0] + other_box[2]
		same_way := (other_box[1] > from_box[1]) == goes_down
		if !same_column || !same_way {
			continue
		}

		count += 1
		other_reach := abs(other_box[1] - from_box[1])
		if other_reach < reach || other_reach == reach && other.id < arrow.id {
			nest += 1
		}
	}
	return nest, count
}

route_arrow :: proc(arrow: db.Arrow) -> Route {
	route: Route
	route.points = make([dynamic][2]f64, tick_alloc())

	from_box, from_ok := frame_rect(arrow.from_frame)
	to_box, to_ok := frame_rect(arrow.to_frame)
	if !from_ok || !to_ok {
		return route
	}

	is_pointer := arrow.heads == "dot"
	from_anchor := from_box
	to_anchor := to_box
	if is_pointer && arrow.to_node != "" {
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
		to_is_below :=
			to_box[1] >= from_bottom && to_box[1] - from_bottom >= ARROW_VERTICAL_MIN_GAP
		to_is_above :=
			to_bottom <= from_box[1] && from_box[1] - to_bottom >= ARROW_VERTICAL_MIN_GAP

		auto_from := "right"
		auto_to := "left"
		switch {
		case to_is_right:
			auto_from = "right"
			auto_to = "left"
		case to_is_left:
			auto_from = "left"
			auto_to = "right"
		case to_is_below && !has_caption(arrow.from_frame):
			auto_from = "bottom"
			auto_to = "top"
		case to_is_above && !has_caption(arrow.to_frame):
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

	from_along: f64
	to_along: f64
	shared_lo: f64
	shared_hi: f64
	if horizontal_side(from_side) {
		from_along = from_anchor[1] + from_anchor[3] / 2
		shared_lo = max(from_anchor[1], to_anchor[1])
		shared_hi = min(from_anchor[1] + from_anchor[3], to_anchor[1] + to_anchor[3])
		if shared_hi > shared_lo {
			from_along = (shared_lo + shared_hi) / 2
		}
		if shared_hi <= shared_lo && !is_pointer {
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
	if sibling_count > 1 {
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
		from_along_within :=
			from_along >= to_anchor[1] && from_along <= to_anchor[1] + to_anchor[3]
		apart_vertically :=
			from_anchor[1] + from_anchor[3] <= to_anchor[1] ||
			to_anchor[1] + to_anchor[3] <= from_anchor[1]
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
		from_along_within :=
			from_along >= to_anchor[0] && from_along <= to_anchor[0] + to_anchor[2]
		if !horizontal_side(from_side) && from_along_within {
			to_along = from_along
		}
	}

	rail := max(ARROW_RAIL_MIN, ARROW_RAIL_PX / zoom)
	beside := 0
	if from_side == to_side && horizontal_side(from_side) && !is_pointer {
		nest, count := rail_nest(arrow, from_box, to_box, from_side)
		if count > 1 {
			direction: f64 = 1
			if to_box[1] < from_box[1] {
				direction = -1
			}
			share := 0.2 + 0.25 * f64(count - nest) / f64(count)
			from_along = from_anchor[1] + from_anchor[3] / 2 + direction * from_anchor[3] * share
			rail += f64(nest) * max(ARROW_RAIL_MIN, ARROW_NEST_PX / zoom)
			beside = -1
			if from_side == "left" {
				beside = 1
			}
		}
	}

	start_point := side_point(from_anchor, from_side, from_along)
	end_point := side_point(to_anchor, to_side, to_along)

	append(&route.points, start_point)

	goes_right := from_side == "right" && to_side == "left" && end_point.x > start_point.x
	goes_left := from_side == "left" && to_side == "right" && end_point.x < start_point.x
	goes_down := from_side == "bottom" && to_side == "top" && end_point.y > start_point.y
	goes_up := from_side == "top" && to_side == "bottom" && end_point.y < start_point.y

	switch {
	case goes_right, goes_left:
		if start_point.y != end_point.y {
			mid_x := (start_point.x + end_point.x) / 2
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
					comes_before :=
						other_box[1] < from_box[1] ||
						other_box[1] == from_box[1] && other.id < arrow.id
					if ok && comes_before {
						pointer_index += 1
					}
				}

				share := f64(pointer_index + 1) / f64(pointer_count + 1)
				if from_side == "left" {
					mid_x = to_box[0] + to_box[2] + (from_box[0] - to_box[0] - to_box[2]) * share
				} else {
					mid_x =
						from_box[0] + from_box[2] + (to_box[0] - from_box[0] - from_box[2]) * share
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
		stub := max(ARROW_RAIL_MIN, ARROW_RAIL_PX / zoom)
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

	route.beside = beside
	route.ok = true

	return route
}

ARROW_NEST_PX :: 24.0

route_arrows :: proc() -> map[i64]Route {
	routes := make(map[i64]Route, allocator = tick_alloc())
	for arrow in app.arrows {
		if find_design(app.designs, arrow.from_frame) == nil ||
		   find_design(app.designs, arrow.to_frame) == nil {
			continue
		}

		route := route_arrow(arrow)
		if route.ok {
			routes[arrow.id] = route
		}
	}

	blockers := make([dynamic][4]f64, tick_alloc())
	for arrow in app.arrows {
		route := routes[arrow.id] or_continue
		if arrow.label == "" {
			continue
		}

		clear(&blockers)
		for other in app.arrows {
			if other.id == arrow.id {
				continue
			}
			other_route := routes[other.id] or_continue
			for i in 0 ..< len(other_route.points) - 1 {
				a := other_route.points[i]
				b := other_route.points[i + 1]
				append(
					&blockers,
					[4]f64{min(a.x, b.x), min(a.y, b.y), abs(b.x - a.x), abs(b.y - a.y)},
				)
			}
			if other_route.label_ok {
				append(&blockers, arrow_label_box(other.label, other_route.label_at))
			}
		}

		route.label_at, route.label_ok = label_spot(
			arrow.label,
			route.points[:],
			blockers[:],
			route.beside,
		)
		routes[arrow.id] = route
	}

	return routes
}

ARROW_LABEL_LINE_PX :: 10.0
ARROW_LABEL_CLEAR_PX :: 6.0
ARROW_LABEL_TIE :: 0.5

label_blockers :: proc() -> [][4]f64 {
	blockers := make([dynamic][4]f64, tick_alloc())
	for frame in app.frames {
		if is_section(frame) {
			continue
		}

		box := frame_rect(frame.id) or_continue
		append(&blockers, box)

		band := render.frame_label_span(frame_key(frame.id)) or_continue
		append(&blockers, [4]f64{band.x0, band.y0, band.x1 - band.x0, band.y1 - band.y0})
	}
	return blockers[:]
}

label_spot :: proc(
	text: string,
	points: [][2]f64,
	placed: [][4]f64,
	beside := 0,
) -> (
	[2]f64,
	bool,
) {
	zoom := render.state.camera.zoom
	label_w := render.arrow_label_w(text) / zoom
	label_h := render.arrow_label_h(text) / zoom
	clearance := ARROW_LABEL_CLEAR_PX / zoom
	line_room := ARROW_LABEL_LINE_PX / zoom
	blockers := make([dynamic][4]f64, tick_alloc())
	append(&blockers, ..label_blockers())
	append(&blockers, ..placed)

	found := false
	best_score := 0.0
	best_at: [2]f64
	for i in 0 ..< len(points) - 1 {
		segment_start := points[i]
		segment_end := points[i + 1]
		axis := 0
		if abs(segment_end.x - segment_start.x) < abs(segment_end.y - segment_start.y) {
			axis = 1
		}
		cross := 1 - axis
		if beside != 0 && axis == 0 {
			continue
		}

		along_size := label_w
		across_size := label_h
		if axis == 1 {
			along_size = label_h
			across_size = label_w
		}

		spans := make([dynamic][2]f64, tick_alloc())
		lo := min(segment_start[axis], segment_end[axis]) + along_size / 2 + line_room
		hi := max(segment_start[axis], segment_end[axis]) - along_size / 2 - line_room
		if hi < lo {
			continue
		}
		append(&spans, [2]f64{lo, hi})

		line_at := segment_start[cross]
		if beside != 0 {
			line_at += f64(beside) * (across_size / 2 + clearance)
		}
		for box in blockers {
			box_lo := box[cross] - clearance
			box_hi := box[cross] + box[cross + 2] + clearance
			if box_hi <= line_at - across_size / 2 || box_lo >= line_at + across_size / 2 {
				continue
			}

			cut_lo := box[axis] - clearance - along_size / 2
			cut_hi := box[axis] + box[axis + 2] + clearance + along_size / 2
			kept := make([dynamic][2]f64, tick_alloc())
			for span in spans {
				if cut_hi <= span[0] || cut_lo >= span[1] {
					append(&kept, span)
					continue
				}
				if cut_lo > span[0] {
					append(&kept, [2]f64{span[0], cut_lo})
				}
				if cut_hi < span[1] {
					append(&kept, [2]f64{cut_hi, span[1]})
				}
			}
			spans = kept
		}

		for span in spans {
			score := span[1] - span[0]
			if beside != 0 {
				score = -abs((span[0] + span[1]) / 2 - segment_end[axis])
			}
			if !found || score > best_score + ARROW_LABEL_TIE {
				found = true
				best_score = score
				best_at = segment_start
				best_at[cross] = line_at
				best_at[axis] = (span[0] + span[1]) / 2
			}
		}
	}

	return best_at, found
}

arrow_label_box :: proc(text: string, at: [2]f64) -> [4]f64 {
	zoom := render.state.camera.zoom
	label_w := render.arrow_label_w(text) / zoom
	label_h := render.arrow_label_h(text) / zoom
	return {at.x - label_w / 2, at.y - label_h / 2, label_w, label_h}
}

draw_board_arrows :: proc() {
	if app.screen != .Editor || len(app.arrows) == 0 {
		return
	}

	render.arrow_gaps_begin()
	Drawn :: struct {
		arrow: db.Arrow,
		route: Route,
	}

	drawn := make([dynamic]Drawn, context.temp_allocator)
	routes := route_arrows()
	for arrow in app.arrows {
		route := routes[arrow.id] or_continue
		append(&drawn, Drawn{arrow, route})
		if route.label_ok {
			label_x := render.device_x(route.label_at.x)
			label_y := render.device_y(route.label_at.y)
			render.arrow_label_gap(arrow.label, label_x, label_y)
		}
	}

	for item in drawn {
		arrow := item.arrow
		ink := arrow_ink(arrow.color)
		arrow_draw := render.Arrow_Draw {
			points     = item.route.points[:],
			color      = ink.line,
			dashed     = arrow.dashed,
			head_end   = arrow.heads == "end" || arrow.heads == "both" || arrow.heads == "",
			head_start = arrow.heads == "start" || arrow.heads == "both",
			dot_end    = arrow.heads == "dot",
		}
		render.draw_arrow(arrow_draw)
	}

	for item in drawn {
		if !item.route.label_ok {
			continue
		}

		ink := arrow_ink(item.arrow.color)
		label_x := render.device_x(item.route.label_at.x)
		label_y := render.device_y(item.route.label_at.y)
		render.arrow_label(item.arrow.label, label_x, label_y, ink.text)
	}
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
		if arrow.to_node == "" {
			continue
		}

		node_box := render.node_world_rect(arrow.to_node) or_continue
		fmt.sbprintf(
			&builder,
			"node %s %.2f %.2f %.2f %.2f\n",
			arrow.to_node,
			node_box[0],
			node_box[1],
			node_box[2],
			node_box[3],
		)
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
	return(
		x1 > box[0] + 1 &&
		x0 < box[0] + box[2] - 1 &&
		y1 > box[1] + 1 &&
		y0 < box[1] + box[3] - 1 \
	)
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

board_issues :: proc(arg: string) -> bool {
	out_path, _, only := strings.partition(arg, "@")
	builder := strings.builder_make(tick_alloc())
	zoom := render.state.camera.zoom

	pictured := make(map[i64]bool, allocator = tick_alloc())
	if only != "" {
		keys := make([dynamic]string, tick_alloc())
		for part in strings.split(only, ",", tick_alloc()) {
			id := strconv.parse_i64(strings.trim_space(part)) or_continue
			append(&keys, frame_key(id))
		}
		for key in with_children(keys[:]) {
			pictured[key_frame(key)] = true
		}
	}

	items := make([dynamic]Board_Item, tick_alloc())
	for frame in app.frames {
		if only != "" && !pictured[frame.id] {
			continue
		}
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

			first_is_disc_on_second :=
				first.frame.kind == "disc" && first.frame.parent == second.frame.id
			second_is_disc_on_first :=
				second.frame.kind == "disc" && second.frame.parent == first.frame.id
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

	Routed :: struct {
		arrow: db.Arrow,
		name:  string,
		route: Route,
	}

	routed := make([dynamic]Routed, tick_alloc())
	routes := route_arrows()
	steps := make(map[i64]bool, allocator = tick_alloc())
	for arrow in app.arrows {
		if only != "" && (!pictured[arrow.from_frame] || !pictured[arrow.to_frame]) {
			continue
		}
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

		route := routes[arrow.id] or_continue

		name: string
		if arrow.label != "" {
			name = tprintf("arrow %d %q", arrow.id, arrow.label)
		} else {
			name = tprintf("arrow %d", arrow.id)
		}
		append(&routed, Routed{arrow, name, route})

		if arrow.heads != "dot" {
			steps[arrow.from_frame] = true
			steps[arrow.to_frame] = true
		}
	}

	runs := make([dynamic]Arrow_Run, tick_alloc())
	label_boxes := make([dynamic][4]f64, tick_alloc())
	for current in routed {
		arrow := current.arrow
		route := current.route
		name := current.name
		from_frame := find_design(app.designs, arrow.from_frame)
		is_pointer := arrow.heads == "dot"

		if !is_pointer {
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

			own_ends := [2]i64{arrow.from_frame, arrow.to_frame}
			over_own: for end_id in own_ends {
				end_box := frame_rect(end_id) or_continue
				for i in 0 ..< len(route.points) - 1 {
					if segment_hits(route.points[i], route.points[i + 1], end_box) {
						issue(
							&builder,
							&issue_count,
							"%s runs over its own frame %d: an arrow leaves one edge and enters the next; give it sides that face each other (-from-side, -to-side)",
							name,
							end_id,
						)
						break over_own
					}
				}
			}
		}

		for item in items {
			is_arrow_end := item.frame.id == arrow.from_frame || item.frame.id == arrow.to_frame
			if is_arrow_end || is_section(item.frame) {
				continue
			}
			if related(item.frame, from_frame) &&
			   item.frame.kind == "note" &&
			   item.frame.parent == from_frame.id {
				continue
			}

			for i in 0 ..< len(route.points) - 1 {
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

		if arrow.label == "" {
			continue
		}

		if !route.label_ok {
			issue(
				&builder,
				&issue_count,
				"%s's label has no room on its line with the whole page on screen: shorten it to a word or two, or move its frames apart",
				name,
			)
			continue
		}

		label_box := arrow_label_box(arrow.label, route.label_at)
		for other_box in label_boxes {
			overlap_w, overlap_h := overlap(other_box, label_box)
			if overlap_w > 0 && overlap_h > 0 {
				issue(
					&builder,
					&issue_count,
					"%s's label lies on another arrow's label: move the frames apart, or give one of them sides",
					name,
				)
				break
			}
		}
		append(&label_boxes, label_box)

		for other in routed {
			if other.arrow.id == arrow.id {
				continue
			}

			crossed := false
			for i in 0 ..< len(other.route.points) - 1 {
				if segment_hits(other.route.points[i], other.route.points[i + 1], label_box) {
					crossed = true
					break
				}
			}

			if crossed {
				issue(
					&builder,
					&issue_count,
					"%s's label sits on the line of %s, so a reader can't tell whose it is: move the frames apart, or give one of them sides",
					name,
					other.name,
				)
				break
			}
		}
	}

	for item in items {
		if !is_design(item.frame) || !steps[item.frame.id] || has_caption(item.frame.id) {
			continue
		}

		issue(
			&builder,
			&issue_count,
			"%s is a step with no caption: caption %d 'What happens here, and what leads on'",
			item_name(item.frame),
			item.frame.id,
		)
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

board_rects :: proc(arg: string) -> bool {
	out_path, _, only := strings.partition(arg, "@")
	pictured := make(map[i64]bool, allocator = tick_alloc())
	if only != "" {
		keys := make([dynamic]string, tick_alloc())
		for part in strings.split(only, ",", tick_alloc()) {
			id := strconv.parse_i64(strings.trim_space(part)) or_continue
			append(&keys, frame_key(id))
		}
		for key in with_children(keys[:]) {
			pictured[key_frame(key)] = true
		}
	}

	builder := strings.builder_make(tick_alloc())
	for frame in app.frames {
		if !is_design(frame) || only != "" && !pictured[frame.id] {
			continue
		}

		box := frame_rect(frame.id) or_continue
		x0 := render.device_x(box[0])
		y0 := render.device_y(box[1])
		x1 := render.device_x(box[0] + box[2])
		y1 := render.device_y(box[1] + box[3])
		fmt.sbprintf(
			&builder,
			"%d %.0f %.0f %.0f %.0f %.0f %.0f %s\n",
			frame.id,
			x0,
			y0,
			x1 - x0,
			y1 - y0,
			box[2],
			box[3],
			frame.name,
		)
	}

	report := strings.to_string(builder)
	return os.write_entire_file(out_path, transmute([]u8)report) == nil
}

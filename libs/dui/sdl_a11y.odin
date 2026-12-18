#+build !js
#+private
package dui

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import ak "libs/accesskit"
import sdl "libs/sdl3"

@(private = "file")
ROOT :: ak.Node_Id(0xd0e1_0000_0000_0001)

@(private = "file")
LIVE :: ak.Node_Id(0xd0e1_0000_0000_0002)

@(private = "file")
Prev_A11y :: struct {
	key:  ak.Node_Id,
	hash: u64,
}

@(private = "file")
Adapter :: struct {
	win:            ^Window,
	ctx:            runtime.Context,
	mac:            ^ak.Macos_Subclassing_Adapter,
	unix:           ^ak.Unix_Adapter,
	windows:        ^ak.Windows_Subclassing_Adapter,
	// Actions the Linux and Windows adapters asked for from another thread, applied on the main one.
	pending:        [dynamic]^ak.Action_Request,
	lock:           sync.Mutex,
	ids:            map[ak.Node_Id]Id,
	pushed:         bool,
	// Whether assistive technology has asked for the tree; Linux's adapter sets it from its thread.
	active:         bool,
	prev_nodes:     [dynamic]Prev_A11y,
	prev_hashes:    map[ak.Node_Id]u64,
	prev_live_hash: u64,
	prev_root_hash: u64,
	live:           string,
	live_off:       bool,
	assertive:      bool,
}

@(private = "file")
format_author_id :: #force_inline proc(buf: ^[24]u8, id: Id) -> string {
	buf[0] = 'd'
	buf[1] = 'u'
	buf[2] = 'i'
	buf[3] = '-'
	v := u64(id)
	if v == 0 {
		buf[4] = '0'
		return string(buf[:5])
	}
	tmp: [16]u8
	n := 0
	for v > 0 {
		d := u8(v & 0xf)
		tmp[n] = d < 10 ? ('0' + d) : ('a' + d - 10)
		v >>= 4
		n += 1
	}
	for i in 0 ..< n {
		buf[4 + i] = tmp[n - 1 - i]
	}
	return string(buf[:4 + n])
}

@(private = "file")
a11y_mix :: proc(a, b: u64) -> u64 {
	mixed := a ~ (b + 0x9e3779b97f4a7c15 + (a << 6) + (a >> 2))
	return mixed * 0xff51afd7ed558ccd
}

@(private = "file")
ak_role :: proc(role: Role) -> ak.Role {
	switch role {
	case .None, .Group, .Popover, .Scroll_Area:
		return .Group
	case .Window:
		return .Window
	case .Main:
		return .Main
	case .Navigation:
		return .Navigation
	case .Region:
		return .Region
	case .Search:
		return .Search
	case .Form:
		return .Form
	case .Article:
		return .Article
	case .Log:
		return .Log
	case .Alert:
		return .Alert
	case .Timer:
		return .Timer
	case .Content_Info:
		return .Content_Info
	case .Complementary:
		return .Complementary
	case .Deletion:
		return .Content_Deletion
	case .Insertion:
		return .Content_Insertion
	case .Web_View:
		return .Web_View
	case .Status:
		return .Status
	case .Banner:
		return .Banner
	case .Button:
		return .Button
	case .Link:
		return .Link
	case .Checkbox:
		return .Check_Box
	case .Switch:
		return .Switch
	case .Radio:
		return .Radio_Button
	case .Radio_Group:
		return .Radio_Group
	case .Slider:
		return .Slider
	case .Text_Field:
		return .Text_Input
	case .Text_Area:
		return .Multiline_Text_Input
	case .Password_Field:
		return .Password_Input
	case .Search_Field:
		return .Search_Input
	case .Static_Text:
		return .Label
	case .Heading:
		return .Heading
	case .Tab_List:
		return .Tab_List
	case .Tab:
		return .Tab
	case .Tab_Panel:
		return .Tab_Panel
	case .Menu:
		return .Menu
	case .Menu_Bar:
		return .Menu_Bar
	case .Menu_Item:
		return .Menu_Item
	case .Menu_Item_Radio:
		return .Menu_Item_Radio
	case .Progress_Bar:
		return .Progress_Indicator
	case .Meter:
		return .Meter
	case .Listbox:
		return .List_Box
	case .Option:
		return .List_Box_Option
	case .Combobox:
		return .Combo_Box
	case .Dialog:
		return .Dialog
	case .Tooltip:
		return .Tooltip
	case .Separator:
		return .Splitter
	case .Toolbar:
		return .Toolbar
	case .Image:
		return .Image
	case .Tree:
		return .Tree
	case .Tree_Item:
		return .Tree_Item
	case .Tree_Grid:
		return .Tree_Grid
	case .Table:
		return .Table
	case .Grid:
		return .Grid
	case .Row:
		return .Row
	case .Cell:
		return .Cell
	case .Grid_Cell:
		return .Grid_Cell
	case .Column_Header:
		return .Column_Header
	case .Row_Header:
		return .Row_Header
	case .Spin_Button:
		return .Spin_Button
	case .Scroll_Bar:
		return .Scroll_Bar
	}
	return .Unknown
}

@(private = "file")
is_text :: proc(role: Role) -> bool {
	return role == .Text_Field || role == .Text_Area || role == .Search_Field || role == .Combobox
}

// Roles AT can press; nodes with other roles are pressable when clickable.
clickable :: proc(role: Role) -> bool {
	#partial switch role {
	case .Button,
	     .Link,
	     .Checkbox,
	     .Switch,
	     .Radio,
	     .Tab,
	     .Menu_Item,
	     .Menu_Item_Radio,
	     .Option,
	     .Tree_Item,
	     .Combobox,
	     .Text_Field,
	     .Text_Area,
	     .Password_Field,
	     .Search_Field,
	     .Grid_Cell:
		return true
	}
	return false
}

@(private = "file")
ak_rect :: proc(rect: Rect) -> ak.Rect {
	return {f64(rect.x), f64(rect.y), f64(rect.x + rect.w), f64(rect.y + rect.h)}
}

@(private = "file")
Run :: struct {
	id:    ak.Node_Id,
	start: int,
	text:  string,
	rect:  Rect,
	chars: []A11y_Char,
	boxes: bool,
}

@(private = "file")
run_id :: proc(key: ak.Node_Id, run_number: int) -> ak.Node_Id {
	return ak.Node_Id(a11y_mix(u64(key), u64(run_number)))
}

@(private = "file")
grapheme_chars :: proc(text: string) -> []A11y_Char {
	chars := make([dynamic]A11y_Char, 0, len(text), context.temp_allocator)
	for at := 0; at < len(text); {
		next := next_grapheme(text, at)
		append(&chars, A11y_Char{len = u8(min(next - at, 255))})
		at = next
	}
	return chars[:]
}

// One run per visual line when the field gives line boxes, else per hard line in the field's box.
// Past A11Y_LINES_MAX the value goes alone: an entry per character would take many times its size.
@(private = "file")
text_runs :: proc(key: ak.Node_Id, source: A11y_Node) -> []Run {
	value := source.value
	if len(source.lines) == 0 && len(value) > A11Y_LINES_MAX do return nil
	runs := make([dynamic]Run, 0, max(4, len(source.lines)), context.temp_allocator)
	if len(source.lines) > 0 {
		for line, line_idx in source.lines {
			text := value[line.start:line.end]
			append(
				&runs,
				Run{run_id(key, line_idx + 1), int(line.start), text, line.rect, line.chars, true},
			)
		}
		return runs[:]
	}

	run_start := 0
	for byte_idx := 0; byte_idx < len(value); byte_idx += 1 {
		if value[byte_idx] != '\n' do continue

		text := value[run_start:byte_idx + 1]
		append(
			&runs,
			Run {
				run_id(key, len(runs) + 1),
				run_start,
				text,
				source.rect,
				grapheme_chars(text),
				false,
			},
		)
		run_start = byte_idx + 1
	}
	text := value[run_start:]
	append(
		&runs,
		Run{run_id(key, len(runs) + 1), run_start, text, source.rect, grapheme_chars(text), false},
	)
	return runs[:]
}

@(private = "file")
text_pos :: proc(runs: []Run, byte_offset: int) -> ak.Text_Position {
	for run, run_idx in runs {
		run_end := run.start + len(run.text)
		is_last := run_idx == len(runs) - 1
		if byte_offset < run_end || is_last {
			offset_in_run := clamp(byte_offset - run.start, 0, len(run.text))
			character_index := 0
			at := 0
			for char in run.chars {
				if at >= offset_in_run do break

				at += int(char.len)
				character_index += 1
			}
			return {run.id, uint(character_index)}
		}
	}
	return {}
}

// The byte offset in the value of an AT text position, or false when it names no run.
@(private = "file")
text_offset :: proc(runs: []Run, position: ak.Text_Position) -> (int, bool) {
	for run in runs {
		if run.id != position.node do continue

		at := run.start
		for char, char_idx in run.chars {
			if char_idx >= int(position.character_index) do break

			at += int(char.len)
		}
		return at, true
	}
	return 0, false
}

@(private = "file")
build_run :: proc(run: Run) -> ^ak.Node {
	node := ak.node_new(.Text_Run)
	ak.set_value(node, run.text)

	count := len(run.chars)
	lengths := make([]u8, count, context.temp_allocator)
	for char, i in run.chars {
		lengths[i] = char.len
	}
	ak.node_set_character_lengths(node, uint(count), raw_data(lengths))

	positions := make([]f32, count, context.temp_allocator)
	widths := make([]f32, count, context.temp_allocator)
	for char, char_idx in run.chars {
		positions[char_idx] = char.x
		widths[char_idx] = char.w
		if !run.boxes {
			positions[char_idx] = 0
			widths[char_idx] = run.rect.w
		}
	}
	ak.node_set_character_positions(node, uint(count), raw_data(positions))
	ak.node_set_character_widths(node, uint(count), raw_data(widths))
	ak.node_set_text_direction(node, .Left_To_Right)
	if run.rect.h > 0 {
		ak.node_set_bounds(node, ak_rect(run.rect))
	}
	return node
}

@(private = "file")
build_node :: proc(
	adapter: ^Adapter,
	update: ^ak.Tree_Update,
	nodes: []A11y_Node,
	keys: []ak.Node_Id,
	node_children: []ak.Node_Id,
	node_idx: int,
) {
	source := &nodes[node_idx]
	key := keys[node_idx]
	role := source.role
	states := source.states
	disabled := .Disabled in states

	ak_kind := ak_role(role)
	if role == .Combobox && source.autocomplete != .None {
		ak_kind = .Editable_Combo_Box
	}
	if role == .Text_Field && source.search {
		ak_kind = .Search_Input
	}
	node := ak.node_new(ak_kind)
	if role == .Static_Text {
		if len(source.label) > 0 do ak.set_value(node, source.label)
	} else {
		if len(source.label) > 0 do ak.set_label(node, source.label)
	}
	if len(source.role_name) > 0 do ak.set_role_description(node, source.role_name)
	if len(source.placeholder) > 0 do ak.set_placeholder(node, source.placeholder)
	if len(source.shortcut) > 0 do ak.set_keyboard_shortcut(node, source.shortcut)
	if len(source.description) > 0 do ak.set_description(node, source.description)
	author_buf: [24]u8
	ak.set_author_id(node, format_author_id(&author_buf, source.id))

	if source.rect.w > 0 && source.rect.h > 0 {
		ak.node_set_bounds(node, ak_rect(source.rect))
	}

	if disabled do ak.node_set_disabled(node)
	if .Read_Only in states do ak.node_set_read_only(node)
	if .Modal in states do ak.node_set_modal(node)
	if .Busy in states do ak.node_set_busy(node)
	if .Invalid in states do ak.node_set_invalid(node, .True)
	if .Focusable in states do ak.node_add_action(node, .Focus)

	if source.size > 0 {
		invariant(source.pos >= 1, "dui: set position is below one")
		invariant(source.pos <= source.size, "dui: set position is past the set size")
		ak.node_set_position_in_set(node, uint(source.pos))
		ak.node_set_size_of_set(node, uint(source.size))
	}
	if .Required in states {
		ak.node_set_required(node)
	}
	if .Pressed in states || (role == .Button && source.states & {.Checked} != {}) {
		ak.node_set_toggled(node, .True)
	}
	if source.current != .None {
		aria_current: ak.Aria_Current = .True
		if source.current != .True {
			aria_current = ak.Aria_Current(int(source.current) + 1)
		}
		ak.node_set_aria_current(node, aria_current)
	}
	if source.autocomplete != .None {
		kinds := [3]ak.Auto_Complete{.List, .Inline, .Both}
		ak.node_set_auto_complete(node, kinds[int(source.autocomplete) - 1])
	}
	if orientation := node_orientation(source^); orientation != .None {
		ak_orientation: ak.Orientation = .Horizontal
		if orientation == .Vertical {
			ak_orientation = .Vertical
		}
		ak.node_set_orientation(node, ak_orientation)
	}

	relation_key :: proc(nodes: []A11y_Node, keys: []ak.Node_Id, id: Id) -> (ak.Node_Id, bool) {
		if id == 0 do return 0, false

		for other, other_idx in nodes {
			if other.id == id do return keys[other_idx], true
		}
		return 0, false
	}

	if other, ok := relation_key(nodes, keys, source.labelled_by); ok {
		ak.node_push_labelled_by(node, other)
	}
	for target in source.described_by {
		if other, ok := relation_key(nodes, keys, target); ok {
			ak.node_push_described_by(node, other)
		}
	}
	if other, ok := relation_key(nodes, keys, source.controls); ok {
		ak.node_push_controlled(node, other)
	}
	if other, ok := relation_key(nodes, keys, source.error); ok {
		ak.node_set_error_message(node, other)
	}
	for action, action_idx in source.actions {
		custom := ak.custom_action_new(i32(action_idx) + 1)
		ak.custom_action_set_description_with_length(custom, raw_data(action), len(action))
		ak.node_push_custom_action(node, custom)
	}
	if len(source.actions) > 0 {
		ak.node_add_action(node, .Custom_Action)
	}
	if (clickable(role) || source.clickable) && !disabled {
		ak.node_add_action(node, .Click)
	}

	#partial switch role {
	case .Button:
		if len(source.value) > 0 {
			ak.set_value(node, source.value)
		}
	case .Progress_Bar, .Meter:
		if source.max > source.min {
			ak.node_set_min_numeric_value(node, source.min)
			ak.node_set_max_numeric_value(node, source.max)
			if !source.indeterminate {
				ak.node_set_numeric_value(node, source.num)
			}
		}
	case .Checkbox, .Switch, .Radio, .Menu_Item_Radio:
		toggled: ak.Toggled = .False
		if .Checked in states {
			toggled = .True
		}
		if .Mixed in states {
			toggled = .Mixed
		}
		ak.node_set_toggled(node, toggled)
	case .Tab, .Option, .Tree_Item, .Row, .Cell, .Grid_Cell, .Row_Header, .Column_Header:
		ak.node_set_selected(node, .Selected in states || .Checked in states)
	case .Group:
		if len(source.value) > 0 {
			ak.set_value(node, source.value)
		}
	case .Scroll_Bar:
		ak.node_set_numeric_value(node, source.num)
		ak.node_set_min_numeric_value(node, source.min)
		ak.node_set_max_numeric_value(node, source.max)
	case .Slider, .Spin_Button, .Separator:
		if role == .Separator && .Focusable not_in states do break

		ak.node_set_numeric_value(node, source.num)
		ak.node_set_min_numeric_value(node, source.min)
		ak.node_set_max_numeric_value(node, source.max)
		if source.step > 0 {
			ak.node_set_numeric_value_step(node, source.step)
		}
		if len(source.value_text) > 0 {
			ak.set_value(node, source.value_text)
		}
		if !disabled && .Read_Only not_in states {
			ak.node_add_action(node, .Increment)
			ak.node_add_action(node, .Decrement)
			ak.node_add_action(node, .Set_Value)
		}
	}

	if .Has_Popup in states {
		popup: ak.Has_Popup = .Menu
		if role == .Combobox {
			popup = .Listbox
		}
		ak.node_set_has_popup(node, popup)

		if role == .Combobox && !disabled {
			ak.node_add_action(node, .Show_Context_Menu)
		}
	}
	if .Has_Menu in states && !disabled {
		ak.node_add_action(node, .Show_Context_Menu)
	}
	if .Multiselectable in states {
		ak.node_set_multiselectable(node)
	}
	if role == .Button && .Has_Popup in states && !disabled {
		ak.node_add_action(node, .Show_Context_Menu)
	}
	if states & {.Expanded, .Collapsed} != {} && !disabled {
		ak.node_add_action(node, .Expand)
		ak.node_add_action(node, .Collapse)
	}
	if .Expanded in states || .Collapsed in states || .Has_Popup in states {
		ak.node_set_expanded(node, .Expanded in states)
	}
	set_place(node, source.place)
	when ODIN_OS == .Darwin {
		a11y_table_place(source.id, role, source.place)
	}

	if source.active != 0 {
		for other, other_idx in nodes {
			if other.id == source.active {
				ak.node_set_active_descendant(node, keys[other_idx])
				break
			}
		}
	}

	extra_children: [dynamic]ak.Node_Id
	if is_text(role) {
		ak.set_value(node, source.value)
		if !disabled {
			ak.node_add_action(node, .Set_Value)
		}

		runs := text_runs(key, source^)
		if len(runs) > 0 {
			extra_children = make(
				[dynamic]ak.Node_Id,
				0,
				len(node_children) + len(runs),
				context.temp_allocator,
			)
			append(&extra_children, ..node_children)
			for run in runs {
				append(&extra_children, run.id)
				ak.tree_update_push_node(update, run.id, build_run(run))
			}

			invariant(source.sel_start >= 0, "dui: text selection starts before the value")
			invariant(int(source.sel_start) <= len(source.value), "dui: text selection starts past the value")
			invariant(source.sel_end >= 0, "dui: text selection ends before the value")
			invariant(int(source.sel_end) <= len(source.value), "dui: text selection ends past the value")
			selection_anchor := text_pos(runs, int(source.sel_start))
			selection_focus := text_pos(runs, int(source.sel_end))
			ak.node_set_text_selection(node, {selection_anchor, selection_focus})
		}
	}

	if key == ROOT {
		ak.node_set_transform(
			node,
			ak.affine_scale(f64(sdl.GetWindowDisplayScale(adapter.win.window))),
		)
	}

	final_children := extra_children[:] if len(extra_children) > 0 else node_children
	if len(final_children) > 0 {
		ak.node_set_children(node, len(final_children), raw_data(final_children))
	}
	ak.tree_update_push_node(update, key, node)
}

@(private = "file")
set_place :: proc(node: ^ak.Node, place: A11y_Place) {
	if place.level > 0 do ak.node_set_level(node, uint(place.level))
	if place.rows > 0 do ak.node_set_row_count(node, uint(place.rows))
	if place.cols > 0 do ak.node_set_column_count(node, uint(place.cols))
	if place.row > 0 do ak.node_set_row_index(node, uint(place.row - 1))
	if place.col > 0 do ak.node_set_column_index(node, uint(place.col - 1))
	if place.row_span > 1 do ak.node_set_row_span(node, uint(place.row_span))
	if place.col_span > 1 do ak.node_set_column_span(node, uint(place.col_span))
	switch place.sort {
	case .None:
	case .Ascending:
		ak.node_set_sort_direction(node, .Ascending)
	case .Descending:
		ak.node_set_sort_direction(node, .Descending)
	}
}

@(private = "file")
build_tree :: proc(adapter: ^Adapter, full: bool) -> ^ak.Tree_Update {
	nodes: []A11y_Node
	hashes: []u64
	if adapter.win.out != nil {
		nodes = adapter.win.out.a11y
		if adapter.win.ui != nil && len(adapter.win.ui.a11y_hashes) == len(nodes) {
			hashes = adapter.win.ui.a11y_hashes[:]
		}
	}

	n := len(nodes)
	keys := make([]ak.Node_Id, n, context.temp_allocator)
	skip := make([]bool, n, context.temp_allocator)
	child_count := make([]i32, n, context.temp_allocator)
	child_hash := make([]u64, n, context.temp_allocator)
	roots := make([dynamic]ak.Node_Id, 0, 8, context.temp_allocator)

	scale := sdl.GetWindowDisplayScale(adapter.win.window)
	scale_hash := u64(transmute(u32)scale)

	// Fast path: when node count & keys match previous frame in order, avoid all hash map work!
	same_order := !full && adapter.pushed && n == len(adapter.prev_nodes)
	focus := ROOT
	if same_order {
		prev := adapter.prev_nodes[:]
		for &node, node_idx in nodes {
			s := node.role == .Tooltip || (node.parent >= 0 && skip[node.parent])
			skip[node_idx] = s
			if s {
				if prev[node_idx].key != 0 {
					same_order = false
					break
				}
				continue
			}

			key := ak.Node_Id(node.id)
			if node_idx == 0 && node.role == .Window {
				key = ROOT
			}
			if prev[node_idx].key != key {
				same_order = false
				break
			}
			keys[node_idx] = key
			if node.parent >= 0 {
				p := node.parent
				child_count[p] += 1
				child_hash[p] = mix(child_hash[p], u64(key))
			} else {
				append(&roots, key)
			}
			if .Focused in node.states {
				focus = key
			}
		}
	}

	if !same_order {
		clear(&roots)
		for i in 0 ..< n {
			child_count[i] = 0
			child_hash[i] = 0
		}
		seen := make(map[ak.Node_Id]bool, n, context.temp_allocator)
		clear(&adapter.ids)
		focus = ROOT
		for &node, node_idx in nodes {
			s := node.role == .Tooltip || (node.parent >= 0 && skip[node.parent])
			skip[node_idx] = s
			if s do continue

			key := ak.Node_Id(node.id)
			key_taken := key == 0 || key == ROOT || key == LIVE || key in seen
			if node_idx == 0 && node.role == .Window {
				key = ROOT
			} else if key_taken {
				parent_key: u64 = 1
				if node.parent >= 0 {
					parent_key = u64(keys[node.parent])
				}
				role_key := a11y_mix(parent_key, u64(node.role))
				key = ak.Node_Id(a11y_mix(role_key, u64(node_idx)))
			}

			invariant(key not_in seen, "dui: two a11y nodes share a native key")
			keys[node_idx] = key
			seen[key] = true
			adapter.ids[key] = node.id
			if node.parent >= 0 {
				p := node.parent
				child_count[p] += 1
				child_hash[p] = mix(child_hash[p], u64(key))
			} else {
				append(&roots, key)
			}
			if .Focused in node.states {
				focus = key
			}
		}
	}

	window_root := n > 0 && nodes[0].role == .Window
	when DUI_ASSERTS {
		if window_root {
			for node_idx in 1 ..< n {
				if skip[node_idx] do continue
				invariant(nodes[node_idx].parent >= 0, "dui: a11y node beside the window root")
			}
		}
	}
	if window_root {
		child_count[0] += 1
		child_hash[0] = mix(child_hash[0], u64(LIVE))
	} else {
		append(&roots, LIVE)
	}

	// Determine which nodes actually changed since the last pushed AccessKit tree.
	dirty := make([dynamic]int, 0, n if full else 16, context.temp_allocator)
	need_children := false
	combined := make([]u64, n, context.temp_allocator)
	for &node, node_idx in nodes {
		if skip[node_idx] do continue
		key := keys[node_idx]
		nh := hashes[node_idx] if len(hashes) == n else a11y_node_hash(&node)
		ch := mix(nh, child_hash[node_idx] ~ u64(child_count[node_idx]))
		if key == ROOT {
			ch = mix(ch, scale_hash)
		}
		if !same_order &&
		   (node.labelled_by != 0 ||
				   len(node.described_by) > 0 ||
				   node.controls != 0 ||
				   node.error != 0 ||
				   node.active != 0) {
			ch = mix(ch, 0x7e1a710a ~ u64(n))
		}
		combined[node_idx] = ch

		if full {
			append(&dirty, node_idx)
			if child_count[node_idx] > 0 do need_children = true
		} else if same_order {
			if adapter.prev_nodes[node_idx].hash != ch {
				append(&dirty, node_idx)
				if child_count[node_idx] > 0 do need_children = true
				adapter.prev_nodes[node_idx].hash = ch
				adapter.prev_hashes[key] = ch
			}
		} else {
			prev_h, existed := adapter.prev_hashes[key]
			if !existed || prev_h != ch {
				append(&dirty, node_idx)
				if child_count[node_idx] > 0 do need_children = true
			}
		}
	}

	if full || !same_order {
		non_zero_resize(&adapter.prev_nodes, n)
		clear(&adapter.prev_hashes)
		for i in 0 ..< n {
			if skip[i] {
				adapter.prev_nodes[i] = {}
			} else {
				adapter.prev_nodes[i] = {keys[i], combined[i]}
				adapter.prev_hashes[keys[i]] = combined[i]
			}
		}
	}
	when DUI_ASSERTS {
		invariant(len(adapter.prev_nodes) == n, "dui: a11y prev nodes differ in count from the tree")
		for prev_node, i in adapter.prev_nodes {
			if skip[i] do continue
			invariant(prev_node.key == keys[i], "dui: a11y prev node key differs from the tree")
			invariant(adapter.prev_hashes[prev_node.key] == prev_node.hash, "dui: a11y prev hashes disagree")
		}
	}

	live_text := adapter.live
	if adapter.live_off {
		live_text = ""
	}
	politeness: ak.Live = .Polite
	if adapter.assertive {
		politeness = .Assertive
	}
	live_hash := mix(hash_string(live_text), u64(politeness) + 1)
	live_dirty := full || !adapter.pushed || live_hash != adapter.prev_live_hash
	adapter.prev_live_hash = live_hash

	root_dirty := false
	if !window_root {
		rh := scale_hash
		for r in roots do rh = mix(rh, u64(r))
		root_dirty = full || !adapter.pushed || rh != adapter.prev_root_hash
		adapter.prev_root_hash = rh
	}

	cap_hint := len(dirty) + (1 if live_dirty else 0) + (1 if root_dirty else 0)
	update := ak.tree_update_with_capacity_and_focus(uint(cap_hint), focus)
	if full || !adapter.pushed {
		info := ak.tree_info_new(ROOT)
		toolkit_name := "dui"
		ak.tree_info_set_toolkit_name_with_length(info, raw_data(toolkit_name), len(toolkit_name))
		ak.tree_update_set_tree_info(update, info)
	}
	adapter.pushed = true

	if root_dirty {
		root := ak.node_new(.Window)
		ak.node_set_transform(root, ak.affine_scale(f64(scale)))
		ak.node_set_children(root, len(roots), raw_data(roots))
		ak.tree_update_push_node(update, ROOT, root)
	}

	if live_dirty {
		live := ak.node_new(.Label)
		ak.node_set_live(live, politeness)
		ak.set_value(live, live_text)
		ak.tree_update_push_node(update, LIVE, live)
	}

	if len(dirty) == 0 {
		return update
	}

	// Build flat CSR children list ONLY when at least one dirty node actually has children.
	child_off: []i32
	child_pool: []ak.Node_Id
	if need_children {
		child_off = make([]i32, n, context.temp_allocator)
		cursor: i32
		for idx in dirty {
			c := child_count[idx]
			if c > 0 {
				child_off[idx] = cursor + 1 // +1 so 0 means "not collected"
				cursor += c
			}
		}
		if cursor > 0 {
			child_pool = make([]ak.Node_Id, cursor, context.temp_allocator)
			write_pos := make([]i32, n, context.temp_allocator)
			for i in 0 ..< n {
				if skip[i] do continue
				p := nodes[i].parent
				if p >= 0 && child_off[p] > 0 {
					base := child_off[p] - 1
					child_pool[base + write_pos[p]] = keys[i]
					write_pos[p] += 1
				}
			}
			if window_root && child_off[0] > 0 {
				base := child_off[0] - 1
				child_pool[base + write_pos[0]] = LIVE
			}
			when DUI_ASSERTS {
				for idx in dirty {
					if child_off[idx] == 0 do continue

					written := write_pos[idx]
					if window_root && idx == 0 do written += 1
					invariant(written == child_count[idx], "dui: a11y child pool count differs from child count")
				}
			}
		}
	}

	for node_idx in dirty {
		nc: []ak.Node_Id
		if need_children && child_off[node_idx] > 0 {
			base := child_off[node_idx] - 1
			nc = child_pool[base:base + child_count[node_idx]]
		}
		build_node(adapter, update, nodes, keys, nc, node_idx)
	}
	return update
}

// macOS asks for the first tree from inside AT's first request, and must get all of it then: a
// tree left out is built at once from the last frame, which stays in place until the next one.
@(private = "file")
initial_tree_factory :: proc "c" (data: rawptr) -> ^ak.Tree_Update {
	adapter := (^Adapter)(data)
	context = adapter.ctx
	when DUI_TEST do a11y_described += 1
	when ODIN_OS == .Darwin do a11y_extend()
	sync.atomic_store(&adapter.active, true)
	ui := adapter.win.ui
	if ui.in_frame {
		// Never seen: AppKit asks only between frames. The frame's end builds it, then it goes whole.
		ui.a11y_off = false
		sync.atomic_store(&adapter.win.a11y_dirty, true)
		update := build_tree(adapter, true)
		adapter.pushed = false
		return update
	}
	a11y_tree_set(ui, true)
	return build_tree(adapter, true)
}

@(private = "file")
tree_factory :: proc "c" (data: rawptr) -> ^ak.Tree_Update {
	adapter := (^Adapter)(data)
	context = adapter.ctx
	when DUI_TEST do a11y_described += 1
	when ODIN_OS == .Darwin do a11y_extend()
	return build_tree(adapter, !adapter.pushed)
}

@(private = "file")
on_action :: proc "c" (request: ^ak.Action_Request, data: rawptr) {
	adapter := (^Adapter)(data)
	context = adapter.ctx
	when ODIN_OS == .Darwin {
		apply_action(adapter, request)
	} else {
		sync.mutex_lock(&adapter.lock)
		append(&adapter.pending, request)
		sync.mutex_unlock(&adapter.lock)
		sync.atomic_store(&adapter.win.a11y_dirty, true)
		window_wake(adapter.win)
	}
}

// The Linux adapter asks for its first tree from its thread, the Windows one from inside a window
// message; both get it on the next frame.
@(private = "file")
on_activate :: proc "c" (data: rawptr) -> ^ak.Tree_Update {
	adapter := (^Adapter)(data)
	context = adapter.ctx
	adapter.pushed = false
	sync.atomic_store(&adapter.active, true)
	sync.atomic_store(&adapter.win.a11y_dirty, true)
	window_wake(adapter.win)
	return nil
}

// Linux: the last screen reader quit, or AT-SPI was turned off.
@(private = "file")
on_deactivate :: proc "c" (data: rawptr) {
	adapter := (^Adapter)(data)
	sync.atomic_store(&adapter.active, false)
}

// Leaves the tree out while no assistive technology has asked for it. AccessKit says when one
// does: macOS on its first request, Windows on its first WM_GETOBJECT for the window's UIA root,
// Linux when AT-SPI is on; only Linux's turns off again. Between frames, as the frame ends.
a11y_tree_sync :: proc(win: ^Window) {
	adapter := (^Adapter)(win.a11y)
	heard := win.keep_a11y || adapter == nil || sync.atomic_load(&adapter.active)
	if heard != win.ui.a11y_off do return

	a11y_tree_set(win.ui, heard)
	if heard do sync.atomic_store(&win.a11y_dirty, true)
}

@(private = "file")
apply_pending :: proc(adapter: ^Adapter) {
	sync.mutex_lock(&adapter.lock)
	pending := adapter.pending[:]
	adapter.pending = {}
	sync.mutex_unlock(&adapter.lock)
	for request in pending {
		apply_action(adapter, request)
	}
	delete(pending)
}

@(private = "file")
apply_action :: proc(adapter: ^Adapter, request: ^ak.Action_Request) {
	defer ak.action_request_free(request)

	id, ok := adapter.ids[request.target_node]
	if !ok do return

	ui := adapter.win.ui
	#partial switch request.action {
	case .Click:
		input_a11y(ui, id, .Press)
	case .Expand:
		input_a11y(ui, id, .Expand)
	case .Collapse:
		input_a11y(ui, id, .Collapse)
	case .Focus:
		input_a11y(ui, id, .Focus)
	case .Increment:
		input_a11y(ui, id, .Increment)
	case .Decrement:
		input_a11y(ui, id, .Decrement)
	case .Show_Context_Menu:
		input_a11y(ui, id, .Show_Menu)
	case .Custom_Action:
		if !request.data.has_value || request.data.value.tag != .Custom_Action do return

		action_idx := int(request.data.value.custom_action) - 1
		name := ""
		for node in adapter.win.out.a11y {
			if node.id == id && action_idx >= 0 && action_idx < len(node.actions) {
				name = node.actions[action_idx]
			}
		}
		if name == "" do return

		input_a11y(ui, id, .Custom, name)
	case .Set_Value:
		if !request.data.has_value do return

		action_data := request.data.value
		#partial switch action_data.tag {
		case .Value:
			input_a11y(ui, id, .Set_Value, string(action_data.value))
		case .Numeric_Value:
			input_a11y(ui, id, .Set_Value, fmt.tprint(action_data.numeric_value))
		case:
			return
		}
	case:
		return
	}
	window_wake(adapter.win)
}

@(private = "file")
push :: proc(adapter: ^Adapter) {
	when ODIN_OS == .Darwin {
		events := ak.macos_subclassing_adapter_update_if_active(adapter.mac, tree_factory, adapter)
		if events != nil {
			ak.macos_queued_events_raise(events)
		}
	} else when ODIN_OS == .Windows {
		events := ak.windows_subclassing_adapter_update_if_active(
			adapter.windows,
			tree_factory,
			adapter,
		)
		if events != nil {
			ak.windows_queued_events_raise(events)
		}
	} else {
		ak.unix_adapter_update_if_active(adapter.unix, tree_factory, adapter)
	}
}

a11y_attach :: proc(win: ^Window) {
	when ODIN_OS == .Darwin {
		props := sdl.GetWindowProperties(win.window)
		window := sdl.GetPointerProperty(props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil)
		if window == nil do return
	} else when ODIN_OS == .Windows {
		props := sdl.GetWindowProperties(win.window)
		hwnd := sdl.GetPointerProperty(props, sdl.PROP_WINDOW_WIN32_HWND_POINTER, nil)
		// AccessKit aborts the app if the window has been shown already.
		if hwnd == nil || .HIDDEN not_in sdl.GetWindowFlags(win.window) do return
	}

	adapter := new(Adapter)
	adapter.win = win
	adapter.ctx = context
	win.a11y = adapter

	when ODIN_OS == .Darwin {
		a11y_extend_watch(win)
		// AccessKit adds the forwarder to the class, which takes it once for every window.
		@(static) forwarding: bool
		if !forwarding do ak.macos_add_focus_forwarder_to_window_class("SDL3Window")
		forwarding = true
		adapter.mac = ak.macos_subclassing_adapter_for_window(
			window,
			initial_tree_factory,
			adapter,
			on_action,
			adapter,
		)
		a11y_table_attrs_hook(window)
	} else when ODIN_OS == .Windows {
		adapter.windows = ak.windows_subclassing_adapter_new(
			hwnd,
			on_activate,
			adapter,
			on_action,
			adapter,
		)
	} else {
		adapter.unix = ak.unix_adapter_new(
			on_activate,
			adapter,
			on_action,
			adapter,
			on_deactivate,
			adapter,
		)
	}

	if .INPUT_FOCUS in sdl.GetWindowFlags(win.window) {
		a11y_window_focus(win, true)
	}
}

a11y_detach :: proc(win: ^Window) {
	adapter := (^Adapter)(win.a11y)
	if adapter == nil do return

	when ODIN_OS == .Darwin {
		a11y_extend_forget(win)
		if adapter.mac != nil {
			ak.macos_subclassing_adapter_free(adapter.mac)
		}
	} else {
		when ODIN_OS == .Windows {
			if adapter.windows != nil do ak.windows_subclassing_adapter_free(adapter.windows)
		} else {
			if adapter.unix != nil do ak.unix_adapter_free(adapter.unix)
		}
		for request in adapter.pending {
			ak.action_request_free(request)
		}
		delete(adapter.pending)
	}
	delete(adapter.ids)
	delete(adapter.prev_nodes)
	delete(adapter.prev_hashes)
	delete(adapter.live)
	free(adapter)
	win.a11y = nil
}

a11y_window_focus :: proc(win: ^Window, focused: bool) {
	adapter := (^Adapter)(win.a11y)
	if adapter == nil do return

	when ODIN_OS == .Darwin {
		if adapter.mac == nil do return
		events := ak.macos_subclassing_adapter_update_view_focus_state(adapter.mac, focused)
		if events != nil {
			ak.macos_queued_events_raise(events)
		}
	} else when ODIN_OS != .Windows {
		ak.unix_adapter_update_window_focus_state(adapter.unix, focused)
	}
}

a11y_update :: proc(win: ^Window) {
	adapter := (^Adapter)(win.a11y)
	if adapter == nil || win.out == nil do return

	when ODIN_OS == .Darwin {
		if adapter.mac == nil do return
		a11y_extend()
	} else {
		apply_pending(adapter)
		when ODIN_OS != .Windows do window_bounds(adapter)
	}

	for message in win.announce {
		if message.text == adapter.live {
			adapter.live_off = true
			push(adapter)
			adapter.live_off = false
		}

		delete(adapter.live)
		adapter.live = strings.clone(message.text)
		adapter.assertive = message.assertive
		push(adapter)
	}

	if len(win.announce) == 0 {
		push(adapter)
	}
	when ODIN_OS == .Darwin {
		if win.selection.id != 0 {
			a11y_post_selection(win, win.selection)
		}
	}
}

live_name :: proc(node: A11y_Node) -> string {
	live, _ := node_live(node)
	switch live {
	case .Off:
		return "off"
	case .Polite:
		return "polite"
	case .Assertive:
		return "assertive"
	}
	return "off"
}

// Live politeness: explicit, else what the role implies.
node_live :: proc(node: A11y_Node) -> (ak.Live, bool) {
	#partial switch node.live {
	case .Off:
		return .Off, true
	case .Polite:
		return .Polite, true
	case .Assertive:
		return .Assertive, true
	}
	#partial switch node.role {
	case .Status, .Log:
		return .Polite, true
	case .Alert:
		return .Assertive, true
	case .Timer:
		return .Off, true
	}
	return .Off, false
}

node_orientation :: proc(node: A11y_Node) -> Orientation {
	if node.orientation != .None do return node.orientation

	#partial switch node.role {
	case .Slider, .Tab_List, .Separator, .Toolbar, .Menu_Bar:
		return .Horizontal
	case .Menu, .Listbox:
		return .Vertical
	}
	return .None
}

// Screen readers on X11 place the window's nodes from its bounds; Wayland has none to give.
@(private = "file")
window_bounds :: proc(adapter: ^Adapter) {
	x, y, w, h, top, left, bottom, right: i32
	_ = sdl.GetWindowPosition(adapter.win.window, &x, &y)
	_ = sdl.GetWindowSize(adapter.win.window, &w, &h)
	_ = sdl.GetWindowBordersSize(adapter.win.window, &top, &left, &bottom, &right)
	inner := ak.Rect{f64(x), f64(y), f64(x + w), f64(y + h)}
	outer := ak.Rect{f64(x - left), f64(y - top), f64(x + w + right), f64(y + h + bottom)}
	ak.unix_adapter_set_root_window_bounds(adapter.unix, outer, inner)
}

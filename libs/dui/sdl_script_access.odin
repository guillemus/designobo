#+build !js
#+private
package dui

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"

@(private = "file")
Announced :: struct {
	text:  string,
	frame: int,
}

@(private = "file")
Shape :: struct {
	phase:  int,
	id:     Id,
	rect:   Rect,
	toggle: Id,
	before: []u8,
	w, h:   int,
}

@(private = "file")
Access :: struct {
	ids:         map[string]Id,
	trees:       map[string]string,
	announced:   [dynamic]Announced,
	focus_log:   [dynamic]string,
	focus_id:    Id,
	focus_entry: string,
	shape:       Shape,
	deferred:    int,
}

@(private = "file")
access: Access

// Platform notifications arrive through the run loop a little after the frame that posts them.
AX_SETTLE :: 0.1
// Notifications reach the observer through the run loop, late on a busy machine, so a count short
// of the one wanted is read again until AX_WAIT has passed.
AX_WAIT :: 2

@(private = "file")
ax_wait: struct {
	step:  int,
	until: f64,
}

@(private = "file")
wait_ax :: proc(host: ^Sdl_Host) -> bool {
	if ax_wait.step != host.script.at {
		ax_wait = {host.script.at, real_now(host) + AX_WAIT}
	}
	if real_now(host) >= ax_wait.until do return false

	host.script.at -= 1
	script_settle(host, AX_SETTLE)
	wake_frame(host)
	return true
}

@(private = "file")
ax_count_short :: proc(arg: string) -> bool {
	spec, want_text, ok := split2(arg)
	want, is_number := strconv.parse_int(want_text)
	if !ok || !is_number do return false

	name, _, detail := strings.partition(spec, "/")
	return ax_peek(name, detail) < want
}

// Makes the current step run again after a fresh frame and the given delay; true while waiting.
@(private = "file")
defer_step :: proc(host: ^Sdl_Host, seconds: f64) -> bool {
	step_idx := host.script.at
	if access.deferred == step_idx {
		access.deferred = 0
		return false
	}
	access.deferred = step_idx
	host.script.at -= 1
	script_settle(host, seconds)
	wake_frame(host)
	return true
}

a11y_described: int

// Called after every frame_end, so announcements and focus changes from reruns are not missed.
script_access_frame :: proc(host: ^Sdl_Host) {
	if !host.script.active do return

	for message in host.out.announce {
		announced := Announced{strings.clone(message.text), host.frames}
		append(&access.announced, announced)
	}

	focused_id: Id
	entry := ""
	if host.ui.window_focused {
		for node in host.out.a11y {
			if .Focused in node.states {
				focused_id = node.id
				entry = fmt.tprintf("%s %q", role_name(node), node.label)
				break
			}
		}
	}
	if focused_id == access.focus_id && entry == access.focus_entry do return

	if access.focus_id != 0 {
		append(&access.focus_log, fmt.aprintf("lost %s", access.focus_entry))
	}
	if focused_id != 0 {
		append(&access.focus_log, fmt.aprintf("gained %s", entry))
	}
	delete(access.focus_entry)
	access.focus_id = focused_id
	access.focus_entry = strings.clone(entry)
}

// The attributes ax_query reads from the native element, as dui's tree lacks them.
AX_QUERIES :: []string {
	"Actions",
	"LineForIndex",
	"RangeForLine",
	"StringForRange",
	"BoundsForRange",
	"ComposedRange",
}

@(private)
script_access :: proc(host: ^Sdl_Host, command, arg: string) -> bool {
	step := fmt.tprintf("%s:%s", command, arg)
	switch command {
	case "expect-state", "expect-not-state":
		check_state(host, step, arg, command == "expect-state")
	case "expect-attr", "expect-attr-cmp":
		check_attr(host, step, arg)
	case "expect-ax-attr":
		check_ax_attr(host, step, arg)
	case "expect-num":
		check_num(host, step, arg)
	case "expect-ax":
		check_ax_rule(host, step, arg)
	case "audit", "expect-audit":
		violations := audit(host, arg)
		if violations < 0 {
			report(host, false, step, "unknown audit rule")
		} else if command == "audit" {
			report(host, violations == 0, step, fmt.tprintf("%d violations", violations))
		} else {
			report(host, violations > 0, step, "no violations")
		}
	case "at":
		if arg != "on" {
			report(host, false, step, "only at:on is supported")
			return true
		}
		if err := ax_attach(host); err != "" {
			report(host, false, step, err)
		}
	case "ax-watch":
		if err := ax_watch(host, arg); err != "" {
			report(host, false, step, err)
		}
	case "expect-ax-count":
		if defer_step(host, AX_SETTLE) do return true
		if ax_count_short(arg) && wait_ax(host) do return true

		ax_wait = {}
		check_ax_count(host, step, arg)
	case "expect-ax-notified":
		if defer_step(host, AX_SETTLE) do return true

		check_ax_notified(host, step, arg)
	case "id-mark", "expect-id":
		label, name, ok := split2(arg)
		node, found := find_node(host, label)
		if !ok || !found {
			report(host, false, step, failure_text(ok))
			return true
		}
		if command == "id-mark" {
			access.ids[strings.clone(name)] = node.id
			return true
		}
		saved, has := access.ids[name]
		report(
			host,
			has && saved == node.id,
			step,
			fmt.tprintf("id %x, saved %x", u64(node.id), u64(saved)),
		)
	case "tree-mark":
		access.trees[strings.clone(arg)] = tree_text(host.out.a11y, context.allocator)
	case "expect-tree":
		if defer_step(host, 0) do return true

		saved, has := access.trees[arg]
		if !has {
			report(host, false, step, "no tree saved under that name")
			return true
		}
		current_tree := tree_text(host.out.a11y)
		report(host, current_tree == saved, step, first_change(saved, current_tree))
	case "expect-set":
		check_set(host, step, arg)
	case "expect-shortcut":
		label, want, ok := split2(arg)
		node, found := find_node(host, label)
		got := "not found"
		if found do got = node.shortcut
		report(host, ok && found && node.shortcut == want, step, got)
	case "expect-desc":
		label, want, _ := split2(arg)
		node, found := find_node(host, label)
		matches := node.description == ""
		if want != "" {
			matches = glob_match(want, node.description)
		}
		got := "not found"
		if found {
			got = fmt.tprintf("%q", node.description)
		}
		report(host, found && matches, step, got)
	case "expect-count":
		role, want, ok := split2(arg)
		count := 0
		for node in host.out.a11y {
			if role_name(node) == role || role_name(node.role) == role {
				count += 1
			}
		}
		count_text := fmt.tprint(count)
		report(host, ok && count_text == want, step, count_text)
	case "expect-announced":
		found := false
		for entry in access.announced {
			found ||= strings.contains(entry.text, arg)
		}
		report(host, found, step, announced_list())
	case "expect-announced-count":
		text, want, ok := split2(arg)
		count := 0
		for entry in access.announced {
			if strings.contains(entry.text, text) {
				count += 1
			}
		}
		count_text := fmt.tprint(count)
		report(host, ok && count_text == want, step, count_text)
	case "expect-announce":
		this_frame := make([dynamic]string, context.temp_allocator)
		for entry in access.announced {
			if entry.frame == host.frames {
				append(&this_frame, entry.text)
			}
		}
		got := strings.join(this_frame[:], ", ", context.temp_allocator)
		ok := strings.contains(got, arg)
		if arg == "none" {
			ok = len(this_frame) == 0
		}
		report(host, ok, step, got)
	case "expect-described":
		described_text := fmt.tprint(a11y_described)
		report(host, described_text == arg, step, described_text)
	case "expect-focus-log":
		got := strings.join(access.focus_log[:], ", ", context.temp_allocator)
		report(host, strings.contains(got, arg), step, got)
	case "expect-state-shape":
		check_state_shape(host, step, arg)
	case:
		return false
	}
	return true
}

@(private = "file")
split2 :: proc(arg: string) -> (string, string, bool) {
	bar_idx := strings.last_index_byte(arg, '|')
	if bar_idx < 0 do return arg, "", false

	return arg[:bar_idx], arg[bar_idx + 1:], true
}

@(private = "file")
failure_text :: proc(parsed: bool) -> string {
	if parsed do return "not found"

	return "bad step"
}

@(private = "file")
find_node :: proc(host: ^Sdl_Host, spec: string) -> (A11y_Node, bool) {
	return find_label(host.out.a11y, strings.trim_prefix(spec, "@"))
}

@(private = "file")
ui_index :: proc(ui: ^UI, id: Id) -> i32 {
	if id == 0 do return -1

	for node, node_idx in ui.nodes {
		if node.id == id do return i32(node_idx)
	}
	return -1
}

@(private = "file")
check_state :: proc(host: ^Sdl_Host, step, arg: string, want: bool) {
	label, word, ok := split2(arg)
	node, found := find_node(host, label)
	if !found {
		node, found = find_behind_modal(host, strings.trim_prefix(label, "@"))
	}
	if !ok || !found {
		report(host, false, step, failure_text(ok))
		return
	}

	on, known := state_word(host, node, word)
	if !known {
		report(host, false, step, fmt.tprintf("dui has no %s state", word))
		return
	}

	got := word
	if !on {
		got = fmt.tprintf("not %s", word)
	}
	report(host, on == want, step, got)
}

@(private = "file")
state_word :: proc(host: ^Sdl_Host, node: A11y_Node, word: string) -> (on: bool, known: bool) {
	ui := &host.ui
	for state in A11y_State {
		if state_name(state) == word do return state in node.states, true
	}

	node_idx := ui_index(ui, node.id)
	switch word {
	case "dropping":
		return ui.drag_over && ui.shell.drop.hover == node.id, true
	case "current":
		return node.current != .None, true
	case "vertical":
		return node.orientation == .Vertical, true
	case "hovered":
		disabled := node_idx >= 0 && .Disabled in ui.nodes[node_idx].flags
		return hover_shown(ui, node.id) && !disabled, true
	case "held":
		if press_shown(ui, node.id) do return true, true

		holder := ui.key_press
		if holder == 0 && press_shown(ui, ui.active) {
			holder = ui.active
		}
		if holder == 0 || node_idx < 0 || .Clickable in ui.nodes[node_idx].flags {
			return false, true
		}

		holder_idx := ui_index(ui, holder)
		return holder_idx >= 0 && node_inside(ui, holder_idx, node_idx), true
	case "armed":
		if ui.active == 0 || node_idx < 0 || !is_held(ui, ui.active) {
			return false, true
		}

		active_idx := ui_index(ui, ui.active)
		return active_idx >= 0 && node_inside(ui, active_idx, node_idx), true
	case "focus-visible":
		draws_own := node_idx >= 0 && .Text_Input in ui.nodes[node_idx].flags
		return ui.focus == node.id && ui.window_focused && (ui.focus_visible || draws_own), true
	case "dimmed":
		alpha: f32 = 1
		for at := node_idx; at >= 0; at = ui.nodes[at].parent {
			n := &ui.nodes[at]
			parent_disabled := n.parent >= 0 && .Disabled in ui.nodes[n.parent].flags
			if .Disabled in n.flags && .Has_Disabled_Look not_in n.bits && !parent_disabled {
				alpha *= 0.5
			}
			if .Has_Opacity in n.bits {
				opacity := ui.node_extras[n.extra_idx].opacity
				if opacity > 0 && opacity < 1 {
					alpha *= opacity
				}
			}
		}
		return node_idx >= 0 && alpha < 0.99, true
	case "underlined":
		if node_idx < 0 do return false, true

		for at in node_idx ..= ui.nodes[node_idx].end {
			sub := &ui.nodes[at]
			if ex := node_extra(ui, sub); ex != nil && ex.draw == underline_draw do return true, true

			if nt := node_text(ui, sub); nt != nil {
				for span in nt.spans {
					if span.underline.a > 0 do return true, true
				}
			}
		}
		return false, true
	}
	return false, false
}

@(private = "file")
bool_text :: proc(on: bool) -> string {
	if on do return "true"

	return "false"
}

@(private = "file")
number_text :: proc(value: f64) -> string {
	if value == math.floor(value) && abs(value) < 1e15 {
		return fmt.tprintf("%d", i64(value))
	}
	return fmt.tprintf("%g", value)
}

@(private = "file")
RANGE_ROLES :: bit_set[Role]{.Slider, .Progress_Bar, .Meter}

@(private = "file")
node_index :: proc(nodes: []A11y_Node, id: Id) -> int {
	for node, node_idx in nodes {
		if node.id == id do return node_idx
	}
	return -1
}

// Audit flags of a table, grid or header: no-headers when a table has no header cells, unnamed-header
// when a header has no name.
@(private = "file")
table_flags :: proc(nodes: []A11y_Node, node_idx: int) -> string {
	node := nodes[node_idx]
	flags := make([dynamic]string, context.temp_allocator)
	#partial switch node.role {
	case .Table, .Grid, .Tree_Grid:
		headers := 0
		for other in nodes[node_idx + 1:] {
			if other.role != .Column_Header && other.role != .Row_Header do continue

			if nearest(nodes, other, {.Table, .Grid, .Tree_Grid}) == node_idx {
				headers += 1
			}
		}
		if headers == 0 do append(&flags, "no-headers")
	case .Column_Header, .Row_Header:
		if strings.trim_space(node.label) == "" {
			append(&flags, "unnamed-header")
		}
	}
	return strings.join(flags[:], " ", context.temp_allocator)
}

@(private = "file")
nearest :: proc(nodes: []A11y_Node, node: A11y_Node, roles: bit_set[Role]) -> int {
	for at := node.parent; at >= 0; at = nodes[at].parent {
		if nodes[at].role in roles do return int(at)
	}
	return -1
}

@(private = "file")
utf16_count :: proc(text: string) -> int {
	count := 0
	for r in text {
		if r >= 0x10000 {
			count += 2
		} else {
			count += 1
		}
	}
	return count
}

// Run(i).weight, .size, .italic, .color or .text of a rich text node.
@(private = "file")
run_attr :: proc(node: A11y_Node, key: string) -> (string, bool) {
	close_idx := strings.index_byte(key, ')')
	if close_idx < 0 do return "", false

	run_idx, ok := strconv.parse_int(key[4:close_idx])
	if !ok || run_idx < 0 || run_idx >= len(node.runs) {
		return "", false
	}

	run := node.runs[run_idx]
	switch key[close_idx + 1:] {
	case ".weight":
		if run.style.weight == .Inherit do return "regular", true

		weight_name := fmt.tprint(run.style.weight)
		return strings.to_lower(weight_name, context.temp_allocator), true
	case ".size":
		return number_text(f64(run.style.size)), true
	case ".italic":
		return bool_text(run.style.italic), true
	case ".color":
		color := run.style.color
		return fmt.tprintf("#%02x%02x%02x", color.r, color.g, color.b), true
	case ".text":
		if int(run.end) > len(node.label) do return "", false

		return node.label[run.start:run.end], true
	}
	return "", false
}

// Attributes dui exposes in its own tree, by ARIA-like names; absent ones return false.
@(private = "file")
tree_attr :: proc(host: ^Sdl_Host, node: A11y_Node, name: string) -> (string, bool) {
	nodes := host.out.a11y
	node_idx := node_index(nodes, node.id)
	key := strings.to_lower(strings.trim_prefix(name, "aria-"), context.temp_allocator)
	if strings.has_prefix(key, "run(") do return run_attr(node, key)

	is_text_entry := node.role == .Text_Field || node.role == .Password_Field
	switch key {
	case "role":
		return role_name(node), true
	case "name", "label":
		return node.label, true
	// What dui asks of the OS text input for the field: password fields get no autocorrect or
	// predictions.
	case "autocorrect", "predictions":
		if !is_text_entry do return "", false
		if node.role == .Password_Field do return "off", true

		return "on", true
	case "value", "valuenow":
		if node.role in RANGE_ROLES ||
		   node.role == .Scroll_Area ||
		   (node.role == .Separator && node.value == "") {
			return number_text(node.num), true
		}
		return node.value, true
	case "valuemin":
		return number_text(node.min), ranged_role(node.role)
	case "valuemax":
		return number_text(node.max), ranged_role(node.role)
	case "orientation":
		orientation := node_orientation(node)
		orientation_text := "horizontal"
		if orientation == .Vertical {
			orientation_text = "vertical"
		}
		return orientation_text, orientation != .None
	case "placeholder":
		return node.placeholder, true
	case "shortcut", "keyshortcuts":
		return node.shortcut, true
	case "expanded":
		return bool_text(.Expanded in node.states), true
	case "expandable":
		return bool_text(node.states & {.Expanded, .Collapsed, .Has_Popup} != {}), true
	case "checked":
		if .Mixed in node.states do return "mixed", true

		return bool_text(.Checked in node.states), true
	case "selected":
		return bool_text(.Selected in node.states), true
	case "multiselectable":
		return bool_text(.Multiselectable in node.states), true
	case "disabled":
		return bool_text(.Disabled in node.states), true
	case "readonly":
		return bool_text(.Read_Only in node.states), true
	case "multiline":
		return bool_text(.Multiline in node.states), true
	case "modal":
		return bool_text(.Modal in node.states), true
	case "invalid":
		return bool_text(.Invalid in node.states), true
	case "haspopup":
		return bool_text(.Has_Popup in node.states), true
	case "focused":
		return bool_text(.Focused in node.states), true
	case "parent":
		if node.parent < 0 do return "none", true

		return role_name(nodes[node.parent]), true
	case "count":
		count := 0
		for other in nodes {
			if other.parent == i32(node_idx) {
				count += 1
			}
		}
		return fmt.tprint(count), true
	case "posinset":
		return fmt.tprint(node.pos), node.pos > 0
	case "setsize":
		return fmt.tprint(node.size), node.pos > 0
	case "level":
		return fmt.tprint(node.place.level), node.place.level > 0
	case "rowindex":
		return fmt.tprint(node.place.row), node.place.row > 0
	case "colindex", "columnindex":
		return fmt.tprint(node.place.col), node.place.col > 0
	case "rowspan":
		return fmt.tprint(max(node.place.row_span, 1)), node.place.row > 0
	case "colspan", "columnspan":
		return fmt.tprint(max(node.place.col_span, 1)), node.place.col > 0
	case "rowcount":
		return fmt.tprint(node.place.rows), node.place.rows > 0
	case "colcount", "columncount":
		return fmt.tprint(node.place.cols), node.place.cols > 0
	case "sort", "sortdirection":
		if node.role != .Column_Header && node.role != .Row_Header do return "", false

		switch node.place.sort {
		case .Ascending:
			return "ascending", true
		case .Descending:
			return "descending", true
		case .None:
		}
		return "none", true
	case "columnheader":
		if node.place.header == 0 do return "none", true

		header_idx := node_index(nodes, node.place.header)
		if header_idx < 0 do return "missing", true

		return nodes[header_idx].label, true
	case "flags":
		return table_flags(nodes, node_idx), true
	case "description", "describedby":
		return node.description, true
	case "busy":
		return bool_text(.Busy in node.states), true
	case "pressed":
		return bool_text(.Pressed in node.states), true
	case "required":
		return bool_text(.Required in node.states), true
	case "live":
		return live_name(node), true
	case "offscreen":
		window := host.ui.size
		rect := node.rect
		off :=
			rect.w <= 0 ||
			rect.h <= 0 ||
			rect.x + rect.w <= 0 ||
			rect.y + rect.h <= 0 ||
			rect.x >= window.x ||
			rect.y >= window.y
		return bool_text(off), true
	case "markedrange":
		if node.marked == "" do return "none", true

		start := min(int(node.sel_start), len(node.value))
		return fmt.tprintf("%d,%d", utf16_count(node.value[:start]), utf16_count(node.marked)),
			true
	case "runs":
		return fmt.tprint(len(node.runs)), true
	case "activedescendant":
		if node.active == 0 do return "none", true

		active_idx := node_index(nodes, node.active)
		if active_idx < 0 do return "missing", true

		return nodes[active_idx].label, true
	}
	return "", false
}

@(private = "file")
Compare :: enum {
	Eq,
	Ne,
	Has,
	Lacks,
	Gt,
	Lt,
}

@(private = "file")
parse_compare :: proc(spec: string) -> (name: string, op: Compare, want: string, ok: bool) {
	depth := 0
	for i := 0; i < len(spec); i += 1 {
		switch spec[i] {
		case '(':
			depth += 1
		case ')':
			depth -= 1
		}
		if depth > 0 do continue

		rest := spec[i:]
		switch {
		case strings.has_prefix(rest, "!="):
			return spec[:i], .Ne, spec[i + 2:], true
		case strings.has_prefix(rest, "!~"):
			return spec[:i], .Lacks, spec[i + 2:], true
		case rest[0] == '=':
			return spec[:i], .Eq, spec[i + 1:], true
		case rest[0] == '~':
			return spec[:i], .Has, spec[i + 1:], true
		case rest[0] == '>':
			return spec[:i], .Gt, spec[i + 1:], true
		case rest[0] == '<':
			return spec[:i], .Lt, spec[i + 1:], true
		}
	}
	return name, op, want, ok
}

@(private = "file")
compare :: proc(got: string, op: Compare, want: string) -> bool {
	switch op {
	case .Eq:
		return got == want
	case .Ne:
		return got != want
	case .Has, .Lacks:
		got_lower := strings.to_lower(got, context.temp_allocator)
		want_lower := strings.to_lower(want, context.temp_allocator)
		has := strings.contains(got_lower, want_lower)
		return has == (op == .Has)
	case .Gt, .Lt:
		got_num, got_ok := strconv.parse_f64(got)
		want_num, want_ok := strconv.parse_f64(want)
		if !got_ok || !want_ok do return false

		if op == .Gt do return got_num > want_num

		return got_num < want_num
	}
	return false
}

@(private = "file")
check_attr :: proc(host: ^Sdl_Host, step, arg: string) {
	bar_idx := strings.index_byte(arg, '|')
	if bar_idx < 0 {
		report(host, false, step, "bad step")
		return
	}
	node, found := find_node(host, arg[:bar_idx])
	if !found {
		report(host, false, step, "not found")
		return
	}
	name, op, want, ok := parse_compare(arg[bar_idx + 1:])
	if !ok {
		report(host, false, step, "bad comparison")
		return
	}

	got, has := tree_attr(host, node, name)
	if !has {
		native, native_ok, err := ax_query(host, node, name)
		if err != "" {
			report(host, false, step, err)
			return
		}
		if !native_ok {
			report(host, false, step, fmt.tprintf("dui exposes no %s", name))
			return
		}
		got = native
	}
	report(host, compare(got, op, want), step, got)
}

@(private = "file")
check_ax_attr :: proc(host: ^Sdl_Host, step, arg: string) {
	bar_idx := strings.index_byte(arg, '|')
	eq_idx := strings.index_byte(arg, '=')
	if bar_idx < 0 || eq_idx < bar_idx {
		report(host, false, step, "bad step")
		return
	}
	target := arg[:bar_idx]
	name := arg[bar_idx + 1:eq_idx]
	want := arg[eq_idx + 1:]

	values, err := ax_values(host, target, name)
	if err != "" {
		report(host, false, step, err)
		return
	}

	joined := strings.join(values, ", ", context.temp_allocator)
	ok := glob_match(want, joined)
	for value in values {
		ok ||= glob_match(want, value)
	}
	if len(values) == 0 {
		ok = want == "none" || want == ""
	}

	got := joined
	if len(values) == 0 do got = "none"
	report(host, ok, step, got)
}

glob_match :: proc(pattern, text: string) -> bool {
	star := strings.index_byte(pattern, '*')
	if star < 0 do return pattern == text
	if !strings.has_prefix(text, pattern[:star]) do return false

	rest := pattern[star + 1:]
	for start := star; start <= len(text); start += 1 {
		if glob_match(rest, text[start:]) do return true
	}
	return false
}

@(private = "file")
check_num :: proc(host: ^Sdl_Host, step, arg: string) {
	label, spec, ok := split2(arg)
	node, found := find_node(host, label)
	parts := strings.split(spec, ",", context.temp_allocator)
	if !ok || !found || len(parts) != 3 {
		failure := "not found"
		if found do failure = "bad step"
		report(host, false, step, failure)
		return
	}

	has_bounds := node.role not_in bit_set[Role]{.Progress_Bar, .Meter} || node.max > node.min
	has_range := ranged_role(node.role) && has_bounds
	no_value := node.role == .Progress_Bar && node.indeterminate

	num_text := "none"
	if !no_value {
		num_text = number_text(node.num)
	}
	got := fmt.tprintf("%s,%s,%s", number_text(node.min), number_text(node.max), num_text)
	if !has_range {
		got = "none,none,none"
	}

	values := [3]f64{node.min, node.max, node.num}
	pass := true
	for part, part_idx in parts {
		want := strings.trim_space(part)
		value := values[part_idx]
		switch {
		case want == "*":
		case want == "none":
			pass &&= !has_range || (part_idx == 2 && no_value)
		case !has_range || (part_idx == 2 && no_value):
			pass = false
		case strings.contains(want, ".."):
			ends := strings.split(want, "..", context.temp_allocator)
			lo, _ := strconv.parse_f64(ends[0])
			hi, _ := strconv.parse_f64(ends[1])
			pass &&= value >= lo && value <= hi
		case want[0] == '>':
			bound, _ := strconv.parse_f64(want[1:])
			pass &&= value > bound
		case want[0] == '<':
			bound, _ := strconv.parse_f64(want[1:])
			pass &&= value < bound
		case:
			exact, _ := strconv.parse_f64(want)
			pass &&= abs(value - exact) < 1e-6
		}
	}
	report(host, pass, step, got)
}

@(private = "file")
check_set :: proc(host: ^Sdl_Host, step, arg: string) {
	label, want, ok := split2(arg)
	node, found := find_node(host, label)
	if !ok || !found {
		report(host, false, step, failure_text(ok))
		return
	}
	if node.role not_in SET_ROLES && node.pos == 0 {
		report(host, false, step, fmt.tprintf("%s is not a set item", role_name(node)))
		return
	}

	got := fmt.tprintf("%d/%d", node.pos, node.size)
	report(host, got == want, step, got)
}

// Focus is left out: AccessKit carries it on the tree, not as a node state.
@(private = "file")
tree_text :: proc(nodes: []A11y_Node, allocator := context.temp_allocator) -> string {
	builder := strings.builder_make(allocator)
	for node in nodes {
		fmt.sbprintf(
			&builder,
			"%x %d %s %q %q",
			u64(node.id),
			node.parent,
			role_name(node),
			node.label,
			node.value,
		)
		for state in A11y_State {
			if state in node.states && state != .Focused {
				fmt.sbprintf(&builder, " %s", state_name(state))
			}
		}
		strings.write_byte(&builder, '\n')
	}
	return strings.to_string(builder)
}

@(private = "file")
first_change :: proc(saved, now: string) -> string {
	saved_lines := strings.split_lines(saved, context.temp_allocator)
	now_lines := strings.split_lines(now, context.temp_allocator)
	for line, line_idx in saved_lines {
		if line_idx >= len(now_lines) {
			return fmt.tprintf("node %d removed: %s", line_idx, line)
		}

		now_line := now_lines[line_idx]
		if now_line != line {
			return fmt.tprintf("node %d was %s, now %s", line_idx, line, now_line)
		}
	}
	if len(now_lines) > len(saved_lines) {
		added_idx := len(saved_lines)
		return fmt.tprintf("node %d added: %s", added_idx, now_lines[added_idx])
	}
	return "same"
}

@(private = "file")
announced_list :: proc() -> string {
	texts := make([dynamic]string, context.temp_allocator)
	for entry in access.announced {
		append(&texts, entry.text)
	}
	return strings.join(texts[:], ", ", context.temp_allocator)
}

@(private = "file")
check_ax_count :: proc(host: ^Sdl_Host, step, arg: string) {
	spec, want, ok := split2(arg)
	if !ok {
		report(host, false, step, "bad step")
		return
	}
	name := spec
	detail := ""
	slash_idx := strings.index_byte(spec, '/')
	if slash_idx >= 0 {
		name = spec[:slash_idx]
		detail = spec[slash_idx + 1:]
	}
	if want == "*" {
		ax_take(name, detail)
		return
	}
	if !ax_watching(name) {
		report(host, false, step, fmt.tprintf("no ax-watch:%s before this step", name))
		return
	}

	count := ax_take(name, detail)
	count_text := fmt.tprint(count)
	report(host, count_text == want, step, count_text)
}

@(private = "file")
check_ax_notified :: proc(host: ^Sdl_Host, step, arg: string) {
	name, label, ok := split2(arg)
	node, found := find_node(host, label)
	if !ok || !found {
		report(host, false, step, failure_text(ok))
		return
	}
	if !ax_watching(name) {
		report(host, false, step, fmt.tprintf("no ax-watch:%s before this step", name))
		return
	}

	targets := ax_targets(name)
	report(
		host,
		slice.contains(targets, node.id),
		step,
		fmt.tprintf("%d %s on other nodes", len(targets), name),
	)
}

@(private = "file")
LANDMARKS :: []string {
	"main",
	"banner",
	"contentinfo",
	"navigation",
	"complementary",
	"region",
	"search",
	"form",
}

@(private = "file")
is_landmark :: proc(node: A11y_Node) -> (string, bool) {
	name := role_name(node)
	if node.role == .Banner do return "banner", true

	return name, slice.contains(LANDMARKS, name)
}

@(private = "file")
needs_name :: proc(host: ^Sdl_Host, node: A11y_Node) -> bool {
	if interactive_role(node.role) || .Focusable in node.states do return true
	// ARIA and AppKit give scroll bars no name; one stays clickable while always shown.
	if node.role == .Scroll_Bar do return false

	node_idx := ui_index(&host.ui, node.id)
	return node_idx >= 0 && .Clickable in host.ui.nodes[node_idx].flags
}

@(private = "file")
looks_like_id :: proc(name: string) -> bool {
	if len(name) < 3 || strings.contains_any(name, " \t") do return false

	separated := strings.contains_any(name, "_")
	camel := false
	for i in 1 ..< len(name) {
		char := name[i]
		if char >= 0x80 do return false

		previous := name[i - 1]
		if char >= 'A' && char <= 'Z' && previous >= 'a' && previous <= 'z' {
			camel = true
		}
	}
	return separated || camel
}

@(private = "file")
flag :: proc(node: A11y_Node, why: string) {
	rect := node.rect
	out_printfln(
		"  %x %s %q @%.0f,%.0f %.0fx%.0f: %s",
		u64(node.id),
		role_name(node),
		node.label,
		rect.x,
		rect.y,
		rect.w,
		rect.h,
		why,
	)
}

// Returns the number of violations of the rule, or -1 for an unknown rule.
@(private = "file")
audit :: proc(host: ^Sdl_Host, rule: string) -> int {
	nodes := host.out.a11y
	count := 0
	switch rule {
	case "unnamed":
		for node in nodes {
			if needs_name(host, node) && strings.trim_space(node.label) == "" {
				flag(node, "no name")
				count += 1
			}
		}
	case "id-names":
		for node in nodes {
			if node.role != .Static_Text && looks_like_id(node.label) {
				flag(node, "name looks like an identifier")
				count += 1
			}
		}
	case "name-repeat":
		for node in nodes {
			if node.label != "" && node.value == node.label && node.role != .Static_Text {
				flag(node, "value repeats the name")
				count += 1
			}
		}
	case "roles":
		for node in nodes {
			if node.role == .None || role_name(node.role) == "?" {
				flag(node, "role outside the platform set")
				count += 1
			}
		}
	case "headings":
		previous := 0
		for node in nodes {
			if node.role != .Heading do continue

			level := int(node.place.level)
			if level < 1 || level > 6 {
				flag(node, "heading has no level 1-6")
				count += 1
				continue
			}
			if level > previous + 1 {
				flag(node, fmt.tprintf("heading level %d skips from %d", level, previous))
				count += 1
			}
			previous = level
		}
	case "dangling":
		for node in nodes {
			if node.active != 0 && node_index(nodes, node.active) < 0 {
				flag(node, "active descendant is not in the tree")
				count += 1
			}
		}
	case "landmarks":
		for node, node_idx in nodes {
			kind, is := is_landmark(node)
			if !is do continue

			for other in nodes[node_idx + 1:] {
				other_kind, other_is := is_landmark(other)
				if !other_is || other_kind != kind do continue

				if kind == "main" || kind == "banner" || kind == "contentinfo" {
					flag(other, fmt.tprintf("second %s landmark", kind))
					count += 1
				} else if other.label == node.label {
					flag(other, fmt.tprintf("%s landmark repeats the name %q", kind, node.label))
					count += 1
				}
			}
		}
	case:
		return -1
	}
	return count
}

@(private = "file")
press_action :: proc(node: A11y_Node) -> bool {
	return (clickable(node.role) || node.clickable) && .Disabled not_in node.states
}

@(private = "file")
visible :: proc(node: A11y_Node) -> bool {
	return node.rect.w > 0 && node.rect.h > 0
}

@(private = "file")
has_ancestor :: proc(nodes: []A11y_Node, node: A11y_Node, roles: bit_set[Role]) -> bool {
	for at := node.parent; at >= 0; at = nodes[at].parent {
		if nodes[at].role in roles do return true
	}
	return false
}

@(private = "file")
tab_reachable :: proc(ui: ^UI, id: Id) -> bool {
	candidates := tab_candidates(ui)
	for entry in ui.focus_order {
		if entry.id != id do continue

		// Page scroll keys reach the main scroll area without focus.
		if id == ui.main_scroll do return true

		for candidate in candidates {
			if candidate.id == id || candidate.group == id do return true
			if entry.group != 0 && candidate.group == entry.group do return true
		}
	}
	return false
}

@(private = "file")
LEGAL :: [Role]A11y_States {
	.None            = {},
	.Group           = {.Expanded, .Collapsed, .Disabled, .Selected, .Busy},
	.Button          = {
		.Expanded,
		.Collapsed,
		.Disabled,
		.Has_Popup,
		.Has_Menu,
		.Checked,
		.Mixed,
		.Pressed,
		.Busy,
	},
	.Link            = {.Disabled, .Has_Menu},
	.Checkbox        = {.Checked, .Mixed, .Disabled, .Read_Only, .Invalid, .Required},
	.Switch          = {.Checked, .Disabled, .Read_Only},
	.Radio           = {.Checked, .Disabled, .Read_Only},
	.Radio_Group     = {.Disabled, .Invalid, .Read_Only},
	.Slider          = {.Disabled, .Read_Only},
	.Text_Field      = {
		.Disabled,
		.Read_Only,
		.Invalid,
		.Required,
		.Has_Popup,
		.Expanded,
		.Collapsed,
	},
	.Text_Area       = {.Disabled, .Read_Only, .Invalid, .Required, .Multiline},
	.Password_Field  = {.Disabled, .Read_Only, .Invalid, .Required},
	.Static_Text     = {.Selected, .Disabled},
	.Heading         = {},
	.Tab_List        = {.Disabled, .Multiselectable},
	.Tab             = {.Selected, .Checked, .Disabled, .Has_Popup, .Has_Menu},
	.Tab_Panel       = {},
	.Menu            = {.Disabled},
	.Menu_Bar        = {.Disabled},
	.Menu_Item       = {.Checked, .Mixed, .Disabled, .Expanded, .Collapsed, .Has_Popup, .Selected},
	.Listbox         = {.Disabled, .Read_Only, .Invalid, .Multiline, .Multiselectable},
	.Option          = {.Selected, .Checked, .Disabled},
	.Combobox        = {
		.Expanded,
		.Collapsed,
		.Disabled,
		.Read_Only,
		.Invalid,
		.Required,
		.Has_Popup,
	},
	.Dialog          = {.Modal},
	.Tooltip         = {},
	.Scroll_Area     = {.Disabled},
	.Separator       = {.Disabled},
	.Toolbar         = {.Disabled},
	.Image           = {.Disabled},
	.Popover         = {.Modal},
	.Status          = {.Busy},
	.Banner          = {},
	.Tree            = {.Disabled, .Multiselectable},
	.Tree_Item       = {.Selected, .Expanded, .Collapsed, .Disabled},
	.Tree_Grid       = {.Disabled, .Multiselectable},
	.Table           = {.Disabled},
	.Navigation      = {},
	.Grid            = {.Disabled, .Read_Only, .Multiselectable},
	.Row             = {.Selected, .Expanded, .Collapsed, .Disabled},
	.Cell            = {.Selected},
	.Grid_Cell       = {.Selected, .Read_Only, .Disabled},
	.Column_Header   = {.Selected},
	.Row_Header      = {.Selected},
	.Spin_Button     = {.Disabled, .Read_Only, .Invalid},
	.Search_Field    = {.Disabled, .Read_Only, .Invalid, .Required},
	.Progress_Bar    = {.Busy},
	.Meter           = {},
	.Menu_Item_Radio = {.Checked, .Disabled},
	.Main            = {.Busy},
	.Region          = {.Busy},
	.Search          = {},
	.Form            = {},
	.Article         = {},
	.Log             = {.Busy},
	.Alert           = {},
	.Timer           = {},
	.Content_Info    = {},
	.Complementary   = {},
	.Deletion        = {},
	.Insertion       = {},
	.Web_View        = {.Busy},
	.Window          = {},
	.Scroll_Bar      = {.Disabled},
}

@(private = "file")
check_ax_rule :: proc(host: ^Sdl_Host, step, rule: string) {
	ui := &host.ui
	nodes := host.out.a11y
	window := ui.size
	count := 0
	defer report(host, count == 0, step, fmt.tprintf("%d nodes break it", count))

	switch rule {
	case "unique-ids", "tree":
		for node, node_idx in nodes {
			if node.id == 0 {
				flag(node, "no ID")
				count += 1
			}
			for other in nodes[node_idx + 1:] {
				if node.id != 0 && other.id == node.id {
					flag(other, "ID repeats an earlier node")
					count += 1
				}
			}
			if rule == "tree" && (node.parent < -1 || int(node.parent) >= node_idx) {
				flag(node, fmt.tprintf("parent %d does not come before it", node.parent))
				count += 1
			}
		}
	case "named":
		count = audit(host, "unnamed")
	case "relations":
		count = audit(host, "dangling")
	case "landmarks":
		count = audit(host, "landmarks")
	case "headings":
		count = audit(host, "headings")
	case "actionable":
		for node in nodes {
			node_idx := ui_index(ui, node.id)
			clickable :=
				node_idx >= 0 &&
				ui.nodes[node_idx].flags & {.Clickable, .Selectable} == {.Clickable}
			if !(interactive_role(node.role) || clickable) ||
			   .Disabled in node.states ||
			   !visible(node) {
				continue
			}

			if !press_action(node) &&
			   node.role not_in (bit_set[Role]{.Slider, .Spin_Button}) &&
			   len(node.actions) == 0 {
				flag(node, "actionable but advertises no press action")
				count += 1
			}
		}
	case "targets":
		for node in nodes {
			if !press_action(node) && node.role != .Slider do continue

			if !visible(node) || (node.rect.w >= 24 && node.rect.h >= 24) do continue

			// A scroll bar's arrows are the system's size; the wheel, keys and track do the same.
			node_idx := ui_index(ui, node.id)
			if node_idx >= 0 {
				// Scrolled partly out of view, not small.
				whole := ui.nodes[node_idx]
				if whole.w >= 24 && whole.h >= 24 do continue

				parent_idx := ui.nodes[node_idx].parent
				if parent_idx >= 0 && scrollbar_part(ui.nodes[parent_idx].id, node.id) do continue
			}

			center := Vec2{node.rect.x + node.rect.w / 2, node.rect.y + node.rect.h / 2}
			area := Rect{center.x - 12, center.y - 12, 24, 24}
			for other in nodes {
				if other.id == node.id ||
				   !visible(other) ||
				   (!press_action(other) && other.role != .Slider) {
					continue
				}
				if has_ancestor(nodes, other, {node.role}) do continue

				if overlap := rect_intersect(area, other.rect); overlap.w > 0 && overlap.h > 0 {
					flag(node, fmt.tprintf("smaller than 24x24 and crowds %q", other.label))
					count += 1
					break
				}
			}
		}
	case "bounds":
		for node in nodes {
			rect := node.rect
			finite :=
				!math.is_nan(rect.x) &&
				!math.is_nan(rect.y) &&
				!math.is_inf(rect.w) &&
				!math.is_inf(rect.h)
			before_window := rect.x < -1 || rect.y < -1
			past_window := rect.x + rect.w > window.x + 1 || rect.y + rect.h > window.y + 1
			if !finite || rect.w < 0 || rect.h < 0 {
				flag(node, "bounds are not finite and non-negative")
				count += 1
			} else if visible(node) && (before_window || past_window) {
				flag(node, "outside the window")
				count += 1
			}
		}
	case "tab-reachable":
		for node in nodes {
			if .Focusable in node.states &&
			   .Disabled not_in node.states &&
			   !tab_reachable(ui, node.id) {
				flag(node, "focusable but not reachable by Tab")
				count += 1
			}
		}
		for entry in ui.focus_order {
			if entry.tab && node_index(nodes, entry.id) < 0 {
				out_printfln("  %x: in the Tab order but not in the tree", u64(entry.id))
				count += 1
			}
		}
	case "roles":
		for node in nodes {
			if node.role == .None {
				flag(node, "no role")
				count += 1
			}
			legal := LEGAL
			illegal := node.states - legal[node.role] - {.Focused, .Focusable, .Has_Menu}
			if illegal != {} {
				names := make([dynamic]string, context.temp_allocator)
				for state in illegal {
					append(&names, state_name(state))
				}
				illegal_names := strings.join(names[:], " ", context.temp_allocator)
				flag(node, fmt.tprintf("%s not legal for the role", illegal_names))
				count += 1
			}
		}
	case "required-context":
		for node, node_idx in nodes {
			#partial switch node.role {
			case .Option:
				if !has_ancestor(nodes, node, {.Listbox, .Combobox}) {
					flag(node, "option outside a listbox")
					count += 1
				}
			case .Tab:
				if !has_ancestor(nodes, node, {.Tab_List}) {
					flag(node, "tab outside a tablist")
					count += 1
				}
			case .Menu_Item:
				if !has_ancestor(nodes, node, {.Menu, .Menu_Bar}) {
					flag(node, "menuitem outside a menu")
					count += 1
				}
			case .Tab_List, .Radio_Group, .Menu, .Menu_Bar:
				want := Role.Menu_Item
				if node.role == .Tab_List {
					want = .Tab
				} else if node.role == .Radio_Group {
					want = .Radio
				}

				owned := false
				for other in nodes[node_idx + 1:] {
					if other.role == want && has_ancestor(nodes, other, {node.role}) {
						owned = true
						break
					}
				}
				if !owned {
					flag(node, fmt.tprintf("owns no %s", role_name(want)))
					count += 1
				}
			}
		}
	case "ranges":
		for node in nodes {
			if node.role != .Slider do continue

			if !(node.min <= node.num && node.num <= node.max) || node.min >= node.max {
				flag(node, fmt.tprintf("range %v..%v with value %v", node.min, node.max, node.num))
				count += 1
			}
		}
	case "sets":
		for node in nodes {
			if node.role not_in SET_ROLES do continue

			if node.pos < 1 || node.size < 1 || node.pos > node.size {
				flag(node, fmt.tprintf("position %d of %d", node.pos, node.size))
				count += 1
			}
		}
	case "set-consecutive":
		for node, node_idx in nodes {
			if node.role not_in SET_ROLES do continue

			want := 1
			for other in nodes[:node_idx] {
				if other.parent == node.parent && other.role == node.role {
					want += 1
				}
			}
			if int(node.pos) != want {
				flag(node, fmt.tprintf("position %d, sibling order %d", node.pos, want))
				count += 1
			}
		}
	case "one-focus":
		focused := 0
		for node in nodes {
			if .Focused not_in node.states do continue

			focused += 1
			node_idx := ui_index(ui, node.id)
			if .Disabled in node.states || (node_idx >= 0 && .Inert in ui.nodes[node_idx].flags) {
				flag(node, "focused while disabled or inert")
				count += 1
			}
			if focused > 1 {
				flag(node, "second focused node")
				count += 1
			}
		}
		if ui.focus != 0 && focused == 0 {
			out_printfln("  %x: focused but not in the tree", u64(ui.focus))
			count += 1
		}
	case "radio-tab":
		for node, node_idx in nodes {
			if node.role != .Radio_Group && node.role != .Tab_List do continue

			on := 0
			for other in nodes[node_idx + 1:] {
				if other.parent != i32(node_idx) do continue

				if other.role == .Radio && .Checked in other.states {
					on += 1
				}
				if other.role == .Tab && other.states & {.Selected, .Checked} != {} {
					on += 1
				}
			}
			if on > 1 || (node.role == .Tab_List && on != 1) {
				flag(node, fmt.tprintf("%d checked or selected items", on))
				count += 1
			}
		}
	case "dialogs":
		for node in nodes {
			if node.role != .Dialog do continue

			if strings.trim_space(node.label) == "" {
				flag(node, "dialog has no name")
				count += 1
			}
			dialog_idx := ui_index(ui, node.id)
			if .Modal not_in node.states || dialog_idx < 0 do continue

			for entry in tab_candidates(ui) {
				if !node_inside(ui, entry.node, dialog_idx) {
					out_printfln("  %x: reachable by Tab behind the modal dialog", u64(entry.id))
					count += 1
				}
			}
		}
	case "label-in-name":
		for node in nodes {
			if !labels_from_children(node.role) || node.role == .Grid_Cell do continue

			node_idx := ui_index(ui, node.id)
			if node_idx < 0 do continue

			builder := strings.builder_make(context.temp_allocator)
			collect_text(ui, node_idx, &builder)
			text := strings.to_string(builder)
			// A shown value, like a date, is not part of the name.
			if node.value != "" {
				text, _ = strings.replace_all(text, node.value, "", context.temp_allocator)
			}
			text = strings.trim_space(text)
			label := strings.to_lower(node.label, context.temp_allocator)
			if text != "" &&
			   !strings.contains(label, strings.to_lower(text, context.temp_allocator)) {
				flag(node, fmt.tprintf("name does not contain the visible text %q", text))
				count += 1
			}
		}
	case "disabled-tab":
		for node in nodes {
			if .Disabled not_in node.states do continue

			if .Focusable in node.states || tab_reachable(ui, node.id) {
				flag(node, "disabled but in the Tab order")
				count += 1
			} else if press_action(node) {
				flag(node, "disabled but advertises press")
				count += 1
			}
		}
	case "hidden-subtree":
		for hidden, hidden_idx in ui.nodes {
			if .Hidden_A11y not_in hidden.flags do continue

			for at in i32(hidden_idx) + 1 ..= hidden.end {
				inner_id := ui.nodes[at].id
				if node_index(nodes, inner_id) >= 0 && inner_id != 0 {
					out_printfln("  %x: emitted inside a node hidden from AT", u64(inner_id))
					count += 1
				}
			}
		}
	case "actions":
		for node in nodes {
			node_idx := ui_index(ui, node.id)
			if press_action(node) && node_idx >= 0 {
				flags := ui.nodes[node_idx].flags
				if flags & {.Clickable, .Focusable, .Text_Input} == {} {
					flag(node, "advertises press but nothing handles it")
					count += 1
				}
			}
			if .Disabled in node.states && (press_action(node) || .Focusable in node.states) {
				flag(node, "disabled but advertises actions")
				count += 1
			}
		}
	case:
		out_println("  unknown rule")
		count = -1
	}
}

@(private = "file")
gray_at :: proc(pixels: []u8, width: int, x, y: int) -> f32 {
	at := (y * width + x) * 4
	return 0.299 * f32(pixels[at]) + 0.587 * f32(pixels[at + 1]) + 0.114 * f32(pixels[at + 2])
}

// Edge map of the node area in grayscale, so a change of hue alone leaves it the same: bit 0 is
// an edge, the bits above the gray level halved.
@(private = "file")
capture_edges :: proc(host: ^Sdl_Host, rect: Rect) -> (edges: []u8, w, h: int, ok: bool) {
	if host.win.gpu.main.texture == 0 && host.out != nil {
		render(
			&host.win.gpu,
			host.out.commands,
			host.out.clear_color,
			has_gpu = host.out.has_gpu,
			direct = false,
			force_present = true,
		)
		defer gpu_end_frame(&host.win.gpu, false)
	}
	pixels, frame_w, frame_h, captured := gpu_capture(&host.win.gpu)
	if !captured do return edges, w, h, ok

	scale := f32(frame_w) / max(host.ui.size.x, 1)
	x0 := clamp(int(rect.x * scale), 1, int(frame_w) - 2)
	y0 := clamp(int(rect.y * scale), 1, int(frame_h) - 2)
	x1 := clamp(int((rect.x + rect.w) * scale), 1, int(frame_w) - 2)
	y1 := clamp(int((rect.y + rect.h) * scale), 1, int(frame_h) - 2)
	w = x1 - x0
	h = y1 - y0
	if w <= 0 || h <= 0 do return edges, w, h, ok

	edges = make([]u8, w * h)
	for y in 0 ..< h {
		for x in 0 ..< w {
			px := x0 + x
			py := y0 + y
			dx :=
				gray_at(pixels, int(frame_w), px + 1, py) -
				gray_at(pixels, int(frame_w), px - 1, py)
			dy :=
				gray_at(pixels, int(frame_w), px, py + 1) -
				gray_at(pixels, int(frame_w), px, py - 1)
			gray := u8(clamp(gray_at(pixels, int(frame_w), px, py), 0, 255)) >> 1
			edges[y * w + x] = gray << 1 | u8(abs(dx) + abs(dy) > 40)
		}
	}
	return edges, w, h, true
}

@(private = "file")
edge_difference :: proc(a, b: []u8, w, h: int) -> (unmatched, total: int) {
	near :: proc(edges: []u8, w, h, x, y: int) -> bool {
		for dy in -1 ..= 1 {
			for dx in -1 ..= 1 {
				nx := x + dx
				ny := y + dy
				if nx >= 0 && ny >= 0 && nx < w && ny < h && edges[ny * w + nx] & 1 == 1 {
					return true
				}
			}
		}
		return false
	}

	// Only where the state changed the pixels, so text and frames that stay the same, which are
	// many more edges on a 1x screen or with a wider font, don't dilute the change.
	for y in 0 ..< h {
		for x in 0 ..< w {
			at := y * w + x
			if abs(int(a[at] >> 1) - int(b[at] >> 1)) <= 4 do continue
			if a[at] & 1 == 1 {
				total += 1
				if !near(b, w, h, x, y) do unmatched += 1
			}
			if b[at] & 1 == 1 {
				total += 1
				if !near(a, w, h, x, y) do unmatched += 1
			}
		}
	}
	return unmatched, total
}

@(private = "file")
settle :: proc(host: ^Sdl_Host) {
	host.script.at -= 1
	host.script.idle = true
	host.script.idle_until = now(host) + IDLE_SECONDS
	wake_frame(host)
}

// Captures the node, flips its state with AT presses, captures it again and restores it.
@(private = "file")
check_state_shape :: proc(host: ^Sdl_Host, step, arg: string) {
	shape := &access.shape
	nodes := host.out.a11y
	switch shape.phase {
	case 0:
		node, found := find_node(host, arg)
		if !found {
			report(host, false, step, "not found")
			return
		}
		if node.states & {.Checked, .Selected, .Expanded} == {} {
			report(host, false, step, "node is not checked, selected or expanded")
			return
		}
		toggle := node.id
		if node.role == .Radio || node.role == .Tab || node.role == .Option {
			toggle = 0
			for other in nodes {
				is_sibling :=
					other.parent == node.parent && other.role == node.role && other.id != node.id
				if is_sibling && .Disabled not_in other.states {
					toggle = other.id
					break
				}
			}
			if toggle == 0 {
				report(host, false, step, "no other item in its group to compare with")
				return
			}
		}

		edges, w, h, ok := capture_edges(host, node.rect)
		if !ok {
			report(host, false, step, "could not read the window pixels")
			return
		}
		shape^ = {
			phase  = 1,
			id     = node.id,
			rect   = node.rect,
			toggle = toggle,
			before = edges,
			w      = w,
			h      = h,
		}
		input_a11y(&host.ui, toggle, .Press)
		settle(host)
	case 1:
		edges, w, h, ok := capture_edges(host, shape.rect)
		node_idx := node_index(nodes, shape.id)
		flipped := node_idx >= 0 && nodes[node_idx].states & {.Checked, .Selected, .Expanded} == {}
		if !ok || w != shape.w || h != shape.h || !flipped {
			failure := "an AT press did not change the state"
			if flipped do failure = "could not read the window pixels"
			report(host, false, step, failure)
			delete(shape.before)
			shape^ = {}
			return
		}
		unmatched, total := edge_difference(shape.before, edges, w, h)
		delete(shape.before)
		delete(edges)
		shape.phase = 2
		shape.w = unmatched
		shape.h = total
		input_a11y(&host.ui, shape.id, .Press)
		settle(host)
	case 2:
		unmatched := shape.w
		total := shape.h
		shape^ = {}

		ok := unmatched >= 8 && f32(unmatched) >= 0.05 * f32(max(total, 1))
		report(
			host,
			ok,
			step,
			fmt.tprintf(
				"%d of %d edge pixels where the state changed differ in grayscale",
				unmatched,
				total,
			),
		)
	}
}

access_reset :: proc() {
	access = {}
	a11y_described = 0
}

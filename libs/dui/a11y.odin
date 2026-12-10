package dui

import "core:fmt"
import "core:strings"

Role :: enum u8 {
	None,
	Group,
	Button,
	Link,
	Checkbox,
	Switch,
	Radio,
	Radio_Group,
	Slider,
	Text_Field,
	Text_Area,
	Password_Field,
	Static_Text,
	Heading,
	Tab_List,
	Tab,
	Tab_Panel,
	Menu,
	Menu_Bar,
	Menu_Item,
	Listbox,
	Option,
	Combobox,
	Dialog,
	Tooltip,
	Scroll_Area,
	Separator,
	Toolbar,
	Image,
	Popover,
	Status,
	Banner,
	Progress_Bar,
	Main,
	Navigation,
	Region,
	Search,
	Form,
	Article,
	Log,
	Alert,
	Timer,
	Content_Info,
	Complementary,
	Deletion,
	Insertion,
	Web_View,
	Window,
	Meter,
	Menu_Item_Radio,
	Tree,
	Tree_Item,
	Tree_Grid,
	Table,
	Grid,
	Row,
	Cell,
	Grid_Cell,
	Column_Header,
	Row_Header,
	Spin_Button,
	Search_Field,
	Scroll_Bar,
}

Sort_Dir :: enum u8 {
	None,
	Ascending,
	Descending,
}

// Place of a node in a tree, table or grid; counts and indices are 1-based, 0 means unset.
A11y_Place :: struct {
	level:     i32,
	pos:       i32,
	set_size:  i32,
	row:       i32,
	col:       i32,
	row_span:  i32,
	col_span:  i32,
	rows:      i32,
	cols:      i32,
	sort:      Sort_Dir,
	sortable:  bool,
	header:    Id,
	no_header: bool,
}

A11y_State :: enum u8 {
	Focused,
	Selected,
	Checked,
	Mixed,
	Expanded,
	Disabled,
	Has_Popup,
	Modal,
	Read_Only,
	Multiline,
	Focusable,
	Collapsed,
	Has_Menu,
	Invalid,
	Pressed,
	Busy,
	Required,
	Multiselectable,
}

A11y_States :: bit_set[A11y_State;u32]

Live :: enum u8 {
	Default,
	Off,
	Polite,
	Assertive,
}

Current :: enum u8 {
	None,
	Page,
	Step,
	Location,
	Date,
	Time,
	True,
}

Orientation :: enum u8 {
	None,
	Horizontal,
	Vertical,
}

Autocomplete :: enum u8 {
	None,
	List,
	Inline,
	Both,
}

A11y_Info :: struct {
	role:          Role,
	role_name:     string,
	label:         string,
	value:         string,
	placeholder:   string,
	states:        A11y_States,
	num:           f64,
	min:           f64,
	max:           f64,
	sel_start:     i32,
	sel_end:       i32,
	marked:        string,
	active:        Id,
	shortcut:      string,
	description:   string,
	value_text:    string,
	place:         A11y_Place,
	live:          Live,
	current:       Current,
	orientation:   Orientation,
	autocomplete:  Autocomplete,
	indeterminate: bool,
	search:        bool,
	step:          f64,
	labelled_by:   Id,
	described_by:  []Id,
	controls:      Id,
	error:         Id,
	owner:         Id,
	actions:       []string,
}

A11y_Node :: struct {
	using info: A11y_Info,
	id:         Id,
	parent:     i32,
	rect:       Rect,
	pos:        i32,
	size:       i32,
	clickable:  bool,
	lines:      []A11y_Line,
	runs:       []A11y_Run,
}

Selection_Change :: enum u8 {
	Unknown,
	Edit,
	Move,
	Extend,
}

Selection_Granularity :: enum u8 {
	Unknown,
	Character,
	Word,
	Line,
	Sentence,
	Paragraph,
	Page,
	Document,
	All,
}

Selection_Direction :: enum u8 {
	Unknown,
	Beginning,
	End,
	Previous,
	Next,
	Discontiguous,
}

// How a field's caret or selection last moved, for the AT selection-changed notification.
Selection_Note :: struct {
	id:          Id,
	change:      Selection_Change,
	granularity: Selection_Granularity,
	direction:   Selection_Direction,
}

// A styled stretch of rich text: bytes start..end of the label.
A11y_Run :: struct {
	start, end: i32,
	style:      Text_Style,
}

// A visual line of a text field's value: bytes start..end, the line break included.
A11y_Line :: struct {
	start, end: i32,
	rect:       Rect,
	chars:      []A11y_Char,
}

// A grapheme: its length in bytes and its box from the line's left edge.
A11y_Char :: struct {
	len:  u8,
	x, w: f32,
}

@(private)
labels_from_children :: proc(role: Role) -> bool {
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
	     .Heading,
	     .Tooltip,
	     .Tree_Item,
	     .Grid_Cell,
	     .Spin_Button:
		return true
	}

	return false
}

ranged_role :: proc(role: Role) -> bool {
	return(
		role == .Slider ||
		role == .Spin_Button ||
		role == .Separator ||
		role == .Progress_Bar ||
		role == .Meter \
	)
}

@(private)
interactive_role :: proc(role: Role) -> bool {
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
	     .Slider,
	     .Text_Field,
	     .Text_Area,
	     .Password_Field,
	     .Search_Field,
	     .Combobox,
	     .Grid_Cell,
	     .Spin_Button:
		return true
	}

	return false
}

@(private)
interactive_node :: proc(node: ^Node) -> bool {
	return interactive_role(node.a11y.role) || node.flags & {.Focusable, .Clickable} != {}
}

@(private)
collect_text :: proc(ui: ^UI, node_idx: i32, builder: ^strings.Builder) {
	node := &ui.nodes[node_idx]
	if node.kind == .Text {
		if strings.builder_len(builder^) > 0 do strings.write_byte(builder, ' ')
		strings.write_string(builder, node.text)
	}

	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if child.flags & {.Layer, .Hidden_A11y} != {} || interactive_node(child) do continue

		collect_text(ui, child_idx, builder)
	}
}

// The text of the nodes that describe another, hidden ones included; missing ones are skipped.
@(private)
described_text :: proc(ui: ^UI, ids: []Id) -> string {
	builder := strings.builder_make(ui.temp)
	for id in ids {
		for node, node_idx in ui.nodes {
			if node.id != id do continue

			collect_text(ui, i32(node_idx), &builder)
			break
		}
	}

	return strings.to_string(builder)
}

@(private)
SET_ROLES :: bit_set[Role]{.Option, .Tab, .Radio, .Menu_Item, .Menu_Item_Radio}

@(private)
set_places :: proc(ui: ^UI) {
	counts := make(map[u64]i32, 64, ui.temp)
	for node in ui.a11y {
		if node.role not_in SET_ROLES do continue

		set_key := u64(u32(node.parent)) | u64(node.role) << 32
		counts[set_key] += 1
	}

	seen := make(map[u64]i32, 64, ui.temp)
	for &node in ui.a11y {
		if node.place.pos > 0 {
			node.pos = node.place.pos
			node.size = node.place.set_size
			continue
		}
		if node.role not_in SET_ROLES do continue

		key := u64(u32(node.parent)) | u64(node.role) << 32
		seen[key] += 1
		node.pos = seen[key]
		node.size = counts[key]
	}
}

@(private)
a11y_walk :: proc(
	ui: ^UI,
	node_idx: i32,
	parent: i32,
	folded: bool,
	inherit_disabled: bool,
	hosted := false,
) {
	node := &ui.nodes[node_idx]
	if .Hidden_A11y in node.flags do return
	if !hosted && node_idx in ui.a11y_menus do return

	child_parent := parent
	fold_children := folded
	if folded && (interactive_node(node) || .Layer in node.flags) {
		fold_children = false
	}

	disabled := inherit_disabled || .Disabled in node.flags

	role := node.a11y.role
	if !fold_children && role == .None {
		if node.kind == .Text && len(node.text) > 0 {
			role = .Static_Text
		} else if node.kind == .Box && .Text_Input not_in node.flags {
			if .Region not_in node.flags &&
			   node.flags & {.Clickable, .Focusable, .Selectable} == {.Clickable, .Focusable} {
				role = .Button
			} else if len(node.box.label) > 0 ||
			   .Busy in node.a11y.states ||
			   node.a11y.current != .None {
				role = .Group
			}
		}
	}

	// A region or form is a landmark only when it has a name.
	is_landmark := role == .Region || role == .Form
	unnamed := len(node.a11y.label) == 0 && len(node.box.label) == 0 && node.a11y.labelled_by == 0
	if is_landmark && unnamed do role = .Group

	include := role != .None && !fold_children
	if include {
		a11y_node := A11y_Node {
			info   = node.a11y,
			id     = node.id,
			parent = parent,
			rect   = screen_rect(ui, node_idx, rect_intersect(node_rect(node), node.clip_rect)),
		}
		a11y_node.role = role
		a11y_node.clickable = node.flags & {.Clickable, .Selectable, .Drag_Only} == {.Clickable}
		if a11y_node.rect.w <= 0 || a11y_node.rect.h <= 0 {
			a11y_node.rect.w = 0
			a11y_node.rect.h = 0
		}

		if node.kind == .Text && role == .Static_Text do a11y_node.label = node.text
		if .Text_Input in node.flags {
			a11y_node.lines = field_a11y_lines(ui, node, a11y_node.value)
		}
		if len(node.spans) > 0 && a11y_node.label == node.text {
			runs := make([]A11y_Run, len(node.spans), ui.temp)
			run_start: i32
			for span, span_idx in node.spans {
				run_end := run_start + i32(len(span.text))
				runs[span_idx] = {run_start, run_end, merge_style(node.style, span.style)}
				run_start = run_end
			}
			a11y_node.runs = runs
		}
		if len(a11y_node.description) == 0 && len(a11y_node.described_by) > 0 {
			a11y_node.description = described_text(ui, a11y_node.described_by)
		}
		if disabled do a11y_node.states += {.Disabled}

		// Selectable text takes focus only to hold a selection, so AT does not offer it as a stop.
		selectable_only := node.flags & {.Selectable, .No_Tab} == {.Selectable, .No_Tab}
		// A button made unfocusable keeps focus where it was, so AT does not offer it as a stop either.
		unfocusable := node.flags >= {.Clickable, .No_Tab, .No_Click_Focus}
		focus_enabled := .Disabled not_in node.flags || .Focus_Disabled in node.flags
		if .Focusable in node.flags && !selectable_only && !unfocusable && focus_enabled {
			a11y_node.states += {.Focusable}
		}
		if node.id == ui.focus do a11y_node.states += {.Focused}

		if labels_from_children(role) {
			named := len(a11y_node.label) > 0
			if !named {
				builder := strings.builder_make(ui.temp)
				collect_text(ui, node_idx, &builder)
				a11y_node.label = strings.to_string(builder)
			}
			// A table cell named by its position keeps its content readable.
			fold_children = role != .Grid_Cell || !named
		}
		if a11y_node.description == a11y_node.label {
			a11y_node.description = ""
		}

		child_parent = i32(len(ui.a11y))
		append(&ui.a11y, a11y_node)
	}

	// Under a modal layer the rest of the window is hidden from AT; the layer hangs off the window.
	// Layers opened after the modal, like a toast, stay readable.
	if node_idx == 0 && ui.a11y_modal > 0 {
		a11y_walk(ui, ui.a11y_modal, child_parent, false, false)
		modal_opened: u64
		for layer in ui.layers {
			if layer.node == ui.a11y_modal do modal_opened = layer.opened
		}

		walked := make([dynamic]i32, ui.temp)
		append(&walked, ui.a11y_modal)
		for layer in ui.layers {
			if layer.opened <= modal_opened || layer.node in ui.a11y_menus do continue

			inside := false
			for root in walked {
				inside ||= layer.node >= root && layer.node <= ui.nodes[root].end
			}
			if inside do continue

			append(&walked, layer.node)
			a11y_walk(ui, layer.node, child_parent, false, false)
		}
		return
	}

	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		a11y_walk(ui, child_idx, child_parent, fold_children, disabled)
	}

	for menu_idx, anchor_idx in ui.a11y_menus {
		if anchor_idx == node_idx {
			a11y_walk(ui, menu_idx, child_parent, false, false, true)
		}
	}
}

build_a11y :: proc(ui: ^UI) -> bool {
	zone(.A11y)

	clear(&ui.a11y)
	ui.a11y_modal = -1
	if trap := active_trap(ui); trap != 0 {
		for layer in ui.layers {
			if layer.id == trap && .Hidden_A11y not_in ui.nodes[layer.node].flags {
				ui.a11y_modal = layer.node
			}
		}
	}
	// A popup menu hangs off the control that opened it, as AppKit's menus do.
	ui.a11y_menus = make(map[i32]i32, 4, ui.temp)
	for layer in ui.layers {
		if !layer.menu || layer.anchor.to == 0 || i32(layer.node) == ui.a11y_modal do continue

		for node, anchor_idx in ui.nodes {
			if node.id == layer.anchor.to && .Hidden_A11y not_in node.flags {
				ui.a11y_menus[layer.node] = i32(anchor_idx)
				break
			}
		}
	}

	if len(ui.nodes) > 0 do a11y_walk(ui, 0, -1, false, false)
	set_places(ui)
	live_regions(ui)

	hash: u64 = 7
	for a11y_node in ui.a11y {
		parent_role := u64(u32(a11y_node.parent)) | u64(a11y_node.role) << 32
		hash = mix(hash, u64(a11y_node.id))
		hash = mix(hash, parent_role)
		hash = mix(hash, u64(transmute(u32)a11y_node.states))
		hash = mix(hash, hash_string(a11y_node.label))
		hash = mix(hash, hash_string(a11y_node.role_name))
		hash = mix(hash, hash_string(a11y_node.value))
		hash = mix(hash, hash_string(a11y_node.description))
		hash = mix(hash, hash_string(a11y_node.value_text))
		hash = mix(
			hash,
			u64(len(a11y_node.described_by)) ~
			u64(a11y_node.labelled_by) << 1 ~
			u64(a11y_node.controls) << 2 ~
			u64(a11y_node.error) << 3,
		)
		hash = mix(
			hash,
			u64(a11y_node.live) |
			u64(a11y_node.current) << 8 |
			u64(a11y_node.orientation) << 16 |
			u64(a11y_node.autocomplete) << 24 |
			u64(a11y_node.indeterminate) << 32,
		)
		hash = mix(hash, u64(len(a11y_node.actions)))
		hash = mix(hash, transmute(u64)a11y_node.num)
		hash = mix(hash, u64(a11y_node.sel_start) | u64(a11y_node.sel_end) << 32)
		hash = mix(
			hash,
			u64(transmute(u32)a11y_node.rect.x) | u64(transmute(u32)a11y_node.rect.y) << 32,
		)
		hash = mix(
			hash,
			u64(transmute(u32)a11y_node.rect.w) | u64(transmute(u32)a11y_node.rect.h) << 32,
		)
		hash = mix(hash, u64(a11y_node.active))
		place := a11y_node.place
		hash = mix(
			hash,
			u64(place.level) |
			u64(place.pos) << 16 |
			u64(place.set_size) << 32 |
			u64(place.sort) << 48,
		)
		hash = mix(hash, u64(place.row) | u64(place.col) << 32)
		hash = mix(hash, u64(place.rows) | u64(place.cols) << 32)
	}

	changed := hash != ui.a11y_hash
	ui.a11y_hash = hash

	return changed
}

// How politely a node's changes are read: explicit, else what its role implies.
live_level :: proc(node: A11y_Node) -> Live {
	if node.live != .Default do return node.live

	#partial switch node.role {
	case .Status, .Log:
		return .Polite
	case .Alert:
		return .Assertive
	}

	return .Off
}

// The text a live region reads: its text nodes outside busy parts, else its name.
@(private)
live_text :: proc(ui: ^UI, root: int, inside: []bool) -> string {
	builder := strings.builder_make(ui.temp)
	busy := make([]bool, len(ui.a11y), ui.temp)
	for node_idx in root + 1 ..< len(ui.a11y) {
		if !inside[node_idx] do break

		node := ui.a11y[node_idx]
		busy[node_idx] = .Busy in node.states || (int(node.parent) > root && busy[node.parent])
		if busy[node_idx] || node.role != .Static_Text || node.label == "" do continue

		if strings.builder_len(builder) > 0 do strings.write_byte(&builder, ' ')
		strings.write_string(&builder, node.label)
	}
	if strings.builder_len(builder) == 0 do return ui.a11y[root].label

	return strings.to_string(builder)
}

// Reads out what changed in each live region, the outermost one holding any nested in it: a
// region's whole text when it changes, nothing when it first appears (an alert reads at once),
// nothing while busy, and for a log only rows it has not shown before.
@(private)
live_regions :: proc(ui: ^UI) {
	present := make(map[Id]bool, 8, ui.temp)
	inside := make([]bool, len(ui.a11y), ui.temp)
	for root_idx := 0; root_idx < len(ui.a11y); root_idx += 1 {
		root := ui.a11y[root_idx]
		level := live_level(root)
		if level == .Off do continue

		end := root_idx + 1
		for end < len(ui.a11y) {
			parent := ui.a11y[end].parent
			if int(parent) != root_idx && (parent < 0 || !inside[parent]) do break

			inside[end] = true
			end += 1
		}

		present[root.id] = true
		assertive := level == .Assertive

		if root.role == .Log {
			_, shown := ui.live_seen[root.id]
			ui.live_seen[root.id] = 0
			for row_idx in root_idx + 1 ..< end {
				row := ui.a11y[row_idx]
				if int(row.parent) != root_idx do continue

				key := u64(mix(u64(root.id), u64(row.id)))
				if key in ui.live_rows do continue

				ui.live_rows[key] = root.id
				if shown && .Busy not_in root.states {
					row_inside := make([]bool, len(ui.a11y), ui.temp)
					for at in row_idx + 1 ..< end {
						row_inside[at] =
							int(ui.a11y[at].parent) == row_idx || row_inside[ui.a11y[at].parent]
					}

					text := live_text(ui, row_idx, row_inside)
					if text == "" do text = row.label
					if text != "" {
						announce(ui, text, assertive)
					}
				}
			}
		} else if .Busy in root.states {
			if root.id not_in ui.live_seen do ui.live_seen[root.id] = 0
		} else {
			text := live_text(ui, root_idx, inside)
			hash := hash_string(text)
			last, shown := ui.live_seen[root.id]
			ui.live_seen[root.id] = hash

			should_read := root.role == .Alert
			if shown do should_read = last != hash

			if text != "" && should_read {
				announce(ui, text, assertive)
			}
		}

		root_idx = end - 1
	}

	gone := make([dynamic]u64, ui.temp)
	for id in ui.live_seen {
		if id not_in present do append(&gone, u64(id))
	}
	for id in gone do delete_key(&ui.live_seen, Id(id))

	clear(&gone)
	for key, id in ui.live_rows {
		if id not_in present do append(&gone, key)
	}
	for key in gone do delete_key(&ui.live_rows, key)
}

// Something for AT to read out; assertive ones interrupt what it is reading.
Announcement :: struct {
	text:      string,
	assertive: bool,
}

announce :: proc(ui: ^UI, message: string, assertive := false) {
	append(&ui.announce, Announcement{tclone(ui, message), assertive})
}

// Whether the native AT tree leaves the node out: AT reads a tooltip as its trigger's description.
a11y_left_out :: proc(nodes: []A11y_Node, node_idx: int) -> bool {
	for at := i32(node_idx); at >= 0; at = nodes[at].parent {
		if nodes[at].role == .Tooltip do return true
	}

	return false
}

a11y_find :: proc {
	a11y_find_role,
	a11y_find_named,
}

a11y_find_role :: proc(nodes: []A11y_Node, role: Role, label: string) -> (A11y_Node, bool) {
	for node in nodes {
		if node.role == role && node.label == label {
			return node, true
		}
	}

	for node in nodes {
		if node.role == role && strings.has_prefix(node.label, label) {
			return node, true
		}
	}

	return {}, false
}

a11y_find_named :: proc(nodes: []A11y_Node, role: string, label: string) -> (A11y_Node, bool) {
	for node in nodes {
		if role_name(node) == role && node.label == label {
			return node, true
		}
	}

	for node in nodes {
		if role_name(node) == role && strings.has_prefix(node.label, label) {
			return node, true
		}
	}

	return {}, false
}

a11y_dump :: proc(nodes: []A11y_Node, allocator := context.temp_allocator) -> string {
	builder := strings.builder_make(allocator)
	depths := make([]int, len(nodes), allocator)

	for node, node_idx in nodes {
		depth := 0
		if node.parent >= 0 && nodes[node.parent].role != .Window {
			depth = depths[node.parent] + 1
		}
		depths[node_idx] = depth

		for _ in 0 ..< depth {
			strings.write_string(&builder, "  ")
		}
		strings.write_string(&builder, role_name(node))

		if len(node.label) > 0 {
			strings.write_string(&builder, " \"")
			strings.write_string(&builder, node.label)
			strings.write_string(&builder, "\"")
		}

		if len(node.value) > 0 {
			strings.write_string(&builder, " value=\"")
			strings.write_string(&builder, node.value)
			strings.write_string(&builder, "\"")
		}

		for state in A11y_State {
			if state == .Focusable || state == .Multiselectable do continue

			if state in node.states {
				strings.write_byte(&builder, ' ')
				strings.write_string(&builder, state_name(state))
			}
		}

		if node.current != .None do strings.write_string(&builder, " current")
		if node.orientation == .Vertical && node.role == .Slider {
			strings.write_string(&builder, " vertical")
		}
		if node.place.level > 0 && node.role != .Heading {
			fmt.sbprintf(&builder, " level=%d", node.place.level)
		}
		if node.place.pos > 0 {
			fmt.sbprintf(&builder, " posinset=%d setsize=%d", node.place.pos, node.place.set_size)
		} else if node.role == .Radio && node.pos > 0 {
			fmt.sbprintf(&builder, " %d of %d", node.pos, node.size)
		}
		strings.write_byte(&builder, '\n')
	}

	return strings.to_string(builder)
}

role_name :: proc {
	role_name_of_role,
	role_name_of_node,
}

role_name_of_node :: proc(node: A11y_Node) -> string {
	if len(node.role_name) > 0 do return node.role_name

	return role_name_of_role(node.role)
}

role_name_of_role :: proc(role: Role) -> string {
	switch role {
	case .None:
		return "none"
	case .Group:
		return "group"
	case .Button:
		return "button"
	case .Link:
		return "link"
	case .Checkbox:
		return "checkbox"
	case .Switch:
		return "switch"
	case .Radio:
		return "radio"
	case .Radio_Group:
		return "radiogroup"
	case .Slider:
		return "slider"
	case .Text_Field:
		return "textbox"
	case .Text_Area:
		return "textarea"
	case .Password_Field:
		return "password"
	case .Static_Text:
		return "text"
	case .Heading:
		return "heading"
	case .Tab_List:
		return "tablist"
	case .Tab:
		return "tab"
	case .Tab_Panel:
		return "tabpanel"
	case .Menu:
		return "menu"
	case .Menu_Bar:
		return "menubar"
	case .Menu_Item:
		return "menuitem"
	case .Listbox:
		return "listbox"
	case .Option:
		return "option"
	case .Combobox:
		return "combobox"
	case .Dialog:
		return "dialog"
	case .Tooltip:
		return "tooltip"
	case .Scroll_Bar:
		return "scrollbar"
	case .Scroll_Area:
		return "scrollarea"
	case .Separator:
		return "separator"
	case .Toolbar:
		return "toolbar"
	case .Image:
		return "image"
	case .Status:
		return "status"
	case .Banner:
		return "banner"
	case .Popover:
		return "popover"
	case .Progress_Bar:
		return "progressbar"
	case .Main:
		return "main"
	case .Navigation:
		return "navigation"
	case .Region:
		return "region"
	case .Search:
		return "search"
	case .Form:
		return "form"
	case .Article:
		return "article"
	case .Log:
		return "log"
	case .Alert:
		return "alert"
	case .Timer:
		return "timer"
	case .Content_Info:
		return "contentinfo"
	case .Complementary:
		return "complementary"
	case .Deletion:
		return "deletion"
	case .Insertion:
		return "insertion"
	case .Web_View:
		return "webview"
	case .Window:
		return "window"
	case .Search_Field:
		return "searchbox"
	case .Tree:
		return "tree"
	case .Tree_Item:
		return "treeitem"
	case .Tree_Grid:
		return "treegrid"
	case .Table:
		return "table"
	case .Grid:
		return "grid"
	case .Row:
		return "row"
	case .Cell:
		return "cell"
	case .Grid_Cell:
		return "gridcell"
	case .Column_Header:
		return "columnheader"
	case .Row_Header:
		return "rowheader"
	case .Spin_Button:
		return "spinbutton"
	case .Meter:
		return "meter"
	case .Menu_Item_Radio:
		return "menuitemradio"
	}

	return "?"
}

state_name :: proc(state: A11y_State) -> string {
	switch state {
	case .Focused:
		return "focused"
	case .Selected:
		return "selected"
	case .Checked:
		return "checked"
	case .Mixed:
		return "mixed"
	case .Expanded:
		return "expanded"
	case .Disabled:
		return "disabled"
	case .Has_Popup:
		return "haspopup"
	case .Modal:
		return "modal"
	case .Read_Only:
		return "readonly"
	case .Multiline:
		return "multiline"
	case .Focusable:
		return "focusable"
	case .Collapsed:
		return "collapsed"
	case .Has_Menu:
		return "hasmenu"
	case .Invalid:
		return "invalid"
	case .Pressed:
		return "pressed"
	case .Busy:
		return "busy"
	case .Required:
		return "required"
	case .Multiselectable:
		return "multiselectable"
	}

	return "?"
}

// Sets the window title; it is also the name of the window node in the accessibility tree.
set_title :: proc(ui: ^UI, title: string) {
	if title != ui.title {
		delete(ui.title)
		ui.title = strings.clone(title)
	}

	if len(ui.nodes) > 0 {
		ui.nodes[0].a11y.label = ui.title
		ui.nodes[0].box.label = ui.title
	}
}

// The value AT set on a widget this frame, for widgets that keep their own text or number.
a11y_value_set :: proc(ui: ^UI, id: Id) -> (string, bool) {
	if id == 0 || ui.a11y_value_id != id do return "", false

	ui.a11y_value_id = 0
	ui.dirty = true

	return ui.a11y_value, true
}

// The accessibility properties of a node built this frame, for the ones its options don't cover.
// With no id, the innermost open node.
a11y_info :: proc(ui: ^UI, id: Id = 0) -> ^A11y_Info {
	if id == 0 && len(ui.stack) > 0 {
		open_idx := ui.stack[len(ui.stack) - 1]
		return &ui.nodes[open_idx].a11y
	}

	for node_idx := len(ui.nodes) - 1; node_idx >= 0; node_idx -= 1 {
		if ui.nodes[node_idx].id == id do return &ui.nodes[node_idx].a11y
	}

	@(static) scratch: A11y_Info
	scratch = {}

	return &scratch
}

@(private)
a11y_seen :: proc(ui: ^UI, id: Id) -> (A11y_Node, bool) {
	if id == 0 do return {}, false

	for node in ui.a11y {
		if node.id == id do return node, true
	}

	return {}, false
}

// The button Return would press in a dialog: its last enabled button.
@(private)
a11y_default_button :: proc(ui: ^UI, dialog: Id) -> Id {
	dialog_idx := -1
	for node, node_idx in ui.a11y {
		if node.id == dialog {
			dialog_idx = node_idx
			break
		}
	}
	if dialog_idx < 0 do return 0

	found: Id
	for node_idx in dialog_idx + 1 ..< len(ui.a11y) {
		node := ui.a11y[node_idx]
		inside := false
		for at := node.parent; at >= 0; at = ui.a11y[at].parent {
			if int(at) == dialog_idx {
				inside = true
				break
			}
		}
		if !inside do break

		if node.role == .Button && .Disabled not_in node.states {
			found = node.id
		}
	}

	return found
}

// Offers a named action to AT on the innermost open node, or the one given; true when AT runs it.
action :: proc(ui: ^UI, name: string, id: Id = 0) -> bool {
	target := id
	node_idx: i32 = -1
	if len(ui.stack) > 0 {
		node_idx = ui.stack[len(ui.stack) - 1]
	}

	if target != 0 {
		node_idx = -1
		for at := len(ui.nodes) - 1; at >= 0; at -= 1 {
			if ui.nodes[at].id == target {
				node_idx = i32(at)
				break
			}
		}
	}
	if node_idx < 0 do return false

	info := &ui.nodes[node_idx].a11y
	actions := make([]string, len(info.actions) + 1, ui.temp)
	copy(actions, info.actions)
	actions[len(info.actions)] = tclone(ui, name)
	info.actions = actions

	node_id := ui.nodes[node_idx].id
	if ui.a11y_custom_id == node_id && ui.a11y_custom == name {
		ui.a11y_custom_id = 0
		ui.dirty = true
		return true
	}

	return false
}

// Marks the nodes whose text describes the node; AT reads it after the name.
describe :: proc(ui: ^UI, id: Id, targets: ..Id) {
	info := a11y_info(ui, id)
	ids := make([]Id, len(targets), ui.temp)
	copy(ids, targets)
	info.described_by = ids
}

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
interactive_node :: #force_inline proc(ui: ^UI, node: ^Node) -> bool {
	return interactive_role(node_role(ui, node)) || node.flags & {.Focusable, .Clickable} != {}
}

@(private)
collect_text :: proc(ui: ^UI, node_idx: i32, builder: ^strings.Builder) {
	node := &ui.nodes[node_idx]
	if node.kind == .Text && node.text_idx >= 0 {
		if strings.builder_len(builder^) > 0 do strings.write_byte(builder, ' ')
		strings.write_string(builder, ui.node_texts[node.text_idx].text)
	}

	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if child.flags & {.Layer, .Hidden_A11y} != {} || interactive_node(ui, child) do continue

		collect_text(ui, child_idx, builder)
	}
}

// Fast path: if a container (like a button) has a single direct non-interactive text child and no
// other visible children, return its text slice directly without allocating a strings.Builder.
@(private)
collect_label_fast :: proc(ui: ^UI, node_idx: i32) -> string {
	node := &ui.nodes[node_idx]
	if node.kind == .Text && node.first < 0 && node.text_idx >= 0 {
		return ui.node_texts[node.text_idx].text
	}
	if node.kind != .Text && node.first >= 0 && node.first == node.last {
		child := &ui.nodes[node.first]
		if child.kind == .Text &&
		   child.first < 0 &&
		   child.text_idx >= 0 &&
		   child.flags & {.Layer, .Hidden_A11y} == {} &&
		   !interactive_node(ui, child) {
			return ui.node_texts[child.text_idx].text
		}
	}
	builder := strings.builder_make(ui.temp)
	collect_text(ui, node_idx, &builder)
	return strings.to_string(builder)
}

// The text of the nodes that describe another, hidden ones included; missing ones are skipped.
@(private)
described_text :: proc(ui: ^UI, ids: []Id) -> string {
	builder := strings.builder_make(ui.temp)
	for id in ids {
		at := prev_find(ui, id)
		if at < 0 || int(at) >= len(ui.nodes) || ui.nodes[at].id != id {
			at = find_node(ui, id)
		}
		if at >= 0 do collect_text(ui, at, &builder)
	}

	return strings.to_string(builder)
}

@(private)
SET_ROLES :: bit_set[Role]{.Option, .Tab, .Radio, .Menu_Item, .Menu_Item_Radio}

@(private)
set_places :: proc(ui: ^UI) {
	has_set := false
	for &node in ui.a11y {
		if node.place.pos > 0 {
			node.pos = node.place.pos
			node.size = node.place.set_size
			continue
		}
		if node.role in SET_ROLES {
			has_set = true
		}
	}
	if !has_set do return

	counts := make(map[u64]i32, 64, ui.temp)
	for &node in ui.a11y {
		if node.place.pos > 0 || node.role not_in SET_ROLES do continue

		set_key := u64(u32(node.parent)) | u64(node.role) << 32
		counts[set_key] += 1
	}

	seen := make(map[u64]i32, 64, ui.temp)
	for &node in ui.a11y {
		if node.place.pos > 0 || node.role not_in SET_ROLES do continue

		key := u64(u32(node.parent)) | u64(node.role) << 32
		seen[key] += 1
		node.pos = seen[key]
		node.size = counts[key]
		invariant(node.pos >= 1 && node.pos <= node.size, "dui: set position is outside its set")
	}

	when DUI_ASSERTS {
		taken := make(map[[3]u64]bool, 64, ui.temp)
		for node in ui.a11y {
			// Places the app gives may repeat, as with two lists in one parent.
			if node.place.pos > 0 || node.pos <= 0 || node.role not_in SET_ROLES do continue

			place_key := [3]u64{u64(u32(node.parent)), u64(node.role), u64(node.pos)}
			invariant(place_key not_in taken, "dui: two set members share a position")
			taken[place_key] = true
		}
	}
}

@(private)
A11y_Walk_Flags :: struct {
	has_live:       bool,
	has_set:        bool,
	has_transforms: bool,
	has_menus:      bool,
	// What the a11y nodes held as the build began, which memo replays may find still in place.
	kept_data:      rawptr,
	kept_len:       int,
	// The spans memo replays found in place, whose hashes stay as they were.
	kept:           [dynamic][2]int,
}

// A node's role as AT sees it: its own, else what its kind and flags make it.
@(private)
a11y_role :: #force_inline proc(
	ui: ^UI,
	node: ^Node,
	info: ^A11y_Info,
	box_label: string,
	nt: ^Node_Text,
	fold_children: bool,
) -> Role {
	role := info.role if info != nil else node.role
	if fold_children || role != .None do return role

	if node.kind == .Text && nt != nil && len(nt.text) > 0 {
		role = .Static_Text
	} else if node.kind == .Box && .Text_Input not_in node.flags {
		if .Region not_in node.flags &&
		   node.flags & {.Clickable, .Focusable, .Selectable} == {.Clickable, .Focusable} {
			role = .Button
		} else if .Scroll_Y in node.flags && .Focusable in node.flags {
			role = .Scroll_Area
		} else if len(box_label) > 0 ||
		   (info != nil && (.Busy in info.states || info.current != .None)) {
			role = .Group
		}
	}
	return role
}

// Whether a11y_walk folds a node's children into its name, or leaves them out, as it decides.
@(private)
a11y_folds_children :: proc(ui: ^UI, node_idx: i32, folded: bool) -> bool {
	node := &ui.nodes[node_idx]
	if folded && !interactive_node(ui, node) && .Layer not_in node.flags do return true

	info := node_a11y(ui, node)
	box_label := node_box_label(ui, node)
	nt := node_text(ui, node)
	role := a11y_role(ui, node, info, box_label, nt, false)
	if !labels_from_children(role) do return false
	if role != .Grid_Cell do return true

	label := info.label if info != nil else box_label
	named := len(label) > 0 || (node.kind == .Text && nt != nil && len(nt.text) > 0)
	return !named
}

@(private)
a11y_walk :: proc(
	ui: ^UI,
	wf: ^A11y_Walk_Flags,
	node_idx: i32,
	parent: i32,
	folded: bool,
	inherit_disabled: bool,
	hosted := false,
) {
	node := &ui.nodes[node_idx]
	if .Hidden_A11y in node.flags do return
	if wf.has_menus && !hosted && node_idx in ui.a11y_menus do return
	if !folded && .Memo_Hit in node.bits {
		memo_replay_a11y(ui, node_idx, parent, wf)
		return
	}
	is_memo_rec := !folded && .Memo_Record in node.bits
	memo_a11y_start := len(ui.a11y) if is_memo_rec else 0
	defer if is_memo_rec do memo_record_a11y(ui, node_idx, memo_a11y_start)

	child_parent := parent
	fold_children := folded
	if folded && (interactive_node(ui, node) || .Layer in node.flags) {
		fold_children = false
	}

	disabled := inherit_disabled || .Disabled in node.flags
	info_ptr := node_a11y(ui, node)
	box_label := node_box_label(ui, node)
	nt := node_text(ui, node)
	role := a11y_role(ui, node, info_ptr, box_label, nt, fold_children)

	// A region or form is a landmark only when it has a name.
	if role == .Region || role == .Form {
		info_label := info_ptr.label if info_ptr != nil else ""
		info_lby := info_ptr.labelled_by if info_ptr != nil else 0
		if len(info_label) == 0 && len(box_label) == 0 && info_lby == 0 do role = .Group
	}

	include := role != .None && !fold_children
	if include {
		clip := ui.full_clip
		if int(node_idx) < len(ui.previous) && ui.previous[node_idx].id == node.id {
			clip = ui.previous[node_idx].clip
		}
		a11y_idx := i32(len(ui.a11y))
		append(&ui.a11y, A11y_Node{})
		a11y_node := &ui.a11y[a11y_idx]
		if info_ptr != nil {
			a11y_node.info = info_ptr^
			if info_ptr.live != .Default && info_ptr.live != .Off {
				wf.has_live = true
			}
			if info_ptr.place.pos > 0 {
				wf.has_set = true
			}
		} else {
			a11y_node.label = box_label
			if .Disabled in node.flags do a11y_node.states += {.Disabled}
		}
		if role == .Status || role == .Log || role == .Alert {
			wf.has_live = true
		}
		if role in SET_ROLES {
			wf.has_set = true
		}
		a11y_node.id = node.id
		a11y_node.parent = parent
		invariant(a11y_node.parent < a11y_idx, "dui: a11y node parent is not earlier")
		r := rect_intersect(node_rect(node), clip)
		if wf.has_transforms {
			r = screen_rect(ui, node_idx, r)
		}
		if r.w <= 0 || r.h <= 0 {
			r.w = 0
			r.h = 0
		}
		a11y_node.rect = r
		a11y_node.role = role
		a11y_node.clickable = node.flags & {.Clickable, .Selectable, .Drag_Only} == {.Clickable}

		if node.kind == .Text && nt != nil {
			if role == .Static_Text || len(a11y_node.label) == 0 {
				a11y_node.label = nt.text
			}
		}
		if .Text_Input in node.flags {
			a11y_node.lines = field_a11y_lines(ui, node, a11y_node.value)
		}
		if nt != nil && len(nt.spans) > 0 && a11y_node.label == nt.text {
			runs := make([]A11y_Run, len(nt.spans), ui.temp)
			run_start: i32
			for span, span_idx in nt.spans {
				run_end := run_start + i32(len(span.text))
				invariant(run_end <= i32(len(nt.text)), "dui: rich text run is past its text")
				runs[span_idx] = {run_start, run_end, merge_style(nt.style, span.style)}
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
				a11y_node.label = collect_label_fast(ui, node_idx)
			}
			// A table cell named by its position keeps its content readable.
			fold_children = role != .Grid_Cell || !named
		}
		if a11y_node.description == a11y_node.label {
			a11y_node.description = ""
		}

		child_parent = a11y_idx
	}

	when DUI_ASSERTS {
		same_fold := a11y_folds_children(ui, node_idx, folded) == fold_children
		invariant(same_fold, "dui: a11y_folds_children differs from the walk")
	}

	// Under a modal layer the rest of the window is hidden from AT; the layer hangs off the window.
	// Layers opened after the modal, like a toast, stay readable.
	if node_idx == 0 && ui.a11y_modal > 0 {
		a11y_walk(ui, wf, ui.a11y_modal, child_parent, false, false)
		modal_opened: u64
		for layer in ui.layers {
			if layer.node == ui.a11y_modal do modal_opened = layer.opened
		}

		walked := make([dynamic]i32, ui.temp)
		append(&walked, ui.a11y_modal)
		for layer in ui.layers {
			if layer.opened <= modal_opened || (wf.has_menus && layer.node in ui.a11y_menus) do continue

			inside := false
			for root in walked {
				inside ||= layer.node >= root && layer.node <= ui.nodes[root].end
			}
			if inside do continue

			append(&walked, layer.node)
			a11y_walk(ui, wf, layer.node, child_parent, false, false)
		}
		return
	}

	if fold_children {
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if child.first < 0 && .Layer not_in child.flags && !interactive_node(ui, child) {
				continue
			}
			a11y_walk(ui, wf, child_idx, child_parent, true, disabled)
		}
	} else {
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			a11y_walk(ui, wf, child_idx, child_parent, false, disabled)
		}
	}

	if wf.has_menus {
		for menu_idx, anchor_idx in ui.a11y_menus {
			if anchor_idx == node_idx {
				a11y_walk(ui, wf, menu_idx, child_parent, false, false, true)
			}
		}
	}
}

@(private)
a11y_node_hash :: #force_inline proc(n: ^A11y_Node) -> u64 {
	// Hot fields present on every node (id, parent, role, states, clickable, rect, label).
	pr := u64(u32(n.parent)) | (u64(n.role) << 32) | (u64(n.clickable) << 40) | (u64(n.search) << 41)
	h := mix(u64(n.id), pr)
	h = mix(h, u64(transmute(u32)n.states))
	r1 := u64(transmute(u32)n.rect.x) | (u64(transmute(u32)n.rect.y) << 32)
	r2 := u64(transmute(u32)n.rect.w) | (u64(transmute(u32)n.rect.h) << 32)
	h = mix(h ~ r1, r2)
	if len(n.label) > 0 {
		h = mix(h, hash_string(n.label))
	}

	// Cold string fields — skip hashing when empty!
	if len(n.role_name) > 0 do h = mix(h ~ 0x11, hash_string(n.role_name))
	if len(n.value) > 0 do h = mix(h ~ 0x22, hash_string(n.value))
	if len(n.description) > 0 do h = mix(h ~ 0x33, hash_string(n.description))
	if len(n.value_text) > 0 do h = mix(h ~ 0x44, hash_string(n.value_text))
	if len(n.placeholder) > 0 do h = mix(h ~ 0x55, hash_string(n.placeholder))
	if len(n.shortcut) > 0 do h = mix(h ~ 0x66, hash_string(n.shortcut))
	if len(n.marked) > 0 do h = mix(h ~ 0x67, hash_string(n.marked))

	// Cold relations & enum flags.
	if len(n.described_by) > 0 ||
	   n.labelled_by != 0 ||
	   n.controls != 0 ||
	   n.error != 0 ||
	   n.active != 0 ||
	   n.owner != 0 {
		h = mix(h ~ 0x77, u64(len(n.described_by)))
		h = mix(h, u64(n.labelled_by))
		h = mix(h, u64(n.controls))
		h = mix(h, u64(n.error))
		h = mix(h, u64(n.active))
		h = mix(h, u64(n.owner))
		for target in n.described_by do h = mix(h, u64(target))
	}

	flags_pack :=
		u64(n.live) |
		(u64(n.current) << 8) |
		(u64(n.orientation) << 16) |
		(u64(n.autocomplete) << 24) |
		(u64(n.indeterminate) << 32)
	if flags_pack != 0 {
		h = mix(h ~ 0x88, flags_pack)
	}

	// Cold numeric / selection / actions / lines.
	if len(n.actions) > 0 ||
	   len(n.lines) > 0 ||
	   len(n.runs) > 0 ||
	   n.num != 0 ||
	   n.min != 0 ||
	   n.max != 0 ||
	   n.step != 0 ||
	   n.sel_start != 0 ||
	   n.sel_end != 0 {
		h = mix(h ~ 0x99, transmute(u64)n.num)
		h = mix(h, transmute(u64)n.min)
		h = mix(h, transmute(u64)n.max)
		if n.step != 0 do h = mix(h, transmute(u64)n.step)
		h = mix(h, u64(u32(n.sel_start)) | (u64(u32(n.sel_end)) << 32))
		if len(n.actions) > 0 {
			h = mix(h, u64(len(n.actions)))
			for act in n.actions do h = mix(h, hash_string(act))
		}
		if len(n.lines) > 0 {
			h = mix(h ~ 0xaa, u64(len(n.lines)))
			for ln in n.lines {
				h = mix(h, u64(u32(ln.start)) | (u64(u32(ln.end)) << 32))
				h = mix(h, u64(transmute(u32)ln.rect.x) | (u64(transmute(u32)ln.rect.y) << 32))
				h = mix(h, u64(transmute(u32)ln.rect.w) | (u64(transmute(u32)ln.rect.h) << 32))
				h = mix(h, u64(len(ln.chars)))
				for char in ln.chars {
					h = mix(h, u64(char.len) | (u64(transmute(u32)char.x) << 8))
					h = mix(h, u64(transmute(u32)char.w))
				}
			}
		}
		if len(n.runs) > 0 {
			h = mix(h ~ 0xbb, u64(len(n.runs)))
			for run in n.runs {
				h = mix(h, u64(u32(run.start)) | (u64(u32(run.end)) << 32))
				style := run.style
				color := transmute(u32)style.color
				h = mix(h, u64(style.font) | (u64(color) << 32))
				h = mix(h, u64(transmute(u32)style.size) | (u64(transmute(u32)style.line_height) << 32))
				h = mix(h, u64(style.weight) | (u64(style.mono) << 8) | (u64(style.italic) << 9) | (u64(style.dir) << 16))
			}
		}
	}

	// Cold place / set position.
	place := &n.place
	if n.pos != 0 ||
	   n.size != 0 ||
	   place.level != 0 ||
	   place.pos != 0 ||
	   place.set_size != 0 ||
	   place.row != 0 ||
	   place.col != 0 ||
	   place.rows != 0 ||
	   place.cols != 0 ||
	   place.row_span != 0 ||
	   place.col_span != 0 ||
	   place.sort != .None ||
	   place.sortable ||
	   place.header != 0 ||
	   place.no_header {
		h = mix(h ~ 0xcc, u64(u32(place.level)) | (u64(u32(place.pos)) << 32))
		h = mix(h, u64(u32(place.set_size)) | (u64(place.sort) << 32))
		h = mix(h, u64(place.sortable) | (u64(place.no_header) << 1))
		h = mix(h, u64(place.header))
		h = mix(h, u64(u32(place.row)) | (u64(u32(place.col)) << 32))
		h = mix(h, u64(u32(place.rows)) | (u64(u32(place.cols)) << 32))
		h = mix(h, u64(u32(place.row_span)) | (u64(u32(place.col_span)) << 32))
		h = mix(h, u64(u32(n.pos)) | (u64(u32(n.size)) << 32))
	}

	return h
}

@(private)
a11y_hash_span :: proc(ui: ^UI, hash: u64, start, end: int) -> u64 {
	hash := hash
	for idx in start ..< end {
		nh := a11y_node_hash(&ui.a11y[idx])
		ui.a11y_hashes[idx] = nh
		hash = mix(hash, nh)
	}
	return hash
}

// Which layer is modal and which menus hang off their controls, for the walk.
@(private)
a11y_layers_find :: proc(ui: ^UI) {
	ui.a11y_modal = -1
	if len(ui.layers) > 0 {
		if trap := active_trap(ui); trap != 0 {
			for layer in ui.layers {
				if layer.id == trap && .Hidden_A11y not_in ui.nodes[layer.node].flags {
					ui.a11y_modal = layer.node
				}
			}
		}
	}
	invariant(ui.a11y_modal < i32(len(ui.nodes)), "dui: a11y modal is past the tree")
	// A popup menu hangs off the control that opened it, as AppKit's menus do.
	ui.a11y_menus = nil
	if len(ui.layers) > 0 {
		for layer in ui.layers {
			if !layer.menu || layer.anchor.to == 0 || i32(layer.node) == ui.a11y_modal do continue

			for &node, anchor_idx in ui.nodes {
				// Hung off something inside itself, it would go round forever.
				in_layer := i32(anchor_idx) >= layer.node && i32(anchor_idx) <= ui.nodes[layer.node].end
				if in_layer do continue

				if node.id == layer.anchor.to && .Hidden_A11y not_in node.flags {
					if ui.a11y_menus == nil do ui.a11y_menus = make(map[i32]i32, 4, ui.temp)
					ui.a11y_menus[layer.node] = i32(anchor_idx)
					break
				}
			}
		}
	}
}

build_a11y :: proc(ui: ^UI) -> bool {
	zone(.A11y)

	// A live region reads out its changes whether or not AT is on, so the tree is built for it.
	if ui.a11y_off && !a11y_live_anywhere(ui) && a11y_memos_record(ui) do return false

	kept_data := raw_data(ui.a11y)
	kept_len := len(ui.a11y)
	kept_hashes := raw_data(ui.a11y_hashes)
	kept_hashes_len := len(ui.a11y_hashes)
	clear(&ui.a11y)
	clear(&ui.a11y_hashes)
	a11y_layers_find(ui)

	wf := A11y_Walk_Flags {
		has_transforms = len(ui.prev_frames) > 1,
		has_menus      = len(ui.a11y_menus) > 0,
		kept_data      = kept_data,
		kept_len       = kept_len,
		kept           = make([dynamic][2]int, ui.temp),
	}
	if len(ui.nodes) > 0 do a11y_walk(ui, &wf, 0, -1, false, false)
	if wf.has_set do set_places(ui)
	if wf.has_live || len(ui.live_seen) > 0 || len(ui.live_rows) > 0 {
		invariant(!ui.a11y_off || a11y_live_anywhere(ui), "dui: a live region was missed with the tree off")
		live_regions(ui)
	}
	when DUI_ASSERTS {
		seen_ids := make(map[Id]bool, len(ui.a11y) * 2, ui.temp)
		for a11y_node, a11y_idx in ui.a11y {
			invariant(a11y_node.parent < i32(a11y_idx), "dui: a11y node parent is not earlier")
			invariant(a11y_node.parent >= -1, "dui: a11y node parent is negative")
			invariant(a11y_node.id not_in seen_ids, "dui: a11y tree has two nodes with one id")
			seen_ids[a11y_node.id] = true
		}
	}

	non_zero_resize(&ui.a11y_hashes, len(ui.a11y))
	hashes_kept := raw_data(ui.a11y_hashes) == kept_hashes
	hash: u64 = 7
	at := 0
	for span in wf.kept {
		invariant(span[0] >= at, "dui: kept a11y spans are out of order")
		hash = a11y_hash_span(ui, hash, at, span[0])
		if hashes_kept && span[1] <= kept_hashes_len {
			for nh in ui.a11y_hashes[span[0]:span[1]] {
				hash = mix(hash, nh)
			}
			when DUI_ASSERTS {
				for idx in span[0] ..< span[1] {
					same := a11y_node_hash(&ui.a11y[idx]) == ui.a11y_hashes[idx]
					invariant(same, "dui: a kept a11y node's hash is stale")
				}
			}
		} else {
			hash = a11y_hash_span(ui, hash, span[0], span[1])
		}
		at = span[1]
	}
	hash = a11y_hash_span(ui, hash, at, len(ui.a11y))

	changed := hash != ui.a11y_hash
	ui.a11y_hash = hash
	ui.a11y_frame = ui.frame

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
			invariant(int(parent) < end, "dui: a11y node parent is not earlier")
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

	// Scrolled out of view and left unbuilt is not gone: it reads nothing as it comes back.
	kept := make(map[Id]bool, len(ui.live_seen), ui.temp)
	for id in ui.live_seen {
		if id in present || live_culled(ui, id) do kept[id] = true
	}

	gone := make([dynamic]u64, ui.temp)
	for id in ui.live_seen {
		if id not_in kept do append(&gone, u64(id))
	}
	for id in gone do delete_key(&ui.live_seen, Id(id))

	clear(&gone)
	for key, id in ui.live_rows {
		if id not_in kept do append(&gone, key)
	}
	for key in gone do delete_key(&ui.live_rows, key)

	clear(&gone)
	for key, id in ui.live_holders {
		if id in present || id not_in kept do append(&gone, key)
	}
	for key in gone do delete_key(&ui.live_holders, key)

	for id in present {
		ancestor_id := id
		for _ in 0 ..< 256 {
			if ancestor_id == 0 do break
			ui.live_holders[mix(u64(ancestor_id), u64(id))] = id
			at := prev_find(ui, ancestor_id)
			if at < 0 do break
			ancestor_id = ui.previous[at].parent
		}
	}
	when DUI_ASSERTS {
		for _, id in ui.live_holders {
			invariant(id in ui.live_seen, "dui: a live region's ancestors outlive it")
		}
	}
}

// Whether a live region is inside a part left unbuilt as out of view, as it was last built.
@(private)
live_culled :: proc(ui: ^UI, id: Id) -> bool {
	for item in ui.cull_items {
		if mix(u64(item.id), u64(id)) in ui.live_holders do return true
	}
	for hidden_id in ui.hidden_states {
		if mix(u64(hidden_id), u64(id)) in ui.live_holders do return true
	}
	return false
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
		invariant(nodes[at].parent < at, "dui: a11y node parent is not earlier")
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
		root := &ui.nodes[0]
		node_a11y_mut(ui, root).label = ui.title
		node_extra_mut(ui, root).label = ui.title
		root.bits += {.Has_Label}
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
		return node_a11y_mut(ui, &ui.nodes[open_idx])
	}

	for node_idx := len(ui.nodes) - 1; node_idx >= 0; node_idx -= 1 {
		if ui.nodes[node_idx].id == id do return node_a11y_mut(ui, &ui.nodes[node_idx])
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

	info := node_a11y_mut(ui, &ui.nodes[node_idx])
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

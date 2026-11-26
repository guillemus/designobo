package doui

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
}

A11y_States :: bit_set[A11y_State;u16]

A11y_Info :: struct {
	role:        Role,
	role_name:   string,
	label:       string,
	value:       string,
	placeholder: string,
	states:      A11y_States,
	num:         f64,
	min:         f64,
	max:         f64,
	sel_start:   i32,
	sel_end:     i32,
	active:      Id,
	shortcut:    string,
}

A11y_Node :: struct {
	id:          Id,
	parent:      i32,
	role:        Role,
	role_name:   string,
	label:       string,
	value:       string,
	placeholder: string,
	states:      A11y_States,
	num:         f64,
	min:         f64,
	max:         f64,
	sel_start:   i32,
	sel_end:     i32,
	active:      Id,
	rect:        Rect,
	shortcut:    string,
}

@(private)
labels_from_children :: proc(role: Role) -> bool {
	#partial switch role {
	case .Button, .Link, .Checkbox, .Switch, .Radio, .Tab, .Menu_Item, .Option, .Heading, .Tooltip:
		return true
	}
	return false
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
	     .Option,
	     .Slider,
	     .Text_Field,
	     .Text_Area,
	     .Password_Field,
	     .Combobox:
		return true
	}
	return false
}

@(private)
interactive_node :: proc(node: ^Node) -> bool {
	return interactive_role(node.a11y.role) || node.flags & {.Focusable, .Clickable} != {}
}

@(private)
collect_text :: proc(ui: ^Context, node_idx: i32, builder: ^strings.Builder) {
	node := &ui.nodes[node_idx]
	if node.kind == .Text {
		if strings.builder_len(builder^) > 0 {
			strings.write_byte(builder, ' ')
		}
		strings.write_string(builder, node.text)
	}

	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if .Layer in child.flags || interactive_node(child) do continue

		collect_text(ui, child_idx, builder)
	}
}

@(private)
a11y_walk :: proc(ui: ^Context, node_idx: i32, parent: i32, folded: bool) {
	node := &ui.nodes[node_idx]
	if .Hidden_A11y in node.flags do return

	child_parent := parent
	fold_children := folded
	if folded && (interactive_node(node) || .Layer in node.flags) {
		fold_children = false
	}

	role := node.a11y.role
	if node.kind == .Text && !fold_children && role == .None && len(node.text) > 0 {
		role = .Static_Text
	}

	include := role != .None && !fold_children
	if include {
		a11y_node := A11y_Node {
			id          = node.id,
			parent      = parent,
			role        = role,
			role_name   = node.a11y.role_name,
			label       = node.a11y.label,
			value       = node.a11y.value,
			placeholder = node.a11y.placeholder,
			states      = node.a11y.states,
			num         = node.a11y.num,
			min         = node.a11y.min,
			max         = node.a11y.max,
			sel_start   = node.a11y.sel_start,
			sel_end     = node.a11y.sel_end,
			active      = node.a11y.active,
			rect        = rect_intersect(node_rect(node), node.clip_rect),
			shortcut    = node.a11y.shortcut,
		}

		if node.kind == .Text && role == .Static_Text {
			a11y_node.label = node.text
		}
		if .Focusable in node.flags && .Disabled not_in node.flags {
			a11y_node.states += {.Focusable}
		}
		if node.id == ui.focus {
			a11y_node.states += {.Focused}
		}

		if labels_from_children(role) {
			if len(a11y_node.label) == 0 {
				builder := strings.builder_make(ui.temp)
				collect_text(ui, node_idx, &builder)
				a11y_node.label = strings.to_string(builder)
			}
			fold_children = true
		}

		child_parent = i32(len(ui.a11y))
		append(&ui.a11y, a11y_node)
	}

	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		a11y_walk(ui, child_idx, child_parent, fold_children)
	}
}

build_a11y :: proc(ui: ^Context) -> bool {
	zone(.A11y)

	clear(&ui.a11y)
	if len(ui.nodes) > 0 {
		a11y_walk(ui, 0, -1, false)
	}

	hash: u64 = 7
	for a11y_node in ui.a11y {
		parent_role_states :=
			u64(a11y_node.parent) | u64(a11y_node.role) << 32 | u64(transmute(u16)a11y_node.states) << 40
		hash = mix(hash, u64(a11y_node.id))
		hash = mix(hash, parent_role_states)
		hash = mix(hash, hash_string(a11y_node.label))
		hash = mix(hash, hash_string(a11y_node.role_name))
		hash = mix(hash, hash_string(a11y_node.value))
		hash = mix(hash, transmute(u64)a11y_node.num)
		hash = mix(hash, u64(a11y_node.sel_start) | u64(a11y_node.sel_end) << 32)
		hash = mix(hash, u64(transmute(u32)a11y_node.rect.x) | u64(transmute(u32)a11y_node.rect.y) << 32)
		hash = mix(hash, u64(transmute(u32)a11y_node.rect.w) | u64(transmute(u32)a11y_node.rect.h) << 32)
		hash = mix(hash, u64(a11y_node.active))
	}

	changed := hash != ui.a11y_hash
	ui.a11y_hash = hash
	return changed
}

announce :: proc(ui: ^Context, message: string) {
	append(&ui.announce, tclone(ui, message))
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
		if node.parent >= 0 {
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
			if state == .Focusable do continue

			if state in node.states {
				strings.write_byte(&builder, ' ')
				strings.write_string(&builder, state_name(state))
			}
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
	if len(node.role_name) > 0 {
		return node.role_name
	}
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
	}
	return "?"
}

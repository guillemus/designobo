#+build !js
#+private
package doui

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import ak "vendor/accesskit"
import sdl "vendor/sdl3"

@(private = "file")
ROOT :: ak.Node_Id(0xd0e1_0000_0000_0001)

@(private = "file")
LIVE :: ak.Node_Id(0xd0e1_0000_0000_0002)

@(private = "file")
Adapter :: struct {
	host:     ^Sdl_Host,
	ctx:      runtime.Context,
	mac:      ^ak.Macos_Subclassing_Adapter,
	ids:      map[ak.Node_Id]Id,
	live:     string,
	live_off: bool,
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
	case .Static_Text, .Status, .Banner:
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
	}
	return .Unknown
}

@(private = "file")
is_text :: proc(role: Role) -> bool {
	return role == .Text_Field || role == .Text_Area || role == .Combobox
}

@(private = "file")
clickable :: proc(role: Role) -> bool {
	#partial switch role {
	case .Button,
	     .Link,
	     .Checkbox,
	     .Switch,
	     .Radio,
	     .Tab,
	     .Menu_Item,
	     .Option,
	     .Combobox,
	     .Text_Field,
	     .Text_Area,
	     .Password_Field:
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
}

@(private = "file")
run_id :: proc(key: ak.Node_Id, run_number: int) -> ak.Node_Id {
	return ak.Node_Id(a11y_mix(u64(key), u64(run_number)))
}

@(private = "file")
text_runs :: proc(key: ak.Node_Id, value: string) -> []Run {
	runs := make([dynamic]Run, 0, 4, context.temp_allocator)

	run_start := 0
	for byte_idx := 0; byte_idx < len(value); byte_idx += 1 {
		if value[byte_idx] != '\n' do continue

		line_run := Run{run_id(key, len(runs) + 1), run_start, value[run_start:byte_idx + 1]}
		append(&runs, line_run)
		run_start = byte_idx + 1
	}

	last_run := Run{run_id(key, len(runs) + 1), run_start, value[run_start:]}
	append(&runs, last_run)
	return runs[:]
}

@(private = "file")
text_pos :: proc(runs: []Run, byte_offset: int) -> ak.Text_Position {
	for run, run_idx in runs {
		run_end := run.start + len(run.text)
		is_last := run_idx == len(runs) - 1
		if byte_offset < run_end || is_last {
			offset_in_run := clamp(byte_offset - run.start, 0, len(run.text))
			character_index := utf8.rune_count(run.text[:offset_in_run])
			return {run.id, uint(character_index)}
		}
	}
	return {}
}

@(private = "file")
build_run :: proc(run: Run, bounds: Rect) -> ^ak.Node {
	node := ak.node_new(.Text_Run)
	ak.set_value(node, run.text)

	character_lengths := make([dynamic]u8, 0, len(run.text), context.temp_allocator)
	for byte_idx := 0; byte_idx < len(run.text); {
		_, rune_size := utf8.decode_rune(run.text[byte_idx:])
		append(&character_lengths, u8(rune_size))
		byte_idx += rune_size
	}
	ak.node_set_character_lengths(node, len(character_lengths), raw_data(character_lengths))

	if bounds.w > 0 && bounds.h > 0 {
		ak.node_set_bounds(node, ak_rect(bounds))
	}
	return node
}

@(private = "file")
build_node :: proc(
	adapter: ^Adapter,
	update: ^ak.Tree_Update,
	nodes: []A11y_Node,
	keys: []ak.Node_Id,
	children: [][dynamic]ak.Node_Id,
	node_idx: int,
) {
	source := &nodes[node_idx]
	key := keys[node_idx]
	role := source.role
	states := source.states
	disabled := .Disabled in states

	node := ak.node_new(ak_role(role))
	if role == .Static_Text {
		ak.set_value(node, source.label)
	} else {
		ak.set_label(node, source.label)
	}
	ak.set_role_description(node, source.role_name)
	ak.set_placeholder(node, source.placeholder)
	ak.set_keyboard_shortcut(node, source.shortcut)

	if source.rect.w > 0 && source.rect.h > 0 {
		ak.node_set_bounds(node, ak_rect(source.rect))
	}

	if disabled {
		ak.node_set_disabled(node)
	}
	if .Read_Only in states {
		ak.node_set_read_only(node)
	}
	if .Modal in states {
		ak.node_set_modal(node)
	}
	if .Invalid in states {
		ak.node_set_invalid(node, .True)
	}
	if .Focusable in states {
		ak.node_add_action(node, .Focus)
	}
	if clickable(role) && !disabled {
		ak.node_add_action(node, .Click)
	}

	#partial switch role {
	case .Checkbox, .Switch, .Radio:
		toggled: ak.Toggled = .False
		if .Checked in states {
			toggled = .True
		}
		if .Mixed in states {
			toggled = .Mixed
		}
		ak.node_set_toggled(node, toggled)
	case .Tab, .Option:
		ak.node_set_selected(node, .Selected in states || .Checked in states)
	case .Slider:
		ak.node_set_numeric_value(node, source.num)
		ak.node_set_min_numeric_value(node, source.min)
		ak.node_set_max_numeric_value(node, source.max)
		if !disabled {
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
	if .Expanded in states || .Collapsed in states || .Has_Popup in states {
		ak.node_set_expanded(node, .Expanded in states)
	}

	if source.active != 0 {
		for other, other_idx in nodes {
			if other.id == source.active {
				ak.node_set_active_descendant(node, keys[other_idx])
				break
			}
		}
	}

	if is_text(role) {
		ak.set_value(node, source.value)
		if !disabled && .Read_Only not_in states {
			ak.node_add_action(node, .Set_Value)
		}

		runs := text_runs(key, source.value)
		for run in runs {
			append(&children[node_idx], run.id)
			ak.tree_update_push_node(update, run.id, build_run(run, source.rect))
		}

		selection_anchor := text_pos(runs, int(source.sel_start))
		selection_focus := text_pos(runs, int(source.sel_end))
		ak.node_set_text_selection(node, {selection_anchor, selection_focus})
	}

	node_children := children[node_idx]
	if len(node_children) > 0 {
		ak.node_set_children(node, len(node_children), raw_data(node_children))
	}
	ak.tree_update_push_node(update, key, node)
}

@(private = "file")
build_tree :: proc(adapter: ^Adapter) -> ^ak.Tree_Update {
	nodes: []A11y_Node
	if adapter.host.out != nil {
		nodes = adapter.host.out.a11y
	}

	keys := make([]ak.Node_Id, len(nodes), context.temp_allocator)
	children := make([][dynamic]ak.Node_Id, len(nodes), context.temp_allocator)
	roots := make([dynamic]ak.Node_Id, 0, 8, context.temp_allocator)
	seen := make(map[ak.Node_Id]bool, len(nodes), context.temp_allocator)
	clear(&adapter.ids)

	focus := ROOT
	for &node, node_idx in nodes {
		key := ak.Node_Id(node.id)
		key_taken := key == 0 || key == ROOT || key == LIVE || key in seen
		if key_taken {
			parent_key: u64 = 1
			if node.parent >= 0 {
				parent_key = u64(keys[node.parent])
			}
			role_key := a11y_mix(parent_key, u64(node.role))
			key = ak.Node_Id(a11y_mix(role_key, u64(node_idx)))
		}

		keys[node_idx] = key
		seen[key] = true
		adapter.ids[key] = node.id
		children[node_idx] = make([dynamic]ak.Node_Id, 0, 0, context.temp_allocator)

		if node.parent >= 0 {
			append(&children[node.parent], key)
		} else {
			append(&roots, key)
		}

		if .Focused in node.states {
			focus = key
		}
	}
	append(&roots, LIVE)

	update := ak.tree_update_with_capacity_and_focus(uint(len(nodes) + 2), focus)

	info := ak.tree_info_new(ROOT)
	toolkit_name := "doui"
	ak.tree_info_set_toolkit_name_with_length(info, raw_data(toolkit_name), len(toolkit_name))
	ak.tree_update_set_tree_info(update, info)

	display_scale := f64(sdl.GetWindowDisplayScale(adapter.host.window))
	root := ak.node_new(.Window)
	ak.node_set_transform(root, ak.affine_scale(display_scale))
	ak.node_set_children(root, len(roots), raw_data(roots))
	ak.tree_update_push_node(update, ROOT, root)

	live_text := adapter.live
	if adapter.live_off {
		live_text = ""
	}
	live := ak.node_new(.Label)
	ak.node_set_live(live, .Polite)
	ak.set_value(live, live_text)
	ak.tree_update_push_node(update, LIVE, live)

	for _, node_idx in nodes {
		build_node(adapter, update, nodes, keys, children, node_idx)
	}
	return update
}

@(private = "file")
tree_factory :: proc "c" (data: rawptr) -> ^ak.Tree_Update {
	adapter := (^Adapter)(data)
	context = adapter.ctx
	return build_tree(adapter)
}

@(private = "file")
on_action :: proc "c" (request: ^ak.Action_Request, data: rawptr) {
	adapter := (^Adapter)(data)
	context = adapter.ctx
	defer ak.action_request_free(request)

	id, ok := adapter.ids[request.target_node]
	if !ok do return

	ui := &adapter.host.ui
	#partial switch request.action {
	case .Click, .Expand, .Collapse:
		input_a11y(ui, id, .Press)
	case .Focus:
		input_a11y(ui, id, .Focus)
	case .Increment:
		input_a11y(ui, id, .Increment)
	case .Decrement:
		input_a11y(ui, id, .Decrement)
	case .Show_Context_Menu:
		input_a11y(ui, id, .Show_Menu)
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
	wake_frame(adapter.host)
}

@(private = "file")
push :: proc(adapter: ^Adapter) {
	if events := ak.macos_subclassing_adapter_update_if_active(adapter.mac, tree_factory, adapter); events != nil {
		ak.macos_queued_events_raise(events)
	}
}

a11y_attach :: proc(host: ^Sdl_Host) {
	props := sdl.GetWindowProperties(host.window)
	window := sdl.GetPointerProperty(props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil)
	if window == nil do return

	adapter := new(Adapter)
	adapter.host = host
	adapter.ctx = context
	host.a11y = adapter

	ak.macos_add_focus_forwarder_to_window_class("SDL3Window")
	adapter.mac = ak.macos_subclassing_adapter_for_window(window, tree_factory, adapter, on_action, adapter)

	if .INPUT_FOCUS in sdl.GetWindowFlags(host.window) {
		a11y_window_focus(host, true)
	}
}

a11y_detach :: proc(host: ^Sdl_Host) {
	adapter := (^Adapter)(host.a11y)
	if adapter == nil do return

	if adapter.mac != nil {
		ak.macos_subclassing_adapter_free(adapter.mac)
	}
	delete(adapter.ids)
	delete(adapter.live)
	free(adapter)
	host.a11y = nil
}

a11y_window_focus :: proc(host: ^Sdl_Host, focused: bool) {
	adapter := (^Adapter)(host.a11y)
	if adapter == nil || adapter.mac == nil do return

	if events := ak.macos_subclassing_adapter_update_view_focus_state(adapter.mac, focused); events != nil {
		ak.macos_queued_events_raise(events)
	}
}

a11y_update :: proc(host: ^Sdl_Host) {
	adapter := (^Adapter)(host.a11y)
	if adapter == nil || adapter.mac == nil || host.out == nil do return

	for message in host.announce {
		if message == adapter.live {
			adapter.live_off = true
			push(adapter)
			adapter.live_off = false
		}

		delete(adapter.live)
		adapter.live = strings.clone(message)
		push(adapter)
	}

	if len(host.announce) == 0 {
		push(adapter)
	}
}

package accesskit

import "core:c"

foreign import lib {"system:AppKit.framework", "system:Foundation.framework"}

Node_Id :: u64

Node :: struct {}
Tree_Update :: struct {}
Tree_Info :: struct {}
Macos_Subclassing_Adapter :: struct {}
Macos_Queued_Events :: struct {}

Role :: enum u8 {
	Unknown              = 0,
	Text_Run             = 1,
	Label                = 3,
	Image                = 4,
	Link                 = 5,
	List_Box_Option      = 10,
	Menu_Item            = 11,
	Generic_Container    = 14,
	Check_Box            = 15,
	Radio_Button         = 16,
	Text_Input           = 17,
	Button               = 18,
	Switch               = 29,
	Menu                 = 30,
	Multiline_Text_Input = 31,
	Password_Input       = 40,
	Combo_Box            = 56,
	Dialog               = 66,
	Group                = 78,
	Heading              = 80,
	List_Box             = 87,
	Menu_Bar             = 93,
	Radio_Group          = 102,
	Scroll_View          = 108,
	Slider               = 113,
	Splitter             = 115,
	Tab                  = 120,
	Tab_List             = 121,
	Tab_Panel            = 122,
	Toolbar              = 127,
	Tooltip              = 128,
	Window               = 133,
}

Action :: enum u8 {
	Click,
	Focus,
	Blur,
	Collapse,
	Expand,
	Custom_Action,
	Decrement,
	Increment,
	Hide_Tooltip,
	Show_Tooltip,
	Replace_Selected_Text,
	Scroll_Down,
	Scroll_Left,
	Scroll_Right,
	Scroll_Up,
	Scroll_Into_View,
	Scroll_To_Point,
	Set_Scroll_Offset,
	Set_Text_Selection,
	Set_Sequential_Focus_Navigation_Starting_Point,
	Set_Value,
	Show_Context_Menu,
}

Toggled :: enum u8 {
	False,
	True,
	Mixed,
}

Invalid :: enum u8 {
	True,
	Grammar,
	Spelling,
}

Live :: enum u8 {
	Off,
	Polite,
	Assertive,
}

Has_Popup :: enum u8 {
	Menu,
	Listbox,
	Tree,
	Grid,
	Dialog,
}

Rect :: struct {
	x0, y0, x1, y1: f64,
}

Point :: struct {
	x, y: f64,
}

Affine :: struct {
	m: [6]f64,
}

Tree_Id :: struct {
	bytes: [16]u8,
}

Text_Position :: struct {
	node:            Node_Id,
	character_index: c.size_t,
}

Text_Selection :: struct {
	anchor: Text_Position,
	focus:  Text_Position,
}

Action_Data_Tag :: enum c.int {
	Custom_Action,
	Value,
	Numeric_Value,
	Scroll_Unit,
	Scroll_Hint,
	Scroll_To_Point,
	Set_Scroll_Offset,
	Set_Text_Selection,
}

Action_Data :: struct {
	tag:     Action_Data_Tag,
	using _: struct #raw_union {
		custom_action:      i32,
		value:              cstring,
		numeric_value:      f64,
		scroll_unit:        u8,
		scroll_hint:        u8,
		scroll_to_point:    Point,
		set_scroll_offset:  Point,
		set_text_selection: Text_Selection,
	},
}

Opt_Action_Data :: struct {
	has_value: bool,
	value:     Action_Data,
}

Action_Request :: struct {
	action:      Action,
	target_tree: Tree_Id,
	target_node: Node_Id,
	data:        Opt_Action_Data,
}

Tree_Update_Factory :: #type proc "c" (userdata: rawptr) -> ^Tree_Update
Activation_Handler :: #type proc "c" (userdata: rawptr) -> ^Tree_Update
Action_Handler :: #type proc "c" (request: ^Action_Request, userdata: rawptr)

@(default_calling_convention = "c", link_prefix = "accesskit_")
foreign lib {
	node_new :: proc(role: Role) -> ^Node ---
	node_free :: proc(node: ^Node) ---
	node_add_action :: proc(node: ^Node, action: Action) ---
	node_set_hidden :: proc(node: ^Node) ---
	node_set_modal :: proc(node: ^Node) ---
	node_set_read_only :: proc(node: ^Node) ---
	node_set_invalid :: proc(node: ^Node, value: Invalid) ---
	node_set_disabled :: proc(node: ^Node) ---
	node_set_children :: proc(node: ^Node, length: c.size_t, values: [^]Node_Id) ---
	node_push_child :: proc(node: ^Node, child: Node_Id) ---
	node_set_active_descendant :: proc(node: ^Node, value: Node_Id) ---
	node_set_label_with_length :: proc(node: ^Node, value: [^]u8, length: c.size_t) ---
	node_set_description_with_length :: proc(node: ^Node, value: [^]u8, length: c.size_t) ---
	node_set_role_description_with_length :: proc(node: ^Node, value: [^]u8, length: c.size_t) ---
	node_set_value_with_length :: proc(node: ^Node, value: [^]u8, length: c.size_t) ---
	node_set_placeholder_with_length :: proc(node: ^Node, value: [^]u8, length: c.size_t) ---
	node_set_keyboard_shortcut_with_length :: proc(node: ^Node, value: [^]u8, length: c.size_t) ---
	node_set_numeric_value :: proc(node: ^Node, value: f64) ---
	node_set_min_numeric_value :: proc(node: ^Node, value: f64) ---
	node_set_max_numeric_value :: proc(node: ^Node, value: f64) ---
	node_set_numeric_value_step :: proc(node: ^Node, value: f64) ---
	node_set_level :: proc(node: ^Node, value: c.size_t) ---
	node_set_character_lengths :: proc(node: ^Node, length: c.size_t, values: [^]u8) ---
	node_set_word_starts :: proc(node: ^Node, length: c.size_t, values: [^]u8) ---
	node_set_expanded :: proc(node: ^Node, value: bool) ---
	node_set_selected :: proc(node: ^Node, value: bool) ---
	node_set_toggled :: proc(node: ^Node, value: Toggled) ---
	node_set_live :: proc(node: ^Node, value: Live) ---
	node_set_has_popup :: proc(node: ^Node, value: Has_Popup) ---
	node_set_transform :: proc(node: ^Node, value: Affine) ---
	node_set_bounds :: proc(node: ^Node, value: Rect) ---
	node_set_text_selection :: proc(node: ^Node, value: Text_Selection) ---

	tree_info_new :: proc(root: Node_Id) -> ^Tree_Info ---
	tree_info_set_toolkit_name_with_length :: proc(tree: ^Tree_Info, name: [^]u8, length: c.size_t) ---

	tree_update_with_capacity_and_focus :: proc(capacity: c.size_t, focus: Node_Id) -> ^Tree_Update ---
	tree_update_push_node :: proc(update: ^Tree_Update, id: Node_Id, node: ^Node) ---
	tree_update_set_tree_info :: proc(update: ^Tree_Update, tree: ^Tree_Info) ---

	action_request_free :: proc(request: ^Action_Request) ---
	affine_scale :: proc(s: f64) -> Affine ---
}

@(default_calling_convention = "c", link_prefix = "accesskit_")
foreign lib {
	macos_queued_events_raise :: proc(events: ^Macos_Queued_Events) ---
	macos_subclassing_adapter_for_window :: proc(window: rawptr, activation: Activation_Handler, activation_data: rawptr, action: Action_Handler, action_data: rawptr) -> ^Macos_Subclassing_Adapter ---
	macos_subclassing_adapter_free :: proc(adapter: ^Macos_Subclassing_Adapter) ---
	macos_subclassing_adapter_update_if_active :: proc(adapter: ^Macos_Subclassing_Adapter, factory: Tree_Update_Factory, data: rawptr) -> ^Macos_Queued_Events ---
	macos_subclassing_adapter_update_view_focus_state :: proc(adapter: ^Macos_Subclassing_Adapter, focused: bool) -> ^Macos_Queued_Events ---
	macos_add_focus_forwarder_to_window_class :: proc(class_name: cstring) ---
}

set_label :: proc(node: ^Node, text: string) {
	if len(text) > 0 {
		node_set_label_with_length(node, raw_data(text), len(text))
	}
}

@(private)
empty := [1]u8{}

set_value :: proc(node: ^Node, text: string) {
	if len(text) == 0 {
		node_set_value_with_length(node, &empty[0], 0)
		return
	}
	node_set_value_with_length(node, raw_data(text), len(text))
}

set_description :: proc(node: ^Node, text: string) {
	if len(text) > 0 {
		node_set_description_with_length(node, raw_data(text), len(text))
	}
}

set_role_description :: proc(node: ^Node, text: string) {
	if len(text) > 0 {
		node_set_role_description_with_length(node, raw_data(text), len(text))
	}
}

set_placeholder :: proc(node: ^Node, text: string) {
	if len(text) > 0 {
		node_set_placeholder_with_length(node, raw_data(text), len(text))
	}
}

set_keyboard_shortcut :: proc(node: ^Node, text: string) {
	if len(text) > 0 {
		node_set_keyboard_shortcut_with_length(node, raw_data(text), len(text))
	}
}

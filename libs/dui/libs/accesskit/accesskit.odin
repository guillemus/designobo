package accesskit

import "core:c"

// The library itself is in dui's libdui; these are what it needs from the system.
when ODIN_OS == .Darwin {
	foreign import lib {"system:AppKit.framework", "system:Foundation.framework"}
} else when ODIN_OS == .Windows {
	// Its Windows crates name the system DLLs they call themselves (raw-dylib).
	foreign import lib "system:kernel32.lib"
} else {
	foreign import lib "system:c"
}

Node_Id :: u64

Node :: struct {}
Tree_Update :: struct {}
Tree_Info :: struct {}
Macos_Subclassing_Adapter :: struct {}
Macos_Queued_Events :: struct {}

Role :: enum u8 {
	Unknown              = 0,
	Text_Run             = 1,
	Cell                 = 2,
	Label                = 3,
	Image                = 4,
	Link                 = 5,
	Row                  = 6,
	Tree_Item            = 9,
	List_Box_Option      = 10,
	Menu_Item            = 11,
	Paragraph            = 13,
	Generic_Container    = 14,
	Check_Box            = 15,
	Radio_Button         = 16,
	Text_Input           = 17,
	Button               = 18,
	Row_Header           = 21,
	Column_Header        = 22,
	Table                = 25,
	Switch               = 29,
	Menu                 = 30,
	Multiline_Text_Input = 31,
	Search_Input         = 32,
	Password_Input       = 40,
	Alert                = 44,
	Article              = 47,
	Banner               = 49,
	Combo_Box            = 56,
	Editable_Combo_Box   = 57,
	Complementary        = 58,
	Content_Deletion     = 60,
	Content_Insertion    = 61,
	Content_Info         = 62,
	Dialog               = 66,
	Form                 = 75,
	Grid                 = 76,
	Grid_Cell            = 77,
	Group                = 78,
	Heading              = 80,
	List_Box             = 87,
	Log                  = 88,
	Main                 = 89,
	Menu_Bar             = 93,
	Navigation           = 98,
	Menu_Item_Radio      = 95,
	Meter                = 97,
	Progress_Indicator   = 101,
	Radio_Group          = 102,
	Region               = 103,
	Scroll_Bar           = 107,
	Scroll_View          = 108,
	Search               = 109,
	Slider               = 113,
	Spin_Button          = 114,
	Splitter             = 115,
	Status               = 116,
	Tab                  = 120,
	Tab_List             = 121,
	Tab_Panel            = 122,
	Timer                = 125,
	Toolbar              = 127,
	Tooltip              = 128,
	Tree                 = 129,
	Tree_Grid            = 130,
	Web_View             = 132,
	Window               = 133,
}

Text_Direction :: enum u8 {
	Left_To_Right,
	Right_To_Left,
	Top_To_Bottom,
	Bottom_To_Top,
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

Orientation :: enum u8 {
	Horizontal,
	Vertical,
}

Invalid :: enum u8 {
	True,
	Grammar,
	Spelling,
}

Sort_Direction :: enum u8 {
	Ascending,
	Descending,
	Other,
}

Live :: enum u8 {
	Off,
	Polite,
	Assertive,
}

Aria_Current :: enum u8 {
	False,
	True,
	Page,
	Step,
	Location,
	Date,
	Time,
}

Auto_Complete :: enum u8 {
	Inline,
	List,
	Both,
}

Custom_Action :: struct {}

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
	node_set_busy :: proc(node: ^Node) ---
	node_set_orientation :: proc(node: ^Node, value: Orientation) ---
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
	node_set_author_id_with_length :: proc(node: ^Node, value: [^]u8, length: c.size_t) ---
	node_set_min_numeric_value :: proc(node: ^Node, value: f64) ---
	node_set_max_numeric_value :: proc(node: ^Node, value: f64) ---
	node_set_numeric_value_step :: proc(node: ^Node, value: f64) ---
	node_set_level :: proc(node: ^Node, value: c.size_t) ---
	node_set_position_in_set :: proc(node: ^Node, value: c.size_t) ---
	node_set_size_of_set :: proc(node: ^Node, value: c.size_t) ---
	node_set_row_count :: proc(node: ^Node, value: c.size_t) ---
	node_set_column_count :: proc(node: ^Node, value: c.size_t) ---
	node_set_row_index :: proc(node: ^Node, value: c.size_t) ---
	node_set_column_index :: proc(node: ^Node, value: c.size_t) ---
	node_set_row_span :: proc(node: ^Node, value: c.size_t) ---
	node_set_column_span :: proc(node: ^Node, value: c.size_t) ---
	node_set_sort_direction :: proc(node: ^Node, value: Sort_Direction) ---
	node_set_character_lengths :: proc(node: ^Node, length: c.size_t, values: [^]u8) ---
	node_set_word_starts :: proc(node: ^Node, length: c.size_t, values: [^]u8) ---
	node_set_expanded :: proc(node: ^Node, value: bool) ---
	node_set_multiselectable :: proc(node: ^Node) ---
	node_set_selected :: proc(node: ^Node, value: bool) ---
	node_set_toggled :: proc(node: ^Node, value: Toggled) ---
	node_set_live :: proc(node: ^Node, value: Live) ---
	node_set_has_popup :: proc(node: ^Node, value: Has_Popup) ---
	node_set_transform :: proc(node: ^Node, value: Affine) ---
	node_set_bounds :: proc(node: ^Node, value: Rect) ---
	node_set_text_selection :: proc(node: ^Node, value: Text_Selection) ---
	node_set_required :: proc(node: ^Node) ---
	node_push_labelled_by :: proc(node: ^Node, item: Node_Id) ---
	node_push_described_by :: proc(node: ^Node, item: Node_Id) ---
	node_push_controlled :: proc(node: ^Node, item: Node_Id) ---
	node_push_owned :: proc(node: ^Node, item: Node_Id) ---
	node_set_error_message :: proc(node: ^Node, value: Node_Id) ---
	node_set_aria_current :: proc(node: ^Node, value: Aria_Current) ---
	node_set_auto_complete :: proc(node: ^Node, value: Auto_Complete) ---
	node_set_character_positions :: proc(node: ^Node, length: c.size_t, values: [^]f32) ---
	node_set_character_widths :: proc(node: ^Node, length: c.size_t, values: [^]f32) ---
	node_set_text_direction :: proc(node: ^Node, value: Text_Direction) ---
	node_set_scroll_y :: proc(node: ^Node, value: f64) ---
	node_set_scroll_y_min :: proc(node: ^Node, value: f64) ---
	node_set_scroll_y_max :: proc(node: ^Node, value: f64) ---
	node_set_state_description_with_length :: proc(node: ^Node, value: [^]u8, length: c.size_t) ---
	node_set_tooltip_with_length :: proc(node: ^Node, value: [^]u8, length: c.size_t) ---
	node_set_font_weight :: proc(node: ^Node, value: f32) ---
	node_set_live_atomic :: proc(node: ^Node) ---
	custom_action_new :: proc(id: i32) -> ^Custom_Action ---
	custom_action_set_description_with_length :: proc(action: ^Custom_Action, description: [^]u8, length: c.size_t) ---
	node_push_custom_action :: proc(node: ^Node, action: ^Custom_Action) ---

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

// The Linux (AT-SPI) adapter. It calls its handlers from its own thread.
Unix_Adapter :: struct {}
Deactivation_Handler :: #type proc "c" (userdata: rawptr)

@(default_calling_convention = "c", link_prefix = "accesskit_")
foreign lib {
	unix_adapter_new :: proc(activation: Activation_Handler, activation_data: rawptr, action: Action_Handler, action_data: rawptr, deactivation: Deactivation_Handler, deactivation_data: rawptr) -> ^Unix_Adapter ---
	unix_adapter_free :: proc(adapter: ^Unix_Adapter) ---
	unix_adapter_set_root_window_bounds :: proc(adapter: ^Unix_Adapter, outer, inner: Rect) ---
	unix_adapter_update_if_active :: proc(adapter: ^Unix_Adapter, factory: Tree_Update_Factory, data: rawptr) ---
	unix_adapter_update_window_focus_state :: proc(adapter: ^Unix_Adapter, focused: bool) ---
}

// The Windows (UI Automation) adapter. It subclasses the window, so it must come before the window
// is first shown, and follows its focus itself; it may call the action handler from another thread.
Windows_Subclassing_Adapter :: struct {}
Windows_Queued_Events :: struct {}

@(default_calling_convention = "c", link_prefix = "accesskit_")
foreign lib {
	windows_queued_events_raise :: proc(events: ^Windows_Queued_Events) ---
	windows_subclassing_adapter_new :: proc(hwnd: rawptr, activation: Activation_Handler, activation_data: rawptr, action: Action_Handler, action_data: rawptr) -> ^Windows_Subclassing_Adapter ---
	windows_subclassing_adapter_free :: proc(adapter: ^Windows_Subclassing_Adapter) ---
	windows_subclassing_adapter_update_if_active :: proc(adapter: ^Windows_Subclassing_Adapter, factory: Tree_Update_Factory, data: rawptr) -> ^Windows_Queued_Events ---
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

set_author_id :: proc(node: ^Node, text: string) {
	node_set_author_id_with_length(node, raw_data(text), len(text))
}

set_keyboard_shortcut :: proc(node: ^Node, text: string) {
	if len(text) > 0 {
		node_set_keyboard_shortcut_with_length(node, raw_data(text), len(text))
	}
}

set_state_description :: proc(node: ^Node, text: string) {
	if len(text) > 0 {
		node_set_state_description_with_length(node, raw_data(text), len(text))
	}
}

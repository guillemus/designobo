package dui

import "core:mem"

Host :: struct {
	user:                rawptr,
	platform:            Platform,
	shape:               proc(
		user: rawptr,
		font: Font,
		size: f32,
		text: string,
		rtl: bool,
		out: ^Shaped,
	),
	clipboard_get:       proc(user: rawptr, allocator: mem.Allocator) -> string,
	clipboard_set:       proc(user: rawptr, text: string),
	// The X11/Wayland PRIMARY selection, used on linux.
	primary_get:         proc(user: rawptr, allocator: mem.Allocator) -> string,
	primary_set:         proc(user: rawptr, text: string),
	clipboard_set_html:  proc(user: rawptr, text, html: string),
	clipboard_files:     proc(user: rawptr, allocator: mem.Allocator) -> []string,
	clipboard_count:     proc(user: rawptr) -> int,
	// Images as encoded bytes with their MIME type ("image/png", "image/tiff"...).
	clipboard_image:     proc(
		user: rawptr,
		allocator: mem.Allocator,
	) -> (
		bytes: []u8,
		mime: string,
	),
	clipboard_set_image: proc(user: rawptr, bytes: []u8, mime: string),
	file_panel:          proc(user: rawptr, panel: File_Panel),
	image:               proc(user: rawptr, src: string) -> Image_Info,
	wake:                proc(user: rawptr),
	// Opens the Mac Substitutions panel from a field's context menu.
	substitutions_panel: proc(user: rawptr),
	native_menus:        bool,
	number:              Number_Format,
}

Cluster :: struct {
	offset: i32,
	x:      f32,
	w:      f32,
}

Wrap_Seg :: struct {
	first:     i32,
	next:      i32,
	start_x:   f32,
	vis_right: f32,
}

Shaped :: struct {
	width:      f32,
	ascent:     f32,
	descent:    f32,
	// Measured once, as wrapping needs them (wrap_para): the widest word, one-line extent,
	// trailing-space-trimmed width, and clusters[0].x.
	max_word:   f32,
	extent:     f32,
	trim_width: f32,
	x0:         f32,
	clusters:   [dynamic]Cluster,
	levels:     [dynamic]u8,
	segs:       [dynamic]Wrap_Seg,
	level:      u8,
	rtl:        bool,
	bidi:       bool,
	pending:    bool,
	measured:   bool,
}

Shape_Fast_Slot :: struct {
	key:   u64,
	entry: ^Shape_Entry,
}

// active: a field that takes composition is focused. text: something else wants typed text
// (typeahead). secure: a password field is focused. reset: drop the IME's marked text.
Ime :: struct {
	active: bool,
	rect:   Rect,
	text:   bool,
	secure: bool,
	reset:  bool,
}

Output :: struct {
	commands:     []Command,
	cursor:       Cursor,
	ime:          Ime,
	wake_at:      f64,
	rerun:        bool,
	// next_frame was called: another frame as soon as the window can show one.
	next_frame:   bool,
	changed:      bool,
	a11y:         []A11y_Node,
	a11y_changed: bool,
	a11y_focus:   Id,
	announce:     []Announcement,
	selection:    Selection_Note,
	title:        string,
	clear_color:  Color,
	menu:         ^Native_Menu,
	hide_pointer: bool,
	has_gpu:      bool,
}

Node_Kind :: enum u8 {
	Box,
	Text,
}

Node_Flag :: enum u8 {
	Clickable,
	Focusable,
	Hit,
	Layer,
	Scroll_X,
	Scroll_Y,
	Disabled,
	No_Tab,
	Text_Input,
	Selectable,
	Roving_Item,
	Autofocus,
	Modal,
	Grid,
	Fill_Grid,
	Context_Target,
	Clip,
	Hidden_A11y,
	No_Blur,
	Inert,
	Culled,
	Intrinsic,
	Region,
	No_Click_Focus,
	Destructive,
	Focus_Disabled,
	Drag_Only,
	Drags,
	Truncated,
	Default,
	Rows,
}

Node_Flags :: bit_set[Node_Flag;u32]

Node_Bit :: enum u8 {
	Wrap,
	Clip,
	Border_Above,
	Selectable,
	Select_Text,
	Has_Bounds,
	Has_Transform,
	Has_Transition,
	Has_Shadow,
	Has_Gradient,
	Has_Tint,
	Has_Image,
	Has_Svg,
	Has_Border_Sides,
	Has_Opacity,
	Has_Draw,
	Has_Disabled_Look,
	Has_Focus_Look,
	Has_Translate,
	Has_Material,
	Has_Scroll,
	Has_Label,
	Has_Size_Trans,
	Has_Pos_Trans,
	Memo_Hit,
	Memo_Record,
}

Node_Bits :: bit_set[Node_Bit;u32]

@(private)
SPECIAL_PAINT_BITS :: Node_Bits {
	.Has_Transform,
	.Has_Opacity,
	.Has_Shadow,
	.Has_Gradient,
	.Has_Tint,
	.Has_Image,
	.Has_Svg,
	.Has_Border_Sides,
	.Border_Above,
	.Has_Draw,
	.Has_Material,
}

Node :: struct {
	// Cache line 0 (64 bytes): Tree topology + hot layout inputs
	first:        i32,
	next:         i32,
	parent:       i32,
	last:         i32,
	end:          i32,
	flags:        Node_Flags,
	bits:         Node_Bits,
	kind:         Node_Kind,
	dir:          Dir,
	align:        Align,
	justify:      Justify,
	position:     Position,
	width_kind:   Size_Kind,
	height_kind:  Size_Kind,
	text_align:   Align,
	width_val:    f32,
	height_val:   f32,
	gap:          f32,
	pad:          Pad,

	// Cache line 1 (64 bytes): Layout results + identity + hot paint + sidecar indices
	x, y, w, h:   f32,
	min_s, pref_s: f32,
	id:           Id,
	fill:         Color,
	border:       Color,
	radius:       f32,
	border_width: f32,
	extra_idx:    i32,
	text_idx:     i32,
	a11y_idx:     i32,
	cursor:       Cursor,
	role:         Role,
	_pad0:        u16,
}

#assert(size_of(Node) == 128)

Node_Text :: struct {
	text:   string,
	style:  Text_Style,
	layout: ^Text_Layout,
	spans:  []Span,
	rich:   ^Rich_Layout,
	sel_lo: i32,
	sel_hi: i32,
}

Node_Extra :: struct {
	min_w, max_w: f32,
	min_h, max_h: f32,
	shadow:       Shadow,
	gradient:     Gradient,
	tint:         Color,
	opacity:      f32,
	border_sides: Pad,
	border_style: Border_Style,
	material:     Material,
	fit:          Fit,
	image:        string,
	svg:          string,
	style:        Text_Style,
	label:        string,
	translate:    Vec2,
	offset:       Vec2,
	anchor:       Vec2,
	pivot:        Vec2,
	transform:    Transform,
	transition:   Transition,
	span:         i32,
	row_gap:      f32,
	fill_min:     f32,
	columns:      []Size,
	tracks:       []f32,
	row_heights:  []f32,
	grid_run:     i32,
	grid_column:  i32,
	scroll:       Vec2,
	content_w:    f32,
	content_h:    f32,
	natural_w:    f32,
	natural_h:    f32,
	cull_width:   f32,
	cull_first:   i32,
	cull_count:   i32,
	draw:         proc(ui: ^UI, node: ^Node),
	draw_data:    rawptr,
}

// What a painted node was last frame (prev.odin). The last three fields are what culling
// remembers of it (Remembered).
Prev :: struct {
	id:            Id,
	parent:        Id,
	scroller:      Id,
	rect:          Rect,
	clip:          Rect,
	scroll_offset: Vec2,
	parent_width:  f32,
	flags:         Node_Flags,
	frame:         i32,
	cursor:        Cursor,
}

Remembered :: struct {
	rect:          Rect,
	clip:          Rect,
	scroll_offset: Vec2,
	scroller:      Id,
	parent_width:  f32,
}

Remembered_Group :: struct {
	clip:          Rect,
	scroll_offset: Vec2,
	scroller:      Id,
	parent_width:  f32,
}

Remembered_Item :: struct {
	id:    Id,
	rect:  Rect,
	group: i32,
	_pad:  i32,
}

Cull_Ctx :: struct {
	parent_idx:      i32,
	parent_width:    f32,
	parent_gap:      f32,
	scroll_offset:   Vec2,
	scroller:        Id,
	parent_checked:  bool,
	parent_ok:       bool,
	in_rows:         bool,
	is_plain_column: bool,
	is_grid:         bool,
}

Cull_Item :: struct {
	id:      Id,
	rect:    Rect,
	width:   Size,
	rem_idx: i32,
}

Grid_Run :: struct {
	columns:        []f32,
	rows_height:    f32,
	pending_height: f32,
	pending:        i32,
	rows:           i32,
}

Hit :: struct {
	id:     Id,
	rect:   Rect,
	flags:  Node_Flags,
	radius: f32,
	// Its Hit_Frame: rect is in that frame's coordinates. 0 is the window's.
	frame:  i32,
}

// The coordinates of a transformed box (Box.transform) and what is in it.
Hit_Frame :: struct {
	// From the window to the frame, and back.
	inverse: Mat3,
	world:   Mat3,
	// The clips from outside the frame, as upright bounds in the window.
	clip:    Rect,
}

Pointer :: struct {
	// Where the pointer is and whether it moved since the last frame. Read them with pointer_pos
	// and pointer_moved, so dui knows the frame follows the pointer.
	raw_pos:           Vec2,
	inside:            bool,
	down:              [Mouse_Button]bool,
	pressed:           [Mouse_Button]bool,
	released:          [Mouse_Button]bool,
	press_pos:         Vec2,
	clicks:            int,
	last_press_time:   f64,
	last_press_pos:    Vec2,
	last_press_button: Mouse_Button,
	last_press_hot:    Id,
	cancelled:         bool,
	long_fired:        bool,
	ctrl_click:        bool,
	typing:            bool,
	wheel:             Vec2,
	wheel_precise:     bool,
	zoom:              f32,
	pinch:             Pinch_Phase,
	// Zoom since the pinch began, 0 when none is under way.
	pinch_scale:       f32,
	raw_moved:         bool,
	first_mouse:       bool,
}

Event_Kind :: enum u8 {
	Key,
	Text,
	Compose,
	A11y,
	Drop_Text,
}

Event :: struct {
	kind:       Event_Kind,
	key:        Key,
	mods:       Mods,
	repeat:     bool,
	text:       string,
	cursor:     int,
	handled:    bool,
	target:     Id,
	action:     A11y_Action,
	value:      f64,
	carries:    u8,
	pos:        Vec2,
	// A Cmd+. on a Mac, delivered as Escape; shortcuts for Cmd+. still match it.
	cmd_period: bool,
	code:       Key,
	// The key Shift types on the current layout, so Cmd-/ matches Cmd-Shift-7 on German.
	shifted:    Key,
	// Compose: bytes the IME highlights after cursor, such as the clause being converted.
	selected:   int,
}

Focus_Entry :: struct {
	id:    Id,
	node:  i32,
	trap:  Id,
	group: Id,
	stop:  bool,
	tab:   bool,
}

Layer :: struct {
	node:        i32,
	id:          Id,
	anchor:      Anchor,
	modal:       bool,
	dismissable: bool,
	menu:        bool,
	autofocus:   bool,
	keep_focus:  bool,
	order:       u64,
	opened:      u64,
	focus_last:  bool,
}

Layer_Prev :: struct {
	id:          Id,
	anchor:      Id,
	dismissable: bool,
	menu:        bool,
	keep_focus:  bool,
	modal:       bool,
	opened:      u64,
}

Anchor_Mode :: enum u8 {
	Rect,
	Point,
	Fill,
}

Placement :: enum u8 {
	Default,
	Flip,
	Shift,
	Flip_Shift,
}

Anchor :: struct {
	mode:        Anchor_Mode,
	to:          Id,
	rect:        Rect,
	side:        Side,
	align:       Align,
	offset:      f32,
	cross:       f32,
	match_width: bool,
	placement:   Placement,
}

Drag :: struct {
	source:    Id,
	active:    bool,
	start:     Vec2,
	type:      typeid,
	payload:   [64]u8,
	size:      int,
	over:      Id,
	grab:      Vec2,
	rect:      Rect,
	dropped:   bool,
	cancelled: bool,
	hide:      bool,
	custom:    bool,
	lock:      [2]bool,
	bounds:    Rect,
	painted:   Rect,
	pending:   Drag_Pending,
	spring:    Id,
	spring_at: f64,
}

Drag_Miss :: struct {
	type:    typeid,
	payload: [64]u8,
	at:      Vec2,
	frame:   u64,
	live:    bool,
}

Drag_Pending :: struct {
	source:    Id,
	press:     Vec2,
	type:      typeid,
	payload:   [64]u8,
	size:      int,
	threshold: f32,
	frame:     u64,
}

UI :: struct {
	host:                   Host,
	styles:                 Styles,
	fonts:                  Font_Set,
	prefers_dark:           bool,
	// The window shows the system material behind boxes with a material; see_through while it does.
	vibrancy:               bool,
	see_through:            bool,
	locale:                 Locale,
	// Right-to-left layout: rows run right to left and horizontal arrow keys swap.
	rtl:                    bool,
	allocator:              mem.Allocator,
	arena:                  Arena,
	temp:                   mem.Allocator,
	str_cur:                [^]u8,
	str_rem:                int,
	tl_cur:                 [^]Text_Layout,
	tl_rem:                 int,
	frame:                  u64,
	time:                   f64,
	size:                   Vec2,
	density:                f32,
	in_frame:               bool,
	nodes:                  [dynamic]Node,
	node_extras:            [dynamic]Node_Extra,
	node_texts:             [dynamic]Node_Text,
	node_a11ys:             [dynamic]A11y_Info,
	stack:                  [dynamic]i32,
	style_stack:            [dynamic]Text_Style,
	scopes:                 [dynamic]Id,
	seen:                   []Seen_Slot,
	seen_used:              int,
	seen_frame:             u32,
	traps:                  [dynamic]Id,
	groups:                 [dynamic]Id,
	layers:                 [dynamic]Layer,
	previous:               [dynamic]Prev,
	current:                [dynamic]Prev,
	prev_index:             map[Id]i32,
	prev_shift:             i32,
	prev_last:              Id,
	prev_last_at:           i32,
	hits:                   [dynamic]Hit,
	prev_hits:              [dynamic]Hit,
	frames:                 [dynamic]Hit_Frame,
	prev_frames:            [dynamic]Hit_Frame,
	paint_frame:            i32,
	paint_world:            Mat3,
	paint_clip:             Rect,
	states:                 map[Id]State_Entry,
	box_motion_count:       i32,
	shapes:                 map[u64]^Shape_Entry,
	shape_free:             [dynamic]^Shape_Entry,
	shape_fast:             []Shape_Fast_Slot,
	memos:                  map[Id]^Memo_Cache,
	memo_stack:             [dynamic]Memo_Frame,
	pointer:                Pointer,
	pending:                [dynamic]Event,
	events:                 [dynamic]Event,
	pending_text:           [dynamic]u8,
	held:                   [dynamic]Event,
	held_text:              [dynamic]u8,
	chain:                  [dynamic]Id,
	hot:                    Id,
	watch:                  Pointer_Watch,
	active:                 Id,
	active_button:          Mouse_Button,
	right_target:           Id,
	right_click:            Id,
	wheel_target:           Id,
	focus:                  Id,
	focus_visible:          bool,
	keyboard_mode:          bool,
	focus_by_key:           bool,
	window_focused:         bool,
	focus_order:            [dynamic]Focus_Entry,
	focus_before:           Id,
	focus_ancestors_for:    Id,
	focus_ancestors:        [dynamic]Id,
	dismissed:              [dynamic]Id,
	open_layers:            [dynamic]Layer_Prev,
	commands:               [dynamic]Command,
	has_gpu_region:         bool,
	last_hash:              u64,
	carry_changed:          bool,
	repaint:                bool,
	// For tests: run the frames a pointer move would have skipped, and count in
	// Stats.wrong_skips each one that shows something else than the frame before it.
	check_skips:            bool,
	drawing_region:         Id,
	drawing_region_rect:    Rect,
	carry_a11y:             bool,
	a11y:                   [dynamic]A11y_Node,
	a11y_hashes:            [dynamic]u64,
	a11y_hash:              u64,
	live_seen:              map[Id]u64,
	live_rows:              map[u64]Id,
	a11y_modal:             i32,
	a11y_menus:             map[i32]i32,
	a11y_press:             Id,
	a11y_press_quiet:       bool,
	a11y_step:              int,
	a11y_step_id:           Id,
	a11y_value_id:          Id,
	a11y_expand_id:         Id,
	a11y_expand:            bool,
	a11y_value:             string,
	a11y_select_id:         Id,
	a11y_select:            [2]int,
	a11y_insert_id:         Id,
	a11y_insert:            string,
	a11y_cancel:            Id,
	a11y_custom_id:         Id,
	a11y_custom:            string,
	announce:               [dynamic]Announcement,
	selection_note:         Selection_Note,
	title:                  string,
	wake_at:                f64,
	next_frame:             bool,
	dirty:                  bool,
	cursor:                 Cursor,
	drag_over:              bool,
	drag_over_pos:          Vec2,
	drag_over_cursor:       Cursor,
	ime:                    Ime,
	drag:                   Drag,
	last_id:                Id,
	last_node:              i32,
	tooltip:                Tooltip_State,
	typeahead:              [dynamic]u8,
	typeahead_time:         f64,
	clipboard_buffer:       [dynamic]u8,
	kill_ring:              [dynamic]u8,
	edit_target:            Id,
	// The focused region taking text this frame and last, which shortcuts treat as a text field.
	text_region:            Id,
	text_region_last:       Id,
	edit_caps:              Edit_Commands,
	edit_queued:            Maybe(Edit_Command),
	focus_restore:          Id,
	focus_dropped:          Id,
	focus_dropped_frame:    u64,
	focus_fallback:         Id,
	out:                    Output,
	reruns:                 int,
	layer_order:            u64,
	pending_focus:          Id,
	reveal:                 Id,
	reveal_centre:          bool,
	paint_alpha:            f32,
	full_clip:              Rect,
	drag_command_start:     int,
	prefers_reduced_motion: bool,
	previous_time:          f64,
	drag_command_end:       int,
	drag_saved:             [dynamic]Command,
	reorder:                ^Reorder_State,
	menu_mode:              bool,
	mods:                   Mods,
	keys_down:              Keys,
	last_key:               Key,
	last_code:              Key,
	last_location:          Key_Location,
	last_key_text:          [16]u8,
	last_key_text_len:      int,
	keys_changed:           bool,
	menus:                  [dynamic]^Menu_State,
	menu_item:              ^Menu_Item_Open,
	lists:                  [dynamic]List_Ctx,
	trees:                  [dynamic]Tree_Ctx,
	tables:                 [dynamic]Table_Ctx,
	drag_miss:              Drag_Miss,
	close_menus:            bool,
	// A focused closable tab takes Cmd+W, so it closes the tab, not the window.
	closes_tab:             bool,
	menu_right:             bool,
	menu_tab:               int,
	menu_tab_from:          Id,
	menu_tab_node:          i32,
	dismiss_size:           Vec2,
	dismiss_focused:        bool,
	menubar:                ^Menubar_State,
	inert:                  int,
	a11y_menu:              Id,
	native:                 Native_Build,
	native_items:           [dynamic]Native_Item,
	native_arena:           Arena,
	native_request:         Native_Menu,
	native_pick:            [2]Id,
	hidden_states:          [dynamic]Id,
	cull_stack:             [dynamic]Cull_Ctx,
	uncull:                 map[Id]bool,
	recull:                 bool,
	cull_items:             [dynamic]Cull_Item,
	grid_runs:              [dynamic]Grid_Run,
	rem_items:              [dynamic]Remembered_Item,
	rem_groups:             [dynamic]Remembered_Group,
	rem_index:              map[Id]i32,
	rem_cursor:             i32,
	shrink_streak:          int,
	paint_scroller:         Id,
	paint_scroll:           Vec2,
	no_cull:                bool,
	cull_disabled:          bool,
	full_next:              bool,
	sel_regions:            [dynamic]Sel_Frame,
	sel_items:              [dynamic]i32,
	sel_pins:               [dynamic]Id,
	scroll_click:           Id,
	key_scroll:             Id,
	key_scroll_page:        bool,
	main_scroll:            Id,
	main_scroll_area:       f32,
	prev_main_scroll:       Id,
	toolbar:                ^Toolbar_Open,
	accordion:              ^Accordion_Open,
	prev_order:             [dynamic]Id,
	layer_serial:           u64,
	key_press:              Id,
	autofocus_req:          Id,
	pending_scroll:         bool,
	submit_from:            Id,
	submit_next:            Id,
	submit_carried:         bool,
	default_button:         bool,
	label_focus:            bool,
	deactivated:            bool,
	tab_start:              Id,
	roving_every:           Id,
	focus_neighbors:        [8]Id,
	focus_orphan:           u8,
	orphan_visible:         bool,
	system:                 System_Settings,
	look_base:              Styles,
	look_adapted:           Styles,
	look_applied:           bool,
	look_key:               Look_Key,
	look_snap:              bool,
	app_menu:               App_Menu,
	shell:                  Shell,
	saved:                  Saved,
	clip_watch:             Clip_Watch,
	scroll_busy_until:      f64,
	wheel_latch:            Id,
	wheel_latch_until:      f64,
	wheel_passed:           Vec2,
	wheel_passed_precise:   bool,
	wheel_passed_by:        Id,
	wheel_axis:             int,
	swipe_travel:           f32,
	swipe_done:             bool,
	swiped:                 int,
	auto_scroll:            Id,
	auto_scroll_speed:      Vec2,
	auto_scroll_hold:       Id,
	touch:                  Touch_State,
}

ui_init :: proc(ui: ^UI, host: Host, allocator := context.allocator) {
	ui.host = host
	ui.allocator = allocator
	ui.styles = default_styles()
	ui.system = default_system_settings()
	ui.window_focused = true
	ui.density = 1
	ui.locale, _ = locale("en-US")
	arena_init(&ui.arena)
	arena_init(&ui.native_arena)
	ui.temp = arena_allocator(&ui.arena)
	ui.seen_frame = 1
	ui.nodes = make([dynamic]Node, 0, 256, allocator)
	ui.node_extras = make([dynamic]Node_Extra, 0, 32, allocator)
	ui.node_texts = make([dynamic]Node_Text, 0, 128, allocator)
	ui.node_a11ys = make([dynamic]A11y_Info, 0, 32, allocator)
	ui.stack = make([dynamic]i32, 0, 64, allocator)
	ui.style_stack = make([dynamic]Text_Style, 0, 64, allocator)
	ui.scopes = make([dynamic]Id, 0, 64, allocator)
	ui.traps = make([dynamic]Id, 0, 8, allocator)
	ui.groups = make([dynamic]Id, 0, 8, allocator)
	ui.layers = make([dynamic]Layer, 0, 8, allocator)
	ui.previous = make([dynamic]Prev, 0, 256, allocator)
	ui.current = make([dynamic]Prev, 0, 256, allocator)
	ui.prev_index = make(map[Id]i32, 256, allocator)
	ui.hits = make([dynamic]Hit, 0, 256, allocator)
	ui.prev_hits = make([dynamic]Hit, 0, 256, allocator)
	ui.frames = make([dynamic]Hit_Frame, 0, 8, allocator)
	ui.prev_frames = make([dynamic]Hit_Frame, 0, 8, allocator)
	ui.states = make(map[Id]State_Entry, 64, allocator)
	ui.shapes = make(map[u64]^Shape_Entry, 256, allocator)
	ui.shape_free = make([dynamic]^Shape_Entry, 0, 64, allocator)
	ui.pending = make([dynamic]Event, 0, 32, allocator)
	ui.events = make([dynamic]Event, 0, 32, allocator)
	ui.pending_text = make([dynamic]u8, 0, 256, allocator)
	ui.held = make([dynamic]Event, 0, 8, allocator)
	ui.held_text = make([dynamic]u8, 0, 64, allocator)
	ui.chain = make([dynamic]Id, 0, 32, allocator)
	ui.watch.hovers = make([dynamic]Id, 0, 64, allocator)
	ui.watch.rects = make([dynamic]Watched_Rect, 0, 16, allocator)
	ui.watch.old_chain = make([dynamic]Id, 0, 32, allocator)
	ui.focus_order = make([dynamic]Focus_Entry, 0, 64, allocator)
	ui.focus_ancestors = make([dynamic]Id, 0, 16, allocator)
	ui.live_seen = make(map[Id]u64, 8, allocator)
	ui.live_rows = make(map[u64]Id, 8, allocator)
	ui.dismissed = make([dynamic]Id, 0, 8, allocator)
	ui.open_layers = make([dynamic]Layer_Prev, 0, 8, allocator)
	ui.commands = make([dynamic]Command, 0, 256, allocator)
	ui.a11y = make([dynamic]A11y_Node, 0, 64, allocator)
	ui.a11y_hashes = make([dynamic]u64, 0, 64, allocator)
	ui.announce = make([dynamic]Announcement, 0, 4, allocator)
	ui.typeahead = make([dynamic]u8, 0, 32, allocator)
	ui.clipboard_buffer = make([dynamic]u8, 0, 64, allocator)
	ui.kill_ring = make([dynamic]u8, 0, 0, allocator)
	ui.menus = make([dynamic]^Menu_State, 0, 8, allocator)
	ui.lists = make([dynamic]List_Ctx, 0, 8, allocator)
	ui.trees = make([dynamic]Tree_Ctx, 0, 4, allocator)
	ui.tables = make([dynamic]Table_Ctx, 0, 4, allocator)
	ui.hidden_states = make([dynamic]Id, 0, 8, allocator)
	ui.cull_stack = make([dynamic]Cull_Ctx, 0, 64, allocator)
	ui.uncull = make(map[Id]bool, 64, allocator)
	ui.cull_items = make([dynamic]Cull_Item, 0, 1024, allocator)
	ui.grid_runs = make([dynamic]Grid_Run, 0, 16, allocator)
	ui.rem_items = make([dynamic]Remembered_Item, 0, 256, allocator)
	ui.rem_groups = make([dynamic]Remembered_Group, 0, 16, allocator)
	ui.rem_index = make(map[Id]i32, 256, allocator)
	ui.sel_regions = make([dynamic]Sel_Frame, 0, 4, allocator)
	ui.sel_items = make([dynamic]i32, 0, 256, allocator)
	ui.sel_pins = make([dynamic]Id, 0, 4, allocator)
	ui.prev_order = make([dynamic]Id, 0, 64, allocator)
}

ui_destroy :: proc(ui: ^UI) {
	app_menu_destroy(ui)
	shell_destroy(ui)
	saved_destroy(ui)
	delete(ui.clip_watch.text, ui.allocator)
	for _, &entry in ui.states {
		state_free(ui, &entry)
	}

	shapes_clear(ui)

	delete(ui.nodes)
	delete(ui.node_extras)
	delete(ui.node_texts)
	delete(ui.node_a11ys)
	delete(ui.stack)
	delete(ui.style_stack)
	delete(ui.scopes)
	delete(ui.seen, ui.allocator)
	delete(ui.traps)
	delete(ui.groups)
	delete(ui.layers)
	delete(ui.previous)
	delete(ui.current)
	delete(ui.prev_index)
	delete(ui.hits)
	delete(ui.prev_hits)
	delete(ui.frames)
	delete(ui.prev_frames)
	delete(ui.states)
	delete(ui.shapes)
	delete(ui.shape_fast, ui.allocator)
	delete(ui.shape_free)
	memos_destroy(ui)
	delete(ui.pending)
	delete(ui.events)
	delete(ui.pending_text)
	delete(ui.held)
	delete(ui.held_text)
	delete(ui.chain)
	delete(ui.watch.hovers)
	delete(ui.watch.rects)
	delete(ui.watch.old_chain)
	delete(ui.focus_order)
	delete(ui.focus_ancestors)
	delete(ui.live_seen)
	delete(ui.live_rows)
	delete(ui.dismissed)
	delete(ui.open_layers)
	delete(ui.commands)
	delete(ui.a11y)
	delete(ui.a11y_hashes)
	delete(ui.announce)
	delete(ui.title)
	delete(ui.typeahead)
	delete(ui.clipboard_buffer)
	delete(ui.kill_ring)
	delete(ui.menus)
	delete(ui.hidden_states)
	delete(ui.cull_stack)
	delete(ui.uncull)
	delete(ui.cull_items)
	delete(ui.grid_runs)
	delete(ui.rem_items)
	delete(ui.rem_groups)
	delete(ui.rem_index)
	delete(ui.sel_regions)
	delete(ui.sel_items)
	delete(ui.sel_pins)
	delete(ui.prev_order)
	delete(ui.native_items)
	arena_destroy(&ui.native_arena)
	delete(ui.lists)
	delete(ui.trees)
	delete(ui.tables)
	arena_destroy(&ui.arena)
}

tclone :: #force_inline proc(ui: ^UI, text: string) -> string {
	n := len(text)
	if n == 0 do return ""

	if n <= ui.str_rem {
		dst := ui.str_cur[:n]
		ui.str_cur = ui.str_cur[n:]
		ui.str_rem -= n
		copy(dst, text)
		return string(dst)
	}
	return tclone_slow(ui, text)
}

@(private)
tclone_slow :: proc(ui: ^UI, text: string) -> string {
	n := len(text)
	slab := max(n, 64 * 1024)
	bytes, err := mem.alloc_bytes_non_zeroed(slab, 1, ui.temp)
	if err != nil {
		cloned := make([]u8, n, ui.temp)
		copy(cloned, text)
		return string(cloned)
	}
	copy(bytes[:n], text)
	ui.str_cur = raw_data(bytes)[n:]
	ui.str_rem = slab - n
	return string(bytes[:n])
}

// Asks for another frame as soon as the window can show one, as for an animation of the app's.
next_frame :: proc(ui: ^UI) {
	ui.next_frame = true
}

wake :: proc(ui: ^UI, at: f64) {
	if at <= ui.time do return

	if ui.wake_at == 0 || at < ui.wake_at {
		ui.wake_at = at
	}
}

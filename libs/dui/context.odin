package dui

import "core:mem"

Host :: struct {
	user:          rawptr,
	platform:      Platform,
	shape:         proc(user: rawptr, font: Font, size: f32, text: string, rtl: bool, out: ^Shaped),
	clipboard_get: proc(user: rawptr, allocator: mem.Allocator) -> string,
	clipboard_set: proc(user: rawptr, text: string),
	image:         proc(user: rawptr, src: string) -> Image_Info,
	wake:          proc(user: rawptr),
	native_menus:  bool,
}

Cluster :: struct {
	offset: i32,
	x:      f32,
	w:      f32,
}

Shaped :: struct {
	width:    f32,
	ascent:   f32,
	descent:  f32,
	clusters: [dynamic]Cluster,
	levels:   [dynamic]u8,
	level:    u8,
	rtl:      bool,
	bidi:     bool,
	pending:  bool,
}

Ime :: struct {
	active: bool,
	rect:   Rect,
}

Output :: struct {
	commands:     []Command,
	cursor:       Cursor,
	ime:          Ime,
	wake_at:      f64,
	rerun:        bool,
	changed:      bool,
	a11y:         []A11y_Node,
	a11y_changed: bool,
	a11y_focus:   Id,
	announce:     []string,
	clear_color:  Color,
	menu:         ^Native_Menu,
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
}

Node_Flags :: bit_set[Node_Flag;u32]

Node :: struct {
	id:          Id,
	kind:        Node_Kind,
	flags:       Node_Flags,
	parent:      i32,
	first:       i32,
	last:        i32,
	next:        i32,
	end:         i32,
	box:         Box,
	style:       Text_Style,
	text:        string,
	wrap:        bool,
	text_align:  Align,
	selectable:  bool,
	layout:      ^Text_Layout,
	spans:       []Span,
	rich:        ^Rich_Layout,
	cull_width:  f32,
	cull_first:  i32,
	cull_count:  i32,
	grid_run:    i32,
	grid_column: i32,
	sel_lo:      i32,
	sel_hi:      i32,
	draw:        proc(ui: ^Context, node: ^Node),
	draw_data:   rawptr,
	a11y:        A11y_Info,
	look:        Look,
	min_w:       f32,
	pref_w:      f32,
	min_h:       f32,
	pref_h:      f32,
	w, h:        f32,
	natural_w:   f32,
	natural_h:   f32,
	x, y:        f32,
	content_w:   f32,
	content_h:   f32,
	scroll:      Vec2,
	clip_rect:   Rect,
	tracks:      []f32,
	row_heights: []f32,
	group:       Id,
	trap:        Id,
	value:       int,
}

Prev :: struct {
	rect:   Rect,
	clip:   Rect,
	parent: Id,
	flags:  Node_Flags,
	layer:  Id,
	cursor: Cursor,
}

Remembered :: struct {
	rect:          Rect,
	clip:          Rect,
	scroll_offset: Vec2,
	scroller:      Id,
	parent_width:  f32,
}

Cull_Item :: struct {
	id:    Id,
	rect:  Rect,
	width: Size,
}

Grid_Run :: struct {
	columns:        []f32,
	rows_height:    f32,
	pending_height: f32,
	pending:        i32,
	rows:           i32,
}

Hit :: struct {
	id:    Id,
	rect:  Rect,
	flags: Node_Flags,
}

Pointer :: struct {
	pos:             Vec2,
	inside:          bool,
	down:            [Mouse_Button]bool,
	pressed:         [Mouse_Button]bool,
	released:        [Mouse_Button]bool,
	press_pos:       Vec2,
	clicks:          int,
	last_press_time: f64,
	last_press_pos:  Vec2,
	wheel:           Vec2,
	zoom:            f32,
	moved:           bool,
}

Event_Kind :: enum u8 {
	Key,
	Text,
	Compose,
	A11y,
}

Event :: struct {
	kind:    Event_Kind,
	key:     Key,
	mods:    Mods,
	repeat:  bool,
	text:    string,
	cursor:  int,
	handled: bool,
	target:  Id,
	action:  A11y_Action,
	value:   f64,
	carries: u8,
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
}

Layer_Prev :: struct {
	id:          Id,
	anchor:      Id,
	dismissable: bool,
	menu:        bool,
	keep_focus:  bool,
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
}

Context :: struct {
	host:                   Host,
	styles:                 Styles,
	fonts:                  Font_Set,
	prefers_dark:           bool,
	allocator:              mem.Allocator,
	arena:                  Arena,
	temp:                   mem.Allocator,
	frame:                  u64,
	time:                   f64,
	size:                   Vec2,
	density:                f32,
	in_frame:               bool,
	nodes:                  [dynamic]Node,
	stack:                  [dynamic]i32,
	scopes:                 [dynamic]Id,
	seen:                   map[Id]u32,
	traps:                  [dynamic]Id,
	groups:                 [dynamic]Id,
	layers:                 [dynamic]Layer,
	previous:               map[Id]Prev,
	current:                map[Id]Prev,
	hits:                   [dynamic]Hit,
	prev_hits:              [dynamic]Hit,
	states:                 map[Id]State_Entry,
	shapes:                 map[u64]^Shape_Entry,
	pointer:                Pointer,
	pending:                [dynamic]Event,
	events:                 [dynamic]Event,
	pending_text:           [dynamic]u8,
	held:                   [dynamic]Event,
	held_text:              [dynamic]u8,
	chain:                  [dynamic]Id,
	hot:                    Id,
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
	dismissed:              [dynamic]Id,
	open_layers:            [dynamic]Layer_Prev,
	commands:               [dynamic]Command,
	last_hash:              u64,
	carry_changed:          bool,
	repaint:                bool,
	carry_a11y:             bool,
	a11y:                   [dynamic]A11y_Node,
	a11y_hash:              u64,
	a11y_press:             Id,
	a11y_step:              int,
	a11y_step_id:           Id,
	a11y_value_id:          Id,
	a11y_value:             string,
	announce:               [dynamic]string,
	wake_at:                f64,
	dirty:                  bool,
	cursor:                 Cursor,
	ime:                    Ime,
	drag:                   Drag,
	last_id:                Id,
	last_node:              i32,
	tooltip:                Tooltip_State,
	typeahead:              [dynamic]u8,
	typeahead_time:         f64,
	clipboard_buffer:       [dynamic]u8,
	focus_restore:          Id,
	out:                    Output,
	reruns:                 int,
	layer_order:            u64,
	pending_focus:          Id,
	reveal:                 Id,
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
	keys_changed:           bool,
	menus:                  [dynamic]^Menu_State,
	menu_item:              ^Menu_Item_Open,
	lists:                  [dynamic]List_Ctx,
	close_menus:            bool,
	menu_right:             bool,
	menubar:                ^Menubar_State,
	inert:                  int,
	a11y_menu:              Id,
	native:                 Native_Build,
	native_items:           [dynamic]Native_Item,
	native_arena:           Arena,
	native_request:         Native_Menu,
	native_pick:            [2]Id,
	culled:                 map[Id]bool,
	uncull:                 map[Id]bool,
	cull_items:             [dynamic]Cull_Item,
	grid_runs:              [dynamic]Grid_Run,
	remembered:             map[Id]Remembered,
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
}

context_init :: proc(ui: ^Context, host: Host, allocator := context.allocator) {
	ui.host = host
	ui.allocator = allocator
	ui.styles = default_styles()
	ui.window_focused = true
	ui.density = 1
	arena_init(&ui.arena)
	arena_init(&ui.native_arena)
	ui.temp = arena_allocator(&ui.arena)
	ui.nodes = make([dynamic]Node, 0, 1024, allocator)
	ui.stack = make([dynamic]i32, 0, 64, allocator)
	ui.scopes = make([dynamic]Id, 0, 64, allocator)
	ui.seen = make(map[Id]u32, 1024, allocator)
	ui.traps = make([dynamic]Id, 0, 8, allocator)
	ui.groups = make([dynamic]Id, 0, 8, allocator)
	ui.layers = make([dynamic]Layer, 0, 8, allocator)
	ui.previous = make(map[Id]Prev, 1024, allocator)
	ui.current = make(map[Id]Prev, 1024, allocator)
	ui.hits = make([dynamic]Hit, 0, 256, allocator)
	ui.prev_hits = make([dynamic]Hit, 0, 256, allocator)
	ui.states = make(map[Id]State_Entry, 64, allocator)
	ui.shapes = make(map[u64]^Shape_Entry, 256, allocator)
	ui.pending = make([dynamic]Event, 0, 32, allocator)
	ui.events = make([dynamic]Event, 0, 32, allocator)
	ui.pending_text = make([dynamic]u8, 0, 256, allocator)
	ui.held = make([dynamic]Event, 0, 8, allocator)
	ui.held_text = make([dynamic]u8, 0, 64, allocator)
	ui.chain = make([dynamic]Id, 0, 32, allocator)
	ui.focus_order = make([dynamic]Focus_Entry, 0, 64, allocator)
	ui.dismissed = make([dynamic]Id, 0, 8, allocator)
	ui.open_layers = make([dynamic]Layer_Prev, 0, 8, allocator)
	ui.commands = make([dynamic]Command, 0, 1024, allocator)
	ui.a11y = make([dynamic]A11y_Node, 0, 256, allocator)
	ui.announce = make([dynamic]string, 0, 4, allocator)
	ui.typeahead = make([dynamic]u8, 0, 32, allocator)
	ui.clipboard_buffer = make([dynamic]u8, 0, 64, allocator)
	ui.menus = make([dynamic]^Menu_State, 0, 8, allocator)
	ui.lists = make([dynamic]List_Ctx, 0, 8, allocator)
	ui.culled = make(map[Id]bool, 64, allocator)
	ui.uncull = make(map[Id]bool, 64, allocator)
	ui.cull_items = make([dynamic]Cull_Item, 0, 1024, allocator)
	ui.grid_runs = make([dynamic]Grid_Run, 0, 16, allocator)
	ui.remembered = make(map[Id]Remembered, 1024, allocator)
	ui.sel_regions = make([dynamic]Sel_Frame, 0, 4, allocator)
	ui.sel_items = make([dynamic]i32, 0, 256, allocator)
	ui.sel_pins = make([dynamic]Id, 0, 4, allocator)
}

context_destroy :: proc(ui: ^Context) {
	for _, &entry in ui.states {
		state_free(ui, &entry)
	}

	for _, shape_entry in ui.shapes {
		delete(shape_entry.shaped.clusters)
		delete(shape_entry.shaped.levels)
		free(shape_entry, ui.allocator)
	}

	delete(ui.nodes)
	delete(ui.stack)
	delete(ui.scopes)
	delete(ui.seen)
	delete(ui.traps)
	delete(ui.groups)
	delete(ui.layers)
	delete(ui.previous)
	delete(ui.current)
	delete(ui.hits)
	delete(ui.prev_hits)
	delete(ui.states)
	delete(ui.shapes)
	delete(ui.pending)
	delete(ui.events)
	delete(ui.pending_text)
	delete(ui.held)
	delete(ui.held_text)
	delete(ui.chain)
	delete(ui.focus_order)
	delete(ui.dismissed)
	delete(ui.open_layers)
	delete(ui.commands)
	delete(ui.a11y)
	delete(ui.announce)
	delete(ui.typeahead)
	delete(ui.clipboard_buffer)
	delete(ui.menus)
	delete(ui.culled)
	delete(ui.uncull)
	delete(ui.cull_items)
	delete(ui.grid_runs)
	delete(ui.remembered)
	delete(ui.sel_regions)
	delete(ui.sel_items)
	delete(ui.sel_pins)
	delete(ui.native_items)
	arena_destroy(&ui.native_arena)
	delete(ui.lists)
	arena_destroy(&ui.arena)
}

tclone :: proc(ui: ^Context, text: string) -> string {
	if len(text) == 0 {
		return ""
	}

	cloned := make([]u8, len(text), ui.temp)
	copy(cloned, text)
	return string(cloned)
}

wake :: proc(ui: ^Context, at: f64) {
	if at <= ui.time do return

	if ui.wake_at == 0 || at < ui.wake_at {
		ui.wake_at = at
	}
}

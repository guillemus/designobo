package dui

Vec2 :: [2]f32

Rect :: struct {
	x, y, w, h: f32,
}

Color :: [4]u8

Id :: distinct u64

Font :: distinct u32

Mod :: enum u8 {
	Shift,
	Ctrl,
	Alt,
	Cmd,
}

Mods :: bit_set[Mod;u8]

// Where a key sits: the numeric keypad, or the left or right copy of a modifier.
Key_Location :: enum u8 {
	Standard,
	Left,
	Right,
	Numpad,
}

Key :: enum u8 {
	None,
	A,
	B,
	C,
	D,
	E,
	F,
	G,
	H,
	I,
	J,
	K,
	L,
	M,
	N,
	O,
	P,
	Q,
	R,
	S,
	T,
	U,
	V,
	W,
	X,
	Y,
	Z,
	N0,
	N1,
	N2,
	N3,
	N4,
	N5,
	N6,
	N7,
	N8,
	N9,
	Enter,
	Escape,
	Tab,
	Backspace,
	Delete,
	Space,
	Left,
	Right,
	Up,
	Down,
	Home,
	End,
	Page_Up,
	Page_Down,
	F2,
	F10,
	Comma,
	Period,
	Slash,
	Minus,
	Equals,
	Menu,
	Insert,
	F6,
	Alt,
	Left_Bracket,
	Right_Bracket,
}

Keys :: bit_set[Key;u128]

Platform :: enum u8 {
	Mac,
	Windows,
	Linux,
}

Mouse_Button :: enum u8 {
	Left,
	Right,
	Middle,
	Back,
	Forward,
}

Cursor :: enum u8 {
	Default,
	Pointer,
	Text,
	Grab,
	Grabbing,
	Move,
	Resize_EW,
	Resize_NS,
	Not_Allowed,
	Crosshair,
	Resize_NWSE,
	Resize_NESW,
}

Fit :: enum u8 {
	Cover,
	Contain,
	Fill,
}

Image_State :: enum u8 {
	Loading,
	Ready,
	Failed,
}

Image_Info :: struct {
	state: Image_State,
	size:  Vec2,
}

Dir :: enum u8 {
	Column,
	Row,
}

Align :: enum u8 {
	Start,
	Center,
	End,
	Stretch,
}

Justify :: enum u8 {
	Start,
	Center,
	End,
	Between,
}

Size_Kind :: enum u8 {
	Fit,
	Grow,
	Fixed,
	Percent,
}

Size :: struct {
	kind:  Size_Kind,
	value: f32,
	min:   f32,
	max:   f32,
}

fit :: proc(min: f32 = 0, max: f32 = 0) -> Size {
	return {kind = .Fit, min = min, max = max}
}

grow :: proc(weight: f32 = 1, min: f32 = 0, max: f32 = 0) -> Size {
	return {kind = .Grow, value = weight, min = min, max = max}
}

fixed :: proc(v: f32) -> Size {
	return {kind = .Fixed, value = v}
}

percent :: proc(p: f32) -> Size {
	return {kind = .Percent, value = p}
}

Pad :: struct {
	left, top, right, bottom: f32,
}

all :: proc(v: f32) -> Pad {
	return {v, v, v, v}
}

pad :: proc(x, y: f32) -> Pad {
	return {x, y, x, y}
}

Position :: enum u8 {
	Flow,
	Absolute,
	// In flow, but held at the top of the nearest scroll area until its parent's end pushes it out.
	Sticky,
}

Side :: enum u8 {
	Bottom,
	Top,
	Right,
	Left,
}

Shadow :: struct {
	color:  Color,
	offset: Vec2,
	blur:   f32,
	spread: f32,
}

MAX_GRADIENT_STOPS :: 4

Gradient_Stop :: struct {
	pos:   f32,
	color: Color,
}

Gradient :: struct {
	angle: f32,
	count: u32,
	stops: [MAX_GRADIENT_STOPS]Gradient_Stop,
}

Border_Style :: enum u8 {
	Solid,
	Dashed,
	Dotted,
}

Look :: struct {
	fill:         Color,
	gradient:     Gradient,
	border:       Color,
	text:         Color,
	tint:         Color,
	opacity:      f32,
	shadow:       Shadow,
	radius:       f32,
	border_width: f32,
	translate:    Vec2,
	// Replaces the box's transform when set.
	transform:    Transform,
}

Weight :: enum u8 {
	Inherit,
	Regular,
	Medium,
	Bold,
}

Text_Style :: struct {
	font:        Font,
	size:        f32,
	color:       Color,
	weight:      Weight,
	line_height: f32,
	mono:        bool,
	italic:      bool,
	dir:         Text_Dir,
}

Material :: enum u8 {
	None,
	Sidebar,
}

Box :: struct {
	dir:           Dir,
	width:         Size,
	height:        Size,
	padding:       Pad,
	gap:           f32,
	align:         Align,
	justify:       Justify,
	wrap:          bool,
	position:      Position,
	offset:        Vec2,
	anchor:        Vec2,
	pivot:         Vec2,
	span:          int,
	columns:       []Size,
	row_gap:       f32,
	fill_min:      f32,
	fill:          Color,
	// Shows the system material instead of fill where the host offers it (Config.vibrancy).
	material:      Material,
	gradient:      Gradient,
	image:         string,
	fit:           Fit,
	svg:           string,
	border:        Color,
	border_width:  f32,
	border_sides:  Pad,
	border_style:  Border_Style,
	border_above:  bool,
	radius:        f32,
	shadow:        Shadow,
	hover:         Look,
	pressed:       Look,
	focus:         Look,
	disabled_look: Look,
	translate:     Vec2,
	transform:     Transform,
	transition:    Transition,
	text:          Text_Style,
	clip:          bool,
	opacity:       f32,
	role:          Role,
	role_name:     string,
	label:         string,
	clickable:     bool,
	block_pointer: bool,
	focusable:     bool,
	select_text:   bool,
	disabled:      bool,
	// Painted but hidden from AT, with everything inside it.
	hidden:        bool,
	cursor:        Cursor,
	key:           u64,
}

Result :: struct {
	id:             Id,
	rect:           Rect,
	hovered:        bool,
	pressed:        bool,
	clicked:        bool,
	double_clicked: bool,
	right_clicked:  bool,
	focused:        bool,
	focus_visible:  bool,
	changed:        bool,
	submitted:      bool,
	committed:      bool,
	cancelled:      bool,
	selected:       bool,
	open:           bool,
	by_key:         bool,
	long_pressed:   bool,
}

Region :: struct {
	using result: Result,
	// The pointer in the region's own coordinates. It follows the pointer while the region is
	// hovered or holds a button.
	pointer:      Vec2,
	delta:        Vec2,
	held:         [Mouse_Button]bool,
	went_down:    [Mouse_Button]bool,
	went_up:      [Mouse_Button]bool,
	wheel:        Vec2,
	// The wheel came from a trackpad or Magic Mouse in pixels, not mouse notches: pan by it as is.
	precise:      bool,
	zoom:         f32,
	// The pinch gesture's phase this frame; a cancelled one's zoom undoes it.
	pinch:        Pinch_Phase,
	mods:         Mods,
}

rgb :: proc(hex: u32, a: u8 = 255) -> Color {
	return {u8(hex >> 16), u8(hex >> 8), u8(hex), a}
}

with_alpha :: proc(c: Color, a: u8) -> Color {
	return {c.r, c.g, c.b, a}
}

linear_gradient :: proc(angle: f32, colors: ..Color) -> Gradient {
	gradient := Gradient {
		angle = angle,
		count = u32(min(len(colors), MAX_GRADIENT_STOPS)),
	}

	for stop_idx in 0 ..< int(gradient.count) {
		pos: f32 = 0
		if gradient.count > 1 {
			pos = f32(stop_idx) / f32(gradient.count - 1)
		}

		gradient.stops[stop_idx] = {pos, colors[stop_idx]}
	}

	return gradient
}

gradient_stops :: proc(angle: f32, stops: ..Gradient_Stop) -> Gradient {
	gradient := Gradient {
		angle = angle,
		count = u32(min(len(stops), MAX_GRADIENT_STOPS)),
	}
	copy(gradient.stops[:gradient.count], stops)

	return gradient
}

rect_contains :: proc(r: Rect, p: Vec2) -> bool {
	return p.x >= r.x && p.y >= r.y && p.x < r.x + r.w && p.y < r.y + r.h
}

rect_intersect :: proc(a, b: Rect) -> Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.w, b.x + b.w)
	y1 := min(a.y + a.h, b.y + b.h)

	return {x0, y0, max(0, x1 - x0), max(0, y1 - y0)}
}

// The smallest rect around both.
rect_union :: proc(a, b: Rect) -> Rect {
	x0 := min(a.x, b.x)
	y0 := min(a.y, b.y)
	x1 := max(a.x + a.w, b.x + b.w)
	y1 := max(a.y + a.h, b.y + b.h)

	return {x0, y0, x1 - x0, y1 - y0}
}

rect_inset :: proc(r: Rect, d: f32) -> Rect {
	return {r.x + d, r.y + d, max(0, r.w - 2 * d), max(0, r.h - 2 * d)}
}

rect_center :: proc(r: Rect) -> Vec2 {
	return {r.x + r.w / 2, r.y + r.h / 2}
}

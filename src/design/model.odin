#+feature dynamic-literals
package design

// The model of a frame document: the tree of nodes the canvas draws, its JSON (the renderer's
// scene format for one frame, read by src/render/parse.odin), the HTML subset agents write and
// read, and every edit the CLI makes.
//
// Invariants: a Document's root is a box with a fixed size whose id is "<file id>-0"; every node
// id is "<file id>-<n>" with n below next_id and unique, and numbers are never reused. Text nodes
// carry their resolved text style (the renderer has no inheritance) while boxes keep what they
// declare in text_style, so text written into them later inherits like CSS. Operations never
// mutate their input documents and either fail whole or return a document within the limits.

MAX_DOCUMENT_BYTES :: 2 << 20
MAX_NODES :: 5000
MAX_DEPTH :: 40
MAX_HTML_BYTES :: 512 << 10
MAX_SVG_BYTES :: 128 << 10
MAX_TEXT_BYTES :: 16 << 10
MAX_SPANS :: 200
MAX_NAME_RUNES :: 100
MAX_FRAME_SIDE :: 20000
MAX_SHADOWS :: 8
MAX_GRADIENT_STOPS :: 8
MAX_TREE_DEPTH :: 10
MAX_WARNINGS :: 40

DEFAULT_FRAME_W :: 1440
DEFAULT_FRAME_H :: 900

// Errors are messages; these start the ones callers may recognise.
ERR_INVALID_NODE_ID :: "invalid node id"
ERR_UNKNOWN_NODE :: "unknown node"
ERR_NOT_TEXT :: "not a text node"
ERR_NOT_BOX :: "not a box"
ERR_ROOT :: "frame root"
ERR_INVALID_MOVE :: "invalid move"
ERR_NO_NODES :: "html has no nodes"
ERR_LIMIT :: "limit exceeded"
ERR_INVALID :: "invalid document"
ERR_TEXT_CHANGED :: "the text changed since"

// Document is one frame: its root box and the counter that numbers new node ids.
Document :: struct {
	root:      ^Box,
	next_id:   int,
	// States are the frame's other looks, such as loading, error or view=list, as changes to its
	// default tree. The canvas draws each as a card beside the frame.
	states:    [dynamic]State,
	// hug_w and hug_h make instances fit their content on that axis (the root's width:
	// fit-content) unless they set a size; the root keeps its px size for the canvas card.
	hug_w:     bool,
	hug_h:     bool,
	// theme is what var() resolves against while the document is worked on; it is attached on
	// load and never stored. theme_key is the theme key its values were resolved against.
	theme:     Theme,
	theme_key: string,
	// root_text is what the frame's root passes down to text that sets no font or colour.
	root_text: Root_Text,
}

// Root_Text is a frame's default font and text colour: its theme's var(--font-sans) and
// var(--foreground). Zero fields are Inter and black, as without a theme.
// Theme is the CSS variables a frame's var() references resolve against: its theme's, in its
// mode. key tells them apart, to know whether a stored frame was resolved against them.
Theme :: struct {
	vars: map[string]string,
	key:  string,
}

Root_Text :: struct {
	font_family: string,
	color:       Maybe(Color),
}

Node :: union {
	^Box,
	^Rect,
	^Text,
	^Image,
	^SVG,
	^Instance,
}

// Base holds what every node kind has: identity, size and placement in its parent.
Base :: struct {
	id:           string,
	name:         string,
	w, h:         Size,
	absolute:     bool,
	// x, y, right and bottom anchor an absolute node to its parent's border box.
	x, y:         Maybe(f64),
	right:        Maybe(f64),
	bottom:       Maybe(f64),
	min_w:        Maybe(f64),
	max_w:        Maybe(f64),
	min_h:        Maybe(f64),
	max_h:        Maybe(f64),
	// grow weighs a node that fills its parent's main axis against its siblings, as flex-grow;
	// 0 counts as 1.
	grow:         f64,
	align_self:   Maybe(Align),
	opacity:      Maybe(f64),
	// prop names the layer as a parameter of its frame used as a component (data-prop).
	prop:         string,
	control:      Prop_Control,
	// Hidden layers are left out wherever the frame is drawn; states and props show them.
	hidden:       bool,
	// to is where a click on the layer goes when the frame plays (data-to).
	to:           string,
	// vars are the longhands written with var(), by property.
	vars:         map[string]string,
	margin:       Margin,
	z:            Maybe(int),
	isolate:      bool,
	transforms:   [dynamic]Transform_Fn,
	origin:       Maybe(Origin),
	grid_column:  Grid_Place,
	grid_row:     Grid_Place,
	justify_self: Maybe(Align),
}

// Paint is the paint of a box-shaped node.
Paint :: struct {
	fill:    Fill,
	stroke:  Maybe(Stroke),
	radius:  Corners,
	shadows: [dynamic]Shadow,
}

Box :: struct {
	using base:  Base,
	using paint: Paint,
	layout:      Layout,
	gap:         f64,
	padding:     Sides,
	align:       Align,
	justify:     Justify,
	wrap:        bool,
	clip:        bool,
	// text_style is what the box declares for the text inside it, as CSS inheritance would pass
	// it down. It is not painted.
	text_style:  Text_Style,
	children:    [dynamic]Node,
	// slot marks a box of a component that takes an instance's children (data-slot), by name.
	slot:        Maybe(string),
	grid:        Grid,
}

Grid :: struct {
	columns:       [dynamic]Track,
	rows:          [dynamic]Track,
	auto_rows:     Track,
	row_gap:       Maybe(f64),
	justify_items: Align,
	align_content: Maybe(Justify),
}

Track :: struct {
	min, max: Track_Size,
	repeat:   Auto_Repeat,
}

Track_Size :: struct {
	unit:  Track_Unit,
	value: f64,
}

Track_Unit :: enum {
	Auto,
	Px,
	Percent,
	Fr,
	Min_Content,
	Max_Content,
}

Auto_Repeat :: enum {
	None,
	Fill,
	Fit,
}

Grid_Place :: struct {
	start, end: int,
	span:       int,
}

Rect :: struct {
	using base:  Base,
	using paint: Paint,
}

// Text is a leaf with its fully resolved style. Spans, when present, replace text.
Text :: struct {
	using base:       Base,
	using typography: Typography,
	text:             string,
	spans:            [dynamic]Span,
	max_lines:        int,
	// own are the properties written on the text itself.
	own:              Text_Props,
	// transform is CSS text-transform in effect, which text and spans hold untransformed.
	transform:        Text_Transform,
	no_wrap:          bool,
}

Image :: struct {
	using base:  Base,
	using paint: Paint,
	src:         string,
	fit:         Fit,
	position:    Position,
}

// SVG keeps the sanitised markup; color is its currentColor.
SVG :: struct {
	using base: Base,
	markup:     string,
	color:      Color,
	own_color:  bool,
}

// Instance draws another frame of the project, its component, in a state, with its props and
// what goes in its slots.
Instance :: struct {
	using base: Base,
	component:  i64,
	state:      string,
	props:      map[string]string,
	sized_w:    bool,
	sized_h:    bool,
	overrides:  map[string]Change,
	children:   [dynamic]Node,
}

State :: struct {
	name:    string,
	changes: map[string]Change,
}

// Change is what a state or an instance changes on one layer.
Change :: struct {
	css:      map[string]string,
	text:     Maybe(string),
	markup:   Maybe(string),
	src:      Maybe(string),
	hidden:   Maybe(bool),
	state:    Maybe(string),
	props:    map[string]string,
	children: [dynamic]string,
}

Size_Mode :: enum {
	Hug,
	Fixed,
	Fill,
	Percent,
}

Size :: struct {
	mode:    Size_Mode,
	px:      f64,
	percent: f64,
}

fixed :: proc(px: f64) -> Size {return Size{mode = .Fixed, px = px}}
SIZE_HUG :: Size{mode = .Hug}
SIZE_FILL :: Size{mode = .Fill}

// Sides are top, right, bottom, left.
Sides :: [4]f64
// Corners are top-left, top-right, bottom-right, bottom-left.
Corners :: [4]f64

Margin :: struct {
	px:   Sides,
	auto: [4]bool,
}

Transform_Fn :: struct {
	kind: Transform_Kind,
	x, y: Length,
}

Transform_Kind :: enum {
	Translate,
	Scale,
	Rotate,
	Skew,
}

Length :: struct {
	value:   f64,
	percent: bool,
}

Origin :: [2]Length

Layout :: enum {
	None,
	Row,
	Column,
	Grid,
}

Align :: enum {
	Start,
	Center,
	End,
	Stretch,
	Baseline,
}

Justify :: enum {
	Start,
	Center,
	End,
	Space_Between,
	Space_Around,
	Space_Evenly,
}

Fit :: enum {
	Cover,
	Contain,
	Fill,
}

Stroke_Align :: enum {
	Inside,
	Center,
	Outside,
}

Stroke_Style :: enum {
	Solid,
	Dashed,
	Dotted,
}

Text_Align :: enum {
	Left,
	Center,
	Right,
}

Decoration :: struct {
	lines:     Decoration_Lines,
	style:     Decoration_Style,
	color:     Maybe(Color),
	thickness: f64,
}

Decoration_Line :: enum u8 {
	Underline,
	Line_Through,
	Overline,
}
Decoration_Lines :: bit_set[Decoration_Line;u8]

Decoration_Style :: enum u8 {
	Solid,
	Double,
	Dotted,
	Dashed,
	Wavy,
}

Text_Transform :: enum {
	None,
	Uppercase,
	Lowercase,
	Capitalize,
}

Color :: struct {
	r, g, b, a: u8,
}

BLACK :: Color{0, 0, 0, 255}
WHITE :: Color{255, 255, 255, 255}

Fill :: union {
	Solid,
	Linear_Gradient,
	Image_Fill,
}

Solid :: struct {
	color: Color,
}

// Linear_Gradient uses CSS angles: 0 points up, 90 to the right.
Linear_Gradient :: struct {
	angle: f64,
	stops: [dynamic]Stop,
}

Stop :: struct {
	color: Color,
	pos:   Maybe(f64),
}

Image_Fill :: struct {
	src:      string,
	fit:      Fit,
	position: Position,
}

// Position is a CSS position as fractions of the free space: {0, 0} top left, {0.5, 0.5} center.
Position :: [2]f64

POSITION_CENTER :: Position{0.5, 0.5}

Stroke :: struct {
	color:       Color,
	side_colors: Maybe([4]Color),
	width:       Sides,
	align:       Stroke_Align,
	style:       Stroke_Style,
}

stroke_side_color :: proc(s: Stroke, i: int) -> Color {
	if colors, ok := s.side_colors.?; ok do return colors[i]
	return s.color
}

Shadow :: struct {
	x, y, blur, spread: f64,
	color:              Color,
	inset:              bool,
}

// Typography is a text node's resolved style. line_height is a multiple of font_size, 0 for normal.
Typography :: struct {
	color:          Color,
	font_family:    string,
	font_size:      f64,
	font_weight:    int,
	italic:         bool,
	line_height:    f64,
	letter_spacing: f64,
	text_align:     Text_Align,
	decoration:     Decoration,
	font_features:  Font_Features,
}

DEFAULT_TYPOGRAPHY :: Typography {
	color       = BLACK,
	font_family = "Inter",
	font_size   = 16,
	font_weight = 400,
}

// Text_Style is what a box declares; absent fields inherit from its parent.
Text_Style :: struct {
	color:          Maybe(Color),
	font_family:    Maybe(string),
	font_size:      Maybe(f64),
	font_weight:    Maybe(int),
	italic:         Maybe(bool),
	line_height:    Maybe(Line_Height),
	letter_spacing: Maybe(f64),
	text_align:     Maybe(Text_Align),
	decoration:     Maybe(Decoration),
	text_transform: Maybe(Text_Transform),
	font_features:  Maybe(Font_Features),
}

Text_Prop :: enum u16 {
	Color,
	Font_Family,
	Font_Size,
	Font_Weight,
	Italic,
	Line_Height,
	Letter_Spacing,
	Text_Align,
	Decoration,
	Transform,
	Font_Features,
}
Text_Props :: bit_set[Text_Prop;u16]

// The stored names of Text_Props, in bit order.
TEXT_PROP_NAMES := [Text_Prop]string {
	.Color          = "color",
	.Font_Family    = "fontFamily",
	.Font_Size      = "fontSize",
	.Font_Weight    = "fontWeight",
	.Italic         = "italic",
	.Line_Height    = "lineHeight",
	.Letter_Spacing = "letterSpacing",
	.Text_Align     = "textAlign",
	.Decoration     = "decoration",
	.Transform      = "textTransform",
	.Font_Features  = "fontFeatures",
}

// own_props are the properties a style sets.
own_props :: proc(ts: Text_Style) -> (own: Text_Props) {
	if ts.color != nil do own += {.Color}
	if ts.font_family != nil do own += {.Font_Family}
	if ts.font_size != nil do own += {.Font_Size}
	if ts.font_weight != nil do own += {.Font_Weight}
	if ts.italic != nil do own += {.Italic}
	if ts.line_height != nil do own += {.Line_Height}
	if ts.letter_spacing != nil do own += {.Letter_Spacing}
	if ts.text_align != nil do own += {.Text_Align}
	if ts.decoration != nil do own += {.Decoration}
	if ts.text_transform != nil do own += {.Transform}
	if ts.font_features != nil do own += {.Font_Features}
	return
}

// Line_Height is a multiple of the font size, or px; the zero value is normal.
Line_Height :: struct {
	value: f64,
	px:    bool,
}

// Span is a run of rich text; absent fields use the text node's style.
Span :: struct {
	text:          string,
	font_family:   Maybe(string),
	font_weight:   Maybe(int),
	italic:        Maybe(bool),
	color:         Maybe(Color),
	decoration:    Maybe(Decoration),
	font_features: Maybe(Font_Features),
}

Dimensions :: struct {
	w, h: f64,
}

// Prop_Control is what data-prop-type says of a prop: "text", "boolean", or empty to follow the
// layer (a text's content, else whether it shows).
Prop_Control :: struct {
	type: string,
}

PARAM_TEXT :: "text"
PARAM_BOOLEAN :: "boolean"

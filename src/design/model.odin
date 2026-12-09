package design

// The model of a frame document: the tree of nodes the canvas draws, the HTML subset agents
// write and read (and the database stores), and every edit the CLI and the canvas make.
//
// Invariants: a Document's root is a box with a fixed size whose id is "<file id>-0"; every node
// id is "<file id>-<n>" with n below next_id and unique, and numbers are never reused. Text nodes
// carry their resolved text style (the renderer has no inheritance) while boxes keep what they
// declare in text_style, so text written into them later inherits like CSS. Operations never
// mutate their input documents and either fail whole or return a document within the limits.

MAX_NODES :: 5000
MAX_DEPTH :: 40
MAX_HTML_BYTES :: 512 << 10
MAX_SVG_BYTES :: 128 << 10
MAX_TEXT_BYTES :: 16 << 10
MAX_SPANS :: 200
MAX_NAME_RUNES :: 100
MAX_FRAME_SIDE :: 20000
MAX_SHADOWS :: 8
MAX_GRADIENT_STOPS :: 32
MAX_FILLS :: 8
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
	root:     ^Box,
	next_id:  int,
	// hug_w and hug_h make instances fit their content on that axis (the root's width:
	// fit-content) unless they set a size; the root keeps its px size for the canvas card.
	hug_w:    bool,
	hug_h:    bool,
	// source is the frame's HTML as written, with ids added; each node's at points into it. A
	// document without one, such as an expanded frame, is only drawn.
	source:   string,
	lib:      ^Library,
	// problems are the warnings the source reads with, which an edit does not add to.
	problems: [dynamic]string,
	dark:     bool,
}

// Source_Span is where an element is in its frame's source: its start tag, content and end tag.
Source_Span :: struct {
	start, open_end, close_start, end: int,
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
	id:                 string,
	// at is where the node's element is in its frame's source; zero without one.
	at:                 Source_Span,
	name:               string,
	w, h:               Size,
	positioning:        Positioning,
	// x, y, right and bottom anchor an absolute node to its parent's border box, or a fixed one
	// to the frame; they move a relative or sticky one from where it flows.
	x, y:               Maybe(f64),
	right:              Maybe(f64),
	bottom:             Maybe(f64),
	min_w:              Maybe(f64),
	max_w:              Maybe(f64),
	// min_w_pct and max_w_pct are fractions of the parent's width, plus the px calc() adds.
	min_w_pct:          f64,
	max_w_pct:          f64,
	min_w_offset:       f64,
	max_w_offset:       f64,
	min_h:              Maybe(f64),
	max_h:              Maybe(f64),
	// grow weighs a node that fills its parent's main axis against its siblings, as flex-grow;
	// 0 counts as 1.
	grow:               f64,
	basis:              Maybe(Size),
	shrink:             Maybe(f64),
	align_self:         Maybe(Align),
	opacity:            Maybe(f64),
	// prop names the layer as a parameter of its frame used as a component (data-prop).
	prop:               string,
	// Hidden layers are left out wherever the frame is drawn; props show them.
	hidden:             bool,
	// to is where a click on the layer goes when the frame plays (data-to).
	to:                 string,
	margin:             Margin,
	z:                  Maybe(int),
	isolate:            bool,
	transforms:         [dynamic]Transform_Fn,
	origin:             Maybe(Origin),
	// perspective is the CSS property: the distance its children's 3D transforms are seen from,
	// 0 for none.
	perspective:        f64,
	perspective_origin: Maybe(Origin),
	backface_hidden:    bool,
	effects:            Effects,
	grid_column:        Grid_Place,
	grid_row:           Grid_Place,
	justify_self:       Maybe(Align),
	// marker is what a list item draws before itself.
	marker:             ^Marker,
}

// Paint is the paint of a box-shaped node.
Paint :: struct {
	fill:      Fill,
	stroke:    Maybe(Stroke),
	radius:    Corners,
	radius_y:  Corners,
	under:     Color,
	// layers are the background layers under fill, the top one first, as CSS lists them.
	layers:    [dynamic]Fill,
	shadows:   [dynamic]Shadow,
	// text_clip is background-clip: text, the background shown only through the text inside.
	text_clip: bool,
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

// Instance draws another frame of the project, its component, with its props and what goes in
// its slots. What it shows of the component is only what those set.
Instance :: struct {
	using base: Base,
	component:  i64,
	tag:        string,
	props:      map[string]string,
	// css is what the tag's style sets on the component's root beyond its place and size.
	css:        map[string]string,
	sized_w:    bool,
	sized_h:    bool,
	children:   [dynamic]Node,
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
	// offset is the px calc() adds to a percentage.
	offset:  f64,
}

fixed :: proc(px: f64) -> Size {
	return Size{mode = .Fixed, px = px}
}

SIZE_HUG :: Size {
	mode = .Hug,
}
SIZE_FILL :: Size {
	mode = .Fill,
}

// Sides are top, right, bottom, left.
Sides :: [4]f64
// Corners are top-left, top-right, bottom-right, bottom-left.
Corners :: [4]f64

Margin :: struct {
	px:   Sides,
	auto: [4]bool,
}

Transform_Fn :: struct {
	kind:  Transform_Kind,
	x, y:  Length,
	z:     f64,
	angle: f64,
}

Transform_Kind :: enum {
	Translate,
	Scale,
	Rotate,
	Skew,
	Perspective, // x is the distance, px
	Rotate_X, // x is degrees
	Rotate_Y,
	Translate_Z, // x is px
	Scale_Z, // x is the factor
	Rotate_3D, // about the axis (x, y, z), normalised, by angle degrees
}

Length :: struct {
	value:   f64,
	percent: bool,
}

Origin :: [2]Length

Positioning :: enum {
	Static,
	Relative,
	Absolute,
	Sticky,
	Fixed,
}

POSITION_NAMES := [Positioning]string {
	.Static   = "static",
	.Relative = "relative",
	.Absolute = "absolute",
	.Sticky   = "sticky",
	.Fixed    = "fixed",
}

// out_of_flow is an absolute or fixed node, which takes no room among its siblings.
out_of_flow :: proc(positioning: Positioning) -> bool {
	return positioning == .Absolute || positioning == .Fixed
}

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

// Text_Wrap is where lines may break: word-break, overflow-wrap and text-wrap-style.
Text_Wrap :: struct {
	word_break:    Word_Break,
	overflow_wrap: Overflow_Wrap,
	style:         Wrap_Style,
}

Word_Break :: enum u8 {
	Normal,
	Break_All,
	Keep_All,
}

Overflow_Wrap :: enum u8 {
	Normal,
	Anywhere,
	Break_Word,
}

Wrap_Style :: enum u8 {
	Auto,
	Balance,
	Pretty,
}

Color :: struct {
	r, g, b, a: u8,
}

BLACK :: Color{0, 0, 0, 255}
WHITE :: Color{255, 255, 255, 255}

Fill :: union {
	Solid,
	Gradient,
	Image_Fill,
}

Solid :: struct {
	color: Color,
}

Gradient_Kind :: enum u8 {
	Linear,
	Radial,
	Conic,
}

// Radial_Extent is how far a radial gradient's ending shape reaches; Sized takes radius.
Radial_Extent :: enum u8 {
	Farthest_Corner,
	Farthest_Side,
	Closest_Corner,
	Closest_Side,
	Sized,
}

// Gradient is a CSS gradient image. Angles are CSS degrees: 0 points up, 90 to the right; a
// linear one's corner (to top right: {1, -1}) takes its angle from the box it paints. A
// background gradient is one tile the size of the box unless sized, like an image.
Gradient :: struct {
	kind:      Gradient_Kind,
	repeating: bool,
	angle:     f64,
	corner:    [2]i8,
	circle:    bool,
	extent:    Radial_Extent,
	radius:    [2]Length,
	at:        [2]Length,
	stops:     [dynamic]Stop,
	space:     Color_Space,
	tile:      Tile,
}

// Color_Space is where a gradient mixes its stops.
Color_Space :: enum u8 {
	Srgb,
	Linear_Srgb,
	Oklab,
	Oklch,
}

// Stop is a colour at a fraction of the gradient's line, ray or turn; px stops are lengths.
Stop :: struct {
	color: Color,
	pos:   Maybe(f64),
	px:    bool,
}

// Tile is where a background layer sits in its box (a percentage of the room left, or px) and
// whether it repeats; sized layers take size, a percentage on an axis in size_pct, else they
// fill the box.
Tile :: struct {
	position: [2]Length,
	sized:    bool,
	size:     [2]f64,
	size_pct: [2]bool,
	repeat:   [2]bool,
}

Image_Fill :: struct {
	src:      string,
	fit:      Fit,
	position: Position,
	sized:    bool,
	size:     [2]f64,
	size_pct: [2]bool,
	repeat:   [2]bool,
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
	side_styles: Maybe([4]Stroke_Style),
}

stroke_side_color :: proc(stroke: Stroke, side: int) -> Color {
	if colors, ok := stroke.side_colors.?; ok {
		return colors[side]
	}

	return stroke.color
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
	wrap:           Text_Wrap,
	shadows:        Text_Shadows,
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
	wrap:           Maybe(Text_Wrap),
	shadows:        Maybe(Text_Shadows),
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
	Wrap,
	Shadows,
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
	.Wrap           = "textWrap",
	.Shadows        = "textShadow",
}

// own_props are the properties a style sets.
own_props :: proc(text_style: Text_Style) -> Text_Props {
	own: Text_Props
	if text_style.color != nil {
		own += {.Color}
	}
	if text_style.font_family != nil {
		own += {.Font_Family}
	}
	if text_style.font_size != nil {
		own += {.Font_Size}
	}
	if text_style.font_weight != nil {
		own += {.Font_Weight}
	}
	if text_style.italic != nil {
		own += {.Italic}
	}
	if text_style.line_height != nil {
		own += {.Line_Height}
	}
	if text_style.letter_spacing != nil {
		own += {.Letter_Spacing}
	}
	if text_style.text_align != nil {
		own += {.Text_Align}
	}
	if text_style.decoration != nil {
		own += {.Decoration}
	}
	if text_style.text_transform != nil {
		own += {.Transform}
	}
	if text_style.font_features != nil {
		own += {.Font_Features}
	}
	if text_style.wrap != nil {
		own += {.Wrap}
	}
	if text_style.shadows != nil {
		own += {.Shadows}
	}

	return own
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
	font_size:     Maybe(f64),
	// shift raises the span's baseline in px (vertical-align: super, sub or a length).
	shift:         Maybe(f64),
}

Dimensions :: struct {
	w, h: f64,
}

// A prop sets a text layer's content, or shows or hides any other layer.
PARAM_TEXT :: "text"
PARAM_BOOLEAN :: "boolean"

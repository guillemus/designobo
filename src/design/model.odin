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

// Percents are the percentages of a node's style whose base only the layout knows, each added to
// the px of the field it is named after. Sides go top, right, bottom, left.
Percents :: struct {
	inset, padding, margin: Sides,
	min_h, max_h, basis:    f64,
	// gap is a box's own row and column gaps, of its own content box.
	gap:                    [2]f64,
	// inner is box-sizing: content-box, whose sizes grow by the padding.
	inner:                  bool,
}

Content_Size :: enum u8 {
	None,
	Min_Content,
	Max_Content,
	Fit_Content,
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
	percents:           Percents,
	// content_limits are min-width, max-width, min-height and max-height set to content sizes.
	content_limits:     [4]Content_Size,
	// basis_min is flex-basis: min-content.
	basis_min:          bool,
	// grow weighs a node that fills its parent's main axis against its siblings, as flex-grow;
	// 0 counts as 1.
	grow:               f64,
	basis:              Maybe(Size),
	// aspect is an aspect-ratio (width over height), which the layout applies to the side that
	// hugs; 0 for none.
	aspect:             f64,
	// aspect_inner makes the ratio that of the content box: box-sizing: content-box, or auto beside
	// the ratio.
	aspect_inner:       bool,
	// min_content_w is width: min-content on a hugging width.
	min_content_w:      bool,
	// max_content_w is width: max-content, likewise.
	max_content_w:      bool,
	// text_trim is text-box: what the first line's top and the last line's bottom are cut to.
	text_trim:          [2]Text_Edge,
	shrink:             Maybe(f64),
	align_self:         Maybe(Align),
	opacity:            Maybe(f64),
	// prop names the layer as a parameter of its frame used as a component (data-prop).
	prop:               string,
	// Hidden layers are left out wherever the frame is drawn; props show them.
	hidden:             bool,
	// invisible is visibility: hidden: the layer keeps its space but its own paint isn't drawn.
	invisible:          bool,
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
	// safe_align_self and safe_justify_self keep an item bigger than its space at its start.
	safe_align_self:    bool,
	safe_justify_self:  bool,
	// marker is what a list item draws before itself.
	marker:             ^Marker,
	// part marks a node a control draws from its state (control_children); it is drawn, but it is
	// not a node of the document, so no layer or edit reaches it.
	part:               bool,
	// valign is vertical-align on an atomic inline, a child of a text that sits on its lines.
	valign:             Vertical_Align,
	// outside marks an absolute layer of a component that goes against a box around the component,
	// until expanding it puts it there.
	outside:            bool,
	// switches are what shows and hides an absolute layer placed outside the element it is written
	// in: its own prop, then that of each element around it which has one or is hidden. It shows
	// when all of them do.
	switches:           [dynamic]Switch,
	// in_slots are the ids of the slot boxes an absolute layer is written in but placed outside of:
	// it goes when one of them is filled.
	in_slots:           [dynamic]string,
	// made_relative is whether expanding positioned the layer for the absolute ones in it.
	made_relative:      bool,
}

// Switch is a prop that shows and hides a layer, if any, and how it is without a value.
Switch :: struct {
	prop:   string,
	hidden: bool,
}

// Table_Part is what a box is in a table: the table itself, one of its rows or one of a row's cells.
Table_Part :: enum u8 {
	None,
	Table,
	Row,
	Cell,
	Caption,
}

Valign :: enum u8 {
	Top,
	Middle,
	Bottom,
	Baseline,
}

// Col is a table column element's span and px width, 0 when the column is auto.
Col :: struct {
	span:    int,
	width:   f64,
	// percent is a percentage of the table's width.
	percent: f64,
}

// Cell is a table cell's spans and vertical alignment; header marks a th.
Cell :: struct {
	col_span, row_span: int,
	valign:             Valign,
	header:             bool,
}

// Vertical_Align places an atomic inline on its line: its baseline raised by shift px, or by a
// keyword.
Vertical_Align :: struct {
	shift: f64,
	align: Maybe(Inline_Align),
}

// OBJECT_CHAR stands in a text for each of its children, atomic inlines, in order.
OBJECT_CHAR :: '\uFFFC'
OBJECT_STRING :: "\uFFFC"

// Paint is the paint of a box-shaped node.
Paint :: struct {
	fill:         Fill,
	stroke:       Maybe(Stroke),
	radius:       Corners,
	radius_y:     Corners,
	// radius_pct are the corners set as percentages of a box whose size the layout finds.
	radius_pct:   Corners,
	// radius_pct_y are their vertical radii when they differ, with radius_y.
	radius_pct_y: Corners,
	under:        Color,
	// layers are the background layers under fill, the top one first, as CSS lists them.
	layers:       [dynamic]Fill,
	shadows:      [dynamic]Shadow,
	// text_clip is background-clip: text, the background shown only through the text inside.
	text_clip:    bool,
	// bg_clip is background-clip: the box the background colour is drawn inside.
	bg_clip:      Background_Clip,
	// fill_clips and fill_origins are the boxes fill, then each of layers, is drawn inside and
	// sized and placed in.
	fill_clips:   [MAX_FILLS]Background_Clip,
	fill_origins: [MAX_FILLS]Background_Origin,
	// outline is a CSS outline the stroke can't hold: one beside a border, or at another offset.
	outline:      Maybe(Outline),
}

Background_Clip :: enum u8 {
	Border_Box,
	Padding_Box,
	Content_Box,
}

Background_Origin :: enum u8 {
	Padding_Box,
	Border_Box,
	Content_Box,
}

Outline :: struct {
	color:  Color,
	width:  f64,
	style:  Stroke_Style,
	offset: f64,
}

Box :: struct {
	using base:   Base,
	using paint:  Paint,
	layout:       Layout,
	gap:          f64,
	padding:      Sides,
	align:        Align,
	justify:      Justify,
	wrap:         bool,
	// reversed is flex-direction: row-reverse or column-reverse, and wrap_back wrap-reverse.
	reversed:     bool,
	wrap_back:    bool,
	// safe_justify and safe_content are the safe of justify-content and align-content.
	safe_justify: bool,
	safe_content: bool,
	// safe_align is that of align-items.
	safe_align:   bool,
	clip:         bool,
	// clip_only is overflow: clip, which clips but, not being a scroll container, keeps a flex
	// item's automatic minimum size.
	clip_only:    bool,
	// clip_x and clip_y are the axes of overflow: clip when it clips just one.
	clip_x:       bool,
	clip_y:       bool,
	// text_style is what the box declares for the text inside it, as CSS inheritance would pass
	// it down. It is not painted.
	text_style:   Text_Style,
	children:     [dynamic]Node,
	// slot marks a box of a component that takes an instance's children (data-slot), by name.
	slot:         Maybe(string),
	grid:         Grid,
	// table is the box's part of a table: its table (layout Table, whose children are rows), a
	// row (whose children are cells) or a cell.
	table:        Table_Part,
	// spacing is border-spacing, horizontal then vertical, of a table; collapse is
	// border-collapse: collapse and fixed_layout is table-layout: fixed.
	spacing:      [2]f64,
	collapse:     bool,
	fixed_layout: bool,
	cell:         Cell,
	cols:         [dynamic]Col,
	// control is set on a form control. Its document children are its content (a button's
	// label); the parts it draws from its state come from control_children.
	control:      ^Control,
	// inline_block is display: inline-block on a box in a text: its baseline is its last line's,
	// or its bottom margin edge when it has none or scrolls.
	inline_block: bool,
	// flow marks a block container (display: block, not flex or grid), which paints the boxes in it
	// before their text.
	flow:         bool,
	// flow_text marks a block container of just the text in it.
	flow_text:    bool,
}

// Control_Kind is the form element a control box is: it is written back as that element.
Control_Kind :: enum u8 {
	Button,
	Input,
	Textarea,
	Select,
}

// Control is what a form element says besides its style. Its visible parts are built from it at
// render time (control_children), so export writes only the element and its state.
Control :: struct {
	kind:         Control_Kind,
	// disabled is the disabled attribute: the control is drawn greyed.
	disabled:     bool,
	// typography is the text style the control's text is set in, resolved at import.
	typography:   Typography,
	transform:    Text_Transform,
	// styled is a control that sets its own background or border, which loses the native look
	// for the default frame of its kind.
	styled:       bool,
	// type is an input's type: text, search, email, password, url, tel, number, checkbox, radio,
	// or submit, reset and button (which draw as a button). A <button> has none.
	type:         string,
	value:        string,
	placeholder:  string,
	checked:      bool,
	// accent is accent-color, which a checked checkbox or radio is drawn in; nil for the default.
	accent:       Maybe(Color),
	// size is the default width of an input, in characters.
	size:         int,
	// rows and cols are a textarea's default size.
	rows, cols:   int,
	// options are a select's option texts; selected is the one it shows.
	options:      [dynamic]string,
	selected:     int,
	has_selected: bool,
}

Grid :: struct {
	columns:       [dynamic]Track,
	rows:          [dynamic]Track,
	// auto_rows and auto_columns size the tracks past those, in turns.
	auto_rows:     [dynamic]Track,
	auto_columns:  [dynamic]Track,
	// sub_columns and sub_rows are subgrid: the tracks of the grid this one is an item of.
	sub_columns:   bool,
	sub_rows:      bool,
	// flow_column is grid-auto-flow: column, which fills each column before the next.
	flow_column:   bool,
	// dense fills the holes earlier items left.
	dense:         bool,
	row_gap:       Maybe(f64),
	justify_items: Align,
	safe_items:    bool,
	align_content: Maybe(Justify),
}

Track :: struct {
	min, max: Track_Size,
	repeat:   Auto_Repeat,
}

Track_Size :: struct {
	unit:   Track_Unit,
	value:  f64,
	// offset is the px a Percent size adds, from calc(50% - 10px).
	offset: f64,
}

Track_Unit :: enum {
	Auto,
	Px,
	Percent,
	Fr,
	Min_Content,
	Max_Content,
	// Fit_Content is fit-content(value px): max-content, at most value.
	Fit_Content,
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
	// size_probe is a control's size text, which sizes it as its size or cols attribute does.
	size_probe:       bool,
	// round_up makes the text's width whole px, as a select's size text is.
	round_up:         bool,
	// children are the atomic inlines on the text's lines (inline-blocks, images, svgs), each
	// where the text has an OBJECT_CHAR.
	children:         [dynamic]Node,
	// link is where the element itself, or one around it, goes as a link; its spans' are inside it.
	link:             string,
	// folded is the format all of the text shares, which typography has too; nil when none.
	folded:           ^Folded_Format,
	// lists hangs the lines a list item of the text wraps to under its words (data-lists).
	lists:            bool,
	// boxes are the inline boxes around parts of the text, each after the one that holds it.
	boxes:            [dynamic]Span_Box,
}

// Span_Box is an inline element with a box of its own: a background, border, padding or margin
// that flows with the text and is cut where its line breaks.
Span_Box :: struct {
	using paint:  Paint,
	// parent is 1 + the box around this one in Text.boxes, 0 for none.
	parent:       int,
	// format is the element's own format, whose font gives the box its height.
	format:       Span,
	// padding includes the border, as a Box's does.
	padding:      Sides,
	margin_left:  f64,
	margin_right: f64,
}

// Folded_Format is a format inside a text's element that its whole text shares: base is the
// element's own style, which the span's fields are relative to.
Folded_Format :: struct {
	base: Typography,
	span: Span,
}

Image :: struct {
	using base:  Base,
	using paint: Paint,
	src:         string,
	// video is the absolute path of a video file: a <video>. src is then its poster, or without one
	// STILL_PREFIX and the path.
	video:       string,
	fit:         Fit,
	position:    Position,
	// offset is px added to the position, as in Image_Fill.
	offset:      [2]f64,
	// natural is the size of the image itself in px, which its width and height follow where the
	// style leaves them; 0 when unknown.
	natural:     Dimensions,
	// padding includes the border, as a box's.
	padding:     Sides,
}

// image_natural finds the size of the image at a src, as image:<sha>. The app sets it.
image_natural: proc(src: string) -> (Dimensions, bool)

// SVG keeps the sanitised markup; color is its currentColor.
SVG :: struct {
	using base:  Base,
	using paint: Paint,
	markup:      string,
	// padding includes the border, as a box's.
	padding:     Sides,
	// natural is its size where the style leaves it: its width and height, else its viewBox's.
	natural:     Dimensions,
	color:       Color,
	own_color:   bool,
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
	// placed is where the tag was read, for reading its component there.
	placed:     ^Placement,
	children:   [dynamic]Node,
}

// Placement is an instance's place as its frame's source gives it: the parent it sits in, what its
// tag's style writes, and the margins it had before collapsing with its neighbours'.
Placement :: struct {
	parent:     Parent_Context,
	decls:      []Decl,
	margin:     Margin,
	// atom is whether it sits on a line of text.
	atom:       bool,
	// part is the part of a table it is, if any; valign is what its row or row group aligns cells to,
	// and row_fill what its row group paints on it.
	part:       Placed_Part,
	valign:     Maybe(Valign),
	row_fill:   Fill,
	// containing is what the children of the nearest positioned layer around it resolve against.
	containing: Parent_Context,
}

Placed_Part :: enum u8 {
	None,
	Row_Group,
	Row,
	Cell,
	Caption,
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
	// lo and hi are what max(), min() and clamp() keep a percentage between, 0 for none. They
	// apply only where the percentage does.
	lo, hi:  f64,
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
	Table,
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
	None,
	Scale_Down,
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
	Double,
	Groove,
	Ridge,
	Inset,
	Outset,
}

Text_Align :: enum {
	Left,
	Center,
	Right,
	Justify,
}

// Text_Align_Last is text-align-last: Auto takes text-align, except that justify starts the line.
Text_Align_Last :: enum {
	Auto,
	Left,
	Center,
	Right,
	Justify,
}

Decoration :: struct {
	lines:            Decoration_Lines,
	style:            Decoration_Style,
	color:            Maybe(Color),
	thickness:        f64,
	// underline_offset is text-underline-offset in px; nil is auto.
	underline_offset: Maybe(f64),
	// skip_ink is false for text-decoration-skip-ink: none, a line through the descenders; nil is
	// auto.
	skip_ink:         Maybe(bool),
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
	hint:  bool, // no colour of its own: where the ones around it are mixed evenly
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
	// offset is px added to a position that is a percentage.
	offset:   [2]f64,
}

Image_Fill :: struct {
	src:      string,
	fit:      Fit,
	position: Position,
	// offset is px added to the position, from lengths and edge offsets such as right 12px.
	offset:   [2]f64,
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

// Text_Indent is text-indent: px plus a fraction of the containing block's width.
Text_Indent :: struct {
	px:  f64,
	pct: f64,
}

// Typography is a text node's resolved style. line_height is a multiple of font_size, 0 for normal.
Typography :: struct {
	color:           Color,
	font_family:     string,
	font_size:       f64,
	font_weight:     int,
	italic:          bool,
	line_height:     f64,
	// line_height_px: it was set in px, so spans of another size keep it as is.
	line_height_px:  bool,
	letter_spacing:  f64,
	word_spacing:    f64,
	text_indent:     Text_Indent,
	text_align:      Text_Align,
	text_align_last: Text_Align_Last,
	decoration:      Decoration,
	font_features:   Font_Features,
	wrap:            Text_Wrap,
	shadows:         Text_Shadows,
	stroke:          Text_Stroke,
	// weight_axis is font-variation-settings' "wght", drawn whatever font_weight is; 0 for none.
	weight_axis:     int,
}

// Text_Stroke is -webkit-text-stroke, centred on the outline of the glyphs; no colour is the text's.
Text_Stroke :: struct {
	width: f64,
	color: Maybe(Color),
}

// Text_Edge is where text-box-trim cuts a side of a text to: the font's ascent or descent, the top
// of its capitals or of its x, or the baseline.
Text_Edge :: enum u8 {
	None,
	Text,
	Cap,
	Ex,
	Alphabetic,
}

TEXT_EDGE_NAMES := [Text_Edge]string {
	.None       = "auto",
	.Text       = "text",
	.Cap        = "cap",
	.Ex         = "ex",
	.Alphabetic = "alphabetic",
}

DEFAULT_TYPOGRAPHY :: Typography {
	color       = BLACK,
	font_family = "Inter",
	font_size   = 16,
	font_weight = 400,
}

// Text_Style is what a box declares; absent fields inherit from its parent.
Text_Style :: struct {
	color:           Maybe(Color),
	font_family:     Maybe(string),
	font_size:       Maybe(f64),
	font_weight:     Maybe(int),
	italic:          Maybe(bool),
	line_height:     Maybe(Line_Height),
	letter_spacing:  Maybe(f64),
	word_spacing:    Maybe(f64),
	text_indent:     Maybe(Text_Indent),
	text_align:      Maybe(Text_Align),
	text_align_last: Maybe(Text_Align_Last),
	decoration:      Maybe(Decoration),
	text_transform:  Maybe(Text_Transform),
	font_features:   Maybe(Font_Features),
	wrap:            Maybe(Text_Wrap),
	shadows:         Maybe(Text_Shadows),
	stroke:          Maybe(Text_Stroke),
	weight_axis:     Maybe(int),
}

Text_Prop :: enum u16 {
	Color,
	Font_Family,
	Font_Size,
	Font_Weight,
	Italic,
	Line_Height,
	Letter_Spacing,
	Word_Spacing,
	Text_Indent,
	Text_Align,
	Text_Align_Last,
	Decoration,
	Transform,
	Font_Features,
	Wrap,
	Shadows,
	Stroke,
	Weight_Axis,
}
Text_Props :: bit_set[Text_Prop;u32]

// The stored names of Text_Props, in bit order.
TEXT_PROP_NAMES := [Text_Prop]string {
	.Color           = "color",
	.Font_Family     = "fontFamily",
	.Font_Size       = "fontSize",
	.Font_Weight     = "fontWeight",
	.Italic          = "italic",
	.Line_Height     = "lineHeight",
	.Letter_Spacing  = "letterSpacing",
	.Word_Spacing    = "wordSpacing",
	.Text_Indent     = "textIndent",
	.Text_Align_Last = "textAlignLast",
	.Text_Align      = "textAlign",
	.Decoration      = "decoration",
	.Transform       = "textTransform",
	.Font_Features   = "fontFeatures",
	.Wrap            = "textWrap",
	.Shadows         = "textShadow",
	.Stroke          = "textStroke",
	.Weight_Axis     = "weightAxis",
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
	if text_style.word_spacing != nil {
		own += {.Word_Spacing}
	}
	if text_style.text_indent != nil {
		own += {.Text_Indent}
	}
	if text_style.text_align_last != nil {
		own += {.Text_Align_Last}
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
	if text_style.stroke != nil {
		own += {.Stroke}
	}
	if text_style.weight_axis != nil {
		own += {.Weight_Axis}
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
	text:           string,
	font_family:    Maybe(string),
	font_weight:    Maybe(int),
	italic:         Maybe(bool),
	color:          Maybe(Color),
	decoration:     Maybe(Decoration),
	font_features:  Maybe(Font_Features),
	font_size:      Maybe(f64),
	line_height:    Maybe(Line_Height),
	letter_spacing: Maybe(f64),
	word_spacing:   Maybe(f64),
	shadows:        Maybe(Text_Shadows),
	stroke:         Maybe(Text_Stroke),
	weight_axis:    Maybe(int),
	// shift raises the span's baseline in px (vertical-align: super, sub or a length).
	shift:          Maybe(f64),
	// align places the span by the font metrics of the text or the line (vertical-align: middle,
	// text-top, text-bottom, top, bottom).
	align:          Maybe(Inline_Align),
	// link is where the run's <a href> goes, "" for none. The run's look is its own style.
	link:           string,
	// box is 1 + the innermost of Text.boxes the run is in, 0 for none.
	box:            int,
}

Inline_Align :: enum u8 {
	Middle,
	Text_Top,
	Text_Bottom,
	Top,
	Bottom,
}

Dimensions :: struct {
	w, h: f64,
}

// A prop sets a text layer's content, or shows or hides any other layer.
PARAM_TEXT :: "text"
PARAM_BOOLEAN :: "boolean"

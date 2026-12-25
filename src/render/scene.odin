package renderer

import design "app:design"
import "app:prof"
import "base:runtime"
import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "core:strings"

Color :: [4]u8

Node_Kind :: enum u8 {
	Box,
	Rect,
	Text,
	Image,
	Svg,
}

NODE_KIND_NAMES := [Node_Kind]string {
	.Box   = "box",
	.Rect  = "rect",
	.Text  = "text",
	.Image = "image",
	.Svg   = "svg",
}

Size_Mode :: enum u8 {
	Fixed,
	Hug,
	Fill,
}

Layout_Mode :: enum u8 {
	None,
	Row,
	Column,
	Grid,
	Table,
}

// Table_Part is a table node's part: the table, a row or a cell (table.odin).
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

// A grid column or row, as CSS minmax(min, max); a lone size has min == max (grid.odin).
Track :: struct {
	min, max: Track_Size,
	repeat:   Track_Repeat,
}

Track_Size :: struct {
	unit:   Track_Unit,
	value:  f32, // px, a percentage as a fraction, or an fr factor
	offset: f32, // px a percentage adds
}

Track_Unit :: enum u8 {
	Auto,
	Px,
	Percent,
	Fr,
	Min_Content,
	Max_Content,
	Fit_Content,
}

// Tracks of repeat(auto-fill, tracks) or repeat(auto-fit, tracks): as many as fit the grid.
Track_Repeat :: enum u8 {
	None,
	Fill,
	Fit,
}

// A node's tracks in fr.tracks.
Track_Range :: struct {
	first, count: u32,
}

Align :: enum u8 {
	Start,
	Center,
	End,
	Stretch,
	Baseline, // first text baselines line up (CSS align-items: baseline)
}

Justify :: enum u8 {
	Start,
	Center,
	End,
	Space_Between,
	Space_Around,
	Space_Evenly,
}

// Auto defers to the parent's `align`; the rest map onto Align by subtracting one.
Align_Self :: enum u8 {
	Auto,
	Start,
	Center,
	End,
	Stretch,
	Baseline,
}

// Which edges an absolute child is anchored to (CSS left/top/right/bottom).
Anchor :: enum u8 {
	Left,
	Top,
	Right,
	Bottom,
}

Decoration :: enum u8 {
	Underline,
	Line_Through,
	Overline,
}

Decoration_Style :: enum u8 {
	Solid,
	Double,
	Dotted,
	Dashed,
	Wavy,
	Box, // not a line: a line's part of an inline box
}

// A CSS text-decoration: no color is the text's, zero thickness the font's, no offset the font's
// underline position.
Text_Decoration :: struct {
	lines:            bit_set[Decoration;u8],
	style:            Decoration_Style,
	has_color:        bool,
	color:            Color,
	thickness:        f32,
	has_offset:       bool,
	underline_offset: f32, // px from the baseline, set by text-underline-offset
	no_skip:          bool, // text-decoration-skip-ink: none
}

Text_Align :: enum u8 {
	Left,
	Center,
	Right,
	Justify,
}

Text_Align_Last :: enum u8 {
	Auto,
	Left,
	Center,
	Right,
	Justify,
}

Stroke_Align :: enum u8 {
	Inside,
	Center,
	Outside,
}

Stroke_Style :: enum u8 {
	Solid,
	Dashed,
	Dotted,
	Double,
	Groove,
	Ridge,
	Inset,
	Outset,
}

Image_Fit :: enum u8 {
	Cover,
	Contain,
	Fill,
	None,
	Scale_Down,
}

Content_Size :: enum u8 {
	None,
	Min,
	Max,
	Fit,
}

Transform_Kind :: enum u8 {
	Translate,
	Scale,
	Rotate,
	Skew,
	Perspective, // values[0] is the distance
	Rotate_X,
	Rotate_Y,
	Translate_Z,
	Scale_Z,
	Rotate_3D, // values are the unit axis, then degrees
}

// One CSS transform function. Translate is in px, or a fraction of the node's own box on an
// axis in pct; scale is a factor per axis; rotate (v[0]) and skew are degrees.
Transform_Fn :: struct {
	kind:    Transform_Kind,
	percent: bit_set[0 ..< 2;u8],
	values:  [4]f32,
}

Fill_Kind :: enum u8 {
	None,
	Solid,
	Gradient,
	Image,
}

// Offset into the owning frame's string pool. Offsets instead of slices so the pool can grow
// and be compacted without fixing up pointers.
Str :: struct {
	offset, len: u32,
}

Rect :: struct {
	x, y, w, h: f32,
}

Marker_Shape :: enum u8 {
	None,
	Disc,
	Circle,
	Square,
	Text,
}

// Bg_Clip is CSS background-clip: the box the fill is drawn inside.
Bg_Clip :: enum u8 {
	Border,
	Padding,
	Content,
}

Node :: struct {
	id:                   Str,
	// Not drawn: the inspector shows them as the document has them (selection_info).
	name:                 Str,
	// The path of the video an image node is the still of, empty for the others.
	video:                Str,
	end:                  u32, // index one past the last descendant (nodes are stored in pre-order)
	parent:               u32, // index of the parent node (the root's is 0), set by layout
	paint_span:           u32,
	kind:                 Node_Kind,
	w_mode, h_mode:       Size_Mode,
	layout:               Layout_Mode,
	align:                Align,
	justify:              Justify,
	table:                Table_Part,
	valign:               Valign, // a table cell's vertical alignment
	collapse:             bool, // a table or its cell in border-collapse: collapse
	edge_inset:           [4]f32, // a collapsed box's inset: half its winning borders, top, right, bottom, left
	joints:               [4][2]f32, // where a collapsed cell's sides start and end (edge_joint), left or top first
	fixed_layout:         bool, // a table's table-layout: fixed
	wrap:                 bool,
	absolute:             bool,
	marker:               Marker_Shape, // a list item's marker, the first child of its item
	positioned:           bool, // CSS position: relative, sticky or fixed
	sticky:               bool,
	fixed:                bool, // absolute against anchor, not its parent
	anchor:               u32, // layout output: a fixed node's containing block, the root or a holds_fixed ancestor
	holds_fixed:          bool, // a transform, perspective or filter: the containing block of fixed nodes inside
	clip:                 bool,
	flow:                 bool, // a block container: its boxes paint before their text
	flow_text:            bool, // a block of just a text
	scroller:             bool, // clips as a scroll container (not overflow: clip): no automatic minimum size
	fill_kind:            Fill_Kind,
	stroke_align:         Stroke_Align,
	stroke_sides:         bool, // stroke_widths differ per side (CSS border-*), always inside
	stroke_multi:         bool, // stroke_colors or stroke_styles differ per side; implies stroke_sides
	stroke_style:         Stroke_Style,
	outline_style:        Stroke_Style,
	bg_clip:              Bg_Clip, // the background color's
	fill_clip:            Bg_Clip,
	fill_origin:          Bg_Clip, // the box the fill is sized and placed in
	fills_clipped:        bool, // some background is drawn inside less than the border box
	text_align:           Text_Align,
	fit:                  Image_Fit,
	align_self:           Align_Self,
	anchors:              bit_set[Anchor;u8],
	frozen:               bool, // layout scratch: fill size pinned by a min/max constraint
	nowrap:               bool, // text stays on one line and overflows, without an ellipsis
	size_probe:           bool, // a control's size text: its width is what its size attribute gives
	round_up:             bool, // a select's size text: its width is whole px
	clip_axis:            Clip_Axis, // the one axis overflow-x or overflow-y: clip clips
	safe_main:            bool, // CSS justify-content: safe, which doesn't overflow past the start
	safe_lines:           bool, // likewise align-content
	reversed:             bool, // CSS row-reverse or column-reverse
	wrap_back:            bool, // CSS wrap-reverse
	part:                 bool, // drawn from a control's state, not a document node: no layer, no hit
	max_content_w:        bool, // likewise, width: max-content
	text_trim:            [2]design.Text_Edge, // text-box-trim: what the first and last lines are cut to
	// Whether align-items, justify-items, align-self and justify-self are safe: an item bigger than
	// its space stays at its start.
	safe_items:           bool,
	safe_justify_items:   bool,
	safe_self:            bool,
	safe_justify_self:    bool,
	min_content_w:        bool, // a hugging width takes the min-content width, as CSS width: min-content
	min_w_set:            bool, // minW was given, which replaces CSS's automatic minimum of flex items
	min_h_set:            bool, // likewise minH
	late_stroke:          bool, // a clipping box whose child reaches into the stroke band paints the stroke after the subtree
	basis_content:        bool,
	basis_min:            bool, // flex-basis: min-content
	content_limits:       [4]Content_Size, // min and max width, then min and max height
	basis_set:            bool, // a flex-basis on an item that doesn't fill, used instead of its size
	written_clip:         bool,
	z_set:                bool, // z is CSS z-index; without it, auto
	isolate:              bool, // CSS isolation: isolate, a stacking context
	backface_hidden:      bool, // CSS backface-visibility: hidden
	justify_items:        Align, // a grid's inline-axis alignment of its items in their cells
	justify_self:         Align_Self,
	align_content:        Justify, // a grid's rows in its free height, when align_content_set
	// Without align-content (CSS normal), a grid stretches its auto rows over its free height.
	align_content_set:    bool,
	margin_auto:          bit_set[0 ..< 4;u8],
	origin_percent:       bit_set[0 ..< 2;u8],
	direction:            Text_Dir,
	max_lines:            u16,
	text_index:           u32, // 1 + its index in fr.texts, 0 for none (text_of)
	grid_index:           u32, // 1 + its index in fr.grids, 0 for none (grid_of)
	percents:             u32, // 1 + its index in fr.percents, 0 for none
	effect_index:         u32, // 1 + its index in fr.effects, 0 for none (effect_of)
	x, y, w, h:           f32,
	right, bottom:        f32,
	min_w, max_w:         f32,
	percent_min_w:        f32,
	percent_max_w:        f32,
	min_h, max_h:         f32,
	gap:                  f32,
	row_gap:              f32, // between a wrapping row's lines
	grow:                 f32, // a fill's weight against its siblings that fill, as CSS flex-grow; 0 is 1
	basis:                f32,
	aspect:               f32, // CSS aspect-ratio, width over height; 0 for none
	aspect_inner:         bool, // the ratio is the content box's
	natural:              [2]f32, // the size of an image itself, which sizes it; 0 when unknown
	shrink:               f32,
	// A percentage of the parent's content box as a fraction, 0 for none: layout turns it into a
	// fixed size once it knows the parent's, and hugs until then.
	percent_w, percent_h: f32,
	offset_w, offset_h:   f32, // px calc() adds to a percentage
	offset_min_w:         f32, // likewise to percent_min_w and percent_max_w
	offset_max_w:         f32,
	padding:              [4]f32, // top, right, bottom, left
	// CSS margin outside the box, top, right, bottom, left; an auto side is 0 here and takes free
	// space on its axis.
	margin:               [4]f32,
	z:                    i32,
	// CSS transform functions in fr.transforms, in the order they apply; paint only.
	transform_first:      u32,
	transform_count:      u32,
	origin:               [2]f32, // transform-origin, px or a fraction of the box on an axis in origin_pct
	perspective:          f32, // CSS perspective on the children, 0 for none
	perspective_origin:   [2]f32, // like origin
	perspective_percent:  bit_set[0 ..< 2;u8],
	fill:                 Color,
	under:                Color,
	gradient:             u32,
	stroke:               Color,
	stroke_colors:        [4]Color, // top, right, bottom, left, when stroke_multi
	stroke_styles:        [4]Stroke_Style, // likewise
	stroke_width:         f32, // the widest side
	stroke_widths:        [4]f32, // top, right, bottom, left
	outline:              Color, // a CSS outline drawn apart from the stroke, when outline_width > 0
	outline_width:        f32,
	outline_offset:       f32,
	radius:               [4]f32, // tl, tr, br, bl
	radius_y:             [4]f32,
	opacity:              f32,
	shadow_first:         u32,
	shadow_count:         u32,
	// Background layers under the fill, in fr.fills, the top one first.
	layer_first:          u32,
	layer_count:          u32,
	image:                i32, // image node source or image fill, -1 = none
	image_pos:            [2]f32, // CSS object-/background-position as fractions of the free space
	image_px:             [2]f32, // px added to image_pos
	bg_size:              [2]f32,
	bg_size_pct:          bit_set[0 ..< 2;u8],
	bg_repeat:            bit_set[0 ..< 2;u8],
	bg_sized:             bool,
	svg:                  i32, // -1 = none
	// A child of a text sits on its lines as an atomic inline (CSS inline-block, image, svg):
	// placed by vertical-align, its baseline its last line's when inline_block.
	inline_align:         Inline_Align,
	valign_shift:         f32, // px its baseline is raised
	inline_block:         bool,
	cut:                  bool, // layout output: an atomic inline an ellipsis or line clamp left out, not drawn
	// An inline box of a text is a child after its atomic inlines, always cut: draw_inline_boxes
	// draws its paint around its parts of the lines (decorations of style Box). inline_box is 1 + its
	// parent box, or 1 for none; its font, size, inline_align and valign_shift place it.
	inline_box:           u16,
	box_font:             u16,
	box_size:             f32,

	// Layout output, relative to the frame origin.
	box:                  Rect,
	bounds:               Rect, // painted area of the node and its subtree
	content_w:            f32,
	min_content:          f32, // min-content width: narrowest the content gets without overflowing
	content_h:            f32,
	line_x, line_y:       f32, // an atomic inline's border box from its text's, set by layout_text
	// Where the node paints: frame units of its layout box to frame units on screen, its
	// ancestors' transforms included. Hit testing and highlights follow it (paint_box).
	xform:                Xform,
	// 1 + the node's own Warp in fr.warps, 0 for none; xform stops short of it.
	warp_index:           u32,
	// 1 + the Warp of the nearest warped node from this one up, whose projection takes the node's
	// xform to the screen; 0 for none.
	projection_index:     u32,
}

Text_Info :: struct {
	text:             Str,
	family:           Str, // fontFamily as written, before generic families map to Noto
	source:           Str, // the text before textTransform; empty when it is the text
	span_first:       u32, // rich text runs in fr.spans; none means one run in the node's style
	span_count:       u32,
	font_size:        f32,
	line_height:      f32, // multiple of font_size
	line_height_px:   bool, // set in px: spans of another size keep it
	letter_spacing:   f32,
	word_spacing:     f32,
	align_last:       Text_Align_Last,
	// text-indent: px plus a fraction of the box width, on the first line only.
	indent_px:        f32,
	indent_pct:       f32,
	decoration:       Text_Decoration,
	font:             u16,
	features:         u16, // OpenType feature set (feature_intern), 0 for the font's defaults
	stroke_width:     f32, // -webkit-text-stroke, px
	stroke:           Color,
	wrap:             design.Text_Wrap,
	lists:            bool, // the lines a list item wraps to hang under its words
	box_first:        u32, // its inline boxes' nodes, from its own
	box_count:        u16,
	// text-shadow in fr.shadows, the first on top.
	shadow_first:     u32,
	shadow_count:     u32,
	// Layout output.
	glyph_first:      u32,
	glyph_count:      u32,
	line_first:       u32,
	line_count:       u32,
	decoration_first: u32,
	decoration_count: u32,
}

Grid_Info :: struct {
	// A grid's tracks and its gap between rows (gap is between columns); a grid item's CSS
	// grid-column and grid-row as start line, end line and span, 0 for auto.
	columns, rows: Track_Range,
	auto_rows:     Track_Range,
	auto_columns:  Track_Range,
	sub_columns:   bool, // grid-template-columns: subgrid
	sub_rows:      bool,
	flow_column:   bool,
	dense:         bool, // grid-auto-flow: dense
	row_gap:       f32,
	grid_column:   [3]i16,
	grid_row:      [3]i16,
	// Layout output. A grid item's cell: column, row, column span, row span. A grid's track
	// sizes in fr.grid, its columns then its rows.
	cell:          [4]u16,
	grid_first:    u32,
	grid_columns:  u16,
	grid_rows:     u16,
	// How often a grid's auto-repeat columns and rows repeat, and those auto-fit left out.
	repeats:       [2]u16,
	dropped:       [2]Dropped_Tracks,
}

DROPPABLE_TRACKS :: 128

Dropped_Tracks :: bit_set[0 ..< DROPPABLE_TRACKS;u128]

@(rodata)
NO_TEXT := Text_Info{}

@(rodata)
NO_GRID := Grid_Info{}

text_of :: #force_inline proc(frame: ^Frame, node: ^Node) -> ^Text_Info {
	if node.text_index == 0 do return &NO_TEXT

	return &frame.texts[node.text_index - 1]
}

grid_of :: #force_inline proc(frame: ^Frame, node: ^Node) -> ^Grid_Info {
	if node.grid_index == 0 do return &NO_GRID

	return &frame.grids[node.grid_index - 1]
}

text_add :: proc(frame: ^Frame, node: ^Node) -> ^Text_Info {
	if node.text_index == 0 {
		append(&frame.texts, Text_Info{font_size = 16})
		node.text_index = u32(len(frame.texts))
	}

	return &frame.texts[node.text_index - 1]
}

grid_add :: proc(frame: ^Frame, node: ^Node) -> ^Grid_Info {
	if node.grid_index == 0 {
		append(&frame.grids, Grid_Info{})
		node.grid_index = u32(len(frame.grids))
	}

	return &frame.grids[node.grid_index - 1]
}

MAX_STOPS :: 32

Gradient_Kind :: enum u8 {
	Linear,
	Radial,
	Conic,
}

// A CSS gradient as the document has it (design.Gradient); what depends on the box resolves
// when it is drawn (paint_record). Lengths are px, or fractions of the box in the pct sets.
Gradient :: struct {
	kind:       Gradient_Kind,
	repeating:  bool,
	space:      u8, // design.Color_Space
	circle:     bool,
	extent:     u8, // design.Radial_Extent
	corner:     [2]i8,
	angle:      f32, // CSS degrees: 0 = to top, 90 = to right; a conic gradient's from
	radius:     [2]f32,
	radius_pct: bit_set[0 ..< 2;u8],
	at:         [2]f32,
	at_pct:     bit_set[0 ..< 2;u8],
	tile_pos:   [2]f32,
	tile_pct:   bit_set[0 ..< 2;u8],
	tile_px:    [2]f32, // added to a tile_pos that is a fraction
	count:      u32,
	stops:      [MAX_STOPS]Gradient_Stop,
}

Gradient_Stop :: struct {
	pos:   f32, // a fraction of the line, ray or turn; px when px
	color: Color,
	set:   bool, // pos was given
	px:    bool,
	hint:  bool, // no color: where the stops around it are mixed evenly
}

// A background layer under a node's own fill (Node.layer_first): the node's fill fields, for
// one more layer. Gradients keep theirs here too (Node.gradient).
Fill_Layer :: struct {
	kind:        Fill_Kind,
	color:       Color,
	image:       i32,
	fit:         Image_Fit,
	image_pos:   [2]f32,
	image_px:    [2]f32,
	bg_size:     [2]f32,
	bg_size_pct: bit_set[0 ..< 2;u8],
	bg_repeat:   bit_set[0 ..< 2;u8],
	bg_sized:    bool,
	clip:        Bg_Clip,
	origin:      Bg_Clip,
	gradient:    Gradient,
}

// A CSS box-shadow. Outer ones show only outside the border box; inset ones inside the padding
// box, over the fill.
Shadow :: struct {
	x, y, blur, spread: f32,
	color:              Color,
	inset:              bool,
	span:               u16, // 1 + the only span of the text it is of, 0 for all of them
}

Glyph :: struct {
	x, y: f32, // glyph origin (pen plus shaping offset), relative to the text node box
	id:   u32, // glyph index in `font`
	font: u16, // the face actually used, which may be a fallback
	span: u16, // index into the node's spans (0 when it has none)
}

// vertical-align keywords that place a span or an atomic inline by the text's font metrics or
// the line; None places it by shift.
Inline_Align :: enum u8 {
	None,
	Middle,
	Text_Top,
	Text_Bottom,
	Top, // the line box's top
	Bottom,
}

// A run of rich text: a byte range of the node's text with its own font, color and decoration.
Span :: struct {
	start, end:      u32, // relative to the node's text
	font:            u16,
	decoration:      Text_Decoration,
	color:           Color,
	features:        u16,
	size:            f32, // font size in px
	letter:          f32, // letter-spacing and word-spacing, px
	word:            f32,
	line_height:     f32, // a multiple of size, or px; 0 for normal
	line_height_px:  bool,
	line_height_own: bool, // set on the span, not the text's
	shift:           f32, // baseline raised by vertical-align, px
	align:           Inline_Align,
	stroke_width:    f32, // -webkit-text-stroke, px
	stroke:          Color,
	box:             u16, // 1 + the innermost inline box it is in, 0 for none
}

// One decoration line, laid out with the text (relative to the node box). h is its thickness; a
// double line is two, and a wavy one h thick starts at the top of its wave. For style Box it is
// the border box of an inline box's part on a line, and span is the box's index.
Decoration_Rect :: struct {
	x, y, w, h:     f32,
	color:          Color,
	style:          Decoration_Style,
	// Glyphs of the text's line reaching into the band skip_h tall at skip_y open a gap in it; 0
	// for none.
	skip_y, skip_h: f32,
	line:           u32,
	span:           u16,
	ends:           Box_Ends,
}

// Box_Ends are the ends of an inline box a line has, which its side borders, padding and corners
// go to.
Box_Ends :: bit_set[Box_End;u8]
Box_End :: enum u8 {
	Left,
	Right,
}

Text_Line :: struct {
	x, y, w, h:  f32, // line box relative to the text node box
	baseline:    f32,
	glyph_first: u32,
	glyph_count: u32,
	start, end:  u32, // logical byte range of the node's text on this line (SVG export)
	ellipsis:    bool, // the line ends in "…"
	rtl:         bool, // the paragraph's base direction
}

// Corners are a node's radii as its style sets them, which its size changes: percentages, and
// ones too big for a side.
Corners :: struct {
	node:               u32,
	radius, radius_y:   [4]f32,
	percent, percent_y: [4]f32,
}

Clip_Axis :: enum u8 {
	Both,
	X,
	Y,
}

// Percents are the percentages of a node's style the layout resolves against its parent's size, as
// fractions, and the px they are added to. Sides go top, right, bottom, left.
Percents :: struct {
	node:                                   u32,
	inset, padding, margin:                 [4]f32,
	inset_px, padding_px, margin_px:        [4]f32,
	min_h, max_h, basis:                    f32,
	// size_lo and size_hi keep a percentage width and height between them.
	size_lo, size_hi:                       [2]f32,
	gap, gap_px:                            [2]f32, // the node's own, between rows and columns
	w_px, h_px, basis_px:                   f32,
	min_w_px, max_w_px, min_h_px, max_h_px: f32,
	// inner is box-sizing: content-box, whose set sizes grow by the padding.
	inner:                                  bool,
}

Frame :: struct {
	arena:        ^virtual.Arena,
	name:         Str,
	x, y:         f64, // world position; f64 so far-away frames stay precise at 6400%
	nodes:        [dynamic]Node, // nodes[0] is the frame's root box
	strings:      [dynamic]u8,
	garbage:      int, // pool bytes no node references any more
	fills:        [dynamic]Fill_Layer,
	shadows:      [dynamic]Shadow,
	percents:     [dynamic]Percents, // by Node.percents
	corners:      [dynamic]Corners, // corner radii the layout works out, by node
	transforms:   [dynamic]Transform_Fn,
	spans:        [dynamic]Span,
	texts:        [dynamic]Text_Info,
	grids:        [dynamic]Grid_Info,
	effects:      [dynamic]Effect,
	clip_points:  [dynamic][2]Len, // by Effect.point_first
	glyphs:       [dynamic]Glyph, // layout output
	lines:        [dynamic]Text_Line, // layout output
	decorations:  [dynamic]Decoration_Rect, // layout output
	warps:        [dynamic]Warp, // layout output
	dirty:        bool,
	// Paint order as node indices when z-index or positioning reorders siblings (paint_order);
	// empty when it is the array order. paint_pos is each node's place in it.
	paint:        [dynamic]u32,
	paint_pos:    [dynamic]u32,
	tracks:       [dynamic]Track,
	grid:         [dynamic]f32, // layout output: grid track sizes
	// Some text waits for a font: laid out again when one arrives (fonts_changed).
	text_pending: bool,
	raised:       bool,
	uid:          u64,
	gen:          u32,
	edits:        u32,
	version:      u64,
	pic:          i32,
	tint:         Color,
	tint_version: u64,
	stub:         bool,
	stub_kids:    bool,
	lazy:         bool,
	strip:        bool,
	heap:         bool,
	has_video:    bool, // a node of it has a video
}

raise_frames :: proc(ids: []string, on: bool) {
	for &frame in state.frames {
		frame.raised = false
	}

	if on {
		for id in ids {
			if ref, ok := node_ref(id); ok {
				state.frames[ref.frame].raised = true
			}
		}
	}

	scene_moved()
}

frame_arena :: proc(block: uint = FRAME_BLOCK) -> ^virtual.Arena {
	arena, _ := virtual.arena_growing_bootstrap_new_by_offset(virtual.Arena, 0, block)
	return arena
}

frame_make :: proc(small := false) -> Frame {
	block: uint = FRAME_BLOCK
	node_capacity := 64
	string_capacity := 1024
	big := 1
	if small {
		block = SMALL_FRAME_BLOCK
		node_capacity = 1
		string_capacity = 64
		big = 0
	}

	arena := frame_arena(block)
	allocator := virtual.arena_allocator(arena)

	return Frame {
		arena = arena,
		nodes = make([dynamic]Node, 0, node_capacity, allocator),
		strings = make([dynamic]u8, 0, string_capacity, allocator),
		fills = make([dynamic]Fill_Layer, 0, 4 * big, allocator),
		shadows = make([dynamic]Shadow, 0, 8 * big, allocator),
		corners = make([dynamic]Corners, 0, 0, allocator),
		percents = make([dynamic]Percents, 0, 0, allocator),
		transforms = make([dynamic]Transform_Fn, 0, 0, allocator),
		spans = make([dynamic]Span, 0, 0, allocator),
		texts = make([dynamic]Text_Info, 0, 0, allocator),
		grids = make([dynamic]Grid_Info, 0, 0, allocator),
		effects = make([dynamic]Effect, 0, 0, allocator),
		clip_points = make([dynamic][2]Len, 0, 0, allocator),
		glyphs = make([dynamic]Glyph, 0, 256 * big, allocator),
		lines = make([dynamic]Text_Line, 0, 32 * big, allocator),
		decorations = make([dynamic]Decoration_Rect, 0, 0, allocator),
		warps = make([dynamic]Warp, 0, 0, allocator),
		paint = make([dynamic]u32, 0, 0, allocator),
		paint_pos = make([dynamic]u32, 0, 0, allocator),
		tracks = make([dynamic]Track, 0, 0, allocator),
		grid = make([dynamic]f32, 0, 0, allocator),
		dirty = true,
	}
}

FRAME_BLOCK :: 256 << 10
SMALL_FRAME_BLOCK :: 4 << 10

frame_destroy :: proc(frame: ^Frame) {
	if frame.heap {
		delete(frame.nodes)
		delete(frame.strings)
		frame.nodes = nil
		frame.strings = nil
		frame.heap = false
		return
	}

	if frame.arena == nil do return

	bury(frame.arena)
	frame.arena = nil
}

frame_bytes :: proc(frame: ^Frame) -> int {
	if frame.arena == nil {
		return cap(frame.nodes) * size_of(Node) + cap(frame.strings)
	}

	return int(frame.arena.total_used)
}

str_get :: #force_inline proc(frame: ^Frame, str: Str) -> string {
	return string(frame.strings[str.offset:][:str.len])
}

str_put :: proc(frame: ^Frame, text: string) -> Str {
	offset := len(frame.strings)
	append(&frame.strings, text)
	return {u32(offset), u32(len(text))}
}

frame_id :: proc(frame: ^Frame) -> string {
	return str_get(frame, frame.nodes[0].id)
}

find_frame :: proc(id: string) -> int {
	return frame_slot(id)
}

// The frame whose root id is id, through the node index, where roots always hold their ids.
frame_slot :: proc(id: string) -> int {
	ref, ok := node_ref(id)
	if ok && ref.node == 0 {
		return int(ref.frame)
	}

	return -1
}

// Where the host puts a frame and what it calls it.
Frame_Root :: struct {
	id, name: string,
	x, y:     f64,
	version:  u64,
	lazy:     bool,
}

// put_frame draws doc, already expanded, as the frame with root's id, replacing the one there.
put_frame :: proc(doc: design.Document, root: Frame_Root) -> int {
	main_only()

	started_at := host_now()
	defer mem.dynamic_arena_reset(&state.parse_arena)

	// The frame and the fonts, images and features it interns outlive the caller's allocator.
	context.allocator = runtime.default_allocator()

	frame := frame_make()
	frame_from_document(doc, &frame)
	frame.nodes[0].id = str_put(&frame, root.id)
	frame.name = str_put(&frame, root.name)
	frame.x = root.x
	frame.y = root.y
	frame.version = root.version
	frame.lazy = root.lazy

	slot := install_frame(frame)
	state.stats.parse_ms = f32(host_now() - started_at)
	return slot
}

install_frame :: proc(new_frame: Frame) -> int {
	main_only()

	frame := new_frame
	armed := flash_armed
	flash_armed = false
	state.sweep = true

	if frame.uid == 0 {
		state.next_uid += 1
		frame.uid = state.next_uid
	}

	if frame.version == 0 do frame.version = fresh_version()

	root_id := frame_id(&frame)
	frame.pic = screen_attach(root_id)

	slot := frame_slot(root_id)
	// Not when a stub's own screen loads: that comes with looking around, and changes nothing.
	changed := slot < 0 || state.frames[slot].version != frame.version
	if slot >= 0 && armed {
		before: map[string]u64
		if state.frames[slot].stub {
			before = make(map[string]u64, context.temp_allocator)
		} else {
			before = node_hashes(&state.frames[slot])
		}

		flash_changed(before, &frame)
	}

	if slot >= 0 {
		tint_carry(&frame, &state.frames[slot])
		unindex_frame(slot)
		frame_destroy(&state.frames[slot])
		state.frames[slot] = frame
	} else {
		slot = len(state.frames)
		append(&state.frames, frame)
	}

	index_frame(slot)
	sweep_mark(&state.frames[slot])
	if changed do retry_failed_resources()

	scene_moved_slot(slot)
	return slot
}

swap_frame :: proc(slot: int, frame: Frame) {
	main_only()

	frame := frame
	tint_carry(&frame, &state.frames[slot])
	unindex_frame(slot)
	frame_destroy(&state.frames[slot])
	state.frames[slot] = frame
	index_frame(slot)
	sweep_mark(&state.frames[slot])
	state.sweep = true
}

// clear_frames removes every frame, as when leaving a project.
clear_frames :: proc() {
	main_only()

	doomed := make([dynamic]^virtual.Arena, 0, len(state.frames), context.temp_allocator)
	for &frame in state.frames {
		screen_detach(frame.pic)
		if !frame.heap && frame.arena != nil {
			append(&doomed, frame.arena)
			frame.arena = nil
		} else {
			frame_destroy(&frame)
		}
	}

	bury_all(doomed[:])
	tints_forget()
	clear(&state.frames)
	sweep_restart()
	ramps_restart()
	rebuild_node_ids()
	scene_moved()
}

// The canvas closed: what was kept to come back to a page fast goes. After clear_frames.
canvas_closed :: proc() {
	main_only()

	previews_forget()
	lives_clear()
	slice.fill(state.image_missing[:], false)
	state.sweep = true
	gpu_trim()
}

// Puts the frames with these root ids in this paint order, in the slots they hold; others stay.
order_frames :: proc(ids: []string) {
	main_only()

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	from_slots := make([dynamic]int, 0, len(ids), context.temp_allocator)
	for id in ids {
		if slot := frame_slot(id); slot >= 0 {
			append(&from_slots, slot)
		}
	}

	if slice.is_sorted(from_slots[:]) do return

	to_slots := slice.clone(from_slots[:], context.temp_allocator)
	slice.sort(to_slots)

	moving_frames := make([]Frame, len(from_slots), context.temp_allocator)
	for slot, i in from_slots {
		moving_frames[i] = state.frames[slot]
	}

	for i in 0 ..< len(from_slots) {
		state.frames[to_slots[i]] = moving_frames[i]
		reindex_frame(to_slots[i], from_slots[i])
	}

	clear(&state.label_spans)
	scene_moved()
}

move_frame :: proc(id: string, x, y: f64) -> bool {
	slot := find_frame(id)
	if slot < 0 do return false

	state.frames[slot].x = x
	state.frames[slot].y = y
	scene_moved()
	return true
}

// Removes the frames with these root ids ('\n' separated) and returns how many there were.
// Linear in the nodes of the removed frames and of those that slide down: leaving a page drops
// hundreds at once, and re-indexing every node per frame took about a second.
remove_frames :: proc(ids: string) -> int {
	main_only()

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	gone := make(map[int]struct{}, 16, context.temp_allocator)
	rest := ids

	for id in strings.split_lines_iterator(&rest) {
		if slot := frame_slot(id); slot >= 0 {
			gone[slot] = {}
		}
	}

	if len(gone) == 0 do return 0

	if len(gone) == len(state.frames) {
		for &frame in state.frames {
			screen_detach(frame.pic)
			frame_destroy(&frame)
		}

		clear(&state.frames)
		rebuild_node_ids()
	} else {
		kept := 0
		for slot in 0 ..< len(state.frames) {
			if slot in gone {
				unindex_frame(slot)
				screen_detach(state.frames[slot].pic)
				frame_destroy(&state.frames[slot])
				continue
			}

			if kept != slot {
				state.frames[kept] = state.frames[slot]
				reindex_frame(kept, slot)
			}

			kept += 1
		}

		resize(&state.frames, kept)
		state.stats.frames = u32(kept)
	}

	sweep_restart()
	state.sweep = true
	scene_moved()
	return len(gone)
}

// Points the index entries of the frame that moved from slot `from` to slot `to`.
reindex_frame :: proc(to, from: int) {
	frame := &state.frames[to]
	for &node in frame.nodes[:ids_indexed(frame)] {
		node_id := str_get(frame, node.id)
		ref, ok := node_ref_ptr(node_id)
		if ok && ref.frame == u32(from) {
			ref.frame = u32(to)
		}
	}
}

// Copies live strings, shadows and fills into a fresh arena and drops the old one.
compact_frame :: proc(frame: ^Frame) {
	arena := frame_arena()
	allocator := virtual.arena_allocator(arena)
	pooled_strings := make([dynamic]u8, 0, len(frame.strings) - frame.garbage + 64, allocator)
	shadows := make([dynamic]Shadow, 0, len(frame.shadows), allocator)
	transforms := make([dynamic]Transform_Fn, 0, len(frame.transforms), allocator)
	fills := make([dynamic]Fill_Layer, 0, len(frame.fills), allocator)
	spans := make([dynamic]Span, 0, len(frame.spans), allocator)
	tracks := make([dynamic]Track, 0, len(frame.tracks), allocator)
	texts := make([dynamic]Text_Info, 0, len(frame.texts), allocator)
	grids := make([dynamic]Grid_Info, 0, len(frame.grids), allocator)
	effects := make([dynamic]Effect, 0, len(frame.effects), allocator)

	move_str :: proc(pool: ^[dynamic]u8, frame: ^Frame, str: Str) -> Str {
		offset := len(pool)
		append(pool, str_get(frame, str))
		return {u32(offset), str.len}
	}

	frame.name = move_str(&pooled_strings, frame, frame.name)
	for &node in frame.nodes {
		node.id = move_str(&pooled_strings, frame, node.id)
		node.name = move_str(&pooled_strings, frame, node.name)
		node.video = move_str(&pooled_strings, frame, node.video)

		if node.shadow_count > 0 {
			first := len(shadows)
			append(&shadows, ..frame.shadows[node.shadow_first:][:node.shadow_count])
			node.shadow_first = u32(first)
		}

		if node.transform_count > 0 {
			first := len(transforms)
			append(&transforms, ..frame.transforms[node.transform_first:][:node.transform_count])
			node.transform_first = u32(first)
		}

		if node.fill_kind == .Gradient {
			append(&fills, frame.fills[node.gradient])
			node.gradient = u32(len(fills) - 1)
		}

		if node.layer_count > 0 {
			first := len(fills)
			append(&fills, ..frame.fills[node.layer_first:][:node.layer_count])
			node.layer_first = u32(first)
		}

		if node.text_index > 0 {
			text_info := frame.texts[node.text_index - 1]
			text_info.text = move_str(&pooled_strings, frame, text_info.text)
			text_info.family = move_str(&pooled_strings, frame, text_info.family)
			text_info.source = move_str(&pooled_strings, frame, text_info.source)
			if text_info.span_count > 0 {
				first := len(spans)
				append(&spans, ..frame.spans[text_info.span_first:][:text_info.span_count])
				text_info.span_first = u32(first)
			}
			if text_info.shadow_count > 0 {
				first := len(shadows)
				append(&shadows, ..frame.shadows[text_info.shadow_first:][:text_info.shadow_count])
				text_info.shadow_first = u32(first)
			}

			append(&texts, text_info)
			node.text_index = u32(len(texts))
		}

		if node.effect_index > 0 {
			effect := frame.effects[node.effect_index - 1]
			if effect.mask >= 0 {
				append(&fills, frame.fills[effect.mask])
				effect.mask = i32(len(fills) - 1)
			}
			append(&effects, effect)
			node.effect_index = u32(len(effects))
		}

		if node.grid_index > 0 {
			grid_info := frame.grids[node.grid_index - 1]
			grid_info.columns = move_tracks(&tracks, frame, grid_info.columns)
			grid_info.rows = move_tracks(&tracks, frame, grid_info.rows)
			grid_info.auto_rows = move_tracks(&tracks, frame, grid_info.auto_rows)
			grid_info.auto_columns = move_tracks(&tracks, frame, grid_info.auto_columns)
			append(&grids, grid_info)
			node.grid_index = u32(len(grids))
		}
	}

	moved := frame^
	moved.arena = arena
	moved.strings = pooled_strings
	moved.shadows = shadows
	moved.fills = fills
	moved.spans = spans
	moved.transforms = transforms
	moved.tracks = tracks
	moved.texts = texts
	moved.grids = grids
	moved.effects = effects

	moved.nodes = copy_into(frame.nodes, allocator)
	moved.glyphs = copy_into(frame.glyphs, allocator)
	moved.lines = copy_into(frame.lines, allocator)
	moved.decorations = copy_into(frame.decorations, allocator)
	moved.warps = copy_into(frame.warps, allocator)
	moved.corners = copy_into(frame.corners, allocator)
	moved.percents = copy_into(frame.percents, allocator)
	moved.clip_points = copy_into(frame.clip_points, allocator)
	moved.paint = copy_into(frame.paint, allocator)
	moved.paint_pos = copy_into(frame.paint_pos, allocator)
	moved.grid = copy_into(frame.grid, allocator)
	moved.garbage = 0

	frame_destroy(frame)
	frame^ = moved
}

copy_into :: proc(src: [dynamic]$T, allocator: mem.Allocator) -> [dynamic]T {
	copied := make([dynamic]T, len(src), max(len(src), 1), allocator)
	copy(copied[:], src[:])
	return copied
}

move_tracks :: proc(dst: ^[dynamic]Track, from: ^Frame, range: Track_Range) -> Track_Range {
	if range.count == 0 do return {}

	first := len(dst)
	append(dst, ..from.tracks[range.first:][:range.count])
	return {u32(first), range.count}
}

rebuild_node_ids :: proc() {
	old_ids := state.node_ids
	state.node_ids = ids_make(state.allocator)
	for shard in old_ids.shards {
		bury_ids(shard)
	}

	state.stats.frames = 0
	state.stats.nodes = 0
	state.stats.text_nodes = 0
	state.stats.scene_bytes = 0

	for _, slot in state.frames {
		index_frame(slot)
	}
}

// Adds a frame's ids to the index and its counts to the stats. An id another frame
// already holds keeps pointing there, unless it is this frame's root id. Per frame, so
// loading n frames one by one stays linear in their nodes. A lazy frame only adds its root.
index_frame :: proc(slot: int) {
	prof.zone("index frame")
	frame := &state.frames[slot]
	text_count := 0

	for &node in frame.nodes {
		if node.kind == .Text do text_count += 1
	}

	ids_add(slot, 0, ids_indexed(frame))

	state.stats.frames = u32(len(state.frames))
	state.stats.nodes += u32(len(frame.nodes))
	state.stats.text_nodes += u32(text_count)
	state.stats.scene_bytes += u32(frame_bytes(frame))
}

// Takes a frame's ids out of the index and its counts out of the stats.
unindex_frame :: proc(slot: int) {
	prof.zone("unindex frame")
	frame := &state.frames[slot]
	text_count := 0

	for &node in frame.nodes {
		if node.kind == .Text do text_count += 1
	}

	ids_drop(slot, 0, ids_indexed(frame))

	state.stats.nodes -= min(state.stats.nodes, u32(len(frame.nodes)))
	state.stats.text_nodes -= min(state.stats.text_nodes, u32(text_count))
	state.stats.scene_bytes -= min(state.stats.scene_bytes, u32(frame_bytes(frame)))
}

layout_dirty_frames :: proc() {
	main_only()

	if state.layout_gen == state.scene_gen do return
	state.layout_gen = state.scene_gen

	any_dirty := false
	started_at := host_now()

	for &frame in state.frames {
		if frame.dirty && frame.stub {
			frame.dirty = false
		} else if frame.dirty {
			layout_frame(&frame)
			frame.dirty = false
			if frame.gen > 0 do frame.version = fresh_version()

			frame.gen += 1
			any_dirty = true
		}
	}

	if any_dirty {
		bytes := 0
		for &frame in state.frames {
			bytes += frame_bytes(&frame)
		}
		state.scene_gen += 1
		state.layout_gen = state.scene_gen
		state.stats.layout_ms = f32(host_now() - started_at)
		state.stats.scene_bytes = u32(bytes)
	}
}

layout_one :: proc(slot: int) {
	main_only()

	if slot < 0 || slot >= len(state.frames) {
		return
	}

	frame := &state.frames[slot]
	if !frame.dirty do return

	frame.dirty = false
	if frame.stub do return

	prof.zone("layout one")
	layout_frame(frame)
	if frame.gen > 0 do frame.version = fresh_version()

	frame.gen += 1
	scene_moved_slot(slot)
}

mark_all_dirty :: proc() {
	main_only()

	for &frame in state.frames {
		frame.dirty = true
	}

	scene_changed()
}

ids_indexed :: proc(frame: ^Frame) -> int {
	if frame.lazy {
		return min(len(frame.nodes), 1)
	}

	return len(frame.nodes)
}

@(private = "file")
ids_add :: proc(slot, first, end: int) {
	frame := &state.frames[slot]
	for node_idx in first ..< end {
		id := str_get(frame, frame.nodes[node_idx].id)
		if id == "" do continue

		key, ref, inserted := ids_entry(&state.node_ids, id)
		if inserted {
			key^ = strings.clone(id, runtime.heap_allocator())
			ref^ = {u32(slot), u32(node_idx)}
		} else if node_idx == 0 {
			ref^ = {u32(slot), 0}
		}
	}
}

@(private = "file")
ids_drop :: proc(slot, first, end: int) {
	frame := &state.frames[slot]
	for i in first ..< end {
		id := str_get(frame, frame.nodes[i].id)
		ref, ok := node_ref(id)
		if ok && ref.frame == u32(slot) {
			key := ids_delete(&state.node_ids, id)
			delete(key, runtime.heap_allocator())
		}
	}
}

// A lazy frame is drawn only for its picture and goes back to a stub: the index holds its root
// alone, like a stub's, until it stops being lazy.
frame_set_lazy :: proc(slot: int, lazy: bool) {
	if slot < 0 || slot >= len(state.frames) {
		return
	}

	frame := &state.frames[slot]
	frame.strip = false
	if frame.lazy == lazy do return

	if lazy {
		ids_drop(slot, 1, len(frame.nodes))
		frame.lazy = true
	} else {
		frame.lazy = false
		ids_add(slot, 1, len(frame.nodes))
	}
}

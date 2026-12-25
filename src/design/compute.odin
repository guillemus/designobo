#+feature dynamic-literals
package design

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"

// Inherited is the text style in effect at a point of the tree, as CSS inheritance computes it.
Inherited :: struct {
	typo:        Typography,
	line_height: Line_Height,
	transform:   Text_Transform,
	// white_space only flows down while parsing; nodes do not store it.
	white_space: string,
	// nowrap is white-space: nowrap or pre, or text-wrap-mode: nowrap, which children inherit.
	nowrap:      bool,
	// shift is how far vertical-align raises the baseline of inline text here, in px.
	shift:       f64,
	// align is the vertical-align keyword of the element itself; children do not inherit it.
	align:       Maybe(Inline_Align),
	list_style:  Marker_Kind,
	list_depth:  int,
	// invisible is visibility: hidden or collapse, which children inherit.
	invisible:   bool,
	theme:       ^Theme,
	dark:        bool,
	// link is the href of the <a> around what is parsed.
	link:        string,
}

root_inherited :: proc(theme: ^Theme = nil, dark := false) -> Inherited {
	inherited := Inherited {
		typo        = DEFAULT_TYPOGRAPHY,
		white_space = "normal",
		theme       = theme,
		dark        = dark,
	}
	if family, ok := theme_font(theme, "font-sans", dark); ok {
		inherited.typo.font_family = family
	}
	return inherited
}

inherited_with :: proc(inherited: Inherited, text_style: Text_Style) -> Inherited {
	inherited := inherited
	inherited.align = nil

	if color, ok := text_style.color.?; ok {
		inherited.typo.color = color
	}
	if font_family, ok := text_style.font_family.?; ok {
		inherited.typo.font_family = font_family
	}
	if font_size, ok := text_style.font_size.?; ok {
		inherited.typo.font_size = font_size
	}
	if font_weight, ok := text_style.font_weight.?; ok {
		inherited.typo.font_weight = font_weight
	}
	if italic, ok := text_style.italic.?; ok {
		inherited.typo.italic = italic
	}
	if line_height, ok := text_style.line_height.?; ok {
		inherited.line_height = line_height
	}
	if letter_spacing, ok := text_style.letter_spacing.?; ok {
		inherited.typo.letter_spacing = letter_spacing
	}
	if word_spacing, ok := text_style.word_spacing.?; ok {
		inherited.typo.word_spacing = word_spacing
	}
	if text_indent, ok := text_style.text_indent.?; ok {
		inherited.typo.text_indent = text_indent
	}
	if text_align_last, ok := text_style.text_align_last.?; ok {
		inherited.typo.text_align_last = text_align_last
	}
	if text_align, ok := text_style.text_align.?; ok {
		inherited.typo.text_align = text_align
	}

	// Decorations propagate to descendants, which cannot remove them.
	decoration, has_decoration := text_style.decoration.?
	if has_decoration {
		inherited.typo.decoration = inherited_decoration(inherited.typo.decoration, decoration)
	}

	if font_features, ok := text_style.font_features.?; ok {
		inherited.typo.font_features = font_features
	}
	if text_transform, ok := text_style.text_transform.?; ok {
		inherited.transform = text_transform
	}
	if wrap, ok := text_style.wrap.?; ok {
		inherited.typo.wrap = wrap
	}
	if shadows, ok := text_style.shadows.?; ok {
		inherited.typo.shadows = shadows
	}
	if stroke, ok := text_style.stroke.?; ok {
		inherited.typo.stroke = stroke
	}
	if weight_axis, ok := text_style.weight_axis.?; ok {
		inherited.typo.weight_axis = weight_axis
	}

	return inherited
}

// font_ch_ex is a font's 0 advance and x-height in px, as Chrome measures them; 0 when unknown.
// Inter's optical size axis follows the font size from 14px to 32px, narrowing its glyphs.
font_ch_ex :: proc(family: string, font_size: f64) -> (ch, ex: f64) {
	switch lower(family) {
	case "inter":
		// Without optical sizing, as Google Fonts serves it.
		return font_size * 0.6307, font_size * 0.5457
	case "roboto mono":
		return font_size * 0.6, 0
	}
	return 0, 0
}

// line_height_px is a line height in px; normal is Inter's ascent and descent, each rounded to
// whole px as Blink does.
line_height_px :: proc(line_height: Line_Height, font_size: f64) -> f64 {
	if line_height.px do return line_height.value
	if line_height.value > 0 do return line_height.value * font_size
	return math.round(font_size * 0.96875) + math.round(font_size * 0.2421875)
}

// inherited_decoration is the decoration a child gets: the parent's, with what the element sets.
// Decorations propagate and cannot be removed, but the underline offset is a plain inherited
// value, so an element that sets only it still passes it on.
inherited_decoration :: proc(parent, own: Decoration) -> Decoration {
	result := parent
	if own.lines != {} {
		result.lines = own.lines
		result.style = own.style
		result.color = own.color
		result.thickness = own.thickness
	}
	if own.underline_offset != nil do result.underline_offset = own.underline_offset
	if own.skip_ink != nil do result.skip_ink = own.skip_ink
	return result
}

line_height_multiple :: proc(line_height: Line_Height, font_size: f64) -> f64 {
	if line_height.px && font_size > 0 {
		return round4(line_height.value / font_size)
	}

	return line_height.value
}

inherited_typography :: proc(inherited: Inherited) -> Typography {
	typography := inherited.typo
	typography.line_height = line_height_multiple(inherited.line_height, typography.font_size)
	typography.line_height_px = inherited.line_height.px
	return typography
}

// Parent_Context is what a node's styles resolve against: its parent's inherited text style, layout
// direction and content size.
Parent_Context :: struct {
	inherit:       Inherited,
	// layout is .None when there is no parent (the frame root).
	layout:        Layout,
	align:         Align,
	inner_w:       Maybe(f64),
	inner_h:       Maybe(f64),
	// The padding box, what absolute children's percentages are of.
	outer_w:       Maybe(f64),
	outer_h:       Maybe(f64),
	// border is the parent's stroke widths, which absolute offsets start inside of in CSS.
	border:        Sides,
	viewport:      Dimensions,
	// justify_items is how a grid aligns its items along the row.
	justify_items: Align,
	// flow marks a block container (not flex), where inline content runs together into text.
	flow:          bool,
	// grid is what the children of a grid know of their cells' widths.
	grid:          Maybe(Grid_Cells),
	// inline marks an inline-level box in a block container: CSS sizes it to its content and
	// places it by the parent's text-align instead of stretching it.
	inline:        bool,
	wrap:          bool,
	// wrap_back marks a wrap-reverse parent, whose lines end where they start in others.
	wrap_back:     bool,
	// positioned marks a parent that is the containing block of its absolute children.
	positioned:    bool,
	// areas are the named areas of a grid parent.
	areas:         map[string][4]int,
	// span_box is 1 + the inline box of a text its inline content is in, 0 for none.
	span_box:      int,
}

// box_context is what the children of f resolve against, given f's own parent context.
box_context :: proc(box: ^Box, parent: Parent_Context) -> Parent_Context {
	child_context := Parent_Context {
		inherit   = inherited_with(parent.inherit, box.text_style),
		layout    = box.layout,
		align     = box.align,
		viewport  = parent.viewport,
		wrap      = box.wrap,
		wrap_back = box.wrap_back,
	}
	child_context.inherit.invisible = box.invisible

	if width, ok := known_width(box.base, parent).?; ok {
		child_context.inner_w = max(width - box.padding[1] - box.padding[3], 0)
	}

	if box.h.mode == .Fixed {
		child_context.inner_h = max(box.h.px - box.padding[0] - box.padding[2], 0)
	}
	if size, ok := fixed_size(box.base).?; ok {
		child_context.inner_w = max(size.w - box.padding[1] - box.padding[3], 0)
		child_context.inner_h = max(size.h - box.padding[0] - box.padding[2], 0)
	}

	parent_height, has_parent_height := parent.inner_h.?
	if has_parent_height && box.h.mode == .Percent && !out_of_flow(box.positioning) {
		percent_height := parent_height * box.h.percent / 100 + box.h.offset
		child_context.inner_h = max(percent_height - box.padding[0] - box.padding[2], 0)
	}

	border := inside_stroke(box.paint)
	child_context.border = border
	if inner_w, ok := child_context.inner_w.?; ok {
		child_context.outer_w = inner_w + box.padding[1] + box.padding[3] - border[1] - border[3]
	}
	if inner_h, ok := child_context.inner_h.?; ok {
		child_context.outer_h = inner_h + box.padding[0] + box.padding[2] - border[0] - border[2]
	}

	if box.layout == .Grid {
		child_context.justify_items = box.grid.justify_items
		child_context.grid = cells_of(box, child_context.inner_w)
	}

	return child_context
}

// known_width is a node's width when it follows from fixed sizes without layout: a column
// stretches its hug and fill children across, like CSS block layout.
known_width :: proc(base: Base, parent: Parent_Context) -> Maybe(f64) {
	alignment := base.align_self.? or_else parent.align

	width: f64
	switch {
	case base.w.mode == .Fixed:
		width = base.w.px

	case parent.layout == .Grid && !out_of_flow(base.positioning):
		cells, ok := parent.grid.?
		if !ok do return nil

		cell_width := cells_width(cells, base.grid_column)
		justify_self := base.justify_self.? or_else cells.justify
		stretches_in_cell :=
			justify_self == .Stretch && !base.margin.auto[1] && !base.margin.auto[3]
		switch {
		case base.w.mode == .Fill:
			width = cell_width
		case base.w.mode == .Percent:
			width = cell_width * base.w.percent / 100 + base.w.offset
		case stretches_in_cell:
			width = max(cell_width - base.margin.px[1] - base.margin.px[3], 0)
		case:
			return nil
		}

	case base.w.mode == .Percent:
		inner_width, ok := parent.inner_w.?
		if !ok || out_of_flow(base.positioning) || parent.layout == .Grid {
			return nil
		}

		width = inner_width * base.w.percent / 100 + base.w.offset

	case out_of_flow(base.positioning) || parent.layout != .Column:
		return nil

	case base.w.mode == .Fill:
		inner_width, ok := parent.inner_w.?
		if !ok do return nil

		width = inner_width

	case alignment == .Stretch && !base.margin.auto[1] && !base.margin.auto[3]:
		inner_width, ok := parent.inner_w.?
		if !ok do return nil

		width = max(inner_width - base.margin.px[1] - base.margin.px[3], 0)

	case:
		return nil
	}

	if max_width, ok := base.max_w.?; ok {
		width = min(width, max_width)
	}
	if min_width, ok := base.min_w.?; ok {
		width = max(width, min_width)
	}

	return width
}

Size_Spec :: struct {
	size:        Size,
	// px is a percentage in px against a parent whose size is known, for nodes that need a
	// fixed size.
	px:          Maybe(f64),
	// fit_content sizes to the content even where the parent would stretch it.
	fit_content: bool,
	// min_content is width: min-content, the narrowest the content gets.
	min_content: bool,
	// max_content is width: max-content, which doesn't wrap to fit.
	max_content: bool,
	// stretch is width: stretch, 100% less the margins.
	stretch:     bool,
}

Border_Side :: struct {
	width: f64,
	// sized: its width was set, even to 0; a side with only a style is MEDIUM_BORDER wide.
	sized: bool,
	style: string,
	color: Maybe(Color),
}

// Style is one element's declarations resolved to px and enums, before they become a node.
Style :: struct {
	display:            string,
	direction:          Layout,
	reversed:           bool,
	wrap_back:          bool,
	// justify_side is justify-content: left or right, which mean nothing along a column.
	justify_side:       bool,
	// These alignments name a side of the box (start, end), not of a line that may run backwards.
	justify_physical:   bool,
	align_physical:     bool,
	self_physical:      bool,
	content_physical:   bool,
	safe_justify:       bool,
	safe_align:         bool,
	safe_align_self:    bool,
	safe_justify_items: bool,
	safe_justify_self:  bool,
	safe_content:       bool,
	wrap:               bool,
	row_gap:            Maybe(f64),
	column_gap:         Maybe(f64),
	// gap_math are gaps with a percentage in min(), max() or clamp(), which need the own size here.
	gap_math:           [2]string,
	// percent_gap are the percentages of the row and column gaps, of the own content box.
	percent_gap:        [2]f64,
	align:              Maybe(Align),
	justify:            Maybe(Justify),
	align_self:         Maybe(Align),
	grow:               Maybe(f64),
	shrink:             Maybe(f64),
	basis:              Maybe(Size),
	basis_min:          bool,
	content_limits:     [4]Content_Size,
	width:              Maybe(Size_Spec),
	height:             Maybe(Size_Spec),
	min_w:              Maybe(f64),
	max_w:              Maybe(f64),
	min_w_pct:          f64,
	max_w_pct:          f64,
	min_w_offset:       f64,
	max_w_offset:       f64,
	min_h:              Maybe(f64),
	max_h:              Maybe(f64),
	aspect:             Maybe(f64),
	aspect_auto:        bool,
	position:           Positioning,
	left:               Maybe(f64),
	top:                Maybe(f64),
	right:              Maybe(f64),
	bottom:             Maybe(f64),
	// The insets (top, right, bottom, left) and margins as an absolute box takes them, whose
	// percentages are of the parent's padding box, not its content box.
	absolute_insets:    [4]Maybe(f64),
	absolute_margins:   [4]Maybe(f64),
	padding:            Sides,
	margin:             Margin,
	// The sides written with a percentage, by the box it is of, which can be one the layout finds.
	percent_padding:    [4]Percent_Length,
	percent_margin:     [4]Percent_Length,
	percent_insets:     [4]Percent_Length,
	percent_min_h:      Percent_Length,
	percent_max_h:      Percent_Length,
	z_index:            Maybe(int),
	isolate:            bool,
	// content_box is box-sizing: content-box: sizes leave out padding and border.
	content_box:        bool,
	effects:            Effects,
	mask_image:         string,
	mask_size:          string,
	mask_position:      string,
	mask_repeat:        string,
	bg_clip:            string,
	bg_origin:          string,
	text_trim:          [2]bool,
	text_edges:         [2]Text_Edge,
	transform:          [dynamic]Transform_Fn,
	translate:          [dynamic]Transform_Fn,
	scale:              [dynamic]Transform_Fn,
	rotate:             [dynamic]Transform_Fn,
	origin:             Maybe(Origin),
	perspective:        f64,
	perspective_origin: Maybe(Origin),
	backface_hidden:    bool,
	columns:            [dynamic]Track,
	rows:               [dynamic]Track,
	auto_rows:          [dynamic]Track,
	auto_columns:       [dynamic]Track,
	sub_columns:        bool,
	sub_rows:           bool,
	flow_column:        bool,
	flow_dense:         bool,
	// areas are grid-template-areas: the row start, column start, row end and column end lines
	// of each name.
	areas:              map[string][4]int,
	justify_items:      Maybe(Align),
	justify_self:       Maybe(Align),
	align_content:      Maybe(Justify),
	grid_column:        Grid_Place,
	grid_row:           Grid_Place,
	bg_color:           Maybe(Color),
	bg_image:           string,
	bg_size:            string,
	bg_position:        string,
	bg_position_x:      string,
	bg_position_y:      string,
	bg_repeat:          string,
	border:             [4]Border_Side,
	outline:            Border_Side,
	outline_offset:     f64,
	radius:             [4]string,
	shadows:            [dynamic]Shadow,
	opacity:            Maybe(f64),
	clip:               [2]bool,
	// scroll marks the axes whose overflow makes a scroll container (all but clip).
	scroll:             [2]bool,
	text:               Text_Style,
	white_space:        Maybe(string),
	inherit:            Inherited,
	line_clamp:         int,
	ellipsis:           bool,
	nowrap:             bool,
	nowrap_set:         bool, // the element sets nowrap, else it inherits it
	fit:                Maybe(Fit),
	object_pos:         Maybe(Position),
	object_offset:      [2]f64,
	vertical_align:     string,
	// valign is vertical-align top, middle or bottom, which a table cell takes.
	valign:             Maybe(Valign),
	// spacing is border-spacing of a table, horizontal then vertical.
	spacing:            Maybe([2]f64),
	collapse:           bool,
	fixed_layout:       bool,
}

// user_agent_decls are the browser defaults the format keeps: heading sizes, bold, italic, underline.
// Margins and paddings of the user agent stylesheet are not applied, like a CSS reset.
user_agent_decls :: proc(tag: string) -> []Decl {
	switch tag {
	case "h1":
		return decls({"font-size", "2em"}, {"font-weight", "bold"})
	case "h2":
		return decls({"font-size", "1.5em"}, {"font-weight", "bold"})
	case "h3":
		return decls({"font-size", "1.17em"}, {"font-weight", "bold"})
	case "h4":
		return decls({"font-size", "1em"}, {"font-weight", "bold"})
	case "h5":
		return decls({"font-size", "0.83em"}, {"font-weight", "bold"})
	case "h6":
		return decls({"font-size", "0.67em"}, {"font-weight", "bold"})
	case "button":
		return decls({"text-align", "center"})
	case "b", "strong":
		return decls({"font-weight", "bolder"})
	case "th":
		return decls({"font-weight", "bolder"}, {"text-align", "center"})
	case "table":
		return decls({"border-spacing", "2px"})
	case "caption":
		return decls({"text-align", "center"})
	case "i", "em", "cite", "var", "dfn":
		return decls({"font-style", "italic"})
	case "u", "ins":
		return decls({"text-decoration-line", "underline"})
	case "s", "del", "strike":
		return decls({"text-decoration-line", "line-through"})
	case "small":
		return decls({"font-size", "smaller"})
	case "sup":
		return decls({"vertical-align", "super"}, {"font-size", "smaller"})
	case "sub":
		return decls({"vertical-align", "sub"}, {"font-size", "smaller"})
	case "mark":
		return decls({"background-color", "yellow"}, {"color", "black"})
	case "code", "kbd", "samp", "tt":
		return decls({"font-family", "monospace"})
	case "pre":
		return decls({"font-family", "monospace"}, {"white-space", "pre"})
	case "ul", "menu":
		return decls({"list-style-type", "disc"})
	case "ol":
		return decls({"list-style-type", "decimal"})
	}

	return nil
}

// IGNORED_PROPS have no effect on a static design, so they are dropped without a warning.
IGNORED_PROPS := map[string]bool {
	"cursor"                      = true,
	"order"                       = true,
	"transition"                  = true,
	"transition-property"         = true,
	"transition-duration"         = true,
	"transition-timing-function"  = true,
	"transition-delay"            = true,
	"animation"                   = true,
	"animation-name"              = true,
	"animation-duration"          = true,
	"animation-delay"             = true,
	"animation-iteration-count"   = true,
	"animation-timing-function"   = true,
	"pointer-events"              = true,
	"user-select"                 = true,
	"-webkit-user-select"         = true,
	"-webkit-font-smoothing"      = true,
	"-moz-osx-font-smoothing"     = true,
	"text-rendering"              = true,
	"will-change"                 = true,
	"-webkit-tap-highlight-color" = true,
	"appearance"                  = true,
	"-webkit-appearance"          = true,
	"resize"                      = true,
	"scroll-behavior"             = true,
	"touch-action"                = true,
	"-webkit-box-orient"          = true,
	"font-display"                = true,
	"color-scheme"                = true,
	"text-size-adjust"            = true,
	"-webkit-text-size-adjust"    = true,
}

UNSUPPORTED_PROPS := map[string][2]string {
	"caption-side"  = {
		"caption-side is not supported, so the caption is drawn above the table",
		"put the caption in a div below the table",
	},
	"transform-box" = {
		"transform-box is not supported",
		"transform-origin is relative to the border box",
	},
	"float"         = {"floats are not supported", "use display: flex"},
	"columns"       = {"multi-column layout is not supported", "use a flex row of columns"},
}

unsupported_for :: proc(prop: string) -> ([2]string, bool) {
	if unsupported, ok := UNSUPPORTED_PROPS[prop]; ok {
		return unsupported, true
	}

	if box_prop_of(prop) != .None do return {}, false

	for prefix in ([]string{"grid", "mask", "text-underline"}) {
		if !strings.has_prefix(prop, prefix) do continue

		if prefix == "grid" {
			if GRID_PROPS[prop] do return {}, false

			message := strings.concatenate({prop, " is not supported"})
			return {message, "use grid-template-columns and grid-template-rows"}, true
		}

		if unsupported, ok := UNSUPPORTED_PROPS[prefix]; ok {
			return unsupported, true
		}

		message := strings.concatenate({prop, " is not supported"})
		return {message, ""}, true
	}

	return {}, false
}

DISCARD_WARNINGS: Warnings

// discard_scope reports warnings nobody reads, for working out values a second time.
discard_scope :: proc() -> Scope {
	return Scope{warnings = &DISCARD_WARNINGS}
}

is_discard :: proc(scope: Scope) -> bool {
	return scope.warnings == &DISCARD_WARNINGS
}

// resolve_vars works out var() from the theme, then calc(), min(), max() and clamp().
resolve_vars :: proc(out: ^[dynamic]Decl, decls: []Decl, parent: Parent_Context, scope: Scope) {
	viewport := parent.viewport
	inherit := parent.inherit
	limits := make([dynamic]Decl, context.temp_allocator)
	defer merge_limits(out, limits[:])

	for decl in decls {
		if !strings.contains(decl.value, "var(") {
			append_math(out, &limits, decl, viewport, percent_base(decl.prop, parent))
			continue
		}

		value, ok := resolve_decl_vars(decl, inherit, scope)
		if ok {
			resolved := Decl{decl.prop, value}
			append_math(out, &limits, resolved, viewport, percent_base(decl.prop, parent))
		}
	}
}

// resolve_decl_vars is the declaration's value with its var() worked out from the theme. It warns
// when one has no value.
resolve_decl_vars :: proc(decl: Decl, inherit: Inherited, scope: Scope) -> (string, bool) {
	value, missing, ok := substitute_vars(decl.value, inherit.theme, inherit.dark)
	if ok do return value, true

	switch {
	case missing == "":
		warn(scope, decl.prop, decl.value, "var() needs a variable, such as var(--primary)", "")
	case inherit.theme == nil:
		warn(
			scope,
			decl.prop,
			decl.value,
			"this project has no theme",
			"pick one with designobo theme use, or write the value itself, such as #111111",
		)
	case:
		warn(
			scope,
			decl.prop,
			decl.value,
			fmt.tprintf("%s is not in the theme %s", missing, inherit.theme.name),
			"designobo theme show lists its variables",
		)
	}

	return "", false
}

// percent_base is the known parent length a percentage in prop is of. Grid items are left out:
// theirs are of their area.
percent_base :: proc(prop: string, parent: Parent_Context) -> Maybe(f64) {
	if parent.grid != nil || parent.layout == .Grid do return nil

	switch prop {
	case "flex-basis":
		return parent.inner_h if parent.layout == .Column else parent.inner_w
	case "width", "min-width", "max-width":
		return parent.inner_w
	case "height", "min-height", "max-height":
		return parent.inner_h
	}

	if strings.has_prefix(prop, "padding") || strings.has_prefix(prop, "margin") {
		return parent.inner_w
	}

	return nil
}

MAX_VAR_NESTING :: 16
// MAX_FONT_SIZE times MAX_LINE_HEIGHT_MULTIPLE stays within MAX_LENGTH.
MAX_FONT_SIZE :: 2000
MAX_LINE_HEIGHT_MULTIPLE :: 500
MIN_ASPECT_RATIO :: 1e-3
FONT_SIZE_STEP :: 1.2

// substitute_vars replaces every var() with its theme value, or else its fallback. missing is the
// first variable with neither.
substitute_vars :: proc(
	value: string,
	theme: ^Theme,
	dark: bool,
	nesting := 0,
) -> (
	string,
	string,
	bool,
) {
	if nesting > MAX_VAR_NESTING do return "", "", false

	value := value
	substituted := strings.builder_make()

	for {
		var_start := strings.index(value, "var(")
		if var_start < 0 {
			strings.write_string(&substituted, value)
			return strings.to_string(substituted), "", true
		}

		depth := 0
		var_end := -1
		for i := var_start + 3; i < len(value); i += 1 {
			if value[i] == '(' do depth += 1

			if value[i] == ')' {
				depth -= 1
				if depth == 0 {
					var_end = i
					break
				}
			}
		}

		if var_end < 0 do return "", "", false

		var_args := value[var_start + 4:var_end]
		name, fallback, has_fallback := cut(var_args, ",")
		name = strings.trim_space(name)
		fallback = strings.trim_space(fallback)
		if !strings.has_prefix(name, "--") do return "", "", false

		replacement, themed := theme_value(theme, name, dark)
		if !themed {
			if !has_fallback || fallback == "" do return "", name, false

			replacement = fallback
		}

		resolved, missing, ok := substitute_vars(replacement, theme, dark, nesting + 1)
		if !ok do return "", missing, false

		strings.write_string(&substituted, value[:var_start])
		strings.write_string(&substituted, resolved)
		value = value[var_end + 1:]
	}
}

// compute_style resolves an element's declarations, after the user agent defaults of its tag.
work_out_style :: proc(
	tag: string,
	decls: []Decl,
	parent: Parent_Context,
	scope: Scope,
	set: ^map[string]bool = nil,
) -> Style {
	buffers := &style_buffers
	reused := !buffers.busy
	with_user_agent: [dynamic]Decl
	all_decls: [dynamic]Decl
	if reused {
		buffers.busy = true
		if buffers.with_ua.allocator.procedure == nil {
			buffers.with_ua = make([dynamic]Decl, 0, 64, runtime.heap_allocator())
			buffers.all = make([dynamic]Decl, 0, 64, runtime.heap_allocator())
		}

		clear(&buffers.with_ua)
		clear(&buffers.all)
		with_user_agent = buffers.with_ua
		all_decls = buffers.all
	}
	defer if reused {
		buffers.with_ua = with_user_agent
		buffers.all = all_decls
		buffers.busy = false
	}

	append(&with_user_agent, ..user_agent_decls(tag))
	if (tag == "ul" || tag == "menu") && parent.inherit.list_depth > 0 {
		nested := "circle" if parent.inherit.list_depth == 1 else "square"
		append(&with_user_agent, Decl{"list-style-type", nested})
	}
	resolve_vars(&with_user_agent, decls, parent, scope)
	expand_into(&all_decls, with_user_agent[:], scope)

	kept := 0
	text_fill := ""
	for decl in all_decls {
		// The colour of the text alone, whichever comes first.
		if decl.prop == "-webkit-text-fill-color" {
			text_fill = decl.value
			continue
		}

		if too_big(decl.value) {
			warn(
				scope,
				decl.prop,
				decl.value,
				"number out of range, ignored",
				"lengths go up to 1,000,000px",
			)
			continue
		}

		all_decls[kept] = decl
		kept += 1
	}
	resize(&all_decls, kept)
	if text_fill != "" && lower(text_fill) != "currentcolor" && !is_global(lower(text_fill)) {
		// A stroke with no colour of its own takes the text's, not the fill's.
		color := color_css(parent.inherit.typo.color)
		stroke_color := ""
		if own, ok := parent.inherit.typo.stroke.color.?; ok do stroke_color = color_css(own)
		for decl in all_decls {
			if decl.prop == "color" do color = decl.value
			if decl.prop == "-webkit-text-stroke-color" do stroke_color = decl.value
		}
		if stroke_color == "" || lower(stroke_color) == "currentcolor" {
			append(&all_decls, Decl{"-webkit-text-stroke-color", color})
		}
		append(&all_decls, Decl{"color", text_fill})
	}

	style := Style {
		display = default_display(tag),
	}
	computer := Computer {
		style  = &style,
		parent = parent,
		scope  = scope,
	}

	font_size := parent.inherit.typo.font_size
	for decl in all_decls {
		if decl.prop != "font-size" do continue

		if size, ok := computer_font_size(&computer, decl, parent.inherit.typo.font_size); ok {
			font_size = size
			style.text.font_size = size
		}
	}

	computer.font = Lengths {
		font_size = font_size,
		viewport  = parent.viewport,
	}

	for decl in all_decls {
		if decl.prop == "font-size" {
			if set != nil do set[decl.prop] = true
			continue
		}

		if text_decl(&computer, decl) && set != nil {
			set[decl.prop] = true
		}
	}

	decoration, has_decoration := style.text.decoration.?
	if has_decoration && decoration.lines == {} {
		style.text.decoration = Decoration {
			underline_offset = decoration.underline_offset,
			skip_ink         = decoration.skip_ink,
		}
	}

	style.inherit = inherited_with(parent.inherit, style.text)
	computer.font.ch, computer.font.ex = font_ch_ex(style.inherit.typo.font_family, font_size)
	computer.font.lh = line_height_px(style.inherit.line_height, font_size)
	for decl in all_decls {
		if decl.prop != "visibility" do continue
		switch keyword(decl) {
		case "visible":
			style.inherit.invisible = false
		case "hidden", "collapse":
			style.inherit.invisible = true
		}
	}
	if tag == "ul" || tag == "ol" || tag == "menu" do style.inherit.list_depth += 1
	if white_space, ok := style.white_space.?; ok {
		style.inherit.white_space = white_space
	}
	if style.nowrap_set {
		style.inherit.nowrap = style.nowrap
	} else {
		style.nowrap = style.inherit.nowrap
	}

	// A fixed element's percentages are of the frame.
	if position_of(all_decls[:]) == .Fixed {
		computer.parent.inner_w = parent.viewport.w
		computer.parent.inner_h = parent.viewport.h
	}
	// In a grid, an absolute element's are of the cells it names, which the layout finds.
	if parent.layout == .Grid && position_of(all_decls[:]) == .Absolute {
		for decl in all_decls {
			if !strings.has_prefix(decl.prop, "grid-column-") &&
			   !strings.has_prefix(decl.prop, "grid-row-") {
				continue
			}

			computer.parent.inner_w = nil
			computer.parent.inner_h = nil
			computer.parent.outer_w = nil
			computer.parent.outer_h = nil
		}
	}

	for decl in all_decls {
		if TEXT_PROPS[decl.prop] do continue

		if box_decl(&computer, decl) && set != nil {
			set[decl.prop] = true
		}
	}
	resolve_gap_math(&style, parent.viewport)

	if style.line_clamp > 0 &&
	   style.display != "-webkit-box" &&
	   style.display != "-webkit-inline-box" {
		warn(
			scope,
			"-webkit-line-clamp",
			fmt.tprintf("%d", style.line_clamp),
			"browsers clamp only a display: -webkit-box, so it was ignored",
			"add display: -webkit-box and -webkit-box-orient: vertical",
		)
		style.line_clamp = 0
	}

	switch style.display {
	case "block", "flex", "grid", "list-item", "flow-root":
		style.inherit.shift = 0
	case "inline-block", "inline-flex", "inline-grid", "inline-table":
		// An atomic inline's own vertical-align places it on its line (parse_atom), not its text.
		style.inherit.shift = 0
		style.inherit.align = nil
	case:
		style.inherit.shift += baseline_shift(&style, parent.inherit)
		style.inherit.align = inline_align(style.vertical_align)
	}

	return style
}

// resolve_gap_math works out the gaps in gap_math from a set width or height, or 0 without one.
resolve_gap_math :: proc(style: ^Style, viewport: Dimensions) {
	for value, i in style.gap_math {
		if value == "" do continue

		vertical := i == 0
		spec, _ := (style.height if vertical else style.width).?
		size := spec.px.? or_else 0
		if spec.size.mode == .Fixed do size = spec.size.px
		if size > 0 && !style.content_box {
			for side in ([2]int{0, 2} if vertical else [2]int{1, 3}) {
				size -= style.padding[side]
				if border_visible(style.border[side]) do size -= style.border[side].width
			}
		}

		size = max(size, 0)
		result, ok := eval_math(value, viewport, size)
		gap := round2(max(result.value + result.percent * size / 100, 0)) if ok else 0
		if vertical {
			style.row_gap = gap
		} else {
			style.column_gap = gap
		}
	}
}

inline_align :: proc(value: string) -> Maybe(Inline_Align) {
	switch value {
	case "middle":
		return .Middle
	case "text-top":
		return .Text_Top
	case "text-bottom":
		return .Text_Bottom
	case "top":
		return .Top
	case "bottom":
		return .Bottom
	}

	return nil
}

// baseline_shift is how far vertical-align raises an inline element's baseline, as Chrome
// computes super and sub from the parent's font size.
baseline_shift :: proc(style: ^Style, parent: Inherited) -> f64 {
	parent_size := parent.typo.font_size
	switch style.vertical_align {
	case "", "baseline":
		return 0
	case "super":
		return parent_size / 3 + 1
	case "sub":
		return -(parent_size / 5 + 1)
	}

	if percent, ok := is_percent(style.vertical_align); ok {
		line_height := line_height_px(style.inherit.line_height, style.inherit.typo.font_size)
		return percent / 100 * line_height
	}

	px, _ := lengths_px(Lengths{font_size = style.inherit.typo.font_size}, style.vertical_align)
	return px
}

@(private = "file", thread_local)
style_buffers: struct {
	with_ua, all: [dynamic]Decl,
	busy:         bool,
}

Computer :: struct {
	style:  ^Style,
	parent: Parent_Context,
	scope:  Scope,
	font:   Lengths,
}

warn_unsupported :: proc(computer: ^Computer, decl: Decl, suggestion: string) {
	if next_math(decl.value) >= 0 {
		value := strings.trim_space(decl.value)
		result, evaluated := eval_math(value, computer.font.viewport, font = computer.font)
		if evaluated && result.percent != 0 {
			warn(
				computer.scope,
				decl.prop,
				decl.value,
				"its percentage needs a parent whose size is known here",
				"use a px value, or give the parent a size in px",
			)
			return
		}

		warn(
			computer.scope,
			decl.prop,
			decl.value,
			"min(), max() and clamp() take a percentage only in a width or height, as min(1200px, 100%); calc() takes one where the property does",
			"use a px value or flex: 1",
		)
		return
	}

	warn(computer.scope, decl.prop, decl.value, "unsupported value, ignored", suggestion)
}

keyword :: proc(decl: Decl) -> string {
	trimmed := strings.trim_space(decl.value)
	return lower(trimmed)
}

is_global :: proc(value: string) -> bool {
	return(
		value == "inherit" ||
		value == "initial" ||
		value == "unset" ||
		value == "revert" ||
		value == "revert-layer" \
	)
}

_ :: slice

computer_font_size :: proc(computer: ^Computer, decl: Decl, parent_font_size: f64) -> (f64, bool) {
	value := keyword(decl)
	switch value {
	case "xx-small":
		return 9, true
	case "x-small":
		return 10, true
	case "small":
		return 13, true
	case "medium":
		return 16, true
	case "large":
		return 18, true
	case "x-large":
		return 24, true
	case "xx-large":
		return 32, true
	case "xxx-large":
		return 48, true
	case "larger":
		return round2(parent_font_size * FONT_SIZE_STEP), true
	case "smaller":
		return round2(parent_font_size / FONT_SIZE_STEP), true
	case "initial":
		return DEFAULT_TYPOGRAPHY.font_size, true
	}

	if is_global(value) do return 0, false

	lengths := Lengths {
		font_size = parent_font_size,
		viewport  = computer.parent.viewport,
		percent   = parent_font_size,
	}
	size, ok := lengths_px(lengths, value)
	if !ok || size <= 0 {
		warn_unsupported(computer, decl, "use px, such as 16px")
		return 0, false
	}

	if size > MAX_FONT_SIZE {
		message := strings.concatenate(
			{"font sizes go up to ", css_px(MAX_FONT_SIZE), ", ignored"},
		)
		warn(computer.scope, decl.prop, decl.value, message, "")
		return 0, false
	}

	return size, true
}

TEXT_PROPS := map[string]bool {
	"color"                     = true,
	"font-family"               = true,
	"font-size"                 = true,
	"font-weight"               = true,
	"font-style"                = true,
	"line-height"               = true,
	"letter-spacing"            = true,
	"word-spacing"              = true,
	"text-indent"               = true,
	"text-align-last"           = true,
	"text-align"                = true,
	"text-decoration-line"      = true,
	"text-decoration-style"     = true,
	"text-decoration-color"     = true,
	"text-decoration-thickness" = true,
	"text-underline-offset"     = true,
	"text-decoration-skip-ink"  = true,
	"text-transform"            = true,
	"white-space"               = true,
	"text-shadow"               = true,
	"word-break"                = true,
	"overflow-wrap"             = true,
	"word-wrap"                 = true,
	"text-wrap"                 = true,
	"text-wrap-mode"            = true,
	"text-wrap-style"           = true,
	"font-variant-numeric"      = true,
	"font-feature-settings"     = true,
	"font-variation-settings"   = true,
	"-webkit-text-stroke-width" = true,
	"-webkit-text-stroke-color" = true,
}

// computer_decoration sets one longhand of the box's own decoration; the others keep what the
// box set.
computer_decoration :: proc(computer: ^Computer, decl: Decl, value: string) {
	decoration, _ := computer.style.text.decoration.?

	switch decl.prop {
	case "text-decoration-line":
		decoration.lines = {}
		for part in strings.fields(value) {
			found := false
			for line in Decoration_Line {
				if DECORATION_LINE_NAMES[line] == part {
					decoration.lines += {line}
					found = true
				}
			}

			if !found && part != "none" {
				warn_unsupported(computer, decl, "use underline, line-through, overline or none")
				return
			}
		}

	case "text-decoration-style":
		found := false
		for style in Decoration_Style {
			if DECORATION_STYLE_NAMES[style] == value {
				decoration.style = style
				found = true
			}
		}

		if !found {
			warn_unsupported(computer, decl, "use solid, double, dotted, dashed or wavy")
			return
		}

	case "text-decoration-color":
		decoration.color = nil
		if value != "currentcolor" {
			color, ok := parse_color(value)
			if !ok {
				warn_unsupported(
					computer,
					decl,
					"use a hex, rgb(), hsl(), oklch() or color-mix() colour",
				)
				return
			}

			decoration.color = color
		}

	case "text-decoration-thickness":
		decoration.thickness = 0
		if value != "auto" && value != "from-font" {
			thickness, ok := computer_length(computer, decl, computer.font.font_size)
			if !ok do return

			decoration.thickness = max(thickness, 0)
		}

	case "text-underline-offset":
		decoration.underline_offset = nil
		if value != "auto" {
			offset, ok := computer_length(computer, decl, computer.font.font_size)
			if !ok do return

			decoration.underline_offset = offset
		}

	case "text-decoration-skip-ink":
		switch value {
		case "auto", "all":
			decoration.skip_ink = true
		case "none":
			decoration.skip_ink = false
		case:
			warn_unsupported(computer, decl, "use auto or none")
			return
		}
	}

	computer.style.text.decoration = decoration
}

// text_decl applies an inherited text property; it reports whether prop is one.
text_decl :: proc(computer: ^Computer, decl: Decl) -> bool {
	if !TEXT_PROPS[decl.prop] do return false

	value := keyword(decl)
	if value == "initial" {
		text_initial(computer, decl.prop)
		return true
	}
	if is_global(value) do return true

	parent := computer.parent.inherit
	text := &computer.style.text
	switch decl.prop {
	case "color":
		if value == "currentcolor" do return true

		color, ok := parse_color(value)
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use a hex, rgb(), hsl(), oklch() or color-mix() colour",
			)
			return true
		}

		text.color = color

	case "font-family":
		if family, ok := pick_family(decl.value, computer.scope); ok {
			text.font_family = family
		}

	case "font-weight":
		weight, ok := font_weight(value, parent.typo.font_weight)
		if !ok {
			warn_unsupported(computer, decl, "use 100 to 900")
			return true
		}

		text.font_weight = weight

	case "font-style":
		switch {
		case value == "italic" || strings.has_prefix(value, "oblique"):
			text.italic = true
		case value == "normal":
			text.italic = false
		case:
			warn_unsupported(computer, decl, "use italic or normal")
		}

	case "line-height":
		line_height, ok := computer_line_height(computer, value)
		if !ok {
			warn_unsupported(computer, decl, "use px, such as 24px, or a multiple such as 1.5")
			return true
		}

		text.line_height = line_height

	case "letter-spacing":
		if value == "normal" {
			text.letter_spacing = 0.0
			return true
		}

		spacing, ok := lengths_px(computer.font, value)
		if !ok {
			warn_unsupported(computer, decl, "use px or em, such as -0.02em")
			return true
		}

		text.letter_spacing = spacing

	case "text-align-last":
		switch value {
		case "auto":
			text.text_align_last = .Auto
		case "left", "start":
			text.text_align_last = .Left
		case "center":
			text.text_align_last = .Center
		case "right", "end":
			text.text_align_last = .Right
		case "justify":
			text.text_align_last = .Justify
		case:
			warn_unsupported(computer, decl, "use auto, left, center, right or justify")
		}

	case "text-indent":
		indent, ok := computer_indent(computer, value)
		if !ok {
			warn_unsupported(computer, decl, "use px, a percentage or calc() of them")
			return true
		}

		text.text_indent = indent

	case "word-spacing":
		if value == "normal" {
			text.word_spacing = 0.0
			return true
		}

		spacing, ok := lengths_px(computer.font, value)
		if !ok {
			warn_unsupported(computer, decl, "use px or em, such as 0.25em")
			return true
		}

		text.word_spacing = spacing

	case "text-align":
		switch value {
		case "left", "start":
			text.text_align = .Left
		case "center":
			text.text_align = .Center
		case "right", "end":
			text.text_align = .Right
		case "justify":
			text.text_align = .Justify
		case:
			warn_unsupported(computer, decl, "use left, center, right or justify")
		}

	case "text-decoration-line",
	     "text-decoration-style",
	     "text-decoration-color",
	     "text-decoration-thickness",
	     "text-underline-offset",
	     "text-decoration-skip-ink":
		computer_decoration(computer, decl, value)

	case "text-transform":
		switch value {
		case "none":
			text.text_transform = .None
		case "uppercase":
			text.text_transform = .Uppercase
		case "lowercase":
			text.text_transform = .Lowercase
		case "capitalize":
			text.text_transform = .Capitalize
		case:
			warn_unsupported(computer, decl, "use uppercase, lowercase, capitalize or none")
		}

	case "font-variant-numeric", "font-feature-settings":
		features := text.font_features.? or_else parent.typo.font_features

		ok: bool
		if decl.prop == "font-variant-numeric" {
			features, ok = features_with_numeric(features, value)
		} else {
			settings := strings.trim_space(decl.value)
			features, ok = features_with_settings(features, settings)
		}

		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use tabular-nums, slashed-zero or OpenType features such as \"tnum\", \"cv11\" 2",
			)
			return true
		}

		text.font_features = features

	case "font-variation-settings":
		weight, ok := weight_axis(value)
		if !ok {
			warn_unsupported(computer, decl, "use the weight axis, such as \"wght\" 650")
			return true
		}

		text.weight_axis = weight

	case "-webkit-text-stroke-width":
		stroke := text.stroke.? or_else parent.typo.stroke
		switch value {
		case "thin":
			stroke.width = 1
		case "medium":
			stroke.width = 3
		case "thick":
			stroke.width = 5
		case:
			width, ok := lengths_px(computer.font, value)
			if !ok || width < 0 {
				warn_unsupported(computer, decl, "use px or em, such as 1px")
				return true
			}

			stroke.width = width
		}
		text.stroke = stroke

	case "-webkit-text-stroke-color":
		stroke := text.stroke.? or_else parent.typo.stroke
		stroke.color = nil
		if value != "currentcolor" {
			color, ok := parse_color(value)
			if !ok {
				warn_unsupported(
					computer,
					decl,
					"use a hex, rgb(), hsl(), oklch() or color-mix() colour",
				)
				return true
			}

			stroke.color = color
		}
		text.stroke = stroke

	case "white-space":
		switch value {
		case "normal", "pre", "pre-wrap", "pre-line", "break-spaces":
			computer.style.white_space = value
			computer.style.nowrap = value == "pre"
			computer.style.nowrap_set = true
		case "nowrap":
			computer.style.white_space = "normal"
			computer.style.nowrap = true
			computer.style.nowrap_set = true
		case:
			warn_unsupported(computer, decl, "use normal or pre-wrap")
		}

	case "word-break",
	     "overflow-wrap",
	     "word-wrap",
	     "text-wrap",
	     "text-wrap-mode",
	     "text-wrap-style":
		computer_wrap(computer, decl, value)

	case "text-shadow":
		color := text.color.? or_else parent.typo.color
		shadows, ok := parse_text_shadows(decl.value, computer.font, color)
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"write up to 4 shadows as x y blur colour, such as 0 1px 2px rgba(0, 0, 0, 0.3)",
			)
			return true
		}
		text.shadows = shadows
	}

	return true
}

// text_edges reads text-box-edge: the edge above and the one below, both the same when one.
text_edges :: proc(value: string) -> ([2]Text_Edge, bool) {
	if value == "auto" do return {.Text, .Text}, true

	words := strings.fields(value)
	if len(words) == 0 || len(words) > 2 do return {}, false

	edges: [2]Text_Edge
	for &edge, side in edges {
		word := words[min(side, len(words) - 1)]
		switch word {
		case "text":
			edge = .Text
		case "cap":
			edge = .Cap
		case "ex":
			edge = .Ex
		case "alphabetic":
			edge = .Alphabetic
		case:
			return {}, false
		}
	}

	above_ok := edges[0] != .Alphabetic
	below_ok := edges[1] == .Text || edges[1] == .Alphabetic
	return edges, above_ok && below_ok
}

// weight_axis reads font-variation-settings, whose only axis is the weight; 0 is normal.
weight_axis :: proc(value: string) -> (int, bool) {
	if value == "normal" do return 0, true

	parts := split_top(value, ',')
	if len(parts) != 1 do return 0, false

	words := strings.fields(parts[0])
	if len(words) != 2 || strings.trim(words[0], `"'`) != "wght" do return 0, false

	weight, ok := css_number(words[1])
	if !ok do return 0, false

	return clamp(int(math.round(weight)), 1, 1000), true
}

// computer_indent reads a text-indent: a length, a percentage, or a calc() of both.
computer_indent :: proc(computer: ^Computer, value: string) -> (Text_Indent, bool) {
	if percent, ok := is_percent(value); ok {
		return Text_Indent{pct = round4(percent / 100)}, true
	}

	if strings.has_prefix(value, "calc(") {
		result, ok := eval_math(value, computer.font.viewport)
		if !ok do return {}, false

		return Text_Indent{px = round2(result.value), pct = round4(result.percent / 100)}, true
	}

	px, ok := lengths_px(computer.font, value)
	return Text_Indent{px = px}, ok
}

// computer_wrap sets one part of the box's wrap; the others keep what it inherits or set.
computer_wrap :: proc(computer: ^Computer, decl: Decl, value: string) {
	text := &computer.style.text
	wrap := text.wrap.? or_else computer.parent.inherit.typo.wrap

	switch decl.prop {
	case "word-break":
		switch value {
		case "normal":
			wrap.word_break = .Normal
		case "break-all":
			wrap.word_break = .Break_All
		case "keep-all":
			wrap.word_break = .Keep_All
		case "break-word":
			wrap.word_break = .Normal
			wrap.overflow_wrap = .Anywhere
		case:
			warn_unsupported(computer, decl, "use normal, break-all or keep-all")
			return
		}

	case "overflow-wrap", "word-wrap":
		switch value {
		case "normal":
			wrap.overflow_wrap = .Normal
		case "anywhere":
			wrap.overflow_wrap = .Anywhere
		case "break-word":
			wrap.overflow_wrap = .Break_Word
		case:
			warn_unsupported(computer, decl, "use normal, anywhere or break-word")
			return
		}

	case "text-wrap", "text-wrap-mode", "text-wrap-style":
		for part in strings.fields(value) {
			switch part {
			case "wrap":
				if decl.prop == "text-wrap-style" do break
				computer.style.nowrap = false
				computer.style.nowrap_set = true
			case "nowrap":
				if decl.prop == "text-wrap-style" do break
				computer.style.nowrap = true
				computer.style.nowrap_set = true
			case "auto", "stable":
				if decl.prop == "text-wrap-mode" do break
				wrap.style = .Auto
			case "balance":
				if decl.prop == "text-wrap-mode" do break
				wrap.style = .Balance
			case "pretty":
				if decl.prop == "text-wrap-mode" do break
				wrap.style = .Pretty
			case:
				warn_unsupported(computer, decl, "use wrap, nowrap, balance or pretty")
				return
			}
		}
	}

	text.wrap = wrap
}

text_initial :: proc(computer: ^Computer, prop: string) {
	text := &computer.style.text
	switch prop {
	case "color":
		text.color = DEFAULT_TYPOGRAPHY.color
	case "font-family":
		text.font_family = DEFAULT_TYPOGRAPHY.font_family
	case "font-weight":
		text.font_weight = DEFAULT_TYPOGRAPHY.font_weight
	case "font-style":
		text.italic = false
	case "line-height":
		text.line_height = Line_Height{}
	case "letter-spacing":
		text.letter_spacing = 0.0
	case "word-spacing":
		text.word_spacing = 0.0
	case "text-indent":
		text.text_indent = Text_Indent{}
	case "text-align-last":
		text.text_align_last = .Auto
	case "text-align":
		text.text_align = .Left
	case "text-transform":
		text.text_transform = .None
	case "font-variant-numeric", "font-feature-settings":
		text.font_features = DEFAULT_TYPOGRAPHY.font_features
	case "white-space":
		computer.style.white_space = "normal"
		computer.style.nowrap = false
		computer.style.nowrap_set = true
	case "text-shadow":
		text.shadows = Text_Shadows{}
	case "font-variation-settings":
		text.weight_axis = 0
	case "-webkit-text-stroke-width", "-webkit-text-stroke-color":
		text.stroke = Text_Stroke{}
	case "word-break",
	     "overflow-wrap",
	     "word-wrap",
	     "text-wrap",
	     "text-wrap-mode",
	     "text-wrap-style":
		text.wrap = Text_Wrap{}
		if prop == "text-wrap" || prop == "text-wrap-mode" {
			computer.style.nowrap = false
			computer.style.nowrap_set = true
		}
	}
}

font_weight :: proc(value: string, parent_weight: int) -> (int, bool) {
	switch value {
	case "normal":
		return 400, true
	case "bold":
		return 700, true
	case "bolder":
		switch {
		case parent_weight < 350:
			return 400, true
		case parent_weight < 550:
			return 700, true
		}
		return 900, true
	case "lighter":
		switch {
		case parent_weight < 550:
			return 100, true
		case parent_weight < 750:
			return 400, true
		}
		return 700, true
	}

	weight, ok := css_int(value)
	in_range := weight >= 1 && weight <= 1000
	if !ok || !in_range do return 0, false

	return weight, true
}

computer_line_height :: proc(computer: ^Computer, value: string) -> (Line_Height, bool) {
	if value == "normal" do return {}, true

	if number, ok := css_number(value); ok {
		line_height := Line_Height {
			value = round4(number),
		}
		in_range := number > 0 && number <= MAX_LINE_HEIGHT_MULTIPLE
		return line_height, in_range
	}

	lengths := computer.font
	lengths.percent = computer.font.font_size
	length, ok := lengths_px(lengths, value)
	if !ok || length <= 0 do return {}, false

	return Line_Height{length, true}, true
}

valign_of :: proc(value: string) -> Valign {
	switch value {
	case "top":
		return .Top
	case "bottom":
		return .Bottom
	}

	return .Middle
}

default_display :: proc(tag: string) -> string {
	switch tag {
	case "table":
		return "table"
	case "tr":
		return "table-row"
	case "td", "th":
		return "table-cell"
	case "tbody":
		return "table-row-group"
	case "thead":
		return "table-header-group"
	case "tfoot":
		return "table-footer-group"
	case "caption":
		return "table-caption"
	case "colgroup":
		return "table-column-group"
	case "col":
		return "table-column"
	case "span",
	     "a",
	     "b",
	     "strong",
	     "i",
	     "em",
	     "u",
	     "s",
	     "del",
	     "ins",
	     "strike",
	     "code",
	     "small",
	     "mark",
	     "label",
	     "abbr",
	     "cite",
	     "q",
	     "sub",
	     "sup",
	     "time",
	     "kbd",
	     "samp",
	     "var",
	     "dfn",
	     "tt",
	     "font",
	     "br",
	     "data",
	     "bdi",
	     "bdo",
	     "picture":
		return "inline"
	case "img", "video", "svg", "button", "input", "textarea", "select":
		return "inline-block"
	case "li":
		return "list-item"
	}

	return "block"
}

computer_size :: proc(
	computer: ^Computer,
	decl: Decl,
	base: Maybe(f64),
) -> (
	Maybe(Size_Spec),
	bool,
) {
	value := keyword(decl)
	switch value {
	case "auto", "none", "initial", "unset":
		return nil, true
	case "stretch", "-webkit-fill-available", "-moz-available":
		return Size_Spec{size = Size{mode = .Percent, percent = 100}, stretch = true}, true
	case "fit-content", "-webkit-fit-content", "-moz-fit-content":
		return Size_Spec{size = SIZE_HUG, fit_content = true}, true
	case "max-content":
		return Size_Spec{size = SIZE_HUG, fit_content = true, max_content = true}, true
	case "min-content":
		return Size_Spec{size = SIZE_HUG, fit_content = true, min_content = true}, true
	}

	if percent, ok := is_percent(value); ok {
		if percent < 0 {
			warn_unsupported(computer, decl, "use px, a percentage or fit-content")
			return nil, false
		}

		if percent == 0 {
			return Size_Spec{size = fixed(0)}, true
		}

		spec := Size_Spec {
			size = Size{mode = .Percent, percent = round4(percent)},
		}
		if base_px, known := base.?; known {
			spec.px = round2(base_px * percent / 100)
		}

		return spec, true
	}

	if strings.has_prefix(value, "calc(") {
		result, ok := eval_math(value, computer.font.viewport, font = computer.font)
		if ok && result.percent > 0 {
			spec := Size_Spec {
				size = Size {
					mode = .Percent,
					percent = round4(result.percent),
					offset = round2(result.value),
				},
			}
			if base_px, known := base.?; known {
				spec.px = max(round2(base_px * result.percent / 100 + result.value), 0)
			}

			return spec, true
		}
	}

	percent, lo, hi, limited := limited_percent(value, computer.font.viewport, computer.font)
	if limited && percent.percent > 0 {
		size := Size {
			mode    = .Percent,
			percent = round4(percent.percent),
			offset  = round2(percent.value),
			lo      = lo,
			hi      = hi,
		}
		spec := Size_Spec {
			size = size,
		}
		if base_px, known := base.?; known {
			px := round2(base_px * percent.percent / 100 + percent.value)
			spec.px = size_limited(size, px)
		}

		return spec, true
	}

	lengths := computer.font
	lengths.percent = base
	length, ok := lengths_px(lengths, value)
	if !ok || length < 0 {
		warn_unsupported(computer, decl, "use px, 100% or fit-content")
		return nil, false
	}

	return Size_Spec{size = fixed(length)}, true
}

computer_length :: proc(computer: ^Computer, decl: Decl, base: Maybe(f64)) -> (f64, bool) {
	lengths := computer.font
	lengths.percent = base
	length, ok := lengths_px(lengths, keyword(decl))
	if !ok {
		warn_unsupported(computer, decl, "use px")
		return 0, false
	}

	return length, true
}

optional_length :: proc(computer: ^Computer, decl: Decl, base: Maybe(f64)) -> Maybe(f64) {
	value := keyword(decl)
	if value == "auto" || value == "none" || is_global(value) {
		return nil
	}

	length, ok := computer_length(computer, decl, base)
	if !ok do return nil

	return length
}

// Percent_Length is a length with a percentage in it: 5%, or calc(5% + 2px).
Percent_Length :: struct {
	percent, px: f64,
}

percent_length :: proc(computer: ^Computer, value: string) -> (Percent_Length, bool) {
	if percent, ok := is_percent(value); ok do return {percent = round4(percent)}, percent != 0
	if !strings.has_prefix(value, "calc(") do return {}, false

	result, ok := eval_math(value, computer.font.viewport, nil, computer.font)
	return {round4(result.percent), round2(result.value)}, ok && result.percent != 0
}

// percent_px is what a length with a percentage comes to, once what it is of is known.
percent_px :: proc(length: Percent_Length, base: Maybe(f64)) -> (f64, bool) {
	base_px, known := base.?
	return round2(length.px + length.percent * base_px / 100), known
}

// The length as an absolute box takes it, when it has a percentage of the padding box `outer`:
// `length` is the same resolved against the content box.
absolute_length :: proc(
	computer: ^Computer,
	decl: Decl,
	length: Maybe(f64),
	outer: Maybe(f64),
) -> Maybe(f64) {
	if length == nil || !strings.contains(keyword(decl), "%") do return length
	if outer == nil do return nil

	lengths := computer.font
	lengths.percent = outer
	px, ok := lengths_px(lengths, keyword(decl))
	if !ok do return length

	return px
}

align_value :: proc(value: string) -> (Align, bool) {
	value := strings.trim_prefix(value, "unsafe ")
	value = strings.trim_prefix(value, "safe ")
	switch value {
	case "flex-start", "start", "self-start", "left":
		return .Start, true
	case "center":
		return .Center, true
	case "flex-end", "end", "self-end", "right":
		return .End, true
	case "stretch", "normal":
		return .Stretch, true
	case "baseline", "first baseline":
		return .Baseline, true
	}

	return {}, false
}

justify_value :: proc(value: string) -> (Justify, bool) {
	value := strings.trim_prefix(value, "unsafe ")
	value = strings.trim_prefix(value, "safe ")
	switch value {
	case "flex-start", "start", "left", "normal", "stretch":
		return .Start, true
	case "center":
		return .Center, true
	case "flex-end", "end", "right":
		return .End, true
	case "space-between":
		return .Space_Between, true
	case "space-around":
		return .Space_Around, true
	case "space-evenly":
		return .Space_Evenly, true
	}

	return {}, false
}

// names_side is whether an alignment names a side of the box, which stays where it is when the
// line runs backwards, as flex-start and flex-end don't.
names_side :: proc(value: string) -> bool {
	value := strings.trim_prefix(value, "unsafe ")
	value = strings.trim_prefix(value, "safe ")
	switch value {
	case "start", "end", "self-start", "self-end", "left", "right":
		return true
	}

	return false
}

align_opposite :: proc(align: Align) -> Align {
	#partial switch align {
	case .Start:
		return .End
	case .End:
		return .Start
	}

	return align
}

justify_opposite :: proc(justify: Justify) -> Justify {
	#partial switch justify {
	case .Start:
		return .End
	case .End:
		return .Start
	}

	return justify
}

// box_decl applies a non-inherited property; it reports whether prop is supported.
box_decl :: proc(computer: ^Computer, decl: Decl) -> bool {
	style := computer.style
	value := keyword(decl)

	if IGNORED_PROPS[decl.prop] do return false

	if unsupported, ok := unsupported_for(decl.prop); ok {
		is_neutral := value == "none" || value == "auto" || value == "normal" || value == "0"
		if is_neutral do return false

		warn(computer.scope, decl.prop, decl.value, unsupported[0], unsupported[1])
		return false
	}

	if used, known := box_prop(computer, style, decl, value); known {
		return used
	}

	if side, part, ok := border_prop(decl.prop); ok {
		border_decl(computer, decl, &style.border[side], part)
		return true
	}

	if corner, ok := radius_prop(decl.prop); ok {
		style.radius[corner] = value
		return true
	}

	// Read by the form controls it applies to (controls.odin).
	if decl.prop == "accent-color" do return false

	warn(computer.scope, decl.prop, decl.value, "property is not supported", "")
	return false
}

// BOX_PROPS are the non-inherited properties box_prop applies besides the border and radius
// longhands, so tests can list what the engine supports.
BOX_PROPS :: []string {
	"display",
	"flex-direction",
	"flex-wrap",
	"row-gap",
	"column-gap",
	"align-items",
	"align-self",
	"justify-content",
	"grid-template-columns",
	"grid-template-rows",
	"grid-auto-rows",
	"grid-auto-columns",
	"grid-auto-flow",
	"grid-template-areas",
	"grid-column-start",
	"grid-column-end",
	"grid-row-start",
	"grid-row-end",
	"justify-items",
	"justify-self",
	"align-content",
	"flex-grow",
	"flex-shrink",
	"flex-basis",
	"width",
	"height",
	"min-width",
	"max-width",
	"min-height",
	"max-height",
	"aspect-ratio",
	"position",
	"left",
	"right",
	"top",
	"bottom",
	"padding-top",
	"padding-right",
	"padding-bottom",
	"padding-left",
	"margin-top",
	"margin-right",
	"margin-bottom",
	"margin-left",
	"transform",
	"translate",
	"rotate",
	"scale",
	"transform-origin",
	"perspective",
	"perspective-origin",
	"backface-visibility",
	"transform-style",
	"isolation",
	"visibility",
	"box-sizing",
	"z-index",
	"background-color",
	"background-image",
	"background-size",
	"background-position",
	"background-position-x",
	"background-position-y",
	"background-repeat",
	"background-clip",
	"background-origin",
	"text-box-trim",
	"text-box-edge",
	"-webkit-background-clip",
	"box-shadow",
	"opacity",
	"vertical-align",
	"filter",
	"backdrop-filter",
	"-webkit-backdrop-filter",
	"mix-blend-mode",
	"clip-path",
	"mask",
	"-webkit-mask",
	"mask-image",
	"-webkit-mask-image",
	"mask-size",
	"-webkit-mask-size",
	"mask-position",
	"-webkit-mask-position",
	"mask-repeat",
	"-webkit-mask-repeat",
	"overflow-x",
	"overflow-y",
	"object-fit",
	"object-position",
	"line-clamp",
	"text-overflow",
	"list-style-type",
	"list-style-position",
	"list-style-image",
	"fill",
	"stroke",
	"outline-width",
	"outline-style",
	"outline-color",
	"outline-offset",
}

// box_prop applies one non-inherited property: used reports whether the value was used, known
// whether prop is one of BOX_PROPS.
Box_Prop :: enum u8 {
	None,
	Display,
	Flex_Direction,
	Flex_Wrap,
	Row_Gap,
	Column_Gap,
	Align_Items,
	Align_Self,
	Justify_Content,
	Grid_Template_Columns,
	Grid_Template_Rows,
	Grid_Auto_Rows,
	Grid_Auto_Columns,
	Grid_Auto_Flow,
	Grid_Template_Areas,
	Grid_Column_Start,
	Grid_Column_End,
	Grid_Row_Start,
	Grid_Row_End,
	Justify_Items,
	Justify_Self,
	Align_Content,
	Flex_Grow,
	Flex_Shrink,
	Flex_Basis,
	Width,
	Height,
	Min_Width,
	Max_Width,
	Min_Height,
	Max_Height,
	Aspect_Ratio,
	Position,
	Left,
	Right,
	Top,
	Bottom,
	Padding_Top,
	Padding_Right,
	Padding_Bottom,
	Padding_Left,
	Margin_Top,
	Margin_Right,
	Margin_Bottom,
	Margin_Left,
	Transform,
	Translate,
	Rotate,
	Scale,
	Transform_Origin,
	Perspective,
	Perspective_Origin,
	Backface_Visibility,
	Transform_Style,
	Isolation,
	Visibility,
	Box_Sizing,
	Border_Spacing,
	Border_Collapse,
	Table_Layout,
	Z_Index,
	Background_Color,
	Background_Image,
	Background_Size,
	Background_Position,
	Background_Position_X,
	Background_Position_Y,
	Background_Repeat,
	Background_Clip,
	Background_Origin,
	Text_Box_Trim,
	Text_Box_Edge,
	Webkit_Background_Clip,
	Box_Shadow,
	Opacity,
	Vertical_Align,
	Filter,
	Backdrop_Filter,
	Webkit_Backdrop_Filter,
	Mix_Blend_Mode,
	Clip_Path,
	Mask,
	Webkit_Mask,
	Mask_Image,
	Webkit_Mask_Image,
	Mask_Size,
	Webkit_Mask_Size,
	Mask_Position,
	Webkit_Mask_Position,
	Mask_Repeat,
	Webkit_Mask_Repeat,
	Overflow_X,
	Overflow_Y,
	Object_Fit,
	Object_Position,
	Line_Clamp,
	Text_Overflow,
	List_Style_Type,
	List_Style_Position,
	List_Style_Image,
	Fill,
	Stroke,
	Outline_Width,
	Outline_Style,
	Outline_Color,
	Outline_Offset,
}

BOX_PROP_NAMES := [Box_Prop]string {
	.None                   = "",
	.Display                = "display",
	.Flex_Direction         = "flex-direction",
	.Flex_Wrap              = "flex-wrap",
	.Row_Gap                = "row-gap",
	.Column_Gap             = "column-gap",
	.Align_Items            = "align-items",
	.Align_Self             = "align-self",
	.Justify_Content        = "justify-content",
	.Grid_Template_Columns  = "grid-template-columns",
	.Grid_Template_Rows     = "grid-template-rows",
	.Grid_Auto_Rows         = "grid-auto-rows",
	.Grid_Auto_Columns      = "grid-auto-columns",
	.Grid_Auto_Flow         = "grid-auto-flow",
	.Grid_Template_Areas    = "grid-template-areas",
	.Grid_Column_Start      = "grid-column-start",
	.Grid_Column_End        = "grid-column-end",
	.Grid_Row_Start         = "grid-row-start",
	.Grid_Row_End           = "grid-row-end",
	.Justify_Items          = "justify-items",
	.Justify_Self           = "justify-self",
	.Align_Content          = "align-content",
	.Flex_Grow              = "flex-grow",
	.Flex_Shrink            = "flex-shrink",
	.Flex_Basis             = "flex-basis",
	.Width                  = "width",
	.Height                 = "height",
	.Min_Width              = "min-width",
	.Max_Width              = "max-width",
	.Min_Height             = "min-height",
	.Max_Height             = "max-height",
	.Aspect_Ratio           = "aspect-ratio",
	.Position               = "position",
	.Left                   = "left",
	.Right                  = "right",
	.Top                    = "top",
	.Bottom                 = "bottom",
	.Padding_Top            = "padding-top",
	.Padding_Right          = "padding-right",
	.Padding_Bottom         = "padding-bottom",
	.Padding_Left           = "padding-left",
	.Margin_Top             = "margin-top",
	.Margin_Right           = "margin-right",
	.Margin_Bottom          = "margin-bottom",
	.Margin_Left            = "margin-left",
	.Transform              = "transform",
	.Translate              = "translate",
	.Rotate                 = "rotate",
	.Scale                  = "scale",
	.Transform_Origin       = "transform-origin",
	.Perspective            = "perspective",
	.Perspective_Origin     = "perspective-origin",
	.Backface_Visibility    = "backface-visibility",
	.Transform_Style        = "transform-style",
	.Isolation              = "isolation",
	.Visibility             = "visibility",
	.Box_Sizing             = "box-sizing",
	.Border_Spacing         = "border-spacing",
	.Border_Collapse        = "border-collapse",
	.Table_Layout           = "table-layout",
	.Z_Index                = "z-index",
	.Background_Color       = "background-color",
	.Background_Image       = "background-image",
	.Background_Size        = "background-size",
	.Background_Position    = "background-position",
	.Background_Position_X  = "background-position-x",
	.Background_Position_Y  = "background-position-y",
	.Background_Repeat      = "background-repeat",
	.Background_Clip        = "background-clip",
	.Background_Origin      = "background-origin",
	.Text_Box_Trim          = "text-box-trim",
	.Text_Box_Edge          = "text-box-edge",
	.Webkit_Background_Clip = "-webkit-background-clip",
	.Box_Shadow             = "box-shadow",
	.Opacity                = "opacity",
	.Vertical_Align         = "vertical-align",
	.Filter                 = "filter",
	.Backdrop_Filter        = "backdrop-filter",
	.Webkit_Backdrop_Filter = "-webkit-backdrop-filter",
	.Mix_Blend_Mode         = "mix-blend-mode",
	.Clip_Path              = "clip-path",
	.Mask                   = "mask",
	.Webkit_Mask            = "-webkit-mask",
	.Mask_Image             = "mask-image",
	.Webkit_Mask_Image      = "-webkit-mask-image",
	.Mask_Size              = "mask-size",
	.Webkit_Mask_Size       = "-webkit-mask-size",
	.Mask_Position          = "mask-position",
	.Webkit_Mask_Position   = "-webkit-mask-position",
	.Mask_Repeat            = "mask-repeat",
	.Webkit_Mask_Repeat     = "-webkit-mask-repeat",
	.Overflow_X             = "overflow-x",
	.Overflow_Y             = "overflow-y",
	.Object_Fit             = "object-fit",
	.Object_Position        = "object-position",
	.Line_Clamp             = "line-clamp",
	.Text_Overflow          = "text-overflow",
	.List_Style_Type        = "list-style-type",
	.List_Style_Position    = "list-style-position",
	.List_Style_Image       = "list-style-image",
	.Fill                   = "fill",
	.Stroke                 = "stroke",
	.Outline_Width          = "outline-width",
	.Outline_Style          = "outline-style",
	.Outline_Color          = "outline-color",
	.Outline_Offset         = "outline-offset",
}

// box_prop_of finds a property's case in box_prop with one hashed probe, where a switch on the
// string compares it with each case in turn.
box_prop_of :: proc(prop: string) -> Box_Prop {
	slot := box_prop_hash(prop)
	for {
		slot_prop := box_prop_slots[slot]
		if slot_prop == .None || BOX_PROP_NAMES[slot_prop] == prop {
			return slot_prop
		}

		slot = (slot + 1) & (len(box_prop_slots) - 1)
	}
}

@(private = "file")
box_prop_slots: [256]Box_Prop

@(private = "file")
box_prop_hash :: #force_inline proc "contextless" (name: string) -> u32 {
	length := len(name)
	if length == 0 do return 0

	hash :=
		u32(length) * 0x9E3779B1 ~
		u32(name[0]) * 0x85EBCA77 ~
		u32(name[length - 1]) * 0xC2B2AE3D ~
		u32(name[length / 2]) * 0x27D4EB2F
	return hash >> 24
}

@(init, private = "file")
box_prop_init :: proc "contextless" () {
	for name, prop in BOX_PROP_NAMES {
		if prop == .None do continue

		slot := box_prop_hash(name)
		for box_prop_slots[slot] != .None {
			slot = (slot + 1) & (len(box_prop_slots) - 1)
		}

		box_prop_slots[slot] = prop
	}
}

box_prop :: proc(
	computer: ^Computer,
	style: ^Style,
	decl: Decl,
	value: string,
) -> (
	used: bool,
	known: bool,
) {
	known = true

	#partial switch box_prop_of(decl.prop) {
	case .Display:
		switch value {
		case "flex",
		     "inline-flex",
		     "block",
		     "inline",
		     "inline-block",
		     "none",
		     "flow-root",
		     "list-item",
		     "-webkit-box",
		     "contents",
		     "grid",
		     "inline-grid":
			style.display = value
		case "table",
		     "inline-table",
		     "table-row",
		     "table-cell",
		     "table-row-group",
		     "table-header-group",
		     "table-footer-group",
		     "table-column",
		     "table-column-group",
		     "table-caption":
			style.display = value
		case:
			warn_unsupported(computer, decl, "use flex or block")
		}
		return true, known

	case .Flex_Direction:
		switch value {
		case "row", "row-reverse":
			style.direction = .Row
			style.reversed = value != "row"
		case "column", "column-reverse":
			style.direction = .Column
			style.reversed = value != "column"
		case:
			warn_unsupported(computer, decl, "use row or column")
		}
		return true, known

	case .Flex_Wrap:
		switch value {
		case "wrap", "wrap-reverse":
			style.wrap = true
			style.wrap_back = value != "wrap"
		case "nowrap":
			style.wrap = false
			style.wrap_back = false
		case:
			warn_unsupported(computer, decl, "use wrap or nowrap")
		}
		return true, known

	case .Row_Gap, .Column_Gap:
		if value == "normal" do return true, known

		axis := 1
		if decl.prop == "row-gap" do axis = 0
		gap: f64
		style.percent_gap[axis] = 0
		if length, is_length := percent_length(computer, value); is_length && length.percent > 0 {
			gap = length.px
			style.percent_gap[axis] = length.percent
		} else if strings.contains(value, "%") {
			style.gap_math[axis] = value
			return true, known
		} else {
			px, ok := computer_length(computer, decl, nil)
			if !ok do return false, known

			gap = px
		}
		style.gap_math[axis] = ""

		if decl.prop == "row-gap" {
			style.row_gap = gap
		} else {
			style.column_gap = gap
		}
		return true, known

	case .Align_Items, .Align_Self:
		if decl.prop == "align-self" && value == "auto" {
			style.align_self = nil
			return true, known
		}

		align, ok := align_value(value)
		if value == "left" || value == "right" do ok = false
		if value == "last baseline" {
			// Items share a last baseline at the end of their line, which is where one alone goes.
			align = .End
			ok = true
		}

		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use flex-start, center, flex-end, stretch or baseline",
			)
			return false, known
		}

		if decl.prop == "align-items" {
			style.align = align
			style.safe_align = strings.has_prefix(value, "safe ")
			style.align_physical = names_side(value)
		} else {
			style.align_self = align
			style.safe_align_self = strings.has_prefix(value, "safe ")
			style.self_physical = names_side(value)
		}
		return true, known

	case .Justify_Content:
		justify, ok := justify_value(value)
		if !ok {
			warn_unsupported(computer, decl, "use flex-start, center, flex-end or space-between")
			return false, known
		}

		style.justify = justify
		style.safe_justify = strings.has_prefix(value, "safe ")
		style.justify_side = value == "left" || value == "right"
		style.justify_physical = names_side(value)
		return true, known

	case .Grid_Template_Columns, .Grid_Template_Rows:
		is_columns := decl.prop == "grid-template-columns"
		subgrid := value == "subgrid" || strings.has_prefix(value, "subgrid ")
		tracks: [dynamic]Track
		if !subgrid {
			ok: bool
			tracks, ok = track_list(computer, decl)
			if !ok do return false, known
		}

		if is_columns {
			style.columns = tracks
			style.sub_columns = subgrid
		} else {
			style.rows = tracks
			style.sub_rows = subgrid
		}
		return true, known

	case .Grid_Auto_Rows:
		tracks, ok := track_list(computer, decl)
		if !ok || len(tracks) == 0 {
			return false, known
		}

		style.auto_rows = tracks
		return true, known

	case .Grid_Auto_Columns:
		tracks, ok := track_list(computer, decl)
		if !ok || len(tracks) == 0 {
			return false, known
		}

		style.auto_columns = tracks
		return true, known

	case .Grid_Template_Areas:
		if value == "none" {
			style.areas = nil
			return true, known
		}

		areas, ok := grid_areas(decl.value)
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"write one quoted string per row, such as \"head head\" \"side main\"",
			)
			return false, known
		}

		style.areas = areas
		return true, known

	case .Grid_Auto_Flow:
		switch value {
		case "row", "column", "dense", "row dense", "dense row", "column dense", "dense column":
		case:
			warn_unsupported(computer, decl, "use row, column or dense")
			return false, known
		}

		style.flow_column = strings.contains(value, "column")
		style.flow_dense = strings.contains(value, "dense")
		return true, known

	case .Grid_Column_Start, .Grid_Column_End:
		return grid_line(computer, decl, &style.grid_column), known
	case .Grid_Row_Start, .Grid_Row_End:
		return grid_line(computer, decl, &style.grid_row), known

	case .Justify_Items, .Justify_Self:
		// normal stretches where the items' own alignment is something else.
		if value == "normal" && decl.prop == "justify-self" {
			style.justify_self = .Stretch
			return true, known
		}
		if value == "auto" || value == "normal" || value == "legacy" {
			if decl.prop == "justify-items" {
				style.justify_items = nil
			} else {
				style.justify_self = nil
			}
			return true, known
		}

		align, ok := align_value(value)
		if value == "last baseline" {
			align = .End
			if decl.prop == "justify-self" && computer.parent.flow do align = .Start
			ok = true
		}
		if !ok {
			warn_unsupported(computer, decl, "use start, center, end or stretch")
			return false, known
		}
		// Along the row there are no baselines to share.
		if align == .Baseline do align = .Start

		if decl.prop == "justify-items" {
			style.justify_items = align
			style.safe_justify_items = strings.has_prefix(value, "safe ")
		} else {
			style.justify_self = align
			style.safe_justify_self = strings.has_prefix(value, "safe ")
		}
		return true, known

	case .Align_Content:
		if value == "normal" || value == "stretch" {
			style.align_content = nil
			return true, known
		}

		align_content, ok := justify_value(value)
		if !ok || value == "left" || value == "right" {
			warn_unsupported(computer, decl, "use start, center, end or space-between")
			return false, known
		}

		style.align_content = align_content
		style.content_physical = names_side(value)
		style.safe_content = strings.has_prefix(value, "safe ")
		return true, known

	case .Flex_Grow:
		grow, ok := css_number(value)
		if !ok || grow < 0 {
			warn_unsupported(computer, decl, "use 1 to fill the free space")
			return false, known
		}

		style.grow = grow
		return true, known

	case .Flex_Shrink:
		shrink, ok := css_number(value)
		if !ok || shrink < 0 {
			warn_unsupported(computer, decl, "use 0 to keep the size, or 1")
			return false, known
		}

		style.shrink = shrink
		return true, known

	case .Flex_Basis:
		switch value {
		case "auto":
			style.basis = nil
			return true, known
		case "content", "max-content", "fit-content", "min-content":
			style.basis = SIZE_HUG
			style.basis_min = value == "min-content"
			return true, known
		}

		main_base := computer.parent.inner_w
		if computer.parent.layout == .Column {
			main_base = computer.parent.inner_h
		}
		if percent, is_percent_value := is_percent(value); is_percent_value && percent == 0 {
			style.basis = fixed(0)
			return true, known
		} else if is_percent_value && percent > 0 {
			basis := Size {
				mode    = .Percent,
				percent = round4(percent),
			}
			if base_px, known_base := main_base.?; known_base {
				basis.px = round2(base_px * percent / 100)
			}
			style.basis = basis
			return true, known
		}

		if length, is_length := percent_length(computer, value); is_length && main_base == nil {
			style.basis = Size {
				mode    = .Percent,
				percent = length.percent,
				offset  = length.px,
			}
			return true, known
		}

		lengths := computer.font
		lengths.percent = main_base
		basis, ok := lengths_px(lengths, value)
		if !ok || basis < 0 {
			warn_unsupported(computer, decl, "use px or a percentage")
			return false, known
		}

		style.basis = fixed(basis)
		return true, known

	case .Width, .Height, .Min_Width, .Max_Width, .Min_Height, .Max_Height:
		base := computer.parent.inner_w
		if strings.has_suffix(decl.prop, "height") {
			base = computer.parent.inner_h
		}

		is_max := strings.has_prefix(decl.prop, "max-")
		is_limit := strings.has_prefix(decl.prop, "min-") || is_max
		if is_limit {
			slot := 1 if is_max else 0
			if strings.has_suffix(decl.prop, "height") do slot += 2
			content: Content_Size
			switch value {
			case "min-content":
				content = .Min_Content
			case "max-content":
				content = .Max_Content
			case "fit-content":
				content = .Fit_Content
			}
			style.content_limits[slot] = content
			if content != .None {
				switch slot {
				case 0:
					style.min_w = nil
					style.min_w_pct = 0
				case 1:
					style.max_w = nil
					style.max_w_pct = 0
				case 2:
					style.min_h = nil
					style.percent_min_h = {}
				case 3:
					style.max_h = nil
					style.percent_max_h = {}
				}
				return true, known
			}

			percent, is_percent_value := is_percent(value)
			offset: f64
			if strings.has_prefix(value, "calc(") {
				result, ok := eval_math(value, computer.font.viewport)
				if ok && result.percent != 0 {
					percent, offset, is_percent_value = result.percent, result.value, true
				}
			}
			if is_percent_value && strings.has_suffix(decl.prop, "width") {
				if percent < 0 {
					warn_unsupported(computer, decl, "use px or a percentage")
					return false, known
				}

				if decl.prop == "min-width" {
					style.min_w = nil
					style.min_w_pct = round4(percent / 100)
					style.min_w_offset = round2(offset)
				} else {
					style.max_w = nil
					style.max_w_pct = round4(percent / 100)
					style.max_w_offset = round2(offset)
				}
				return true, known
			}

			// In a grid it is of the item's cells, which the layout finds.
			in_cells := computer.parent.layout == .Grid
			if length, is_length := percent_length(computer, value);
			   is_length && (base == nil || in_cells) && length.percent > 0 {
				if decl.prop == "min-height" {
					style.min_h = length.px
					style.percent_min_h = length
				} else {
					style.max_h = length.px
					style.percent_max_h = length
				}
				return true, known
			}

			limit := optional_length(computer, decl, base)
			switch decl.prop {
			case "min-width":
				style.min_w = limit
				style.min_w_pct = 0
				style.min_w_offset = 0
			case "max-width":
				style.max_w = limit
				style.max_w_pct = 0
				style.max_w_offset = 0
			case "min-height":
				style.min_h = limit
				style.percent_min_h = {}
			case:
				style.max_h = limit
				style.percent_max_h = {}
			}
			return true, known
		}

		spec, ok := computer_size(computer, decl, base)
		if !ok do return false, known

		if decl.prop == "width" {
			style.width = spec
		} else {
			style.height = spec
		}
		return true, known

	case .Aspect_Ratio:
		// auto alone is no ratio; before or after one, an image's own wins.
		style.aspect_auto = false
		value := value
		if value == "auto" {
			style.aspect = nil
			return true, known
		}
		if strings.has_prefix(value, "auto ") || strings.has_suffix(value, " auto") {
			value = strings.trim_space(
				strings.trim_suffix(strings.trim_prefix(value, "auto "), " auto"),
			)
			style.aspect_auto = true
		}

		width_text, height_text, has_slash := cut(value, "/")
		ratio, ok := css_number(width_text)
		if has_slash {
			denominator, denominator_ok := css_number(height_text)
			ok = ok && denominator_ok && denominator > 0
			ratio /= denominator
		}

		if !ok || ratio <= 0 {
			warn_unsupported(computer, decl, "use a ratio such as 16 / 9")
			return false, known
		}

		if ratio < MIN_ASPECT_RATIO || ratio > 1 / MIN_ASPECT_RATIO {
			warn(
				computer.scope,
				decl.prop,
				decl.value,
				"aspect ratios go from 1 / 1000 to 1000 / 1, ignored",
				"",
			)
			return false, known
		}

		style.aspect = ratio
		return true, known

	case .Position:
		if position, ok := positioning_keyword(value); ok {
			style.position = position
		} else {
			warn_unsupported(computer, decl, "use absolute")
		}
		return true, known

	case .Top, .Right, .Bottom, .Left:
		side, _ := slice.linear_search(SIDES[:], decl.prop)
		inner := computer.parent.inner_w
		outer := computer.parent.outer_w
		if side == 0 || side == 2 {
			inner = computer.parent.inner_h
			outer = computer.parent.outer_h
		}

		offset, absolute: Maybe(f64)
		if length, is_length := percent_length(computer, value); is_length {
			style.percent_insets[side] = length
			if px, ok := percent_px(length, inner); ok do offset = px
			if px, ok := percent_px(length, outer); ok do absolute = px
		} else {
			style.percent_insets[side] = {}
			offset = optional_length(computer, decl, inner)
			absolute = absolute_length(computer, decl, offset, outer)
		}

		style.absolute_insets[side] = absolute
		switch side {
		case 0:
			style.top = offset
		case 1:
			style.right = offset
		case 2:
			style.bottom = offset
		case 3:
			style.left = offset
		}
		return true, known

	case .Padding_Top, .Padding_Right, .Padding_Bottom, .Padding_Left:
		side_name := strings.trim_prefix(decl.prop, "padding-")
		side, _ := slice.linear_search(SIDES[:], side_name)
		if length, is_length := percent_length(computer, value); is_length && length.percent > 0 {
			style.padding[side] = 0
			style.percent_padding[side] = length
			return true, known
		}

		padding, ok := computer_length(computer, decl, computer.parent.inner_w)
		if !ok do return false, known

		style.padding[side] = max(padding, 0)
		style.percent_padding[side] = {}
		return true, known

	case .Margin_Top, .Margin_Right, .Margin_Bottom, .Margin_Left:
		side_name := strings.trim_prefix(decl.prop, "margin-")
		side, _ := slice.linear_search(SIDES[:], side_name)
		style.percent_margin[side] = {}
		style.absolute_margins[side] = nil
		if value == "auto" {
			style.margin.px[side] = 0
			style.margin.auto[side] = true
			return true, known
		}
		if length, is_length := percent_length(computer, value); is_length {
			style.margin.px[side] = 0
			style.margin.auto[side] = false
			style.percent_margin[side] = length
			return true, known
		}

		margin, ok := computer_length(computer, decl, computer.parent.inner_w)
		if !ok do return false, known

		style.margin.px[side] = margin
		style.margin.auto[side] = false
		style.absolute_margins[side] = absolute_length(
			computer,
			decl,
			margin,
			computer.parent.outer_w,
		)
		return true, known

	case .Transform,
	     .Translate,
	     .Rotate,
	     .Scale,
	     .Transform_Origin,
	     .Perspective,
	     .Perspective_Origin,
	     .Backface_Visibility,
	     .Transform_Style:
		return transform_decl(computer, decl), known

	case .Isolation:
		switch value {
		case "isolate", "auto":
			style.isolate = value == "isolate"
		case:
			warn_unsupported(computer, decl, "use isolate or auto")
			return false, known
		}
		return true, known

	case .Visibility:
		switch value {
		case "visible", "hidden", "collapse":
		case:
			warn_unsupported(computer, decl, "use visible or hidden")
			return false, known
		}
		return true, known

	case .Border_Spacing:
		parts := strings.fields(decl.value)
		if len(parts) == 0 || len(parts) > 2 {
			warn_unsupported(computer, decl, "use one or two lengths")
			return false, known
		}
		spacing: [2]f64
		for part, i in parts {
			length, ok := lengths_px(computer.font, part)
			if !ok || length < 0 {
				warn_unsupported(computer, decl, "use one or two lengths")
				return false, known
			}
			spacing[i] = length
		}
		if len(parts) == 1 do spacing[1] = spacing[0]
		style.spacing = spacing
		return true, known

	case .Border_Collapse:
		switch value {
		case "separate":
			style.collapse = false
		case "collapse":
			style.collapse = true
		case:
			warn_unsupported(computer, decl, "border-collapse only takes collapse or separate")
			return false, known
		}
		return true, known

	case .Table_Layout:
		switch value {
		case "fixed":
			style.fixed_layout = true
		case "auto":
			style.fixed_layout = false
		case:
			warn_unsupported(computer, decl, "use fixed or auto")
			return false, known
		}
		return true, known

	case .Box_Sizing:
		switch value {
		case "content-box", "border-box":
			style.content_box = value == "content-box"
		case:
			warn_unsupported(computer, decl, "use border-box or content-box")
			return false, known
		}
		return true, known

	case .Z_Index:
		if value == "auto" {
			style.z_index = nil
			return true, known
		}

		z_index, ok := css_int(value)
		if !ok {
			warn_unsupported(computer, decl, "use a whole number, such as 1")
			return false, known
		}

		style.z_index = int(min(max(z_index, -2147483648), 2147483647))
		return true, known

	case .Background_Color:
		color, ok := computer_color(computer, decl)
		if !ok do return false, known

		style.bg_color = color
		return true, known

	case .Background_Image:
		style.bg_image = decl.value
		if value == "none" do style.bg_image = ""
		return true, known

	case .Background_Size:
		style.bg_size = value
		return true, known

	case .Background_Position:
		style.bg_position = value
		style.bg_position_x = ""
		style.bg_position_y = ""
		return true, known
	case .Background_Position_X:
		style.bg_position_x = value
		return true, known
	case .Background_Position_Y:
		style.bg_position_y = value
		return true, known

	case .Background_Repeat:
		style.bg_repeat = value
		return true, known

	case .Background_Clip, .Webkit_Background_Clip:
		for clip in split_top(value, ',') {
			switch strings.trim_space(clip) {
			case "text", "border-box", "padding-box", "content-box":
			case:
				warn_unsupported(
					computer,
					decl,
					"use border-box, padding-box, content-box or text",
				)
				return false, known
			}
		}
		style.bg_clip = value
		return true, known

	case .Text_Box_Trim:
		switch value {
		case "none":
			style.text_trim = {}
		case "trim-start":
			style.text_trim = {true, false}
		case "trim-end":
			style.text_trim = {false, true}
		case "trim-both":
			style.text_trim = {true, true}
		case:
			warn_unsupported(computer, decl, "use trim-both, trim-start, trim-end or none")
			return false, known
		}
		return true, known

	case .Text_Box_Edge:
		edges, ok := text_edges(value)
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use auto, text, or an edge each, such as cap alphabetic",
			)
			return false, known
		}

		style.text_edges = edges
		return true, known

	case .Background_Origin:
		for origin in split_top(value, ',') {
			switch strings.trim_space(origin) {
			case "border-box", "padding-box", "content-box":
			case:
				warn_unsupported(computer, decl, "use border-box, padding-box or content-box")
				return false, known
			}
		}
		style.bg_origin = value
		return true, known

	case .Filter, .Backdrop_Filter, .Webkit_Backdrop_Filter:
		filters, ok := parse_filters(decl.value, computer.font, style.inherit.typo.color)
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use up to 8 of blur(), brightness(), contrast(), drop-shadow(), grayscale(), hue-rotate(), invert(), opacity(), saturate() and sepia()",
			)
			return false, known
		}

		if decl.prop == "filter" {
			style.effects.filter = filters
		} else {
			style.effects.backdrop = filters
		}
		return true, known

	case .Vertical_Align:
		switch value {
		case "top", "bottom", "middle", "baseline":
			if style.display == "table-cell" {
				style.valign = .Baseline if value == "baseline" else valign_of(value)
				return true, known
			}
			style.vertical_align = value
			return true, known
		case "sub", "super", "text-top", "text-bottom":
			style.vertical_align = value
			return true, known
		}
		if _, ok := is_percent(value); ok {
			style.vertical_align = value
			return true, known
		}
		if _, ok := lengths_px(computer.font, value); ok {
			style.vertical_align = value
			return true, known
		}
		warn_unsupported(
			computer,
			decl,
			"use baseline, sub, super, middle, text-top, text-bottom, top, bottom, a length or a percentage; to centre items use a flex row with align-items",
		)
		return false, known

	case .Mix_Blend_Mode:
		mode, ok := parse_blend(value)
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use multiply, screen, overlay, darken, lighten, color-dodge, color-burn, hard-light, soft-light, difference, exclusion, hue, saturation, color, luminosity or plus-lighter",
			)
			return false, known
		}
		style.effects.blend = mode
		return true, known

	case .Clip_Path:
		clip, ok := parse_clip_path(decl.value, computer.font)
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use inset(), circle(), ellipse(), polygon(), path(), rect() or xywh(), such as circle(50% at 50% 50%)",
			)
			return false, known
		}
		style.effects.clip = clip
		return true, known

	case .Mask, .Webkit_Mask:
		for longhand in expand_background(decl, computer.scope) {
			switch longhand.prop {
			case "background-image":
				style.mask_image = longhand.value
			case "background-size":
				style.mask_size = longhand.value
			case "background-position":
				style.mask_position = longhand.value
			case "background-repeat":
				style.mask_repeat = longhand.value
			}
		}
		return true, known

	case .Mask_Image, .Webkit_Mask_Image:
		style.mask_image = strings.trim_space(decl.value)
		return true, known

	case .Mask_Size, .Webkit_Mask_Size:
		style.mask_size = value
		return true, known

	case .Mask_Position, .Webkit_Mask_Position:
		style.mask_position = value
		return true, known

	case .Mask_Repeat, .Webkit_Mask_Repeat:
		style.mask_repeat = value
		return true, known

	case .Box_Shadow:
		shadows, note, ok := parse_shadows(decl.value, computer.font, style.inherit.typo.color)
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"write it as x y blur spread colour, such as 0 4px 12px rgba(0, 0, 0, 0.1)",
			)
			return false, known
		}

		if note != "" {
			warn(computer.scope, decl.prop, decl.value, note, "")
		}

		style.shadows = shadows
		return true, known

	case .Opacity:
		opacity, ok := css_number(value)
		if percent, is_percent_value := is_percent(value); is_percent_value {
			opacity = percent / 100
			ok = true
		}

		if !ok {
			warn_unsupported(computer, decl, "use 0 to 1")
			return false, known
		}

		style.opacity = min(max(opacity, 0), 1)
		return true, known

	case .Overflow_X, .Overflow_Y:
		axis := 1
		if decl.prop == "overflow-x" do axis = 0

		switch value {
		case "hidden", "clip", "auto", "scroll":
			style.clip[axis] = true
			style.scroll[axis] = value != "clip"
		case "visible":
			style.clip[axis] = false
			style.scroll[axis] = false
		case:
			warn_unsupported(computer, decl, "use hidden")
		}
		return true, known

	case .Object_Fit:
		switch value {
		case "cover":
			style.fit = .Cover
		case "contain":
			style.fit = .Contain
		case "none":
			style.fit = .None
		case "scale-down":
			style.fit = .Scale_Down
		case "fill":
			style.fit = .Fill
		case:
			warn_unsupported(computer, decl, "use cover, contain or fill")
		}
		return true, known

	case .Object_Position:
		position, offset, ok := background_position(value, computer.font)
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use keywords, percentages or lengths, such as center, top or 50% 20px",
			)
			return false, known
		}

		style.object_pos = position
		style.object_offset = offset
		return true, known

	case .Line_Clamp:
		lines, ok := css_int(value)
		if value == "none" {
			style.line_clamp = 0
			return true, known
		}

		if !ok || lines < 1 {
			warn_unsupported(computer, decl, "use a number of lines")
			return false, known
		}

		style.line_clamp = lines
		return true, known

	case .Text_Overflow:
		switch value {
		case "ellipsis":
			style.ellipsis = true
		case "clip":
			style.ellipsis = false
		case:
			warn_unsupported(computer, decl, "use ellipsis")
		}
		return true, known

	case .List_Style_Type:
		kind, ok := marker_kind(value)
		if !ok {
			warn_unsupported(computer, decl, "use disc, decimal, lower-alpha, upper-roman or none")
			return false, known
		}
		style.inherit.list_style = kind
		return true, known

	case .List_Style_Position:
		switch value {
		case "outside":
		case "inside":
			warn(
				computer.scope,
				decl.prop,
				decl.value,
				"markers are drawn outside the item",
				"use outside, or put the marker in the text",
			)
		case:
			warn_unsupported(computer, decl, "use outside")
			return false, known
		}
		return true, known

	case .List_Style_Image:
		if value != "none" {
			warn(
				computer.scope,
				decl.prop,
				decl.value,
				"list-style-image is not supported",
				"use list-style: none and an svg or image in the item",
			)
			return false, known
		}
		return true, known

	case .Fill, .Stroke:
		warn(
			computer.scope,
			decl.prop,
			decl.value,
			"SVG paint belongs on the svg's own elements",
			"use fill and stroke attributes inside the svg",
		)
		return true, known

	case .Outline_Width, .Outline_Style, .Outline_Color:
		part := strings.trim_prefix(decl.prop, "outline-")
		if part == "style" && keyword(decl) == "hidden" {
			warn_unsupported(computer, decl, "an outline can't be hidden; use none")
			return false, known
		}
		border_decl(computer, decl, &style.outline, part)
		return true, known

	case .Outline_Offset:
		offset, ok := computer_length(computer, decl, nil)
		if !ok do return false, known

		style.outline_offset = offset
		return true, known
	}

	return false, false
}

is_zero :: proc(value: string) -> bool {
	for part in strings.fields(value) {
		number_text := strings.trim_right(part, "pxremvwh%")
		number, ok := css_number(number_text)
		if !ok || number != 0 do return false
	}

	return true
}

computer_color :: proc(computer: ^Computer, decl: Decl) -> (Color, bool) {
	value := keyword(decl)
	if value == "currentcolor" {
		return computer.style.inherit.typo.color, true
	}

	color, ok := parse_color(value)
	if !ok {
		warn_unsupported(computer, decl, "use a hex, rgb(), hsl(), oklch() or color-mix() colour")
		return {}, false
	}

	return color, true
}

SIDES := [4]string{"top", "right", "bottom", "left"}
CORNERS := [4]string{"top-left", "top-right", "bottom-right", "bottom-left"}

border_prop :: proc(prop: string) -> (int, string, bool) {
	rest, ok := cut_prefix(prop, "border-")
	if !ok do return 0, "", false

	for side, side_index in SIDES {
		part, has_side := cut_prefix(rest, side)
		if !has_side || len(part) == 0 || part[0] != '-' {
			continue
		}

		part = part[1:]
		if part == "width" || part == "style" || part == "color" {
			return side_index, part, true
		}
	}

	return 0, "", false
}

radius_prop :: proc(prop: string) -> (int, bool) {
	rest, ok := cut_prefix(prop, "border-")
	if !ok do return 0, false

	rest, ok = cut_suffix(rest, "-radius")
	if !ok do return 0, false

	for corner, corner_index in CORNERS {
		if rest == corner do return corner_index, true
	}

	return 0, false
}

MEDIUM_BORDER :: 3

border_decl :: proc(computer: ^Computer, decl: Decl, side: ^Border_Side, part: string) {
	value := keyword(decl)
	switch part {
	case "width":
		side.sized = true
		switch value {
		case "thin":
			side.width = 1
			return
		case "medium":
			side.width = MEDIUM_BORDER
			return
		case "thick":
			side.width = 5
			return
		}

		width, ok := lengths_px(computer.font, value)
		if !ok || width < 0 {
			warn_unsupported(computer, decl, "use px")
			return
		}

		side.width = width

	case "style":
		if !BORDER_STYLES[value] {
			warn_unsupported(computer, decl, "use solid, dashed or dotted")
			return
		}

		side.style = value
		if !side.sized {
			side.width = MEDIUM_BORDER if border_has_style(side^) else 0
		}

	case "color":
		if value == "currentcolor" {
			side.color = nil
			return
		}

		if color, ok := computer_color(computer, decl); ok {
			side.color = color
		}
	}
}

describe_element :: proc(tag, id, name, text: string) -> string {
	builder := strings.builder_make()
	strings.write_string(&builder, "<")
	strings.write_string(&builder, tag)

	if id != "" {
		strings.write_string(&builder, " id=")
		fmt.sbprintf(&builder, "%q", id)
	}

	if name != "" {
		strings.write_string(&builder, " data-name=")
		fmt.sbprintf(&builder, "%q", name)
	}

	strings.write_string(&builder, ">")
	if text != "" {
		strings.write_string(&builder, " ")
		fmt.sbprintf(&builder, "%q", preview(text, 24))
	}

	return strings.to_string(builder)
}

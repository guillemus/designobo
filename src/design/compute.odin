#+feature dynamic-literals
package design

import "core:slice"
import "core:strings"

// Inherited is the text style in effect at a point of the tree, as CSS inheritance computes it.
Inherited :: struct {
	typo:        Typography,
	line_height: Line_Height,
	transform:   Text_Transform,
	// white_space only flows down while parsing; nodes do not store it.
	white_space: string,
}

root_inherited :: proc(rt: Root_Text) -> Inherited {
	in_ := Inherited {
		typo        = DEFAULT_TYPOGRAPHY,
		white_space = "normal",
	}
	if rt.font_family != "" do in_.typo.font_family = rt.font_family
	if c, ok := rt.color.?; ok do in_.typo.color = c
	return in_
}

inherited_with :: proc(in_: Inherited, ts: Text_Style) -> Inherited {
	in_ := in_
	if v, ok := ts.color.?; ok do in_.typo.color = v
	if v, ok := ts.font_family.?; ok do in_.typo.font_family = v
	if v, ok := ts.font_size.?; ok do in_.typo.font_size = v
	if v, ok := ts.font_weight.?; ok do in_.typo.font_weight = v
	if v, ok := ts.italic.?; ok do in_.typo.italic = v
	if v, ok := ts.line_height.?; ok do in_.line_height = v
	if v, ok := ts.letter_spacing.?; ok do in_.typo.letter_spacing = v
	if v, ok := ts.text_align.?; ok do in_.typo.text_align = v
	// Decorations propagate to descendants, which cannot remove them.
	if v, ok := ts.decoration.?; ok && v.lines != {} do in_.typo.decoration = v
	if v, ok := ts.font_features.?; ok do in_.typo.font_features = v
	if v, ok := ts.text_transform.?; ok do in_.transform = v
	return in_
}

line_height_multiple :: proc(lh: Line_Height, font_size: f64) -> f64 {
	if lh.px && font_size > 0 do return round4(lh.value / font_size)
	return lh.value
}

inherited_typography :: proc(in_: Inherited) -> Typography {
	t := in_.typo
	t.line_height = line_height_multiple(in_.line_height, t.font_size)
	return t
}

// Parent_Ctx is what a node's styles resolve against: its parent's inherited text style, layout
// direction and content size.
Parent_Ctx :: struct {
	inherit:    Inherited,
	// layout is .None when there is no parent (the frame root).
	layout:     Layout,
	align:      Align,
	inner_w:    Maybe(f64),
	inner_h:    Maybe(f64),
	// border is the parent's stroke widths, which absolute offsets start inside of in CSS.
	border:     Sides,
	viewport:   Dimensions,
	// theme is what var() resolves against: the frame's theme variables.
	theme:      map[string]string,
	// flow marks a block container (not flex), where inline content runs together into text.
	flow:       bool,
	// grid is what the children of a grid know of their cells' widths.
	grid:       Maybe(Grid_Cells),
	// inline marks an inline-level box in a block container: CSS sizes it to its content and
	// places it by the parent's text-align instead of stretching it.
	inline:     bool,
	// positioned marks a parent that is the containing block of its absolute children.
	// Otherwise anchor is the nearest positioned ancestor in the HTML being written, if any.
	positioned: bool,
	anchor:     ^Anchor,
}

// Anchor collects the absolute descendants whose containing block is a positioned box further up
// than their parent: they become its children, as they are placed against it.
Anchor :: struct {
	ctx:   Parent_Ctx,
	nodes: [dynamic]Node,
}

// box_ctx is what the children of f resolve against, given f's own parent context.
box_ctx :: proc(f: ^Box, parent: Parent_Ctx) -> Parent_Ctx {
	ctx := Parent_Ctx {
		inherit  = inherited_with(parent.inherit, f.text_style),
		layout   = f.layout,
		align    = f.align,
		viewport = parent.viewport,
		theme    = parent.theme,
	}
	if w, ok := known_width(f.base, parent).?; ok {
		ctx.inner_w = max(w - f.padding[1] - f.padding[3], 0)
	}
	if f.h.mode == .Fixed {
		ctx.inner_h = max(f.h.px - f.padding[0] - f.padding[2], 0)
	}
	if h, ok := parent.inner_h.?; ok && f.h.mode == .Percent && !f.absolute {
		ctx.inner_h = max(h * f.h.percent / 100 - f.padding[0] - f.padding[2], 0)
	}
	ctx.border = inside_stroke(f.paint)
	if f.layout == .Grid do ctx.grid = cells_of(f, ctx.inner_w)
	return ctx
}

get2 :: proc(o: Maybe($T), fallback: T) -> T {
	if v, ok := o.?; ok do return v
	return fallback
}

// known_width is a node's width when it follows from fixed sizes without layout: a column
// stretches its hug and fill children across, like CSS block layout.
known_width :: proc(b: Base, ctx: Parent_Ctx) -> Maybe(f64) {
	w: f64
	switch {
	case b.w.mode == .Fixed:
		w = b.w.px
	case ctx.layout == .Grid && !b.absolute:
		cells, ok := ctx.grid.?
		if !ok do return nil
		cell := cells_width(cells, b.grid_column)
		switch {
		case b.w.mode == .Fill:
			w = cell
		case b.w.mode == .Percent:
			w = cell * b.w.percent / 100
		case get2(b.justify_self, cells.justify) == .Stretch && !b.margin.auto[1] && !b.margin.auto[3]:
			w = max(cell - b.margin.px[1] - b.margin.px[3], 0)
		case:
			return nil
		}
	case b.w.mode == .Percent:
		inner, ok := ctx.inner_w.?
		if !ok || b.absolute || ctx.layout == .Grid do return nil
		w = inner * b.w.percent / 100
	case b.absolute || ctx.layout != .Column:
		return nil
	case b.w.mode == .Fill:
		inner, ok := ctx.inner_w.?
		if !ok do return nil
		w = inner
	case get2(b.align_self, ctx.align) == .Stretch && !b.margin.auto[1] && !b.margin.auto[3]:
		inner, ok := ctx.inner_w.?
		if !ok do return nil
		w = max(inner - b.margin.px[1] - b.margin.px[3], 0)
	case:
		return nil
	}
	if v, ok := b.max_w.?; ok do w = min(w, v)
	if v, ok := b.min_w.?; ok do w = max(w, v)
	return w
}

Size_Spec :: struct {
	size:        Size,
	// px is a percentage in px against a parent whose size is known, for nodes that need a
	// fixed size.
	px:          Maybe(f64),
	// fit_content sizes to the content even where the parent would stretch it.
	fit_content: bool,
}

Border_Side :: struct {
	width: f64,
	style: string,
	color: Maybe(Color),
}

// Style is one element's declarations resolved to px and enums, before they become a node.
Style :: struct {
	set:            map[string]bool,
	display:        string,
	direction:      Layout,
	wrap:           bool,
	row_gap:        Maybe(f64),
	column_gap:     Maybe(f64),
	align:          Maybe(Align),
	justify:        Maybe(Justify),
	align_self:     Maybe(Align),
	grow:           Maybe(f64),
	basis:          Maybe(Size),
	width:          Maybe(Size_Spec),
	height:         Maybe(Size_Spec),
	min_w:          Maybe(f64),
	max_w:          Maybe(f64),
	min_h:          Maybe(f64),
	max_h:          Maybe(f64),
	aspect:         Maybe(f64),
	position:       string,
	left:           Maybe(f64),
	top:            Maybe(f64),
	right:          Maybe(f64),
	bottom:         Maybe(f64),
	padding:        Sides,
	margin:         Margin,
	z_index:        Maybe(int),
	isolate:        bool,
	transform:      [dynamic]Transform_Fn,
	translate:      Maybe(Transform_Fn),
	scale:          Maybe(Transform_Fn),
	rotate:         Maybe(Transform_Fn),
	origin:         Maybe(Origin),
	columns:        [dynamic]Track,
	rows:           [dynamic]Track,
	auto_rows:      Track,
	justify_items:  Maybe(Align),
	justify_self:   Maybe(Align),
	align_content:  Maybe(Justify),
	grid_column:    Grid_Place,
	grid_row:       Grid_Place,
	bg_color:       Maybe(Color),
	bg_image:       string,
	bg_size:        string,
	bg_position:    string,
	border:         [4]Border_Side,
	outline:        Border_Side,
	outline_offset: f64,
	radius:         [4]string,
	shadows:        [dynamic]Shadow,
	// visible is overflow: visible written, which a frame's root needs to stop clipping.
	visible:        bool,
	opacity:        Maybe(f64),
	clip:           bool,
	text:           Text_Style,
	white_space:    Maybe(string),
	inherit:        Inherited,
	line_clamp:     int,
	ellipsis:       bool,
	nowrap:         bool,
	fit:            Maybe(Fit),
	object_pos:     Maybe(Position),
	list_markers:   bool,
	// vars are the longhands written with var(), unresolved.
	vars:           map[string]string,
}

// ua_decls are the browser defaults the format keeps: heading sizes, bold, italic, underline.
// Margins and paddings of the user agent stylesheet are not applied, like a CSS reset.
ua_decls :: proc(tag: string) -> []Decl {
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
	case "b", "strong", "th":
		return decls({"font-weight", "bolder"})
	case "i", "em", "cite", "var", "dfn":
		return decls({"font-style", "italic"})
	case "u", "ins":
		return decls({"text-decoration-line", "underline"})
	case "s", "del", "strike":
		return decls({"text-decoration-line", "line-through"})
	case "small":
		return decls({"font-size", "smaller"})
	case "code", "kbd", "samp", "tt":
		return decls({"font-family", "monospace"})
	case "pre":
		return decls({"font-family", "monospace"}, {"white-space", "pre"})
	case "ul", "ol":
		return decls({"list-style-type", "disc"})
	}
	return nil
}

// IGNORED_PROPS have no effect on a static design, so they are dropped without a warning.
IGNORED_PROPS := map[string]bool {
	"cursor"                      = true,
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
	"box-sizing"                  = true,
	"flex-shrink"                 = true,
	"font-display"                = true,
	"color-scheme"                = true,
	"text-size-adjust"            = true,
	"-webkit-text-size-adjust"    = true,
}

UNSUPPORTED_PROPS := map[string][2]string {
	"transform-style" = {"3D transforms are not supported", ""},
	"transform-box"   = {"transform-box is not supported", "transform-origin is relative to the border box"},
	"float"           = {"floats are not supported", "use display: flex"},
	"filter"          = {"filters are not supported", ""},
	"backdrop-filter" = {"backdrop filters are not supported", ""},
	"mix-blend-mode"  = {"blend modes are not supported", ""},
	"clip-path"       = {"clip paths are not supported", "use border-radius with overflow: hidden, or an svg"},
	"mask"            = {"masks are not supported", "use an svg"},
	"text-shadow"     = {"text shadows are not supported", ""},
	"word-break"      = {"word breaking options are not supported; long words overflow", ""},
	"overflow-wrap"   = {"word breaking options are not supported; long words overflow", ""},
	"word-wrap"       = {"word breaking options are not supported; long words overflow", ""},
	"vertical-align"  = {"vertical-align is not supported", "use a flex row with align-items"},
	"columns"         = {"multi-column layout is not supported", "use a flex row of columns"},
	"order"           = {"order is not supported", "reorder nodes with move_nodes"},
	"text-indent"     = {"text-indent is not supported", "use padding"},
	"visibility"      = {"visibility is not supported", "delete the node or set opacity: 0"},
}

unsupported_for :: proc(prop: string) -> ([2]string, bool) {
	if v, ok := UNSUPPORTED_PROPS[prop]; ok do return v, true
	for prefix in ([]string{"grid", "mask", "text-underline"}) {
		if !has_prefix(prop, prefix) do continue
		if prefix == "grid" {
			if GRID_PROPS[prop] do return {}, false
			if prop == "grid-template-areas" {
				return {"named grid areas are not supported", "use grid-template-columns and grid-template-rows, and place items with grid-column and grid-row"}, true
			}
			return {concat(prop, " is not supported"), "use grid-template-columns and grid-template-rows"}, true
		}
		if v, ok := UNSUPPORTED_PROPS[prefix]; ok do return v, true
		return {concat(prop, " is not supported"), ""}, true
	}
	return {}, false
}

DISCARD_WARNINGS: Warnings

// discard_scope reports warnings nobody reads, for working out values a second time.
discard_scope :: proc() -> Scope {return Scope{ws = &DISCARD_WARNINGS}}

is_discard :: proc(sc: Scope) -> bool {return sc.ws == &DISCARD_WARNINGS}

// resolve_vars replaces var() with the theme's value, else its fallback, and works out calc(),
// min(), max() and clamp(). A declaration with var() is expanded first, so each longhand keeps
// its own reference: they are the node's vars, resolved again when the theme changes. Longhands
// in viewport units are vars too, resolved again when the frame is resized.
resolve_vars :: proc(decls: []Decl, theme: map[string]string, vp: Dimensions, sc: Scope) -> (out: [dynamic]Decl, bound: [dynamic]Decl) {
	for d, i in decls {
		if !contains(d.value, "var(") {
			if !replaced_by_vars(d, decls[i + 1:]) do warn_theme_color(d, theme, sc)
			append(&out, ..math_decls(d, vp)[:])
			if has_viewport_unit(d.value) {
				for l in expand_one(d, discard_scope()) {
					if has_viewport_unit(l.value) do append(&bound, l)
				}
			}
			continue
		}

		raw := expand_one(d, discard_scope())
		value, missing, ok := substitute_vars(d.value, theme)
		if !ok {
			for l in raw do if contains(l.value, "var(") do append(&bound, l)
			switch {
			case missing == "":
				warn(sc, d.prop, d.value, "invalid var()", "write var(--name) or var(--name, fallback)")
			case len(theme) == 0:
				warn(sc, d.prop, d.value, concat("the frame has no theme, so ", missing, " has no value"), concat("apply a theme to the frame with apply_theme, or give a fallback: var(", missing, ", value)"))
			case:
				warn(sc, d.prop, d.value, concat(missing, " is not a variable of the frame's theme"), "use the theme's variables (get_theme), such as var(--primary)")
			}
			continue
		}

		resolved := expand_one(math_decl(Decl{d.prop, value}, vp), sc)
		if !same_props(raw[:], resolved[:]) {
			warn(sc, d.prop, d.value, concat("var() in this shorthand stands for several values, so it was resolved once to ", value, " and stays as it is when the theme changes"), concat("write var() in a longhand, such as ", d.prop, "-color"))
			append(&out, ..resolved[:])
			continue
		}
		for l, j in raw {
			if contains(l.value, "var(") do append(&bound, l)
			append(&out, resolved[j])
		}
	}
	return
}

// warn_theme_color points a literal colour that is one of the theme's to its variable, so it
// follows the theme.
warn_theme_color :: proc(d: Decl, theme: map[string]string, sc: Scope) {
	if len(theme) == 0 || is_discard(sc) || !COLOR_PROPS[d.prop] do return
	for part in split_top(d.value, ' ') {
		c, ok := parse_color(part)
		if !ok || equal_fold(part, "transparent") do continue
		names: [dynamic]string
		for name in sorted_keys(theme) {
			value, _, vok := substitute_vars(theme[name], theme)
			if themed, is_color := parse_color(value); vok && is_color && themed == c {
				append(&names, concat("var(", name, ")"))
			}
		}
		if len(names) > 0 {
			warn(sc, d.prop, d.value, concat(part, " is a colour of the frame's theme"), concat("write ", join(names[:min(len(names), 3)], " or "), " so it follows the theme"))
		}
		return
	}
}

// replaced_by_vars reports a literal whose colours later declarations set with var(): a node's
// stored declarations write the colour a var() resolved to before the var() itself.
replaced_by_vars :: proc(d: Decl, later: []Decl) -> bool {
	if !COLOR_PROPS[d.prop] do return false
	bound := make(map[string]bool)
	for l in later {
		if contains(l.value, "var(") {
			for longhand in expand_one(l, discard_scope()) do bound[longhand.prop] = true
		}
	}
	colors := 0
	for longhand in expand_one(d, discard_scope()) {
		if !has_suffix(longhand.prop, "color") do continue
		colors += 1
		if !bound[longhand.prop] do return false
	}
	return colors > 0
}

COLOR_PROPS := map[string]bool {
	"color"                 = true,
	"background"            = true,
	"background-color"      = true,
	"border"                = true,
	"border-color"          = true,
	"border-top"            = true,
	"border-right"          = true,
	"border-bottom"         = true,
	"border-left"           = true,
	"border-top-color"      = true,
	"border-right-color"    = true,
	"border-bottom-color"   = true,
	"border-left-color"     = true,
	"outline"               = true,
	"outline-color"         = true,
	"text-decoration-color" = true,
}

same_props :: proc(a, b: []Decl) -> bool {
	if len(a) != len(b) do return false
	for x, i in a do if x.prop != b[i].prop do return false
	return true
}

MAX_VAR_NESTING :: 16
// MAX_FONT_SIZE times MAX_LINE_HEIGHT_MULTIPLE stays within MAX_LENGTH.
MAX_FONT_SIZE :: 2000
MAX_LINE_HEIGHT_MULTIPLE :: 500
MIN_ASPECT_RATIO :: 1e-3

// substitute_vars replaces every var() with the theme's value or its fallback. missing is the
// first variable with neither.
substitute_vars :: proc(value: string, theme: map[string]string) -> (out: string, missing: string, ok: bool) {
	return substitute_vars_at(value, theme, 0)
}

substitute_vars_at :: proc(value: string, theme: map[string]string, nesting: int) -> (string, string, bool) {
	if nesting > MAX_VAR_NESTING do return "", "", false
	value := value
	out := strings.builder_make()
	for {
		start := index(value, "var(")
		if start < 0 {
			strings.write_string(&out, value)
			return strings.to_string(out), "", true
		}
		depth, end := 0, -1
		for i := start + 3; i < len(value); i += 1 {
			if value[i] == '(' do depth += 1
			if value[i] == ')' {
				depth -= 1
				if depth == 0 {
					end = i
					break
				}
			}
		}
		if end < 0 do return "", "", false

		name, fallback, has_fallback := cut(value[start + 4:end], ",")
		name, fallback = trim_space(name), trim_space(fallback)
		if !has_prefix(name, "--") do return "", "", false
		sub, found := theme[name]
		if !found {
			if !has_fallback || fallback == "" do return "", name, false
			sub = fallback
		}
		resolved, missing, ok := substitute_vars_at(sub, theme, nesting + 1)
		if !ok do return "", missing, false
		strings.write_string(&out, value[:start])
		strings.write_string(&out, resolved)
		value = value[end + 1:]
	}
}

// compute_style resolves an element's declarations, after the user agent defaults of its tag.
compute_style :: proc(tag: string, decls: []Decl, ctx: Parent_Ctx, sc: Scope) -> ^Style {
	resolved, bound := resolve_vars(decls, ctx.theme, ctx.viewport, sc)
	with_ua: [dynamic]Decl
	append(&with_ua, ..ua_decls(tag))
	append(&with_ua, ..resolved[:])
	expanded := expand(with_ua[:], sc)
	all: [dynamic]Decl
	for d in expanded {
		if too_big(d.value) {
			warn(sc, d.prop, d.value, "number out of range, ignored", "lengths go up to 1,000,000px")
			continue
		}
		append(&all, d)
	}
	st := new(Style)
	st.set = make(map[string]bool)
	st.display = default_display(tag)
	for d in bound {
		if st.vars == nil do st.vars = make(map[string]string)
		st.vars[d.prop] = d.value
	}
	c := Computer {
		st  = st,
		ctx = ctx,
		sc  = sc,
	}

	font_size := ctx.inherit.typo.font_size
	for d in all {
		if d.prop != "font-size" do continue
		if size, ok := computer_font_size(&c, d, font_size); ok {
			font_size = size
			st.text.font_size = size
		}
	}
	c.font = Lengths {
		font_size = font_size,
		viewport  = ctx.viewport,
	}

	for d in all {
		if d.prop == "font-size" {
			st.set[d.prop] = true
			continue
		}
		if text_decl(&c, d) do st.set[d.prop] = true
	}
	if d, ok := st.text.decoration.?; ok && d.lines == {} do st.text.decoration = Decoration{}
	st.inherit = inherited_with(ctx.inherit, st.text)
	if ws, ok := st.white_space.?; ok do st.inherit.white_space = ws

	for d in all {
		if computer_is_text(&c, d.prop) do continue
		if box_decl(&c, d) do st.set[d.prop] = true
	}
	return st
}

Computer :: struct {
	st:   ^Style,
	ctx:  Parent_Ctx,
	sc:   Scope,
	font: Lengths,
}

bad :: proc(c: ^Computer, d: Decl, suggestion: string) {
	if next_math(d.value) >= 0 {
		warn(c.sc, d.prop, d.value, "calc(), min(), max() and clamp() take px, rem, vw, vh and numbers; percentages only as a width's min(1200px, 100%)", "use a px value or flex: 1")
		return
	}
	warn(c.sc, d.prop, d.value, "unsupported value, ignored", suggestion)
}

keyword :: proc(d: Decl) -> string {return lower(trim_space(d.value))}

is_global :: proc(v: string) -> bool {
	return v == "inherit" || v == "initial" || v == "unset" || v == "revert" || v == "revert-layer"
}

_ :: slice

computer_font_size :: proc(c: ^Computer, d: Decl, parent: f64) -> (f64, bool) {
	v := keyword(d)
	switch v {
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
		return round2(parent * 1.2), true
	case "smaller":
		return round2(parent / 1.2), true
	}
	if is_global(v) do return 0, false
	size, ok := lengths_px(Lengths{font_size = parent, viewport = c.ctx.viewport, percent = parent}, v)
	if !ok || size <= 0 {
		bad(c, d, "use px, such as 16px")
		return 0, false
	}
	if size > MAX_FONT_SIZE {
		warn(c.sc, d.prop, d.value, concat("font sizes go up to ", px(MAX_FONT_SIZE), ", ignored"), "")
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
	"text-align"                = true,
	"text-decoration-line"      = true,
	"text-decoration-style"     = true,
	"text-decoration-color"     = true,
	"text-decoration-thickness" = true,
	"text-transform"            = true,
	"white-space"               = true,
	"font-variant-numeric"      = true,
	"font-feature-settings"     = true,
}

// computer_decoration sets one longhand of the box's own decoration; the others keep what the
// box set.
computer_decoration :: proc(c: ^Computer, d: Decl, v: string) {
	deco, _ := c.st.text.decoration.?
	switch d.prop {
	case "text-decoration-line":
		deco.lines = {}
		for part in fields(v) {
			found := false
			for line in Decoration_Line {
				if DECORATION_LINE_NAMES[line] == part {
					deco.lines += {line}
					found = true
				}
			}
			if !found && part != "none" {
				bad(c, d, "use underline, line-through, overline or none")
				return
			}
		}
	case "text-decoration-style":
		found := false
		for style in Decoration_Style {
			if DECORATION_STYLE_NAMES[style] == v {
				deco.style = style
				found = true
			}
		}
		if !found {
			bad(c, d, "use solid, double, dotted, dashed or wavy")
			return
		}
	case "text-decoration-color":
		deco.color = nil
		if v != "currentcolor" {
			color, ok := parse_color(v)
			if !ok {
				bad(c, d, "use a hex, rgb(), hsl() or oklch() colour")
				return
			}
			deco.color = color
		}
	case "text-decoration-thickness":
		deco.thickness = 0
		if v != "auto" && v != "from-font" {
			th, ok := computer_length(c, d, c.font.font_size)
			if !ok do return
			deco.thickness = max(th, 0)
		}
	}
	c.st.text.decoration = deco
}

computer_is_text :: proc(c: ^Computer, prop: string) -> bool {return TEXT_PROPS[prop]}

// text_decl applies an inherited text property; it reports whether prop is one.
text_decl :: proc(c: ^Computer, d: Decl) -> bool {
	if !TEXT_PROPS[d.prop] do return false
	v := keyword(d)
	if is_global(v) do return true

	parent := c.ctx.inherit
	text := &c.st.text
	switch d.prop {
	case "color":
		if v == "currentcolor" do return true
		color, ok := parse_color(v)
		if !ok {
			bad(c, d, "use a hex, rgb(), hsl() or oklch() colour")
			return true
		}
		text.color = color
	case "font-family":
		if family, ok := pick_family(d.value, c.sc); ok do text.font_family = family
	case "font-weight":
		weight, ok := font_weight(v, parent.typo.font_weight)
		if !ok {
			bad(c, d, "use 100 to 900")
			return true
		}
		text.font_weight = weight
	case "font-style":
		switch {
		case v == "italic" || has_prefix(v, "oblique"):
			text.italic = true
		case v == "normal":
			text.italic = false
		case:
			bad(c, d, "use italic or normal")
		}
	case "line-height":
		lh, ok := computer_line_height(c, v)
		if !ok {
			bad(c, d, "use px, such as 24px, or a multiple such as 1.5")
			return true
		}
		text.line_height = lh
	case "letter-spacing":
		if v == "normal" {
			text.letter_spacing = 0.0
			return true
		}
		spacing, ok := lengths_px(c.font, v)
		if !ok {
			bad(c, d, "use px or em, such as -0.02em")
			return true
		}
		text.letter_spacing = spacing
	case "text-align":
		switch v {
		case "left", "start":
			text.text_align = .Left
		case "center":
			text.text_align = .Center
		case "right", "end":
			text.text_align = .Right
		case "justify":
			text.text_align = .Left
			warn(c.sc, d.prop, d.value, "justified text is not supported; it is left aligned", "")
		case:
			bad(c, d, "use left, center or right")
		}
	case "text-decoration-line", "text-decoration-style", "text-decoration-color", "text-decoration-thickness":
		computer_decoration(c, d, v)
	case "text-transform":
		switch v {
		case "none":
			text.text_transform = .None
		case "uppercase":
			text.text_transform = .Uppercase
		case "lowercase":
			text.text_transform = .Lowercase
		case "capitalize":
			text.text_transform = .Capitalize
		case:
			bad(c, d, "use uppercase, lowercase, capitalize or none")
		}
	case "font-variant-numeric", "font-feature-settings":
		features := parent.typo.font_features
		if own, ok := text.font_features.?; ok do features = own
		ok: bool
		if d.prop == "font-variant-numeric" {
			features, ok = features_with_numeric(features, v)
		} else {
			features, ok = features_with_settings(features, trim_space(d.value))
		}
		if !ok {
			bad(c, d, "use tabular-nums, slashed-zero or OpenType features such as \"tnum\", \"cv11\" 2")
			return true
		}
		text.font_features = features
	case "white-space":
		switch v {
		case "normal", "pre", "pre-wrap", "pre-line", "break-spaces":
			c.st.white_space = v
		case "nowrap":
			c.st.white_space = "normal"
			c.st.nowrap = true
		case:
			bad(c, d, "use normal or pre-wrap")
		}
	}
	return true
}

font_weight :: proc(v: string, parent: int) -> (int, bool) {
	switch v {
	case "normal":
		return 400, true
	case "bold":
		return 700, true
	case "bolder":
		switch {
		case parent < 350:
			return 400, true
		case parent < 550:
			return 700, true
		}
		return 900, true
	case "lighter":
		switch {
		case parent < 550:
			return 100, true
		case parent < 750:
			return 400, true
		}
		return 700, true
	}
	weight, ok := atoi(v)
	if !ok || weight < 1 || weight > 1000 do return 0, false
	return weight, true
}

computer_line_height :: proc(c: ^Computer, v: string) -> (Line_Height, bool) {
	if v == "normal" do return {}, true
	if number, ok := parse_number(v); ok {
		return Line_Height{value = round4(number)}, number > 0 && number <= MAX_LINE_HEIGHT_MULTIPLE
	}
	l := c.font
	l.percent = c.font.font_size
	value, ok := lengths_px(l, v)
	if !ok || value <= 0 do return {}, false
	return Line_Height{value, true}, true
}

default_display :: proc(tag: string) -> string {
	switch tag {
	case "span", "a", "b", "strong", "i", "em", "u", "s", "del", "ins", "strike", "code", "small", "mark", "label", "abbr", "cite", "q", "sub", "sup", "time", "kbd", "samp", "var", "dfn", "tt", "font", "br", "data", "bdi", "bdo":
		return "inline"
	case "img", "svg", "button", "input", "textarea", "select":
		return "inline-block"
	}
	return "block"
}

computer_size :: proc(c: ^Computer, d: Decl, base: Maybe(f64)) -> (Maybe(Size_Spec), bool) {
	v := keyword(d)
	switch v {
	case "auto", "none", "initial", "unset":
		return nil, true
	case "100%", "stretch", "-webkit-fill-available", "-moz-available":
		return Size_Spec{size = SIZE_FILL}, true
	case "fit-content", "max-content", "-webkit-fit-content", "-moz-fit-content":
		return Size_Spec{size = SIZE_HUG, fit_content = true}, true
	case "min-content":
		warn(c.sc, d.prop, d.value, "min-content is not supported; fit-content was used", "")
		return Size_Spec{size = SIZE_HUG, fit_content = true}, true
	}
	if pct, is_pct := is_percent(v); is_pct {
		if pct < 0 {
			bad(c, d, "use px, a percentage or fit-content")
			return nil, false
		}
		if pct == 0 do return Size_Spec{size = fixed(0)}, true
		spec := Size_Spec {
			size = Size{mode = .Percent, percent = round4(pct)},
		}
		if b, known := base.?; known do spec.px = round2(b * pct / 100)
		return spec, true
	}
	l := c.font
	l.percent = base
	value, ok := lengths_px(l, v)
	if !ok || value < 0 {
		bad(c, d, "use px, 100% or fit-content")
		return nil, false
	}
	return Size_Spec{size = fixed(value)}, true
}

computer_length :: proc(c: ^Computer, d: Decl, base: Maybe(f64)) -> (f64, bool) {
	l := c.font
	l.percent = base
	value, ok := lengths_px(l, keyword(d))
	if !ok {
		bad(c, d, "use px")
		return 0, false
	}
	return value, true
}

opt_length :: proc(c: ^Computer, d: Decl, base: Maybe(f64)) -> Maybe(f64) {
	v := keyword(d)
	if v == "auto" || v == "none" || is_global(v) do return nil
	value, ok := computer_length(c, d, base)
	if !ok do return nil
	return value
}

align_value :: proc(v: string) -> (Align, bool) {
	switch v {
	case "flex-start", "start", "self-start", "left", "normal":
		return .Start, true
	case "center":
		return .Center, true
	case "flex-end", "end", "self-end", "right":
		return .End, true
	case "stretch":
		return .Stretch, true
	case "baseline", "first baseline":
		return .Baseline, true
	}
	return {}, false
}

justify_value :: proc(v: string) -> (Justify, bool) {
	switch v {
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

// box_decl applies a non-inherited property; it reports whether prop is supported.
box_decl :: proc(c: ^Computer, d: Decl) -> bool {
	st := c.st
	v := keyword(d)
	if IGNORED_PROPS[d.prop] do return false
	if unsupported, ok := unsupported_for(d.prop); ok {
		if v == "none" || v == "auto" || v == "normal" || v == "0" do return false
		warn(c.sc, d.prop, d.value, unsupported[0], unsupported[1])
		return false
	}
	if used, known := box_prop(c, st, d, v); known do return used
	if side, part, ok := border_prop(d.prop); ok {
		border_decl(c, d, &st.border[side], part)
		return true
	}
	if corner, ok := radius_prop(d.prop); ok {
		st.radius[corner] = v
		return true
	}
	warn(c.sc, d.prop, d.value, "property is not supported", "")
	return false
}

// BOX_PROPS are the non-inherited properties box_prop applies besides the border and radius
// longhands, so tests can list what the engine supports.
BOX_PROPS :: []string {
	"display", "flex-direction", "flex-wrap", "row-gap", "column-gap", "align-items", "align-self",
	"justify-content", "grid-template-columns", "grid-template-rows", "grid-auto-rows",
	"grid-auto-columns", "grid-auto-flow", "grid-column-start", "grid-column-end", "grid-row-start",
	"grid-row-end", "justify-items", "justify-self", "align-content", "flex-grow", "flex-basis",
	"width", "height", "min-width", "max-width", "min-height", "max-height", "aspect-ratio",
	"position", "left", "right", "top", "bottom", "padding-top", "padding-right", "padding-bottom",
	"padding-left", "margin-top", "margin-right", "margin-bottom", "margin-left", "transform",
	"translate", "rotate", "scale", "transform-origin", "isolation", "z-index", "background-color",
	"background-image", "background-size", "background-position", "background-repeat",
	"background-clip", "-webkit-background-clip", "box-shadow", "opacity", "overflow-x",
	"overflow-y", "object-fit", "object-position", "line-clamp", "text-overflow", "list-style-type",
	"fill", "stroke", "outline-width", "outline-style", "outline-color", "outline-offset",
}

// box_prop applies one non-inherited property: used reports whether the value was used, known
// whether prop is one of BOX_PROPS.
box_prop :: proc(c: ^Computer, st: ^Style, d: Decl, v: string) -> (used: bool, known: bool) {
	known = true
	switch d.prop {
	case "display":
		switch v {
		case "flex", "inline-flex", "block", "inline", "inline-block", "none", "flow-root", "list-item", "-webkit-box", "contents", "grid", "inline-grid":
			st.display = v
		case "table", "table-row", "table-cell", "table-row-group", "table-header-group", "inline-table":
			st.display = "block"
		case:
			bad(c, d, "use flex or block")
		}
		return true, known
	case "flex-direction":
		switch v {
		case "row":
			st.direction = .Row
		case "column":
			st.direction = .Column
		case "row-reverse", "column-reverse":
			st.direction = v == "column-reverse" ? .Column : .Row
			warn(c.sc, d.prop, d.value, "reversed directions are not supported", "write the children in the order to show them")
		case:
			bad(c, d, "use row or column")
		}
		return true, known
	case "flex-wrap":
		switch v {
		case "wrap":
			st.wrap = true
		case "nowrap":
			st.wrap = false
		case "wrap-reverse":
			st.wrap = true
			warn(c.sc, d.prop, d.value, "wrap-reverse is not supported; wrap was used", "")
		case:
			bad(c, d, "use wrap or nowrap")
		}
		return true, known
	case "row-gap", "column-gap":
		if v == "normal" do return true, known
		gap, ok := computer_length(c, d, nil)
		if !ok do return false, known
		if d.prop == "row-gap" do st.row_gap = gap
		else do st.column_gap = gap
		return true, known
	case "align-items", "align-self":
		if d.prop == "align-self" && v == "auto" {
			st.align_self = nil
			return true, known
		}
		align, ok := align_value(v)
		if v == "last baseline" {
			align, ok = .Baseline, true
			warn(c.sc, d.prop, d.value, "last baseline alignment is not supported; the first baseline was used", "")
		}
		if !ok {
			bad(c, d, "use flex-start, center, flex-end, stretch or baseline")
			return false, known
		}
		if d.prop == "align-items" do st.align = align
		else do st.align_self = align
		return true, known
	case "justify-content":
		value, ok := justify_value(v)
		if !ok {
			bad(c, d, "use flex-start, center, flex-end or space-between")
			return false, known
		}
		st.justify = value
		return true, known
	case "grid-template-columns", "grid-template-rows":
		tracks, ok := track_list(c, d, d.prop == "grid-template-columns")
		if !ok do return false, known
		if d.prop == "grid-template-columns" do st.columns = tracks
		else do st.rows = tracks
		return true, known
	case "grid-auto-rows":
		tracks, ok := track_list(c, d, false)
		if !ok || len(tracks) == 0 do return false, known
		if len(tracks) > 1 do warn(c.sc, d.prop, d.value, "grid-auto-rows takes one size here; the first was used", "")
		st.auto_rows = tracks[0]
		return true, known
	case "grid-auto-columns":
		if v != "auto" {
			warn(c.sc, d.prop, d.value, "grid-auto-columns is not supported; extra columns are auto", "list every column in grid-template-columns")
			return false, known
		}
		return true, known
	case "grid-auto-flow":
		if v != "row" {
			warn(c.sc, d.prop, d.value, "only grid-auto-flow: row is supported", "place items with grid-column and grid-row")
			return false, known
		}
		return true, known
	case "grid-column-start", "grid-column-end":
		return grid_line(c, d, &st.grid_column), known
	case "grid-row-start", "grid-row-end":
		return grid_line(c, d, &st.grid_row), known
	case "justify-items", "justify-self":
		if v == "auto" || v == "normal" || v == "legacy" {
			if d.prop == "justify-items" do st.justify_items = nil
			else do st.justify_self = nil
			return true, known
		}
		align, ok := align_value(v)
		if !ok || align == .Baseline {
			bad(c, d, "use start, center, end or stretch")
			return false, known
		}
		if d.prop == "justify-items" do st.justify_items = align
		else do st.justify_self = align
		return true, known
	case "align-content":
		if v == "normal" || v == "stretch" {
			st.align_content = nil
			return true, known
		}
		value, ok := justify_value(v)
		if !ok {
			bad(c, d, "use start, center, end or space-between")
			return false, known
		}
		st.align_content = value
		return true, known
	case "flex-grow":
		grow, ok := parse_number(v)
		if !ok || grow < 0 {
			bad(c, d, "use 1 to fill the free space")
			return false, known
		}
		st.grow = grow
		return true, known
	case "flex-basis":
		switch v {
		case "auto", "content", "0", "0%", "0px":
			st.basis = nil
			return true, known
		}
		basis, ok := lengths_px(c.font, v)
		if !ok {
			bad(c, d, "use px")
			return false, known
		}
		st.basis = fixed(basis)
		return true, known
	case "width", "height", "min-width", "max-width", "min-height", "max-height":
		base := c.ctx.inner_w
		if has_suffix(d.prop, "height") do base = c.ctx.inner_h
		if has_prefix(d.prop, "min-") || has_prefix(d.prop, "max-") {
			if v == "100%" && has_prefix(d.prop, "max-") do return true, known
			value := opt_length(c, d, base)
			switch d.prop {
			case "min-width":
				st.min_w = value
			case "max-width":
				st.max_w = value
			case "min-height":
				st.min_h = value
			case:
				st.max_h = value
			}
			return true, known
		}
		spec, ok := computer_size(c, d, base)
		if !ok do return false, known
		if d.prop == "width" do st.width = spec
		else do st.height = spec
		return true, known
	case "aspect-ratio":
		w, h, has_slash := cut(v, "/")
		ratio, ok := parse_number(w)
		if has_slash {
			denominator, ok_h := parse_number(h)
			ok = ok && ok_h && denominator > 0
			ratio /= denominator
		}
		if !ok || ratio <= 0 {
			bad(c, d, "use a ratio such as 16 / 9")
			return false, known
		}
		if ratio < MIN_ASPECT_RATIO || ratio > 1 / MIN_ASPECT_RATIO {
			warn(c.sc, d.prop, d.value, "aspect ratios go from 1 / 1000 to 1000 / 1, ignored", "")
			return false, known
		}
		st.aspect = ratio
		return true, known
	case "position":
		switch v {
		case "static", "relative", "absolute":
			st.position = v
		case "fixed":
			st.position = "absolute"
			warn(c.sc, d.prop, d.value, "fixed positioning is treated as absolute", "")
		case "sticky":
			st.position = "static"
			warn(c.sc, d.prop, d.value, "sticky positioning is not supported", "")
		case:
			bad(c, d, "use absolute")
		}
		return true, known
	case "left", "right":
		value := opt_length(c, d, c.ctx.inner_w)
		if d.prop == "left" do st.left = value
		else do st.right = value
		return true, known
	case "top", "bottom":
		value := opt_length(c, d, c.ctx.inner_h)
		if d.prop == "top" do st.top = value
		else do st.bottom = value
		return true, known
	case "padding-top", "padding-right", "padding-bottom", "padding-left":
		value, ok := computer_length(c, d, c.ctx.inner_w)
		if !ok do return false, known
		for side, i in SIDES do if d.prop == concat("padding-", side) do st.padding[i] = max(value, 0)
		return true, known
	case "margin-top", "margin-right", "margin-bottom", "margin-left":
		side := index_of(SIDES[:], trim_prefix(d.prop, "margin-"))
		if v == "auto" {
			st.margin.px[side], st.margin.auto[side] = 0, true
			return true, known
		}
		value, ok := computer_length(c, d, c.ctx.inner_w)
		if !ok do return false, known
		st.margin.px[side], st.margin.auto[side] = value, false
		return true, known
	case "transform", "translate", "rotate", "scale", "transform-origin":
		return transform_decl(c, d), known
	case "isolation":
		switch v {
		case "isolate", "auto":
			st.isolate = v == "isolate"
		case:
			bad(c, d, "use isolate or auto")
			return false, known
		}
		return true, known
	case "z-index":
		if v == "auto" {
			st.z_index = nil
			return true, known
		}
		z, ok := parse_i64(v)
		if !ok {
			bad(c, d, "use a whole number, such as 1")
			return false, known
		}
		st.z_index = int(min(max(z, -2147483648), 2147483647))
		return true, known
	case "background-color":
		color, ok := computer_color(c, d)
		if !ok do return false, known
		st.bg_color = color
		return true, known
	case "background-image":
		st.bg_image = v == "none" ? "" : d.value
		return true, known
	case "background-size":
		st.bg_size = v
		return true, known
	case "background-position":
		st.bg_position = v
		return true, known
	case "background-repeat":
		return true, known
	case "background-clip", "-webkit-background-clip":
		if v == "text" do warn(c.sc, d.prop, d.value, "text fills are not supported", "use a solid color")
		return true, known
	case "box-shadow":
		shadows, note, ok := parse_shadows(d.value, c.font, st.inherit.typo.color)
		if !ok {
			bad(c, d, "write it as x y blur spread colour, such as 0 4px 12px rgba(0, 0, 0, 0.1)")
			return false, known
		}
		if note != "" do warn(c.sc, d.prop, d.value, note, "")
		st.shadows = shadows
		return true, known
	case "opacity":
		opacity, ok := parse_number(v)
		if pct, is_pct := is_percent(v); is_pct do opacity, ok = pct / 100, true
		if !ok {
			bad(c, d, "use 0 to 1")
			return false, known
		}
		st.opacity = min(max(opacity, 0), 1)
		return true, known
	case "overflow-x", "overflow-y":
		switch v {
		case "hidden", "clip", "auto", "scroll":
			st.clip = true
		case "visible":
			st.visible = true
		case:
			bad(c, d, "use hidden")
		}
		return true, known
	case "object-fit":
		switch v {
		case "cover":
			st.fit = .Cover
		case "contain", "scale-down", "none":
			st.fit = .Contain
			if v != "contain" do warn(c.sc, d.prop, d.value, "contain was used", "")
		case "fill":
			st.fit = .Fill
		case:
			bad(c, d, "use cover, contain or fill")
		}
		return true, known
	case "object-position":
		position, ok := parse_position(v)
		if !ok {
			bad(c, d, "use keywords or percentages, such as center, top or 50% 20%")
			return false, known
		}
		st.object_pos = position
		return true, known
	case "line-clamp":
		lines, ok := atoi(v)
		if v == "none" {
			st.line_clamp = 0
			return true, known
		}
		if !ok || lines < 1 {
			bad(c, d, "use a number of lines")
			return false, known
		}
		st.line_clamp = lines
		return true, known
	case "text-overflow":
		switch v {
		case "ellipsis":
			st.ellipsis = true
		case "clip":
			st.ellipsis = false
		case:
			bad(c, d, "use ellipsis")
		}
		return true, known
	case "list-style-type":
		st.list_markers = v != "none"
		return true, known
	case "fill", "stroke":
		warn(c.sc, d.prop, d.value, "SVG paint belongs on the svg's own elements", "use fill and stroke attributes inside the svg")
		return true, known
	case "outline-width", "outline-style", "outline-color":
		border_decl(c, d, &st.outline, trim_prefix(d.prop, "outline-"))
		return true, known
	case "outline-offset":
		offset, ok := computer_length(c, d, nil)
		if !ok do return false, known
		st.outline_offset = offset
		return true, known
	}
	return false, false
}

is_zero :: proc(v: string) -> bool {
	for part in fields(v) {
		number := trim_right(part, "pxremvwh%")
		if f, ok := parse_number(number); !ok || f != 0 do return false
	}
	return true
}

computer_color :: proc(c: ^Computer, d: Decl) -> (Color, bool) {
	v := keyword(d)
	if v == "currentcolor" do return c.st.inherit.typo.color, true
	color, ok := parse_color(v)
	if !ok {
		bad(c, d, "use a hex, rgb(), hsl() or oklch() colour")
		return {}, false
	}
	return color, true
}

SIDES := [4]string{"top", "right", "bottom", "left"}
CORNERS := [4]string{"top-left", "top-right", "bottom-right", "bottom-left"}

border_prop :: proc(prop: string) -> (int, string, bool) {
	rest, ok := cut_prefix(prop, "border-")
	if !ok do return 0, "", false
	for side, i in SIDES {
		if part, has := cut_prefix(rest, concat(side, "-")); has && (part == "width" || part == "style" || part == "color") {
			return i, part, true
		}
	}
	return 0, "", false
}

radius_prop :: proc(prop: string) -> (int, bool) {
	for corner, i in CORNERS do if prop == concat("border-", corner, "-radius") do return i, true
	return 0, false
}

border_decl :: proc(c: ^Computer, d: Decl, side: ^Border_Side, part: string) {
	v := keyword(d)
	switch part {
	case "width":
		switch v {
		case "thin":
			side.width = 1
			return
		case "medium":
			side.width = 3
			return
		case "thick":
			side.width = 5
			return
		}
		w, ok := lengths_px(c.font, v)
		if !ok || w < 0 {
			bad(c, d, "use px")
			return
		}
		side.width = w
	case "style":
		if !BORDER_STYLES[v] {
			bad(c, d, "use solid, dashed or dotted")
			return
		}
		side.style = v
	case "color":
		if v == "currentcolor" {
			side.color = nil
			return
		}
		if color, ok := computer_color(c, d); ok do side.color = color
	}
}

describe_element :: proc(tag, id, name, text: string) -> string {
	s := strings.builder_make()
	strings.write_string(&s, "<")
	strings.write_string(&s, tag)
	if id != "" {
		strings.write_string(&s, " id=")
		strings.write_string(&s, quote(id))
	}
	if name != "" {
		strings.write_string(&s, " data-name=")
		strings.write_string(&s, quote(name))
	}
	strings.write_string(&s, ">")
	if text != "" {
		strings.write_string(&s, " ")
		strings.write_string(&s, quote(preview(text, 24)))
	}
	return strings.to_string(s)
}

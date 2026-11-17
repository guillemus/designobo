#+feature dynamic-literals
package design

import "core:strings"
import "core:unicode/utf8"

// Building nodes from computed styles.

Prop_Group :: enum {
	Base,
	Layout,
	Paint,
	Text,
	Image,
	Clip,
}

group_of :: proc(prop, value: string) -> Prop_Group {
	switch {
	case prop == "gap" || prop == "flex-flow" || strings.has_prefix(prop, "place-") && prop != "place-self":
		return .Layout
	case TEXT_PROPS[prop] || prop == "line-clamp" || prop == "text-overflow":
		return .Text
	case prop == "display":
		v := lower(value)
		if v == "flex" || v == "inline-flex" || v == "grid" || v == "inline-grid" do return .Layout
		return .Base
	case prop == "flex-direction" ||
	     prop == "flex-wrap" ||
	     prop == "row-gap" ||
	     prop == "column-gap" ||
	     prop == "align-items" ||
	     prop == "justify-content" ||
	     strings.has_prefix(prop, "padding") ||
	     prop == "list-style-type" ||
	     prop == "justify-items" ||
	     prop == "align-content" ||
	     strings.has_prefix(prop, "grid-template") ||
	     strings.has_prefix(prop, "grid-auto"):
		return .Layout
	case strings.has_prefix(prop, "background") ||
	     strings.has_prefix(prop, "border") ||
	     strings.has_prefix(prop, "outline") ||
	     prop == "box-shadow":
		return .Paint
	case strings.has_prefix(prop, "object-"):
		return .Image
	case strings.has_prefix(prop, "overflow"):
		return .Clip
	}
	return .Base
}

// warn_inert reports properties that a node of this kind cannot show. Text properties on leaves
// that are not text are only reported when an agent targets the node directly.
warn_inert :: proc(n: Node, decls: []Decl, sc: Scope, direct: bool) {
	for d in decls {
		v := lower(strings.trim_space(d.value))
		if is_zero(v) || v == "none" || v == "normal" || v == "auto" || v == "initial" || v == "transparent" do continue

		group := group_of(d.prop, d.value)
		problem, suggestion: string

		switch _ in n {
		case ^Box:
			if group == .Image do problem = "only applies to images"
		case ^Rect:
			if group == .Layout || (group == .Text && direct) || group == .Image do problem = "has no effect on a rect"

		case ^Text:
			if group == .Layout || group == .Paint || group == .Image {
				problem = "text nodes have no box to paint or lay out"
				suggestion = "put it on a box around the text (write_html replace with a div that holds the text)"
			}
		case ^Image:
			if group == .Layout || (group == .Text && direct) do problem = "has no effect on an image"

		case ^SVG:
			switch {
			case group == .Paint || group == .Layout || group == .Image:
				problem = "has no effect on an svg"
				suggestion = "put it on a box around the svg, or draw it inside the svg"

			case group == .Text && direct && d.prop != "color":
				problem = "has no effect on an svg"
			}
		case ^Instance:
		// Other properties override the component's root.
		}

		if problem != "" do warn(sc, d.prop, d.value, problem, suggestion)
	}
}

style_is_flex :: proc(st: ^Style) -> bool {return st.display == "flex" || st.display == "inline-flex"}

style_is_inline_level :: proc(st: ^Style) -> bool {
	return(
		st.display == "inline" ||
		st.display == "inline-block" ||
		st.display == "inline-flex" ||
		st.display == "inline-grid" \
	)
}

border_visible :: proc(b: Border_Side) -> bool {return b.width > 0 && border_has_style(b)}

border_has_style :: proc(b: Border_Side) -> bool {return b.style != "" && b.style != "none" && b.style != "hidden"}

// style_has_box reports paint or spacing that a text node cannot carry.
style_has_box :: proc(st: ^Style) -> bool {
	if st.padding != {} || len(st.shadows) > 0 || st.bg_image != "" || border_visible(st.outline) do return true
	if c, ok := st.bg_color.?; ok && c.a > 0 do return true
	for side in st.border do if border_visible(side) do return true

	return false
}

@(private = "file")
offset :: proc(v: Maybe(f64), border: f64) -> Maybe(f64) {
	if x, ok := v.?; ok do return round2(x + border)
	return v
}

apply_base :: proc(st: ^Style, b: ^Base, ctx: Parent_Ctx, sc: Scope) {
	b.absolute = st.position == "absolute"
	if !b.absolute && (st.left != nil || st.top != nil || st.right != nil || st.bottom != nil) {
		warn(
			sc,
			"top/left/right/bottom",
			"",
			"offsets only move absolutely positioned nodes",
			"add position: absolute, or use padding and gap",
		)
	}

	b.margin, b.z, b.isolate = st.margin, st.z_index, st.isolate
	if ctx.layout == .None && !b.absolute && b.margin != {} {
		warn(sc, "margin", "", "margins have no effect on the frame itself", "use padding inside it")
		b.margin = {}
	}
	if ctx.inline do b.margin.auto = {}

	// The translate, rotate and scale properties join the transform list, which get_html writes
	// back.
	b.transforms, b.origin = style_transforms(st), st.origin
	if len(b.transforms) == 0 do b.origin = nil
	if ctx.layout == .None && !b.absolute && len(b.transforms) > 0 {
		warn(sc, "transform", "", "transforms have no effect on the frame itself", "move or resize the frame")
		b.transforms, b.origin = nil, nil
	}

	if b.absolute {
		b.x, b.y = offset(st.left, ctx.border[3]), offset(st.top, ctx.border[0])
		b.right, b.bottom = offset(st.right, ctx.border[1]), offset(st.bottom, ctx.border[2])
	}

	if spec, ok := st.width.?; ok do b.w = spec.size
	if spec, ok := st.height.?; ok do b.h = spec.size

	// A block container stacks its children like a flex column, but there vertical auto margins
	// are 0 and a child of auto width spans the line before horizontal ones center or push it
	// (margin: 0 auto with a max-width).
	if ctx.flow && !b.absolute {
		b.margin.auto[0], b.margin.auto[2] = false, false
		if (b.margin.auto[1] || b.margin.auto[3]) && st.width == nil && b.w.mode == .Hug do b.w = SIZE_FILL
	}

	in_grid := ctx.layout == .Grid && !b.absolute
	if in_grid {
		b.grid_column, b.grid_row, b.justify_self = st.grid_column, st.grid_row, st.justify_self
	} else if st.grid_column != {} || st.grid_row != {} {
		warn(
			sc,
			"grid-column/grid-row",
			"",
			"only children of a grid are placed in its cells",
			"put display: grid on the parent",
		)
	}

	main := &b.w
	if ctx.layout == .Column do main = &b.h
	grow, growing := st.grow.?
	b.grow = 0

	if !b.absolute && ctx.layout != .None && !in_grid {
		switch {
		case growing && grow > 0:
			main^ = SIZE_FILL
			if grow != 1 do b.grow = grow
		case st.basis != nil:
			main^ = st.basis.?
		}
	}

	if growing && grow > 0 && (b.absolute || ctx.layout == .None || in_grid) {
		warn(sc, "flex", css_format_number(grow), "only children of a flex parent can grow", "set a width or height")
	}

	b.align_self = st.align_self
	align_set := b.align_self != nil

	// A grid stretches its items on both axes; one sized to its content keeps that size.
	if in_grid {
		if spec, ok := st.width.?; ok && spec.fit_content && b.justify_self == nil do b.justify_self = Align.Start
		if spec, ok := st.height.?; ok && spec.fit_content && !align_set do b.align_self = Align.Start
		align_set = true
	}

	if !align_set && !b.absolute && ctx.align == .Stretch {
		cross := st.width
		if ctx.layout == .Row do cross = st.height

		if spec, ok := cross.?; ok && spec.fit_content {
			b.align_self = Align.Start
			align_set = true
		}
	}

	if !align_set && ctx.inline && !b.absolute && ctx.layout == .Column && b.w.mode != .Fixed {
		switch ctx.inherit.typo.text_align {
		case .Left:
			b.align_self = Align.Start
		case .Center:
			b.align_self = Align.Center
		case .Right:
			b.align_self = Align.End
		}
	}

	if ratio, ok := st.aspect.?; ok {
		switch {
		case b.w.mode == .Fixed && b.h.mode != .Fixed:
			b.h = fixed(round2(b.w.px / ratio))
		case b.h.mode == .Fixed && b.w.mode != .Fixed:
			b.w = fixed(round2(b.h.px * ratio))

		case:
			b.min_w, b.max_w = st.min_w, st.max_w
			if w, known := known_width(b^, ctx).?; known && b.h.mode != .Fixed {
				b.h = fixed(round2(w / ratio))
				break
			}

			if b.w.mode != .Fixed || b.h.mode != .Fixed {
				warn(
					sc,
					"aspect-ratio",
					css_format_number(ratio),
					"aspect-ratio needs a width the server can know",
					"set width or height in px, or width: 100% inside a parent of known width",
				)
			}
		}
	}

	// min-width: 0 is kept: it turns off a flex item's automatic minimum (its min-content).
	b.min_w, b.max_w = st.min_w, st.max_w
	b.min_h, b.max_h = st.min_h, st.max_h
	if x, ok := st.min_h.?; ok && x == 0 do b.min_h = nil

	if opacity, ok := st.opacity.?; ok && opacity < 1 do b.opacity = round4(opacity)
}

// instance_sized reports which sizes an instance's CSS sets; the others are its component's.
instance_sized :: proc(st: ^Style, ctx: Parent_Ctx) -> (bool, bool) {
	grows := st.position != "absolute" && ctx.layout != .None && (st.basis != nil || get2(st.grow, 0) > 0)
	main_w := ctx.layout != .Column
	return st.width != nil || grows && main_w, st.height != nil || grows && !main_w
}

fixed_size :: proc(b: Base) -> Maybe(Dimensions) {
	if b.w.mode != .Fixed || b.h.mode != .Fixed do return nil
	return Dimensions{b.w.px, b.h.px}
}

apply_paint :: proc(st: ^Style, paint: ^Paint, size: Maybe(Dimensions), sc: Scope) {
	current := st.inherit.typo.color
	fill: Fill
	if image := strings.trim_space(st.bg_image); image != "" do fill = image_fill(st, image, size, sc)

	if c, ok := st.bg_color.?; ok && c.a > 0 {
		if fill != nil {
			warn(
				sc,
				"background-color",
				color_css(c),
				"nodes have one fill; the colour under the image or gradient was dropped",
				"put the colour on a box behind it",
			)
		} else {
			fill = Solid{c}
		}
	}

	paint.fill = fill
	paint.stroke = style_stroke(st, current, sc)
	paint.radius = style_corners(st, size, sc)
	paint.shadows = st.shadows
}

image_fill :: proc(st: ^Style, value: string, size: Maybe(Dimensions), sc: Scope) -> Fill {
	if src, ok := css_url(value); ok {
		fit := Fit.Cover
		switch st.bg_size {
		case "", "auto", "cover", "auto auto":
		case "contain":
			fit = .Contain
		case "100% 100%":
			fit = .Fill

		case:
			warn(
				sc,
				"background-size",
				st.bg_size,
				"only cover, contain and 100% 100% are supported; cover was used",
				"",
			)
		}

		position: Position
		if st.bg_position != "" {
			if parsed, pok := parse_position(st.bg_position); pok {
				position = parsed
			} else {
				warn(
					sc,
					"background-position",
					st.bg_position,
					"only keywords and percentages are supported; the top left corner was used",
					"",
				)
			}
		}

		check_image_url(src, "background-image", sc)
		return Image_Fill{src = src, fit = fit, position = position}
	}

	gradient, note, ok := parse_gradient(value, size, st.inherit.typo.color)
	if ok {
		if note != "" do warn(sc, "background-image", value, note, "")
		return gradient
	}

	name, args, is_function := css_function(value)
	if is_function && strings.contains(name, "gradient") {
		for part in split_top(args, ',') {
			for token in split_top(part, ' ') {
				if c, cok := parse_color(token); cok {
					warn(
						sc,
						"background-image",
						value,
						"only linear-gradient() is supported; its first colour was used",
						"use linear-gradient()",
					)
					return Solid{c}
				}
			}
		}
	}

	warn(sc, "background-image", value, "unsupported background, ignored", "use a colour, linear-gradient() or url()")
	return nil
}

check_image_url :: proc(src, prop: string, sc: Scope) {
	l := lower(src)
	for prefix in ([]string{"https://", "http://", "data:image/", "image:", "/"}) do if strings.has_prefix(l, prefix) do return
	warn(sc, prop, src, "images need an absolute URL", "upload the image with upload_file and use its URL")
}

style_stroke :: proc(st: ^Style, current: Color, sc: Scope) -> Maybe(Stroke) {
	widths: Sides
	colors: [4]Color
	styles: [dynamic]Stroke_Style
	visible, styled := false, false
	first := -1

	for side, i in st.border {
		if side.width > 0 && side.style == "" {
			warn(
				sc,
				strings.concatenate({"border-", SIDES[i]}),
				css_px(side.width),
				"a border without a style draws nothing in CSS",
				"add a style, such as 1px solid #e5e7eb",
			)
		}

		colors[i] = get2(side.color, current)
		if side.width <= 0 && border_has_style(side) do styled = true
		if !border_visible(side) do continue
		if first < 0 do first = i
		visible = true
		widths[i] = side.width
		append(&styles, stroke_style(side.style, "border-style", sc))
	}

	if visible {
		for s in styles[1:] {
			if s != styles[0] {
				warn(sc, "border-style", "", "borders have one style; the first side's style was used", "")
				break
			}
		}

		if border_visible(st.outline) {
			warn(sc, "outline", "", "a node with a border cannot also have an outline; the outline was dropped", "")
		}

		stroke := Stroke {
			color = colors[first],
			width = widths,
			style = styles[0],
		}

		for i in 0 ..< 4 {
			if widths[i] > 0 && colors[i] != colors[first] {
				stroke.side_colors = colors
				break
			}
		}

		return stroke
	}

	// A styled border with no width yet keeps its colour and style for a state to give it one.
	if styled && !border_visible(st.outline) {
		for side, i in st.border {
			if border_has_style(side) do return Stroke{color = colors[i], style = stroke_style(side.style, "border-style", sc)}
		}
	}

	if !border_visible(st.outline) do return nil

	w := st.outline.width
	stroke := Stroke {
		color = get2(st.outline.color, current),
		width = {w, w, w, w},
		align = .Outside,
		style = stroke_style(st.outline.style, "outline-style", sc),
	}

	switch st.outline_offset {
	case 0:
	case -w / 2:
		stroke.align = .Center
	case -w:
		stroke.align = .Inside

	case:
		warn(
			sc,
			"outline-offset",
			css_px(st.outline_offset),
			"outline offsets other than 0, -width/2 and -width are not supported",
			"",
		)
	}

	return stroke
}

stroke_style :: proc(style, prop: string, sc: Scope) -> Stroke_Style {
	switch style {
	case "solid":
		return .Solid
	case "dashed":
		return .Dashed
	case "dotted":
		return .Dotted
	}

	warn(sc, prop, style, "only solid, dashed and dotted borders are supported; drawn solid", "")
	return .Solid
}

style_corners :: proc(st: ^Style, size: Maybe(Dimensions), sc: Scope) -> Corners {
	radius: Corners

	for raw, i in st.radius {
		if raw == "" do continue

		if pct, ok := is_percent(raw); ok {
			if box, known := size.?; known {
				radius[i] = round2(pct / 100 * min(box.w, box.h))
				continue
			}

			if pct >= 50 {
				radius[i] = 9999
				continue
			}

			warn(sc, "border-radius", raw, "percentages need a fixed width and height", "use px")
			continue
		}

		v, ok := lengths_px(Lengths{font_size = st.inherit.typo.font_size}, raw)
		if !ok {
			warn(sc, "border-radius", raw, "unsupported value, ignored", "use px")
			continue
		}

		radius[i] = max(v, 0)
	}

	return radius
}

apply_box :: proc(st: ^Style, f: ^Box, ctx: Parent_Ctx, sc: Scope) {
	apply_base(st, &f.base, ctx, sc)

	f.layout = .Column
	if style_is_flex(st) {
		f.layout = .Row
		if st.direction == .Column do f.layout = .Column
	}

	f.align = get2(st.align, Align.Stretch)
	f.justify = get2(st.justify, Justify.Start)
	f.grid = {}

	if style_is_grid(st) {
		f.layout = .Grid
		apply_grid(st, f)
	} else if align, ok := st.align_content.?; ok && st.wrap && align != .Start {
		warn(sc, "align-content", "", "align-content is not supported on wrapping rows", "use align-items and gap")
	}

	f.wrap = st.wrap && f.layout == .Row
	if st.wrap && f.layout == .Column do warn(sc, "flex-wrap", "wrap", "only rows wrap", "use flex-direction: row with flex-wrap: wrap")

	row_gap, has_row := st.row_gap.?
	column_gap, has_column := st.column_gap.?

	switch f.layout {
	case .Grid:

	case .Row:
		f.gap = column_gap
		if f.wrap && has_row && has_column && row_gap != column_gap {
			warn(
				sc,
				"gap",
				strings.concatenate({css_px(row_gap), " ", css_px(column_gap)}),
				"wrapped rows use one gap for both directions; the column gap was used",
				"",
			)
		}

		if !has_column && has_row && f.wrap do f.gap = row_gap

	case .None, .Column:
		f.gap = row_gap
	}

	f.padding = st.padding
	f.clip = st.clip
	f.text_style = st.text
	if st.list_markers do warn(sc, "list-style", "", "list markers are not drawn", "add list-style: none and draw markers as text or svg")
	apply_paint(st, &f.paint, fixed_size(f.base), sc)

	// Strokes take no layout space in the renderer, so a CSS border also pads the content.
	border := inside_stroke(f.paint)
	for i in 0 ..< 4 do f.padding[i] += border[i]
}

// inside_stroke is the space a stroke takes inside the box: a CSS border.
inside_stroke :: proc(paint: Paint) -> Sides {
	stroke, ok := paint.stroke.?
	if !ok || stroke.align != .Inside do return {}
	return stroke.width
}

apply_text :: proc(st: ^Style, t: ^Text, ctx: Parent_Ctx, sc: Scope) {
	apply_base(st, &t.base, ctx, sc)
	t.typography = inherited_typography(st.inherit)
	t.transform = st.inherit.transform
	t.own = own_props(st.text)
	t.max_lines = style_max_lines(st)
	t.no_wrap = st.nowrap && t.max_lines == 0
	if st.ellipsis do check_ellipsis(st, true, sc)
	check_font_face(t.typography, sc)
}

// style_max_lines is the line limit the CSS asks for. As in browsers, text-overflow: ellipsis
// only truncates a text that does not wrap and clips its overflow.
style_max_lines :: proc(st: ^Style) -> int {
	if st.line_clamp > 0 do return st.line_clamp
	if st.ellipsis && st.nowrap && st.clip do return 1
	return 0
}

// check_ellipsis reports a text-overflow: ellipsis that truncates nothing.
check_ellipsis :: proc(st: ^Style, text: bool, sc: Scope) {
	FIX :: "write white-space: nowrap; overflow: hidden; text-overflow: ellipsis on the text element itself"
	switch {
	case !text:
		warn(
			sc,
			"text-overflow",
			"ellipsis",
			"only truncates the text of the element it is on, not the children of a box",
			FIX,
		)
	case st.line_clamp == 0 && (!st.nowrap || !st.clip):
		warn(
			sc,
			"text-overflow",
			"ellipsis",
			"needs white-space: nowrap and overflow: hidden on the same element, so it truncates nothing",
			FIX,
		)
	}
}

apply_image :: proc(st: ^Style, img: ^Image, ctx: Parent_Ctx, intrinsic: [2]Maybe(f64), sc: Scope) {
	apply_base(st, &img.base, ctx, sc)
	leaf_percent(st, &img.base, sc)
	img.fit = get2(st.fit, Fit.Fill)
	img.position = get2(st.object_pos, POSITION_CENTER)
	fix_leaf_size(&img.base, intrinsic, st.aspect, known_width(img.base, ctx), sc, 100)
	apply_paint(st, &img.paint, fixed_size(img.base), sc)
}

// leaf_percent turns the percentages of an image or svg into px, which they need as
// fix_leaf_size does.
leaf_percent :: proc(st: ^Style, b: ^Base, sc: Scope) {
	sides := [2]struct {
		prop: string,
		spec: Maybe(Size_Spec),
		dst:  ^Size,
	}{{"width", st.width, &b.w}, {"height", st.height, &b.h}}

	for side in sides {
		if side.dst.mode != .Percent do continue
		spec, _ := side.spec.?

		if v, ok := spec.px.?; ok {
			side.dst^ = fixed(v)
			continue
		}

		warn(
			sc,
			side.prop,
			strings.concatenate({css_format_number(side.dst.percent), "%"}),
			"percentages on images and svgs need a parent with a fixed size",
			"use px, or 100% to fill",
		)
		side.dst^ = SIZE_HUG
	}
}

// fix_leaf_size gives images, svgs and rects a size, which they need: the server cannot measure
// their content.
fix_leaf_size :: proc(
	b: ^Base,
	intrinsic: [2]Maybe(f64),
	aspect: Maybe(f64),
	width: Maybe(f64),
	sc: Scope,
	fallback: f64,
) {
	if b.w.mode == .Hug {
		if w, ok := intrinsic[0].?; ok do b.w = fixed(w)
	}
	if b.h.mode == .Hug {
		if h, ok := intrinsic[1].?; ok do b.h = fixed(h)
	}

	ratio, has_ratio := aspect.?
	if !has_ratio {
		w, ok_w := intrinsic[0].?
		h, ok_h := intrinsic[1].?
		if ok_w && ok_h && h > 0 do ratio, has_ratio = w / h, true
	}

	if has_ratio && b.w.mode == .Fixed && b.h.mode == .Hug do b.h = fixed(round2(b.w.px / ratio))
	if has_ratio && b.h.mode == .Fixed && b.w.mode == .Hug do b.w = fixed(round2(b.h.px * ratio))
	if w, known := width.?; has_ratio && known && b.w.mode == .Fill && b.h.mode == .Hug do b.h = fixed(round2(w / ratio))

	if b.w.mode == .Hug || b.h.mode == .Hug {
		warn(
			sc,
			"width/height",
			"",
			strings.concatenate({"the size could not be determined; ", css_format_number(fallback), "px was used"}),
			"set width and height in px, or width: 100% with aspect-ratio inside a parent of known width",
		)
		if b.w.mode == .Hug do b.w = fixed(fallback)
		if b.h.mode == .Hug do b.h = fixed(fallback)
	}
}

apply_rect :: proc(st: ^Style, r: ^Rect, ctx: Parent_Ctx, sc: Scope, hr: bool) {
	apply_base(st, &r.base, ctx, sc)
	if r.w.mode == .Hug do r.w = SIZE_FILL

	if hr {
		top := st.border[0]
		has_bg := st.bg_color != nil
		switch {
		case r.h.mode == .Hug && border_visible(top) && !has_bg:
			r.h = fixed(top.width)
			st.bg_color = get2(top.color, st.inherit.typo.color)
			st.border = {}

		case r.h.mode == .Hug && !has_bg && !style_has_box(st):
			r.h = fixed(1)
			st.bg_color = Color{229, 229, 229, 255}
		}
	}

	if r.h.mode == .Hug do r.h = fixed(0)
	apply_paint(st, &r.paint, fixed_size(r.base), sc)
}

preview :: proc(text: string, limit: int) -> string {
	text := strings.join(strings.fields(text)[:], " ")
	runes := utf8_runes(text)

	if len(runes) <= limit do return text
	return strings.concatenate({utf8.runes_to_string(runes[:limit - 1]), "…"})
}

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

FULLY_ROUND_RADIUS :: 9999
IMAGE_FALLBACK_SIZE :: 100

group_of :: proc(prop, value: string) -> Prop_Group {
	switch {
	case prop == "gap" ||
	     prop == "flex-flow" ||
	     strings.has_prefix(prop, "place-") && prop != "place-self":
		return .Layout
	case TEXT_PROPS[prop] || prop == "line-clamp" || prop == "text-overflow":
		return .Text
	case prop == "display":
		display := lower(value)
		if display == "flex" ||
		   display == "inline-flex" ||
		   display == "grid" ||
		   display == "inline-grid" {
			return .Layout
		}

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
warn_inert :: proc(node: Node, decls: []Decl, scope: Scope, direct: bool) {
	for decl in decls {
		value := trim_lower(decl.value)
		is_empty_value :=
			is_zero(value) ||
			value == "none" ||
			value == "normal" ||
			value == "auto" ||
			value == "initial" ||
			value == "transparent"
		if is_empty_value {
			continue
		}

		group := group_of(decl.prop, decl.value)
		problem, suggestion: string

		switch _ in node {
		case ^Box:
			if group == .Image {
				problem = "only applies to images"
			}
		case ^Rect:
			if group == .Layout || (group == .Text && direct) || group == .Image {
				problem = "has no effect on a rect"
			}

		case ^Text:
			if group == .Layout || group == .Paint || group == .Image {
				problem = "text nodes have no box to paint or lay out"
				suggestion = "put it on a box around the text (write_html replace with a div that holds the text)"
			}
		case ^Image:
			if group == .Layout || (group == .Text && direct) {
				problem = "has no effect on an image"
			}

		case ^SVG:
			switch {
			case group == .Paint || group == .Layout || group == .Image:
				problem = "has no effect on an svg"
				suggestion = "put it on a box around the svg, or draw it inside the svg"

			case group == .Text && direct && decl.prop != "color":
				problem = "has no effect on an svg"
			}
		case ^Instance:
		// Other properties override the component's root.
		}

		if problem != "" {
			warn(scope, decl.prop, decl.value, problem, suggestion)
		}
	}
}

style_is_flex :: proc(style: ^Style) -> bool {
	return style.display == "flex" || style.display == "inline-flex"
}

style_is_inline_level :: proc(style: ^Style) -> bool {
	return(
		style.display == "inline" ||
		style.display == "inline-block" ||
		style.display == "inline-flex" ||
		style.display == "inline-grid" \
	)
}

border_visible :: proc(border: Border_Side) -> bool {
	return border.width > 0 && border_has_style(border)
}

border_has_style :: proc(border: Border_Side) -> bool {
	return border.style != "" && border.style != "none" && border.style != "hidden"
}

// style_has_box reports paint or spacing that a text node cannot carry.
style_has_box :: proc(style: ^Style) -> bool {
	has_spacing_or_paint :=
		style.padding != {} ||
		len(style.shadows) > 0 ||
		style.bg_image != "" ||
		border_visible(style.outline)
	if has_spacing_or_paint {
		return true
	}

	bg_color, has_bg_color := style.bg_color.?
	if has_bg_color && bg_color.a > 0 {
		return true
	}

	for side in style.border {
		if border_visible(side) {
			return true
		}
	}

	return false
}

@(private = "file")
offset :: proc(value: Maybe(f64), border: f64) -> Maybe(f64) {
	if px, ok := value.?; ok {
		return round2(px + border)
	}

	return value
}

apply_base :: proc(style: ^Style, base: ^Base, parent: Parent_Context, scope: Scope) {
	base.absolute = style.position == "absolute"
	has_offsets :=
		style.left != nil || style.top != nil || style.right != nil || style.bottom != nil
	if !base.absolute && has_offsets {
		warn(
			scope,
			"top/left/right/bottom",
			"",
			"offsets only move absolutely positioned nodes",
			"add position: absolute, or use padding and gap",
		)
	}

	base.margin = style.margin
	base.z = style.z_index
	base.isolate = style.isolate
	if parent.layout == .None && !base.absolute && base.margin != {} {
		warn(
			scope,
			"margin",
			"",
			"margins have no effect on the frame itself",
			"use padding inside it",
		)
		base.margin = {}
	}
	if parent.inline {
		base.margin.auto = {}
	}

	// The translate, rotate and scale properties join the transform list, which get_html writes
	// back.
	base.transforms = style_transforms(style)
	base.origin = style.origin
	if len(base.transforms) == 0 {
		base.origin = nil
	}
	if parent.layout == .None && !base.absolute && len(base.transforms) > 0 {
		warn(
			scope,
			"transform",
			"",
			"transforms have no effect on the frame itself",
			"move or resize the frame",
		)
		base.transforms = nil
		base.origin = nil
	}

	if base.absolute {
		base.x = offset(style.left, parent.border[3])
		base.y = offset(style.top, parent.border[0])
		base.right = offset(style.right, parent.border[1])
		base.bottom = offset(style.bottom, parent.border[2])
	}

	if width, ok := style.width.?; ok {
		base.w = width.size
	}
	if height, ok := style.height.?; ok {
		base.h = height.size
	}

	// A block container stacks its children like a flex column, but there vertical auto margins
	// are 0 and a child of auto width spans the line before horizontal ones center or push it
	// (margin: 0 auto with a max-width).
	if parent.flow && !base.absolute {
		base.margin.auto[0] = false
		base.margin.auto[2] = false

		has_horizontal_auto := base.margin.auto[1] || base.margin.auto[3]
		if has_horizontal_auto && style.width == nil && base.w.mode == .Hug {
			base.w = SIZE_FILL
		}
	}

	in_grid := parent.layout == .Grid && !base.absolute
	if in_grid {
		base.grid_column = style.grid_column
		base.grid_row = style.grid_row
		base.justify_self = style.justify_self
	} else if style.grid_column != {} || style.grid_row != {} {
		warn(
			scope,
			"grid-column/grid-row",
			"",
			"only children of a grid are placed in its cells",
			"put display: grid on the parent",
		)
	}

	main_size := &base.w
	if parent.layout == .Column {
		main_size = &base.h
	}
	grow, growing := style.grow.?
	base.grow = 0
	base.basis = nil
	base.shrink = nil

	in_flex := !base.absolute && parent.layout != .None && !in_grid
	if in_flex {
		basis, has_basis := style.basis.?
		switch {
		case growing && grow > 0:
			base.basis = grow_basis(main_size^, basis, has_basis)
			main_size^ = SIZE_FILL
			if grow != 1 {
				base.grow = grow
			}
		case has_basis && basis.mode == .Fixed && basis.px == 0:
		case has_basis:
			main_size^ = basis
		}

		if shrink, ok := style.shrink.?; ok && shrink != 1 {
			base.shrink = shrink
		}
	}

	if growing && grow > 0 && !in_flex {
		warn(
			scope,
			"flex",
			css_format_number(grow),
			"only children of a flex parent can grow",
			"set a width or height",
		)
	}

	base.align_self = style.align_self
	align_set := base.align_self != nil

	// A grid stretches its items on both axes; one sized to its content keeps that size.
	if in_grid {
		width, has_width := style.width.?
		if has_width && width.fit_content && base.justify_self == nil {
			base.justify_self = Align.Start
		}

		height, has_height := style.height.?
		if has_height && height.fit_content && !align_set {
			base.align_self = Align.Start
		}

		align_set = true
	}

	if !align_set && !base.absolute && parent.align == .Stretch {
		cross := style.width
		if parent.layout == .Row {
			cross = style.height
		}

		cross_size, has_cross := cross.?
		if has_cross && cross_size.fit_content {
			base.align_self = Align.Start
			align_set = true
		}
	}

	inline_in_column :=
		parent.inline && !base.absolute && parent.layout == .Column && base.w.mode != .Fixed
	if !align_set && inline_in_column {
		switch parent.inherit.typo.text_align {
		case .Left:
			base.align_self = Align.Start
		case .Center:
			base.align_self = Align.Center
		case .Right:
			base.align_self = Align.End
		}
	}

	if ratio, ok := style.aspect.?; ok {
		switch {
		case base.w.mode == .Fixed && base.h.mode != .Fixed:
			base.h = fixed(round2(base.w.px / ratio))
		case base.h.mode == .Fixed && base.w.mode != .Fixed:
			base.w = fixed(round2(base.h.px * ratio))

		case:
			base.min_w = style.min_w
			base.max_w = style.max_w

			known_w, known := known_width(base^, parent).?
			if known && base.h.mode != .Fixed {
				base.h = fixed(round2(known_w / ratio))
				break
			}

			if base.w.mode != .Fixed || base.h.mode != .Fixed {
				warn(
					scope,
					"aspect-ratio",
					css_format_number(ratio),
					"aspect-ratio needs a width the server can know",
					"set width or height in px, or width: 100% inside a parent of known width",
				)
			}
		}
	}

	// min-width: 0 is kept: it turns off a flex item's automatic minimum (its min-content).
	base.min_w = style.min_w
	base.max_w = style.max_w
	base.min_w_pct = style.min_w_pct
	base.max_w_pct = style.max_w_pct
	base.min_h = style.min_h
	base.max_h = style.max_h
	min_h, has_min_h := style.min_h.?
	if has_min_h && min_h == 0 {
		base.min_h = nil
	}

	opacity, has_opacity := style.opacity.?
	if has_opacity && opacity < 1 {
		base.opacity = round4(opacity)
	}
}

// instance_sized reports which sizes an instance's CSS sets; the others are its component's.
instance_sized :: proc(style: ^Style, parent: Parent_Context) -> (bool, bool) {
	grow := style.grow.? or_else 0
	sets_flex_size := style.basis != nil || grow > 0
	grows := style.position != "absolute" && parent.layout != .None && sets_flex_size
	main_is_width := parent.layout != .Column

	sized_w := style.width != nil || grows && main_is_width
	sized_h := style.height != nil || grows && !main_is_width

	return sized_w, sized_h
}

fixed_size :: proc(base: Base) -> Maybe(Dimensions) {
	if base.w.mode != .Fixed || base.h.mode != .Fixed {
		return nil
	}

	return Dimensions{base.w.px, base.h.px}
}

apply_paint :: proc(style: ^Style, paint: ^Paint, size: Maybe(Dimensions), scope: Scope) {
	current := style.inherit.typo.color

	fill: Fill
	if image := strings.trim_space(style.bg_image); image != "" {
		fill = image_fill(style, image, size, scope)
	}

	paint.under = {}
	bg_color, has_bg_color := style.bg_color.?
	if has_bg_color && bg_color.a > 0 {
		if fill != nil {
			paint.under = bg_color
		} else {
			fill = Solid{bg_color}
		}
	}

	paint.fill = fill
	paint.stroke = style_stroke(style, current, scope)
	paint.radius, paint.radius_y = style_corners(style, size, scope)
	paint.shadows = style.shadows
}

image_fill :: proc(style: ^Style, value: string, size: Maybe(Dimensions), scope: Scope) -> Fill {
	if src, ok := css_url(value); ok {
		fill := Image_Fill {
			src = src,
			fit = .Cover,
		}
		switch style.bg_size {
		case "cover":
		case "contain":
			fill.fit = .Contain
		case "100% 100%":
			fill.fit = .Fill
		case:
			if size, pct, size_ok := background_size(style.bg_size, style.inherit.typo.font_size);
			   size_ok {
				fill.sized = true
				fill.size = size
				fill.size_pct = pct
			} else {
				warn(
					scope,
					"background-size",
					style.bg_size,
					"use cover, contain, auto, or one or two lengths or percentages; cover was used",
					"",
				)
			}
		}

		fill.repeat = {true, true}
		switch style.bg_repeat {
		case "", "repeat", "repeat repeat":
		case "no-repeat", "no-repeat no-repeat":
			fill.repeat = {false, false}
		case "repeat-x", "repeat no-repeat":
			fill.repeat = {true, false}
		case "repeat-y", "no-repeat repeat":
			fill.repeat = {false, true}
		case:
			warn(
				scope,
				"background-repeat",
				style.bg_repeat,
				"only repeat, repeat-x, repeat-y and no-repeat are supported; repeat was used",
				"",
			)
		}

		position: Position
		if style.bg_position != "" {
			parsed, parsed_ok := parse_position(style.bg_position)
			if parsed_ok {
				position = parsed
			} else {
				warn(
					scope,
					"background-position",
					style.bg_position,
					"only keywords and percentages are supported; the top left corner was used",
					"",
				)
			}
		}

		check_image_url(src, "background-image", scope)

		fill.position = position
		return fill
	}

	gradient, note, ok := parse_gradient(value, size, style.inherit.typo.color)
	if ok {
		if note != "" {
			warn(scope, "background-image", value, note, "")
		}

		return gradient
	}

	name, args, is_function := css_function(value)
	if is_function && strings.contains(name, "gradient") {
		for part in split_top(args, ',') {
			for token in split_top(part, ' ') {
				if color, is_color := parse_color(token); is_color {
					warn(
						scope,
						"background-image",
						value,
						"only linear-gradient() is supported; its first colour was used",
						"use linear-gradient()",
					)
					return Solid{color}
				}
			}
		}
	}

	warn(
		scope,
		"background-image",
		value,
		"unsupported background, ignored",
		"use a colour, linear-gradient() or url()",
	)
	return nil
}

check_image_url :: proc(src, prop: string, scope: Scope) {
	lower_src := lower(src)
	for prefix in ([]string{"https://", "http://", "data:image/", "image:", "/"}) {
		if strings.has_prefix(lower_src, prefix) {
			return
		}
	}

	warn(
		scope,
		prop,
		src,
		"images need an absolute URL",
		"upload the image with upload_file and use its URL",
	)
}

style_stroke :: proc(style: ^Style, current: Color, scope: Scope) -> Maybe(Stroke) {
	widths: Sides
	colors: [4]Color
	styles: [dynamic]Stroke_Style
	visible := false
	styled := false
	first_visible := -1

	for side, i in style.border {
		if side.width > 0 && side.style == "" {
			warn(
				scope,
				strings.concatenate({"border-", SIDES[i]}),
				css_px(side.width),
				"a border without a style draws nothing in CSS",
				"add a style, such as 1px solid #e5e7eb",
			)
		}

		colors[i] = side.color.? or_else current
		if side.width <= 0 && border_has_style(side) {
			styled = true
		}
		if !border_visible(side) {
			continue
		}

		if first_visible < 0 {
			first_visible = i
		}
		visible = true
		widths[i] = side.width
		append(&styles, stroke_style(side.style, "border-style", scope))
	}

	if visible {
		for side_style in styles[1:] {
			if side_style != styles[0] {
				warn(
					scope,
					"border-style",
					"",
					"borders have one style; the first side's style was used",
					"",
				)
				break
			}
		}

		if border_visible(style.outline) {
			warn(
				scope,
				"outline",
				"",
				"a node with a border cannot also have an outline; the outline was dropped",
				"",
			)
		}

		stroke := Stroke {
			color = colors[first_visible],
			width = widths,
			style = styles[0],
		}

		for i in 0 ..< 4 {
			if widths[i] > 0 && colors[i] != colors[first_visible] {
				stroke.side_colors = colors
				break
			}
		}

		return stroke
	}

	// A styled border with no width yet keeps its colour and style for a later style to give it one.
	if styled && !border_visible(style.outline) {
		for side, i in style.border {
			if border_has_style(side) {
				styled_stroke := Stroke {
					color = colors[i],
					style = stroke_style(side.style, "border-style", scope),
				}
				return styled_stroke
			}
		}
	}

	if !border_visible(style.outline) {
		return nil
	}

	outline_width := style.outline.width
	stroke := Stroke {
		color = style.outline.color.? or_else current,
		width = {outline_width, outline_width, outline_width, outline_width},
		align = .Outside,
		style = stroke_style(style.outline.style, "outline-style", scope),
	}

	switch style.outline_offset {
	case 0:
	case -outline_width / 2:
		stroke.align = .Center
	case -outline_width:
		stroke.align = .Inside

	case:
		warn(
			scope,
			"outline-offset",
			css_px(style.outline_offset),
			"outline offsets other than 0, -width/2 and -width are not supported",
			"",
		)
	}

	return stroke
}

stroke_style :: proc(style, prop: string, scope: Scope) -> Stroke_Style {
	switch style {
	case "solid":
		return .Solid
	case "dashed":
		return .Dashed
	case "dotted":
		return .Dotted
	}

	warn(
		scope,
		prop,
		style,
		"only solid, dashed and dotted borders are supported; drawn solid",
		"",
	)
	return .Solid
}

style_corners :: proc(
	style: ^Style,
	size: Maybe(Dimensions),
	scope: Scope,
) -> (
	radius: Corners,
	radius_y: Corners,
) {
	elliptical := false
	for raw, i in style.radius {
		if raw == "" {
			continue
		}

		parts := strings.fields(raw, context.temp_allocator)
		if len(parts) > 2 {
			warn(scope, "border-radius", raw, "unsupported value, ignored", "use px")
			continue
		}

		x, x_ok := corner_px(style, parts[0], size, false, scope)
		y, y_ok := x, x_ok
		if len(parts) == 2 || (x_ok && is_percent_value(parts[0]) && size != nil) {
			y, y_ok = corner_px(style, parts[len(parts) - 1], size, true, scope)
		}
		if !x_ok || !y_ok {
			continue
		}

		if x <= 0 || y <= 0 {
			continue
		}

		radius[i] = x
		if y != x {
			radius_y[i] = y
			elliptical = true
		}
	}

	if !elliptical {
		return radius, {}
	}

	for i in 0 ..< 4 {
		if radius_y[i] == 0 {
			radius_y[i] = radius[i]
		}
	}

	if box_size, known := size.?; known {
		f := 1.0
		sums := [4]f64 {
			radius[0] + radius[1],
			radius_y[1] + radius_y[2],
			radius[2] + radius[3],
			radius_y[3] + radius_y[0],
		}
		sides := [4]f64{box_size.w, box_size.h, box_size.w, box_size.h}
		for sum, side in sums {
			if sum > sides[side] && sum > 0 {
				f = min(f, sides[side] / sum)
			}
		}
		if f < 1 {
			for i in 0 ..< 4 {
				radius[i] = round2(radius[i] * f)
				radius_y[i] = round2(radius_y[i] * f)
			}
		}
	}

	return radius, radius_y
}

is_percent_value :: proc(value: string) -> bool {
	_, ok := is_percent(value)
	return ok
}

corner_px :: proc(
	style: ^Style,
	raw: string,
	size: Maybe(Dimensions),
	vertical: bool,
	scope: Scope,
) -> (
	f64,
	bool,
) {
	if percent, ok := is_percent(raw); ok {
		if box_size, known := size.?; known {
			side := box_size.h if vertical else box_size.w
			return round2(percent / 100 * side), true
		}

		if percent >= 50 {
			return FULLY_ROUND_RADIUS, true
		}

		warn(scope, "border-radius", raw, "percentages need a fixed width and height", "use px")
		return 0, false
	}

	radius_px, ok := lengths_px(Lengths{font_size = style.inherit.typo.font_size}, raw)
	if !ok {
		warn(scope, "border-radius", raw, "unsupported value, ignored", "use px")
		return 0, false
	}

	return max(radius_px, 0), true
}

apply_box :: proc(style: ^Style, box: ^Box, parent: Parent_Context, scope: Scope) {
	apply_base(style, &box.base, parent, scope)

	box.layout = .Column
	if style_is_flex(style) {
		box.layout = .Row
		if style.direction == .Column {
			box.layout = .Column
		}
	}

	box.align = style.align.? or_else Align.Stretch
	box.justify = style.justify.? or_else Justify.Start
	box.grid = {}

	align_content, has_align_content := style.align_content.?
	if style_is_grid(style) {
		box.layout = .Grid
		apply_grid(style, box)
	} else if has_align_content && style.wrap && align_content != .Start {
		warn(
			scope,
			"align-content",
			"",
			"align-content is not supported on wrapping rows",
			"use align-items and gap",
		)
	}

	box.wrap = style.wrap && box.layout == .Row
	if style.wrap && box.layout == .Column {
		warn(
			scope,
			"flex-wrap",
			"wrap",
			"only rows wrap",
			"use flex-direction: row with flex-wrap: wrap",
		)
	}

	row_gap, has_row := style.row_gap.?
	column_gap, has_column := style.column_gap.?

	switch box.layout {
	case .Grid:

	case .Row:
		box.gap = column_gap
		if box.wrap && has_row && has_column && row_gap != column_gap {
			warn(
				scope,
				"gap",
				strings.concatenate({css_px(row_gap), " ", css_px(column_gap)}),
				"wrapped rows use one gap for both directions; the column gap was used",
				"",
			)
		}

		if !has_column && has_row && box.wrap {
			box.gap = row_gap
		}

	case .None, .Column:
		box.gap = row_gap
	}

	box.padding = style.padding
	box.clip = style_clips(style^)
	box.text_style = style.text
	if style.list_markers {
		warn(
			scope,
			"list-style",
			"",
			"list markers are not drawn",
			"add list-style: none and draw markers as text or svg",
		)
	}
	apply_paint(style, &box.paint, fixed_size(box.base), scope)

	// Strokes take no layout space in the renderer, so a CSS border also pads the content.
	border := inside_stroke(box.paint)
	for i in 0 ..< 4 {
		box.padding[i] += border[i]
	}
}

background_size :: proc(value: string, font_size: f64) -> (size: [2]f64, pct: [2]bool, ok: bool) {
	words := strings.fields(value, context.temp_allocator)
	if len(words) > 2 {
		return {}, {}, false
	}

	for word, axis in words {
		if word == "auto" {
			continue
		}
		if percent, is_percent_value := is_percent(word); is_percent_value && percent >= 0 {
			size[axis] = percent / 100
			pct[axis] = true
			continue
		}
		px, px_ok := lengths_px(Lengths{font_size = font_size}, word)
		if !px_ok || px < 0 {
			return {}, {}, false
		}
		size[axis] = px
	}

	return size, pct, true
}

grow_basis :: proc(main_size: Size, basis: Size, has_basis: bool) -> Maybe(Size) {
	size := main_size
	if has_basis {
		size = basis
	}

	switch size.mode {
	case .Fixed:
		if size.px > 0 {
			return fixed(size.px)
		}
	case .Percent:
		if size.px > 0 {
			return fixed(size.px)
		}
	case .Hug:
		return SIZE_HUG
	case .Fill:
	}

	return nil
}

style_clips :: proc(style: Style) -> bool {
	return style.clip[0] || style.clip[1]
}

// inside_stroke is the space a stroke takes inside the box: a CSS border.
inside_stroke :: proc(paint: Paint) -> Sides {
	stroke, ok := paint.stroke.?
	if !ok || stroke.align != .Inside {
		return {}
	}

	return stroke.width
}

apply_text :: proc(style: ^Style, text: ^Text, parent: Parent_Context, scope: Scope) {
	apply_base(style, &text.base, parent, scope)

	text.typography = inherited_typography(style.inherit)
	text.transform = style.inherit.transform
	text.own = own_props(style.text)
	text.max_lines = style_max_lines(style)
	text.no_wrap = style.nowrap && text.max_lines == 0

	if style.ellipsis {
		check_ellipsis(style, true, scope)
	}
	check_font_face(text.typography, scope)
}

// style_max_lines is the line limit the CSS asks for. As in browsers, text-overflow: ellipsis
// only truncates a text that does not wrap and clips its overflow.
style_max_lines :: proc(style: ^Style) -> int {
	if style.line_clamp > 0 {
		return style.line_clamp
	}
	if style.ellipsis && style.nowrap && style_clips(style^) {
		return 1
	}

	return 0
}

// check_ellipsis reports a text-overflow: ellipsis that truncates nothing.
check_ellipsis :: proc(style: ^Style, is_text: bool, scope: Scope) {
	FIX :: "write white-space: nowrap; overflow: hidden; text-overflow: ellipsis on the text element itself"
	switch {
	case !is_text:
		warn(
			scope,
			"text-overflow",
			"ellipsis",
			"only truncates the text of the element it is on, not the children of a box",
			FIX,
		)
	case style.line_clamp == 0 && (!style.nowrap || !style_clips(style^)):
		warn(
			scope,
			"text-overflow",
			"ellipsis",
			"needs white-space: nowrap and overflow: hidden on the same element, so it truncates nothing",
			FIX,
		)
	}
}

apply_image :: proc(
	style: ^Style,
	image: ^Image,
	parent: Parent_Context,
	intrinsic: [2]Maybe(f64),
	scope: Scope,
) {
	apply_base(style, &image.base, parent, scope)
	leaf_percent(style, &image.base, scope)

	image.fit = style.fit.? or_else Fit.Fill
	image.position = style.object_pos.? or_else POSITION_CENTER

	parent_width := known_width(image.base, parent)
	fix_leaf_size(&image.base, intrinsic, style.aspect, parent_width, scope, IMAGE_FALLBACK_SIZE)
	apply_paint(style, &image.paint, fixed_size(image.base), scope)
}

// leaf_percent turns the percentages of an image or svg into px, which they need as
// fix_leaf_size does.
leaf_percent :: proc(style: ^Style, base: ^Base, scope: Scope) {
	sides := [2]struct {
		prop: string,
		spec: Maybe(Size_Spec),
		dst:  ^Size,
	}{{"width", style.width, &base.w}, {"height", style.height, &base.h}}

	for side in sides {
		if side.dst.mode != .Percent {
			continue
		}

		spec, _ := side.spec.?
		if px, ok := spec.px.?; ok {
			side.dst^ = fixed(px)
			continue
		}

		warn(
			scope,
			side.prop,
			css_percent(side.dst.percent),
			"percentages on images and svgs need a parent with a fixed size",
			"use px, or 100% to fill",
		)
		side.dst^ = SIZE_HUG
	}
}

// fix_leaf_size gives images, svgs and rects a size, which they need: the server cannot measure
// their content.
fix_leaf_size :: proc(
	base: ^Base,
	intrinsic: [2]Maybe(f64),
	aspect: Maybe(f64),
	width: Maybe(f64),
	scope: Scope,
	fallback: f64,
) {
	intrinsic_w, has_intrinsic_w := intrinsic[0].?
	intrinsic_h, has_intrinsic_h := intrinsic[1].?
	if base.w.mode == .Hug && has_intrinsic_w {
		base.w = fixed(intrinsic_w)
	}
	if base.h.mode == .Hug && has_intrinsic_h {
		base.h = fixed(intrinsic_h)
	}

	ratio, has_ratio := aspect.?
	if !has_ratio && has_intrinsic_w && has_intrinsic_h && intrinsic_h > 0 {
		ratio = intrinsic_w / intrinsic_h
		has_ratio = true
	}

	if has_ratio && base.w.mode == .Fixed && base.h.mode == .Hug {
		base.h = fixed(round2(base.w.px / ratio))
	}
	if has_ratio && base.h.mode == .Fixed && base.w.mode == .Hug {
		base.w = fixed(round2(base.h.px * ratio))
	}

	known_w, has_known_w := width.?
	fills_known_width := has_ratio && has_known_w && base.w.mode == .Fill && base.h.mode == .Hug
	if fills_known_width {
		base.h = fixed(round2(known_w / ratio))
	}

	if base.w.mode == .Hug || base.h.mode == .Hug {
		warn(
			scope,
			"width/height",
			"",
			strings.concatenate(
				{"the size could not be determined; ", css_format_number(fallback), "px was used"},
			),
			"set width and height in px, or width: 100% with aspect-ratio inside a parent of known width",
		)

		if base.w.mode == .Hug {
			base.w = fixed(fallback)
		}
		if base.h.mode == .Hug {
			base.h = fixed(fallback)
		}
	}
}

apply_rect :: proc(style: ^Style, rect: ^Rect, parent: Parent_Context, scope: Scope, is_hr: bool) {
	apply_base(style, &rect.base, parent, scope)
	if rect.w.mode == .Hug {
		rect.w = SIZE_FILL
	}

	if is_hr {
		top_border := style.border[0]
		has_bg := style.bg_color != nil
		switch {
		case rect.h.mode == .Hug && border_visible(top_border) && !has_bg:
			rect.h = fixed(top_border.width)
			style.bg_color = top_border.color.? or_else style.inherit.typo.color
			style.border = {}

		case rect.h.mode == .Hug && !has_bg && !style_has_box(style):
			rect.h = fixed(1)
			style.bg_color = Color{229, 229, 229, 255}
		}
	}

	if rect.h.mode == .Hug {
		rect.h = fixed(0)
	}
	apply_paint(style, &rect.paint, fixed_size(rect.base), scope)
}

preview :: proc(text: string, limit: int) -> string {
	text := strings.join(strings.fields(text)[:], " ")
	runes := utf8_runes(text)

	if len(runes) <= limit {
		return text
	}

	truncated := utf8.runes_to_string(runes[:limit - 1])
	return strings.concatenate({truncated, "…"})
}

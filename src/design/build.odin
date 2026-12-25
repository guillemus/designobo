package design

import "core:fmt"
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

// fits_image is whether a layout property means something on an image or an svg.
fits_image :: proc(decl: Decl) -> bool {
	if strings.has_prefix(decl.prop, "padding") do return true

	return decl.prop == "display" && !strings.contains(decl.value, "table")
}

// warn_inert reports properties that a node of this kind cannot show. Text properties on leaves
// that are not text are only reported when an agent targets the node directly.
warn_inert :: proc(node: Node, decls: []Decl, scope: Scope, direct: bool) {
	if is_discard(scope) do return

	for decl in decls {
		value := trim_lower(decl.value)
		is_empty_value :=
			is_zero(value) ||
			value == "none" ||
			value == "normal" ||
			value == "auto" ||
			value == "initial" ||
			value == "transparent"
		if is_empty_value do continue

		group := group_of(decl.prop, decl.value)
		problem, suggestion: string

		switch _ in node {
		case ^Box:
			if group == .Image do problem = "only applies to images"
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
			if (group == .Layout && !fits_image(decl)) || (group == .Text && direct) {
				problem = "has no effect on an image"
			}

		case ^SVG:
			switch {
			case (group == .Layout && !fits_image(decl)) || group == .Image:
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
		style.display == "inline-table" ||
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
		style.percent_padding != {} ||
		len(style.shadows) > 0 ||
		style.bg_image != "" ||
		border_visible(style.outline)
	if has_spacing_or_paint do return true

	bg_color, has_bg_color := style.bg_color.?
	if has_bg_color && bg_color.a > 0 {
		return true
	}

	for side in style.border {
		if border_visible(side) do return true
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
	base.positioning = style.position
	base.percents = {}
	base.percents.inner = style.content_box && style.percent_padding != {}
	absolute := out_of_flow(base.positioning)

	has_offsets :=
		style.left != nil ||
		style.top != nil ||
		style.right != nil ||
		style.bottom != nil ||
		style.percent_insets != {}
	if base.positioning == .Static && has_offsets {
		warn(
			scope,
			"top/left/right/bottom",
			"",
			"offsets only move positioned nodes",
			"add position: relative or absolute, or use padding and gap",
		)
	}

	base.margin = style.margin
	if base.positioning == .Absolute {
		for margin, side in style.absolute_margins {
			if px, ok := margin.?; ok do base.margin.px[side] = px
		}
	}
	for length, side in style.percent_margin {
		if length.percent == 0 do continue
		if px, ok := percent_px(length, edges_base(base^, parent)); ok {
			base.margin.px[side] = px
		} else {
			base.margin.px[side] = length.px
			base.percents.margin[side] = length.percent
		}
	}
	// z-index only orders positioned boxes and the items of a flex box or grid.
	base.z = style.z_index
	if parent.flow && style.position == .Static do base.z = nil
	base.isolate = style.isolate
	if parent.layout == .None && !absolute && base.margin != {} {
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
	if len(base.transforms) == 0 do base.origin = nil
	base.perspective = style.perspective
	base.perspective_origin = style.perspective_origin
	if base.perspective == 0 do base.perspective_origin = nil
	base.backface_hidden = style.backface_hidden
	base.invisible = style.inherit.invisible
	if parent.layout == .None && !absolute && len(base.transforms) > 0 {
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

	if base.positioning != .Static {
		border: Sides
		insets := [4]Maybe(f64){style.top, style.right, style.bottom, style.left}
		if base.positioning == .Absolute {
			border = parent.border
			for &inset, side in insets {
				if absolute, ok := style.absolute_insets[side].?; ok do inset = absolute
				if style.absolute_insets[side] == nil && style.percent_insets[side] != {} {
					inset = nil
				}
			}
		}
		// Those of a sticky box are of what scrolls it, and a grid item's of its cells.
		port_or_cells := base.positioning == .Sticky
		if parent.layout == .Grid && !absolute do port_or_cells = true

		for length, side in style.percent_insets {
			if length.percent == 0 do continue
			if insets[side] != nil && !port_or_cells do continue

			insets[side] = length.px
			base.percents.inset[side] = length.percent
		}

		base.x = offset(insets[3], border[3])
		base.y = offset(insets[0], border[0])
		base.right = offset(insets[1], border[1])
		base.bottom = offset(insets[2], border[2])
	}

	if width, ok := style.width.?; ok {
		base.w = width.size
		base.min_content_w = width.min_content
		base.max_content_w = width.max_content
	}
	if height, ok := style.height.?; ok {
		base.h = height.size
	}
	for trimmed, side in style.text_trim {
		base.text_trim[side] = .None
		if !trimmed do continue

		base.text_trim[side] = .Text
		if style.text_edges[side] != .None do base.text_trim[side] = style.text_edges[side]
	}
	// stretch fills the parent with the margins.
	if width, ok := style.width.?; ok && width.stretch {
		base.w.offset = -(base.margin.px[1] + base.margin.px[3])
	}
	if height, ok := style.height.?; ok && height.stretch {
		base.h.offset = -(base.margin.px[0] + base.margin.px[2])
	}

	// A block container stacks its children like a flex column, but there vertical auto margins
	// are 0 and a child of auto width spans the line before horizontal ones center or push it
	// (margin: 0 auto with a max-width).
	if parent.flow && !absolute {
		base.margin.auto[0] = false
		base.margin.auto[2] = false

		has_horizontal_auto := base.margin.auto[1] || base.margin.auto[3]
		justify := style.justify_self.? or_else parent.align
		if has_horizontal_auto &&
		   justify == .Stretch &&
		   style.width == nil &&
		   base.w.mode == .Hug {
			base.w = SIZE_FILL
		}
	}

	in_grid := parent.layout == .Grid && !absolute
	if absolute && parent.layout == .Grid {
		base.grid_column = style.grid_column
		base.grid_row = style.grid_row
	}
	if in_grid {
		base.grid_column = style.grid_column
		base.grid_row = style.grid_row
		base.justify_self = style.justify_self
		base.safe_justify_self = style.safe_justify_self
		for length, side in style.percent_margin {
			if length.percent == 0 do continue
			if px, ok := percent_px(length, grid_cell_width(base^, parent)); ok {
				base.margin.px[side] = px
				base.percents.margin[side] = 0
			}
		}
	} else if parent.layout != .Grid && (style.grid_column != {} || style.grid_row != {}) {
		warn(
			scope,
			"grid-column/grid-row",
			"",
			"only children of a grid are placed in its cells",
			"put display: grid on the parent",
		)
	}

	main_size := &base.w
	if parent.layout == .Column do main_size = &base.h
	grow, growing := style.grow.?
	base.grow = 0
	base.basis = nil
	base.shrink = nil

	in_flex := !absolute && parent.layout != .None && !in_grid
	if in_flex && !parent.flow {
		basis, has_basis := style.basis.?
		// The layout finds what a percentage basis is of when it isn't known here.
		if has_basis && basis.mode == .Percent && basis.px == 0 {
			base.percents.basis = basis.percent
			basis = Size {
				mode   = .Fixed,
				px     = basis.offset,
				offset = basis.offset,
			}
		}

		switch {
		case growing && grow > 0:
			main_spec := style.height if parent.layout == .Column else style.width
			base.basis = grow_basis(main_size^, main_spec, basis, has_basis)
			if !has_basis && base.basis == nil && main_size.mode == .Percent {
				base.percents.basis = main_size.percent
				base.basis = fixed(main_size.offset)
			}
			// A set size stays as the item's max-content contribution.
			fill := SIZE_FILL
			if main_size.mode == .Fixed do fill.px = main_size.px
			main_size^ = fill
			if grow != 1 do base.grow = grow
		case has_basis:
			// The basis replaces the size while the line is resolved; the size still bounds
			// the item's automatic minimum, as in CSS.
			base.basis = fixed(basis.px) if basis.mode != .Hug else SIZE_HUG
			if base.percents.basis > 0 do base.basis = fixed(basis.offset)
		}
		base.basis_min = has_basis && basis.mode == .Hug && style.basis_min

		if shrink, ok := style.shrink.?; ok && shrink != 1 {
			base.shrink = shrink
		}
	}
	// A frame's root keeps its own, which count where it is placed as a component.
	if parent.layout == .None && !absolute do base.shrink = style.shrink

	if growing && grow > 0 && (!in_flex || parent.flow) {
		warn(
			scope,
			"flex",
			css_format_number(grow),
			"only children of a flex parent can grow",
			"set a width or height",
		)
	}

	base.align_self = style.align_self
	base.safe_align_self = style.safe_align_self
	// In a row, height: stretch is as tall as the line, whose height may come from the others.
	if height, ok := style.height.?; ok && height.stretch && in_flex && !parent.flow {
		if parent.layout == .Row && !parent.wrap {
			base.h = SIZE_HUG
			base.align_self = Align.Stretch
		}
	}
	if align, ok := style.align_self.?; ok && parent.wrap_back && style.self_physical {
		base.align_self = align_opposite(align)
	}
	if parent.flow {
		// Blocks are placed along the line by justify-self, which only inline-level ones ignore.
		base.align_self = nil if parent.inline else style.justify_self
		if absolute {
			base.align_self = style.align_self
			base.justify_self = style.justify_self
		}
	}
	align_set := base.align_self != nil

	// A grid stretches its items on both axes; one sized to its content keeps that size.
	if in_grid {
		width, has_width := style.width.?
		own_width := has_width && width.fit_content && base.justify_self == nil
		if own_width && parent.justify_items == .Stretch {
			base.justify_self = Align.Start
		}

		height, has_height := style.height.?
		own_height := has_height && height.fit_content && !align_set
		if own_height && parent.align == .Stretch {
			base.align_self = Align.Start
		}

		align_set = true
	}

	if !align_set && !absolute && parent.align == .Stretch {
		cross := style.width
		if parent.layout == .Row do cross = style.height

		cross_size, has_cross := cross.?
		if has_cross && cross_size.fit_content {
			base.align_self = Align.Start
			align_set = true
		}
	}

	inline_in_column :=
		parent.inline && !absolute && parent.layout == .Column && base.w.mode != .Fixed
	if !align_set && inline_in_column {
		switch parent.inherit.typo.text_align {
		case .Left, .Justify:
			base.align_self = Align.Start
		case .Center:
			base.align_self = Align.Center
		case .Right:
			base.align_self = Align.End
		}
	}

	if ratio, ok := style.aspect.?; ok {
		base.aspect = ratio
		base.aspect_inner = style.content_box || style.aspect_auto

		// With a ratio, a grid item's normal alignment keeps it: it takes its width, or its height's.
		justify := style.justify_self.? or_else parent.justify_items
		stretched := base.w.mode == .Hug && justify == .Stretch
		if in_grid &&
		   (stretched || base.w.mode != .Hug) &&
		   !align_set_in_grid(style, parent) &&
		   base.h.mode == .Hug {
			base.align_self = Align.Start
		}
		if in_grid && base.justify_self == nil && base.h.mode != .Hug && base.w.mode == .Hug {
			if parent.justify_items == .Stretch do base.justify_self = Align.Start
		}
	}

	// A block container lets a child overflow where a flex column would shrink it, which only one
	// with a set height or that clips can.
	clips := style.clip[0] || style.clip[1]
	set_h := base.h.mode != .Hug || base.aspect > 0 || style.min_h != nil
	if in_flex && parent.flow && base.shrink == nil && (set_h || clips) {
		base.shrink = 0
	}

	// min-width: 0 and min-height: 0 are kept: they turn off a flex item's automatic minimum.
	base.min_w = style.min_w
	base.max_w = style.max_w
	base.min_w_pct = style.min_w_pct
	base.max_w_pct = style.max_w_pct
	base.min_w_offset = style.min_w_offset
	base.max_w_offset = style.max_w_offset
	base.min_h = style.min_h
	base.max_h = style.max_h
	base.content_limits = style.content_limits
	base.percents.min_h = style.percent_min_h.percent
	base.percents.max_h = style.percent_max_h.percent

	opacity, has_opacity := style.opacity.?
	if has_opacity && opacity < 1 {
		base.opacity = round4(opacity)
	}

	base.effects = style.effects
	if mask := strings.trim_space(style.mask_image); mask != "" && lower(mask) != "none" {
		layer := Background_Layer {
			size     = style.mask_size,
			position = style.mask_position,
			repeat   = style.mask_repeat,
		}
		if _, is_url := css_url(mask); is_url {
			warn(
				scope,
				"mask-image",
				mask,
				"masks take a gradient, not an image",
				"use an svg or a lucide icon in the colour you want",
			)
		} else if fill, is_gradient := image_fill(style, mask, layer, scope).(Gradient);
		   is_gradient {
			base.effects.mask = fill
		}
	}
}

// align_set_in_grid is whether a grid item has an alignment of its own or its grid's.
align_set_in_grid :: proc(style: ^Style, parent: Parent_Context) -> bool {
	return style.align_self != nil || parent.align != .Stretch
}

// styles_root is whether an instance's prop joins the style of its component's root, instead of
// placing it.
styles_root :: proc(prop, value: string) -> bool {
	prop := strings.trim_prefix(prop, "-webkit-")
	switch prop {
	case "filter", "backdrop-filter", "mix-blend-mode", "clip-path":
		return true
	case "mask", "mask-image", "mask-size", "mask-position", "mask-repeat":
		return true
	case "perspective", "perspective-origin":
		return true
	case "box-sizing", "list-style-type", "list-style-position", "list-style-image":
		return true
	}

	for longhand in longhands_of(prop) {
		if longhand != prop && styles_root(longhand, "") do return true
	}

	return group_of(prop, value) != .Base
}

// instance_sized reports which sizes an instance's CSS sets; the others are its component's.
instance_sized :: proc(style: ^Style, parent: Parent_Context) -> (bool, bool) {
	grow := style.grow.? or_else 0
	sets_flex_size := style.basis != nil || grow > 0
	grows :=
		!out_of_flow(style.position) && parent.layout != .None && !parent.flow && sets_flex_size
	main_is_width := parent.layout != .Column

	sized_w := style.width != nil || (grows && main_is_width)
	sized_h := style.height != nil || (grows && !main_is_width)

	return sized_w, sized_h
}

fixed_size :: proc(base: Base) -> Maybe(Dimensions) {
	if base.aspect > 0 && !base.aspect_inner {
		if base.w.mode == .Fixed && base.h.mode == .Hug {
			return Dimensions{base.w.px, base.w.px / base.aspect}
		}
		if base.h.mode == .Fixed && base.w.mode == .Hug {
			return Dimensions{base.h.px * base.aspect, base.h.px}
		}
	}

	if base.w.mode != .Fixed || base.h.mode != .Fixed {
		return nil
	}

	return Dimensions{base.w.px, base.h.px}
}

apply_paint :: proc(style: ^Style, paint: ^Paint, size: Maybe(Dimensions), scope: Scope) {
	current := style.inherit.typo.color

	fills: [dynamic]Fill
	paint.fill_clips = {}
	paint.fill_origins = {}
	clips := split_top(style.bg_clip, ',')
	origins := split_top(style.bg_origin, ',')
	color_layer := 0
	if image := strings.trim_space(style.bg_image); image != "" {
		images := split_top(image, ',')
		sizes := split_top(style.bg_size, ',')
		positions := split_top(style.bg_position, ',')
		repeats := split_top(style.bg_repeat, ',')
		positions_x := split_top(style.bg_position_x, ',')
		positions_y := split_top(style.bg_position_y, ',')
		if len(images) > MAX_FILLS {
			warn(
				scope,
				"background-image",
				image,
				fmt.aprintf(
					"backgrounds keep at most %d layers; the top ones were kept",
					MAX_FILLS,
				),
				"",
			)
		}

		for layer, i in images[:min(len(images), MAX_FILLS)] {
			trimmed := strings.trim_space(layer)
			if lower(trimmed) == "none" do continue

			layer_style := Background_Layer {
				size     = cycled(sizes[:], i),
				position = cycled(positions[:], i),
				repeat   = cycled(repeats[:], i),
				x        = cycled(positions_x[:], i),
				y        = cycled(positions_y[:], i),
			}
			if fill := image_fill(style, trimmed, layer_style, scope); fill != nil {
				paint.fill_clips[len(fills)] = background_clip(cycled(clips[:], i))
				paint.fill_origins[len(fills)] = background_origin(cycled(origins[:], i))
				append(&fills, fill)
			}
		}
		color_layer = len(images) - 1
	}

	paint.bg_clip = background_clip(cycled(clips[:], color_layer))
	paint.under = {}
	bg_color, has_bg_color := style.bg_color.?
	if has_bg_color && bg_color.a > 0 {
		if len(fills) > 0 {
			paint.under = bg_color
		} else {
			paint.fill_clips[0] = paint.bg_clip
			append(&fills, Solid{bg_color})
		}
	}

	paint.fill = nil
	paint.layers = nil
	if len(fills) > 0 {
		paint.fill = fills[0]
		for layer in fills[1:] do append(&paint.layers, layer)
	}
	paint.stroke = style_stroke(style, current, scope)
	paint.outline = nil
	stroke, has_stroke := paint.stroke.?
	outline_in_stroke := has_stroke && stroke.align != .Inside
	if border_visible(style.outline) && !outline_in_stroke {
		paint.outline = Outline {
			color  = style.outline.color.? or_else current,
			width  = style.outline.width,
			style  = stroke_style(style.outline.style, "outline-style", scope),
			offset = style.outline_offset,
		}
	}
	corners, corners_y, corners_pct, corners_pct_y := style_corners(style, size, scope)
	paint.radius = corners
	paint.radius_y = corners_y
	paint.radius_pct = corners_pct
	paint.radius_pct_y = corners_pct_y
	paint.shadows = style.shadows
	paint.text_clip = strings.contains(style.bg_clip, "text")
}

background_clip :: proc(value: string) -> Background_Clip {
	switch value {
	case "padding-box":
		return .Padding_Box
	case "content-box":
		return .Content_Box
	}

	return .Border_Box
}

background_origin :: proc(value: string) -> Background_Origin {
	switch value {
	case "border-box":
		return .Border_Box
	case "content-box":
		return .Content_Box
	}

	return .Padding_Box
}

// Background_Layer is what background-size, -position and -repeat give one layer.
Background_Layer :: struct {
	size, position, repeat: string,
	// x and y are background-position-x and -y, which replace that side of position.
	x, y:                   string,
}

layer_moves :: proc(layer: Background_Layer) -> bool {
	return layer.position != "" || layer.x != "" || layer.y != ""
}

// layer_position is a layer's background_position with what replaces one side of it.
layer_position :: proc(
	layer: Background_Layer,
	lengths: Lengths,
) -> (
	fraction: Position,
	offset: [2]f64,
	ok: bool,
) {
	if layer.position != "" {
		fraction, offset = background_position(layer.position, lengths) or_return
	}

	for value, axis in ([2]string{layer.x, layer.y}) {
		if value == "" do continue

		// With the edge offset form, as in right 5px, the other side comes with its keyword too.
		whole := strings.concatenate({"center ", value})
		if axis == 0 do whole = strings.concatenate({value, " center"})
		side, side_offset := background_position(whole, lengths) or_return
		fraction[axis] = side[axis]
		offset[axis] = side_offset[axis]
	}

	return fraction, offset, true
}

// cycled is a list's value for layer i: CSS repeats a short list for the layers past its end.
cycled :: proc(values: []string, i: int) -> string {
	if len(values) == 0 do return ""

	return strings.trim_space(values[i % len(values)])
}

image_fill :: proc(style: ^Style, value: string, layer: Background_Layer, scope: Scope) -> Fill {
	font_size := style.inherit.typo.font_size
	repeat := background_repeat(layer.repeat, scope)

	if src, ok := css_url(value); ok {
		fill := Image_Fill {
			src    = src,
			fit    = .Cover,
			repeat = repeat,
		}
		switch layer.size {
		case "cover":
		case "contain":
			fill.fit = .Contain
		case "100% 100%":
			fill.fit = .Fill
		case:
			size, pct, size_ok := background_size(layer.size, font_size)
			if size_ok {
				fill.sized = true
				fill.size = size
				fill.size_pct = pct
			} else {
				warn(
					scope,
					"background-size",
					layer.size,
					"use cover, contain, auto, or one or two lengths or percentages; cover was used",
					"",
				)
			}
		}

		if layer_moves(layer) {
			lengths := Lengths {
				font_size = font_size,
			}
			position, offset, parsed_ok := layer_position(layer, lengths)
			if parsed_ok {
				fill.position = position
				fill.offset = offset
			} else {
				warn(
					scope,
					"background-position",
					layer.position,
					"use keywords, percentages or lengths, such as right 12px center; the top left corner was used",
					"",
				)
			}
		}

		check_image_url(src, "background-image", scope)
		return fill
	}

	gradient, note, ok := parse_gradient(value, style.inherit.typo.color, font_size)
	if ok {
		if note != "" do warn(scope, "background-image", value, note, "")

		gradient.tile.repeat = repeat
		gradient.tile.position = {{0, true}, {0, true}}
		switch layer.size {
		case "", "auto", "auto auto", "cover", "contain", "100% 100%":
		case:
			size, pct, size_ok := background_size(layer.size, font_size)
			if size_ok {
				gradient.tile.sized = true
				gradient.tile.size = size
				gradient.tile.size_pct = pct
			} else {
				warn(
					scope,
					"background-size",
					layer.size,
					"use auto, or one or two lengths or percentages; auto was used",
					"",
				)
			}
		}

		if layer_moves(layer) {
			position, offset, at_ok := layer_position(layer, Lengths{font_size = font_size})
			if at_ok {
				for axis in 0 ..< 2 {
					gradient.tile.position[axis] = {position[axis] * 100, true}
					if position[axis] == 0 && offset[axis] != 0 {
						gradient.tile.position[axis] = {offset[axis], false}
						offset[axis] = 0
					}
				}
				gradient.tile.offset = offset
			} else {
				warn(
					scope,
					"background-position",
					layer.position,
					"use one or two keywords, percentages or lengths; the top left corner was used",
					"",
				)
			}
		}
		return gradient
	}

	warn(
		scope,
		"background-image",
		value,
		"unsupported background, ignored",
		"use a colour, a linear-, radial- or conic-gradient(), or url()",
	)
	return nil
}

background_repeat :: proc(value: string, scope: Scope) -> [2]bool {
	switch value {
	case "", "repeat", "repeat repeat":
	case "no-repeat", "no-repeat no-repeat":
		return {false, false}
	case "repeat-x", "repeat no-repeat":
		return {true, false}
	case "repeat-y", "no-repeat repeat":
		return {false, true}
	case:
		warn(
			scope,
			"background-repeat",
			value,
			"only repeat, repeat-x, repeat-y and no-repeat are supported; repeat was used",
			"",
		)
	}

	return {true, true}
}

check_image_url :: proc(src, prop: string, scope: Scope) {
	lower_src := lower(src)
	for prefix in ([]string{"https://", "http://", "data:image/", "image:", "/"}) {
		if strings.has_prefix(lower_src, prefix) do return
	}

	warn(
		scope,
		prop,
		src,
		"images need an absolute path or URL",
		"use an absolute file path, or add the image with add-image",
	)
}

style_stroke :: proc(style: ^Style, current: Color, scope: Scope) -> Maybe(Stroke) {
	widths: Sides
	colors: [4]Color
	styles: [4]Stroke_Style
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
		if !border_visible(side) do continue

		if first_visible < 0 do first_visible = i
		visible = true
		widths[i] = side.width
		styles[i] = stroke_style(side.style, "border-style", scope)
	}

	if visible {
		stroke := Stroke {
			color = colors[first_visible],
			width = widths,
			style = styles[first_visible],
		}

		for i in 0 ..< 4 {
			if widths[i] > 0 && colors[i] != colors[first_visible] {
				stroke.side_colors = colors
				break
			}
		}

		for i in 0 ..< 4 {
			if widths[i] > 0 && styles[i] != styles[first_visible] {
				stroke.side_styles = styles
				break
			}
		}

		return stroke
	}

	// A styled border with no width yet keeps its colour and style for a later style to give it one.
	if styled {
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

	// An outline at offset 0 or -width/2 is the stroke, drawn outside or centred; any other is
	// Paint.outline, as are those of more than one ring.
	if !border_visible(style.outline) do return nil

	switch style.outline.style {
	case "double", "groove", "ridge", "inset", "outset":
		return nil
	}

	outline_width := style.outline.width
	align: Stroke_Align
	switch style.outline_offset {
	case 0:
		align = .Outside
	case -outline_width / 2:
		align = .Center
	case:
		return nil
	}

	return Stroke {
		color = style.outline.color.? or_else current,
		width = {outline_width, outline_width, outline_width, outline_width},
		align = align,
		style = stroke_style(style.outline.style, "outline-style", scope),
	}
}

stroke_style :: proc(style, prop: string, scope: Scope) -> Stroke_Style {
	for name, value in STROKE_STYLES {
		if name == style do return value
	}

	warn(scope, prop, style, "not a border style; drawn solid", "")
	return .Solid
}

style_corners :: proc(
	style: ^Style,
	size: Maybe(Dimensions),
	scope: Scope,
) -> (
	radius: Corners,
	radius_y: Corners,
	radius_pct: Corners,
	radius_pct_y: Corners,
) {
	elliptical := false
	for raw, i in style.radius {
		if raw == "" do continue

		parts := split_top(raw, ' ')
		if len(parts) == 0 || len(parts) > 2 {
			warn(scope, "border-radius", raw, "unsupported value, ignored", "use px")
			continue
		}

		if strings.contains(raw, "%") {
			x, x_ok := corner_length(style, parts[0], scope)
			y, y_ok := corner_length(style, parts[len(parts) - 1], scope)
			if !x_ok || !y_ok do continue
			if x == {} || y == {} do continue

			radius[i] = x.px
			radius_pct[i] = x.percent
			if x != y {
				radius_y[i] = y.px
				radius_pct_y[i] = y.percent
			}
			continue
		}

		x, x_ok := corner_px(style, parts[0], size, false, scope)
		y := x
		y_ok := x_ok
		if len(parts) == 2 {
			y, y_ok = corner_px(style, parts[len(parts) - 1], size, true, scope)
		}
		if !x_ok || !y_ok do continue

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
		return radius, radius_y, radius_pct, radius_pct_y
	}

	for i in 0 ..< 4 {
		if radius_y[i] == 0 && radius_pct_y[i] == 0 {
			radius_y[i] = radius[i]
			radius_pct_y[i] = radius_pct[i]
		}
	}
	if radius_pct != {} || radius_pct_y != {} {
		return radius, radius_y, radius_pct, radius_pct_y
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

	return radius, radius_y, radius_pct, radius_pct_y
}

// corner_length is a corner's radius on one axis: px, a percentage of the box, or both in calc().
corner_length :: proc(style: ^Style, raw: string, scope: Scope) -> (Percent_Length, bool) {
	lengths := Lengths {
		font_size = style.inherit.typo.font_size,
	}
	if percent, ok := is_percent(raw); ok do return {percent = max(percent, 0)}, true
	if strings.has_prefix(raw, "calc(") {
		if result, ok := eval_math(raw, lengths.viewport, nil, lengths); ok {
			return {round4(result.percent), round2(result.value)}, true
		}
	}
	if px, ok := lengths_px(lengths, raw); ok do return {px = max(px, 0)}, true

	warn(scope, "border-radius", raw, "unsupported value, ignored", "use px")
	return {}, false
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
			side := box_size.w
			if vertical do side = box_size.h

			return round2(percent / 100 * side), true
		}

		if percent >= 50 do return FULLY_ROUND_RADIUS, true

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
		if style.direction == .Column do box.layout = .Column
	}

	box.align = style.align.? or_else Align.Stretch
	box.justify = style.justify.? or_else Justify.Start
	box.grid = {}

	flex := style_is_flex(style)
	align_content, has_align_content := style.align_content.?
	if !flex && !style_is_grid(style) {
		// A block container only takes align-content, and puts everything it holds together. Its
		// blocks go along the line as justify-items says.
		box.align = style.justify_items.? or_else Align.Stretch
		box.justify = .Start
		#partial switch align_content {
		case .Center, .Space_Around, .Space_Evenly:
			box.justify = .Center
		case .End:
			box.justify = .End
		}
	}

	if style_is_grid(style) {
		box.layout = .Grid
		apply_grid(style, box)
	} else if has_align_content && style.wrap && flex {
		// A wrapping box places its lines like a grid its rows; without align-content they stretch.
		box.grid.align_content = align_content
		if style.wrap_back && style.content_physical {
			box.grid.align_content = justify_opposite(align_content)
		}
	}

	box.wrap = style.wrap && flex
	box.wrap_back = style.wrap_back && box.wrap
	box.reversed = style.reversed && flex
	box.safe_justify = style.safe_justify
	box.safe_content = style.safe_content
	box.safe_align = style.safe_align

	row_gap := style.row_gap.? or_else 0
	column_gap := style.column_gap.? or_else 0

	switch box.layout {
	case .Grid, .Table:

	case .Row:
		box.gap = column_gap
		if box.wrap && row_gap != column_gap do box.grid.row_gap = row_gap

	case .None, .Column:
		// A block container has no gaps.
		if flex do box.gap = row_gap
		if box.wrap && row_gap != column_gap do box.grid.row_gap = column_gap
	}

	if flex || box.layout == .Grid do box.percents.gap = style.percent_gap
	if box.layout == .Column && style.justify_side do box.justify = .Start
	if box.reversed && style.justify_physical do box.justify = justify_opposite(box.justify)
	if box.wrap_back && style.align_physical do box.align = align_opposite(box.align)

	box.padding = padding_of(style, &box.base, parent)
	box.clip = style_clips(style^)
	box.clip_only = box.clip && !style.scroll[0] && !style.scroll[1]
	box.clip_x = box.clip_only && !style.clip[1]
	box.clip_y = box.clip_only && !style.clip[0]
	box.text_style = style.text
	apply_paint(style, &box.paint, fixed_size(box.base), scope)

	// Strokes take no layout space in the renderer, so a CSS border also pads the content.
	border := inside_stroke(box.paint)
	for i in 0 ..< 4 {
		box.padding[i] += border[i]
	}

	if style.content_box do add_padding_to_sizes(&box.base, box.padding, parent)
}

// add_padding_to_sizes turns box-sizing: content-box sizes into the border-box ones nodes have, by
// adding padding (border included) to every set size.
add_padding_to_sizes :: proc(base: ^Base, padding: Sides, parent: Parent_Context) {
	extra_x := padding[1] + padding[3]
	extra_y := padding[0] + padding[2]

	grow :: proc(size: ^Size, extra: f64) {
		switch size.mode {
		case .Fixed:
			size.px = round2(size.px + extra)
		case .Percent:
			size.offset = round2(size.offset + extra)
			if size.lo > 0 do size.lo = round2(size.lo + extra)
			if size.hi > 0 do size.hi = round2(size.hi + extra)
			if size.px > 0 do size.px = round2(size.px + extra)
		case .Fill:
			if size.px > 0 do size.px = round2(size.px + extra)
		case .Hug:
		}
	}
	grow_limit :: proc(limit: ^Maybe(f64), extra: f64) {
		if px, ok := limit.?; ok do limit^ = round2(px + extra)
	}

	grow(&base.w, extra_x)
	grow(&base.h, extra_y)
	grow_limit(&base.min_w, extra_x)
	grow_limit(&base.max_w, extra_x)
	grow_limit(&base.min_h, extra_y)
	grow_limit(&base.max_h, extra_y)
	if base.min_w_pct > 0 do base.min_w_offset = round2(base.min_w_offset + extra_x)
	if base.max_w_pct > 0 do base.max_w_offset = round2(base.max_w_offset + extra_x)

	if basis, ok := base.basis.?; ok && basis.mode == .Fixed {
		extra := extra_y if parent.layout == .Column else extra_x
		base.basis = fixed(round2(basis.px + extra))
	}
}

background_size :: proc(value: string, font_size: f64) -> (size: [2]f64, pct: [2]bool, ok: bool) {
	words := strings.fields(value, context.temp_allocator)
	if len(words) > 2 do return {}, {}, false

	for word, axis in words {
		if word == "auto" do continue

		if percent, is_percent_value := is_percent(word); is_percent_value && percent >= 0 {
			size[axis] = percent / 100
			pct[axis] = true
			continue
		}
		px, px_ok := lengths_px(Lengths{font_size = font_size}, word)
		if !px_ok || px < 0 do return {}, {}, false

		size[axis] = px
	}

	return size, pct, true
}

grow_basis :: proc(
	main_size: Size,
	main_spec: Maybe(Size_Spec),
	basis: Size,
	has_basis: bool,
) -> Maybe(Size) {
	size := main_size
	if has_basis {
		size = basis
	} else if spec, ok := main_spec.?; ok && size.mode == .Percent {
		px, known := spec.px.?
		if !known do return nil
		return fixed(px)
	}

	switch size.mode {
	case .Fixed:
		if size.px > 0 do return fixed(size.px)
	case .Percent:
		if size.px > 0 do return fixed(size.px)
	case .Hug:
		return SIZE_HUG
	case .Fill:
	}

	return nil
}

// grid_cell_width is the width of a grid item's cells, what its percentages are of, when the grid
// knows it.
grid_cell_width :: proc(base: Base, parent: Parent_Context) -> Maybe(f64) {
	if parent.layout != .Grid do return nil

	cells, ok := parent.grid.?
	if !ok do return nil

	return cells_width(cells, base.grid_column)
}

clamp_limits :: proc(px: f64, low, high: Maybe(f64)) -> f64 {
	return max(min(px, high.? or_else px), low.? or_else 0)
}

// inset_sizes are an absolute box's width between its left and right insets, or else its height
// between top and bottom, when its parent's padding box is known.
inset_sizes :: proc(base: Base, parent: Parent_Context) -> (w, h: Maybe(f64)) {
	left, has_left := base.x.?
	right, has_right := base.right.?
	if outer, ok := parent.outer_w.?; ok && has_left && has_right {
		inner := outer - (left - parent.border[3]) - (right - parent.border[1])
		w = max(inner - base.margin.px[1] - base.margin.px[3], 0)
		return
	}

	top, has_top := base.y.?
	bottom, has_bottom := base.bottom.?
	if outer, ok := parent.outer_h.?; ok && has_top && has_bottom {
		inner := outer - (top - parent.border[0]) - (bottom - parent.border[2])
		h = max(inner - base.margin.px[0] - base.margin.px[2], 0)
	}

	return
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

	if style.ellipsis do check_ellipsis(style, true, scope)
	check_font_face(text.typography, scope)
}

// style_max_lines is the line limit the CSS asks for. As in browsers, text-overflow: ellipsis
// only truncates a text that does not wrap and clips its overflow.
style_max_lines :: proc(style: ^Style) -> int {
	if style.line_clamp > 0 do return style.line_clamp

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
	image.fit = style.fit.? or_else image_default_fit(image)
	image.position = style.object_pos.? or_else POSITION_CENTER
	image.offset = style.object_offset

	if image.natural.w > 0 && image.natural.h > 0 {
		image_natural_base(style, &image.base, parent, intrinsic, scope)
	} else {
		apply_base(style, &image.base, parent, scope)
		leaf_percent(style, &image.base)
		parent_width := known_width(image.base, parent)
		fix_leaf_size(
			&image.base,
			intrinsic,
			style.aspect,
			parent_width,
			scope,
			IMAGE_FALLBACK_SIZE,
		)
	}
	apply_paint(style, &image.paint, fixed_size(image.base), scope)

	image.padding = padding_of(style, &image.base, parent) + inside_stroke(image.paint)
	if style.content_box do add_padding_to_sizes(&image.base, image.padding, parent)
}

// image_natural_base places an image whose own size is known, which the layout sizes from it.
image_natural_base :: proc(
	style: ^Style,
	base: ^Base,
	parent: Parent_Context,
	intrinsic: [2]Maybe(f64),
	scope: Scope,
) {
	styled := style^
	styled.aspect = nil
	if width, ok := intrinsic[0].?; ok do styled.width = Size_Spec {
		size = fixed(width),
	}
	if height, ok := intrinsic[1].?; ok do styled.height = Size_Spec {
		size = fixed(height),
	}
	apply_base(&styled, base, parent, scope)
	base.aspect = 0
	if !style.aspect_auto do base.aspect = style.aspect.? or_else 0
	base.aspect_inner = style.content_box

	// A block container or a grid doesn't stretch an image unless told to.
	if out_of_flow(base.positioning) do return

	in_grid := parent.layout == .Grid
	if in_grid && base.justify_self == nil && base.w.mode == .Hug {
		if parent.justify_items == .Stretch do base.justify_self = Align.Start
	}
	if (in_grid && parent.align == .Stretch || parent.flow) && base.align_self == nil {
		base.align_self = Align.Start
	}
}

// edges_base is the width a node's percentages of margin and padding are of, when known: its
// grid cell's, its parent's padding box for an absolute one, else its parent's content box.
edges_base :: proc(base: Base, parent: Parent_Context) -> Maybe(f64) {
	switch {
	case base.positioning == .Fixed:
		return parent.viewport.w
	case base.positioning == .Absolute:
		return parent.outer_w
	case parent.layout == .Grid:
		return grid_cell_width(base, parent)
	}

	return parent.inner_w
}

// padding_of is a style's padding in px. The percentages the layout has to work out go in
// base.percents.
padding_of :: proc(style: ^Style, base: ^Base, parent: Parent_Context) -> Sides {
	padding := style.padding
	for length, side in style.percent_padding {
		if length.percent == 0 do continue

		px, known := percent_px(length, edges_base(base^, parent))
		padding[side] = max(px, 0) if known else length.px
		base.percents.padding[side] = 0 if known else length.percent
	}

	return padding
}

// image_default_fit is the object-fit CSS gives an image, and a video, which it doesn't stretch.
image_default_fit :: proc(image: ^Image) -> Fit {
	if image.video != "" do return .Contain

	return .Fill
}

// leaf_percent turns the percentages of an image into px where its parent's size is known; the
// layout resolves the others.
leaf_percent :: proc(style: ^Style, base: ^Base) {
	sides := [2]struct {
		spec: Maybe(Size_Spec),
		dst:  ^Size,
	}{{style.width, &base.w}, {style.height, &base.h}}

	for side in sides {
		if side.dst.mode != .Percent do continue

		spec, _ := side.spec.?
		if px, ok := spec.px.?; ok do side.dst^ = fixed(px)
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

	// With a percentage on one side, the layout makes the other from the ratio.
	percent_w := base.w.mode == .Percent && base.h.mode == .Hug
	percent_h := base.h.mode == .Percent && base.w.mode == .Hug
	if has_ratio && (percent_w || percent_h) {
		base.aspect = ratio
		return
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
	if rect.w.mode == .Hug && rect.aspect == 0 {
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

	if rect.h.mode == .Hug && rect.aspect == 0 {
		rect.h = fixed(0)
	}
	apply_paint(style, &rect.paint, fixed_size(rect.base), scope)
}

preview :: proc(text: string, limit: int) -> string {
	text := strings.join(strings.fields(text)[:], " ")
	runes := utf8_runes(text)

	if len(runes) <= limit do return text

	truncated := utf8.runes_to_string(runes[:limit - 1])
	return strings.concatenate({truncated, "…"})
}

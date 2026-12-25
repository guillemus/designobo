package design

import "core:fmt"
import "core:slice"
import "core:strings"

// Effects draw a node and its subtree offscreen, then back through CSS filter, mask-image,
// clip-path and mix-blend-mode; backdrop-filter filters what is under it. Each one makes the node
// a stacking context.
Effects :: struct {
	filter:   [dynamic]Filter_Fn,
	backdrop: [dynamic]Filter_Fn,
	blend:    Blend_Mode,
	clip:     Maybe(Clip_Path),
	// A gradient whose alpha masks the node, tiled by mask-size, -position and -repeat.
	mask:     Fill,
}

Filter_Kind :: enum u8 {
	Blur,
	Brightness,
	Contrast,
	Drop_Shadow,
	Grayscale,
	Hue_Rotate,
	Invert,
	Opacity,
	Saturate,
	Sepia,
}

FILTER_NAMES := [Filter_Kind]string {
	.Blur        = "blur",
	.Brightness  = "brightness",
	.Contrast    = "contrast",
	.Drop_Shadow = "drop-shadow",
	.Grayscale   = "grayscale",
	.Hue_Rotate  = "hue-rotate",
	.Invert      = "invert",
	.Opacity     = "opacity",
	.Saturate    = "saturate",
	.Sepia       = "sepia",
}

// Filter_Fn is one CSS filter function: amount is blur's radius in px, hue-rotate's degrees and
// the others' factor; drop-shadow has shadow.
Filter_Fn :: struct {
	kind:   Filter_Kind,
	amount: f64,
	shadow: Shadow,
}

MAX_FILTERS :: 8

Blend_Mode :: enum u8 {
	Normal,
	Multiply,
	Screen,
	Overlay,
	Darken,
	Lighten,
	Color_Dodge,
	Color_Burn,
	Hard_Light,
	Soft_Light,
	Difference,
	Exclusion,
	Hue,
	Saturation,
	Color,
	Luminosity,
	Plus_Lighter,
}

BLEND_NAMES := [Blend_Mode]string {
	.Normal       = "normal",
	.Multiply     = "multiply",
	.Screen       = "screen",
	.Overlay      = "overlay",
	.Darken       = "darken",
	.Lighten      = "lighten",
	.Color_Dodge  = "color-dodge",
	.Color_Burn   = "color-burn",
	.Hard_Light   = "hard-light",
	.Soft_Light   = "soft-light",
	.Difference   = "difference",
	.Exclusion    = "exclusion",
	.Hue          = "hue",
	.Saturation   = "saturation",
	.Color        = "color",
	.Luminosity   = "luminosity",
	.Plus_Lighter = "plus-lighter",
}

Clip_Kind :: enum u8 {
	Inset,
	Circle,
	Ellipse,
	Polygon,
	Path,
	Rect,
	Xywh,
}

// MAX_CLIP_POINTS is how many points a clip-path keeps, its curves' included.
MAX_CLIP_POINTS :: 512

// Clip_Extent is a circle's or ellipse's radius on an axis: a length, or a keyword.
Clip_Extent :: enum u8 {
	Length,
	Closest_Side,
	Farthest_Side,
}

// Clip_Path is a CSS basic shape over the border box.
Clip_Path :: struct {
	kind:    Clip_Kind,
	// inset() and rect(): top, right, bottom, left, rect()'s from the top left corner; xywh(): its
	// values in order. round are their corners in px.
	inset:   [4]Length,
	round:   Corners,
	// circle() uses radius[0]; ellipse() both.
	radius:  [2]Length,
	extent:  [2]Clip_Extent,
	at:      [2]Length,
	points:  [dynamic][2]Length,
	evenodd: bool,
	// path is path()'s data, which points are flattened from, with PATH_BREAK between subpaths.
	path:    string,
}

effects_any :: proc(effects: Effects) -> bool {
	return(
		len(effects.filter) > 0 ||
		len(effects.backdrop) > 0 ||
		effects.blend != .Normal ||
		effects.clip != nil ||
		effects.mask != nil \
	)
}

clone_effects :: proc(effects: Effects) -> Effects {
	effects := effects
	effects.filter = slice.clone_to_dynamic(effects.filter[:])
	effects.backdrop = slice.clone_to_dynamic(effects.backdrop[:])
	effects.mask = clone_fill(effects.mask)
	if clip, ok := effects.clip.?; ok {
		clip.points = slice.clone_to_dynamic(clip.points[:])
		effects.clip = clip
	}
	return effects
}

// parse_filters reads a filter list; none is an empty one.
parse_filters :: proc(
	value: string,
	lengths: Lengths,
	current: Color,
) -> (
	filters: [dynamic]Filter_Fn,
	ok: bool,
) {
	trimmed := strings.trim_space(value)
	if lower(trimmed) == "none" do return nil, true

	rest := trimmed
	for {
		rest = strings.trim_space(rest)
		if rest == "" do break

		open := strings.index_byte(rest, '(')
		if open <= 0 do return nil, false

		depth := 0
		close := -1
		for c, i in rest[open:] {
			if c == '(' do depth += 1
			if c == ')' {
				depth -= 1
				if depth == 0 {
					close = open + i
					break
				}
			}
		}
		if close < 0 do return nil, false

		filter, filter_ok := parse_filter(rest[:close + 1], lengths, current)
		if !filter_ok do return nil, false

		append(&filters, filter)
		rest = rest[close + 1:]
	}

	return filters, len(filters) > 0 && len(filters) <= MAX_FILTERS
}

@(private = "file")
parse_filter :: proc(value: string, lengths: Lengths, current: Color) -> (Filter_Fn, bool) {
	name, args, ok := css_function(value)
	if !ok do return {}, false

	args = strings.trim_space(args)
	for kind in Filter_Kind {
		if lower(name) != FILTER_NAMES[kind] do continue

		filter := Filter_Fn {
			kind = kind,
		}
		switch kind {
		case .Blur:
			if args == "" do return filter, true

			px, px_ok := lengths_px(lengths, args)
			filter.amount = px
			return filter, px_ok && px >= 0

		case .Hue_Rotate:
			if args == "" do return filter, true

			degrees, angle_ok := css_angle(args)
			filter.amount = degrees
			return filter, angle_ok

		case .Drop_Shadow:
			shadows, _, shadow_ok := parse_shadows(args, lengths, current)
			if !shadow_ok || len(shadows) != 1 || shadows[0].inset || shadows[0].spread != 0 {
				return {}, false
			}

			filter.shadow = shadows[0]
			return filter, true

		case .Brightness, .Contrast, .Grayscale, .Invert, .Opacity, .Saturate, .Sepia:
			filter.amount = 1
			if args == "" do return filter, true

			amount, number_ok := css_number(args)
			if percent, is_pct := is_percent(args); is_pct {
				amount = percent / 100
				number_ok = true
			}
			if !number_ok || amount < 0 do return {}, false

			capped := kind == .Grayscale || kind == .Invert || kind == .Opacity || kind == .Sepia
			filter.amount = min(amount, 1) if capped else amount
			return filter, true
		}
	}

	return {}, false
}

// css_angle reads deg, turn, rad or grad, and a bare 0.
css_angle :: proc(value: string) -> (f64, bool) {
	value := lower(strings.trim_space(value))
	units := [?]struct {
		suffix: string,
		scale:  f64,
	}{{"deg", 1}, {"grad", 0.9}, {"rad", 57.29577951308232}, {"turn", 360}}

	for unit in units {
		if !strings.has_suffix(value, unit.suffix) do continue

		number, ok := css_number(value[:len(value) - len(unit.suffix)])
		return number * unit.scale, ok
	}

	number, ok := css_number(value)
	return 0, ok && number == 0
}

filters_css :: proc(filters: []Filter_Fn) -> string {
	if len(filters) == 0 do return "none"

	parts: [dynamic]string
	for filter in filters {
		name := FILTER_NAMES[filter.kind]
		switch filter.kind {
		case .Blur:
			append(&parts, fmt.aprintf("%s(%s)", name, css_px(filter.amount)))
		case .Hue_Rotate:
			append(&parts, fmt.aprintf("%s(%sdeg)", name, css_format_number(filter.amount)))
		case .Drop_Shadow:
			shadow := filter.shadow
			append(
				&parts,
				fmt.aprintf(
					"%s(%s %s %s %s)",
					name,
					css_px(shadow.x),
					css_px(shadow.y),
					css_px(shadow.blur),
					color_css(shadow.color),
				),
			)
		case .Brightness, .Contrast, .Grayscale, .Invert, .Opacity, .Saturate, .Sepia:
			append(&parts, fmt.aprintf("%s(%s)", name, css_format_number(filter.amount)))
		}
	}

	return strings.join(parts[:], " ")
}

parse_blend :: proc(value: string) -> (Blend_Mode, bool) {
	for mode in Blend_Mode {
		if lower(strings.trim_space(value)) == BLEND_NAMES[mode] do return mode, true
	}

	return .Normal, false
}

// parse_clip_path reads inset(), circle(), ellipse() and polygon(), with an optional
// border-box after; none is nil.
parse_clip_path :: proc(value: string, lengths: Lengths) -> (result: Maybe(Clip_Path), ok: bool) {
	trimmed := lower(strings.trim_space(value))
	if trimmed == "none" do return nil, true
	if strings.has_prefix(trimmed, "path(") do return parse_clip_data(value)

	if strings.has_suffix(trimmed, "border-box") {
		trimmed = strings.trim_space(trimmed[:len(trimmed) - len("border-box")])
	}

	name, args, is_function := css_function(trimmed)
	if !is_function do return nil, false

	length :: proc(word: string, lengths: Lengths) -> (Length, bool) {
		if percent, ok := is_percent(word); ok do return {percent, true}, true

		px, ok := lengths_px(lengths, word)
		return {px, false}, ok
	}

	clip := Clip_Path {
		at = {{50, true}, {50, true}},
	}
	switch name {
	case "inset", "rect", "xywh":
		clip.kind = .Inset
		shape, round, has_round := cut_word(args, "round")
		words := split_top(shape, ' ')
		if len(words) == 0 || len(words) > 4 do return nil, false
		if name != "inset" && len(words) != 4 do return nil, false
		if name == "rect" {
			clip.kind = .Rect
			for word, i in words {
				if word != "auto" do continue

				words[i] = "0%"
				if i == 1 || i == 2 do words[i] = "100%"
			}
		}
		if name == "xywh" do clip.kind = .Xywh

		sides: [4]string
		switch len(words) {
		case 1:
			sides = {words[0], words[0], words[0], words[0]}
		case 2:
			sides = {words[0], words[1], words[0], words[1]}
		case 3:
			sides = {words[0], words[1], words[2], words[1]}
		case 4:
			sides = {words[0], words[1], words[2], words[3]}
		}
		for side, i in sides {
			clip.inset[i] = length(side, lengths) or_return
		}

		if has_round {
			radii := strings.fields(round)
			if len(radii) == 0 || len(radii) > 4 do return nil, false

			corners: [4]f64
			for radius, i in radii {
				corners[i], ok = lengths_px(lengths, radius)
				if !ok do return nil, false
			}
			switch len(radii) {
			case 1:
				clip.round = corners[0]
			case 2:
				clip.round = {corners[0], corners[1], corners[0], corners[1]}
			case 3:
				clip.round = {corners[0], corners[1], corners[2], corners[1]}
			case 4:
				clip.round = corners
			}
		}

	case "circle", "ellipse":
		clip.kind = .Circle if name == "circle" else .Ellipse
		clip.extent = {.Closest_Side, .Closest_Side}
		shape, at, has_at := cut_word(args, "at")
		words := strings.fields(shape)
		axes := 1 if clip.kind == .Circle else 2
		if len(words) != 0 && len(words) != axes do return nil, false

		for word, i in words {
			switch word {
			case "closest-side":
				clip.extent[i] = .Closest_Side
			case "farthest-side":
				clip.extent[i] = .Farthest_Side
			case:
				clip.extent[i] = .Length
				clip.radius[i] = length(word, lengths) or_return
			}
		}

		if has_at {
			clip.at = gradient_position(strings.fields(at), lengths) or_return
		}

	case "polygon":
		clip.kind = .Polygon
		points := split_top(args, ',')
		if len(points) > 0 {
			first := strings.fields(points[0])
			if len(first) == 1 && (first[0] == "evenodd" || first[0] == "nonzero") {
				clip.evenodd = first[0] == "evenodd"
				ordered_remove(&points, 0)
			}
		}
		if len(points) < 3 do return nil, false

		for point in points {
			words := strings.fields(point)
			if len(words) != 2 do return nil, false

			x := length(words[0], lengths) or_return
			y := length(words[1], lengths) or_return
			append(&clip.points, [2]Length{x, y})
		}

	case:
		return nil, false
	}

	return clip, true
}

// parse_clip_data reads path(), whose data keeps its case.
@(private = "file")
parse_clip_data :: proc(value: string) -> (Maybe(Clip_Path), bool) {
	name, args, is_function := css_function(value)
	if !is_function || lower(name) != "path" do return nil, false

	clip := Clip_Path {
		kind = .Path,
	}
	data := strings.trim_space(args)
	rule, after, has_rule := cut(data, ",")
	switch lower(strings.trim_space(rule)) {
	case "evenodd":
		clip.evenodd = has_rule
		data = after
	case "nonzero":
		data = after
	}
	data = strings.trim(strings.trim_space(data), `"'`)

	points, ok := path_points(data)
	if !ok || len(points) > MAX_CLIP_POINTS do return nil, false

	clip.path = data
	for point in points {
		append(&clip.points, [2]Length{{point.x, false}, {point.y, false}})
	}
	return clip, true
}

// cut_word splits value around a whole word.
@(private = "file")
cut_word :: proc(value, word: string) -> (before, after: string, found: bool) {
	words := strings.fields(value)
	for w, i in words {
		if w != word do continue

		return strings.join(words[:i], " "), strings.join(words[i + 1:], " "), true
	}

	return value, "", false
}

clip_path_css :: proc(clip: Clip_Path) -> string {
	length :: proc(value: Length) -> string {
		if value.percent do return fmt.aprintf("%s%%", css_format_number(value.value))
		return css_px(value.value)
	}
	extent :: proc(clip: Clip_Path, axis: int) -> string {
		switch clip.extent[axis] {
		case .Closest_Side:
			return "closest-side"
		case .Farthest_Side:
			return "farthest-side"
		case .Length:
		}
		return length(clip.radius[axis])
	}
	at :: proc(clip: Clip_Path) -> string {
		return fmt.aprintf("at %s %s", length(clip.at[0]), length(clip.at[1]))
	}

	switch clip.kind {
	case .Inset, .Rect, .Xywh:
		name := "inset"
		if clip.kind == .Rect do name = "rect"
		if clip.kind == .Xywh do name = "xywh"
		sides := fmt.aprintf(
			"%s %s %s %s",
			length(clip.inset[0]),
			length(clip.inset[1]),
			length(clip.inset[2]),
			length(clip.inset[3]),
		)
		if clip.round == {} do return fmt.aprintf("%s(%s)", name, sides)

		return fmt.aprintf(
			"%s(%s round %s %s %s %s)",
			name,
			sides,
			css_px(clip.round[0]),
			css_px(clip.round[1]),
			css_px(clip.round[2]),
			css_px(clip.round[3]),
		)
	case .Circle:
		return fmt.aprintf("circle(%s %s)", extent(clip, 0), at(clip))
	case .Ellipse:
		return fmt.aprintf("ellipse(%s %s %s)", extent(clip, 0), extent(clip, 1), at(clip))
	case .Path:
		if clip.evenodd do return fmt.aprintf("path(evenodd, %s)", quote_css(clip.path))
		return fmt.aprintf("path(%s)", quote_css(clip.path))
	case .Polygon:
		points: [dynamic]string
		if clip.evenodd do append(&points, "evenodd")
		for point in clip.points {
			append(&points, fmt.aprintf("%s %s", length(point[0]), length(point[1])))
		}
		return fmt.aprintf("polygon(%s)", strings.join(points[:], ", "))
	}

	return "none"
}

// effects_css writes what effects set.
effects_css :: proc(decls: ^[dynamic]Decl, effects: Effects) {
	if len(effects.filter) > 0 {
		append(decls, Decl{"filter", filters_css(effects.filter[:])})
	}
	if len(effects.backdrop) > 0 {
		append(decls, Decl{"backdrop-filter", filters_css(effects.backdrop[:])})
	}
	if effects.blend != .Normal {
		append(decls, Decl{"mix-blend-mode", BLEND_NAMES[effects.blend]})
	}
	if clip, ok := effects.clip.?; ok {
		append(decls, Decl{"clip-path", clip_path_css(clip)})
	}
	if effects.mask != nil {
		images, sizes, positions, repeats: [dynamic]string
		tiled: bool
		fill_layer_css(effects.mask, &images, &sizes, &positions, &repeats, &tiled)
		append(decls, Decl{"mask-image", images[0]})
		if tiled {
			append(decls, Decl{"mask-size", sizes[0]})
			append(decls, Decl{"mask-position", positions[0]})
			append(decls, Decl{"mask-repeat", repeats[0]})
		}
	}
}

MAX_TEXT_SHADOWS :: 4

// Text_Shadows are CSS text-shadow, the first on top.
Text_Shadows :: struct {
	count:   int,
	shadows: [MAX_TEXT_SHADOWS]Shadow,
}

parse_text_shadows :: proc(
	value: string,
	lengths: Lengths,
	current: Color,
) -> (
	Text_Shadows,
	bool,
) {
	shadows, _, ok := parse_shadows(value, lengths, current)
	if !ok || len(shadows) > MAX_TEXT_SHADOWS do return {}, false

	out: Text_Shadows
	for shadow in shadows {
		if shadow.inset || shadow.spread != 0 do return {}, false

		out.shadows[out.count] = shadow
		out.count += 1
	}
	return out, true
}

text_shadows_css :: proc(shadows: Text_Shadows) -> string {
	if shadows.count == 0 do return "none"

	parts: [dynamic]string
	shadows := shadows
	for shadow in shadows.shadows[:shadows.count] {
		append(
			&parts,
			fmt.aprintf(
				"%s %s %s %s",
				css_px(shadow.x),
				css_px(shadow.y),
				css_px(shadow.blur),
				color_css(shadow.color),
			),
		)
	}
	return strings.join(parts[:], ", ")
}

package renderer

import "base:runtime"
import "core:math"
import "core:strings"

// What the inspector shows for a selection, read from the drawn documents so selecting asks the
// server nothing. Values are written like the HTML format writes the document's CSS (the server's
// get_html), which is what the inspector's fields post back (designFieldStyles in
// internal/server/handlers_design_panels.go). A field the selected nodes disagree on, or that only
// some of them have, is mixed. Typography shows, and edits, the selection's texts: those selected
// and those inside selected boxes, as Figma does.

Field :: enum u8 {
	Name,
	X,
	Y,
	W,
	Wmode,
	H,
	Hmode,
	Opacity,
	Flex_Direction,
	Gap,
	Padding_Top,
	Padding_Right,
	Padding_Bottom,
	Padding_Left,
	Align_Items,
	Justify_Content,
	Flex_Wrap,
	Overflow,
	Object_Fit,
	Background_Color,
	Border_Radius,
	Stroke_Color,
	Stroke_Width,
	Shadow_X,
	Shadow_Y,
	Shadow_Blur,
	Shadow_Spread,
	Shadow_Color,
	Color,
	Font_Family,
	Font_Weight,
	Font_Size,
	Line_Height,
	Letter_Spacing,
	Text_Align,
	Text,
}

// The keys of $_design_props.v and .m: the fields' CSS names with '_' for '-'.
FIELD_KEYS := [Field]string {
	.Name             = "name",
	.X                = "x",
	.Y                = "y",
	.W                = "w",
	.Wmode            = "wmode",
	.H                = "h",
	.Hmode            = "hmode",
	.Opacity          = "opacity",
	.Flex_Direction   = "flex_direction",
	.Gap              = "gap",
	.Padding_Top      = "padding_top",
	.Padding_Right    = "padding_right",
	.Padding_Bottom   = "padding_bottom",
	.Padding_Left     = "padding_left",
	.Align_Items      = "align_items",
	.Justify_Content  = "justify_content",
	.Flex_Wrap        = "flex_wrap",
	.Overflow         = "overflow",
	.Object_Fit       = "object_fit",
	.Background_Color = "background_color",
	.Border_Radius    = "border_radius",
	.Stroke_Color     = "stroke_color",
	.Stroke_Width     = "stroke_width",
	.Shadow_X         = "shadow_x",
	.Shadow_Y         = "shadow_y",
	.Shadow_Blur      = "shadow_blur",
	.Shadow_Spread    = "shadow_spread",
	.Shadow_Color     = "shadow_color",
	.Color            = "color",
	.Font_Family      = "font_family",
	.Font_Weight      = "font_weight",
	.Font_Size        = "font_size",
	.Line_Height      = "line_height",
	.Letter_Spacing   = "letter_spacing",
	.Text_Align       = "text_align",
	.Text             = "text",
}

// The fields of the inspector's Typography, which go to the selection's texts.
TYPOGRAPHY :: bit_set[Field] {
	.Color,
	.Font_Family,
	.Font_Weight,
	.Font_Size,
	.Line_Height,
	.Letter_Spacing,
	.Text_Align,
}

Node_Values :: struct {
	set:    bit_set[Field],
	values: [Field]string,
}

inspect_out: strings.Builder

// `ids` are node ids separated by '\n'. Writes the selection's inspector props as JSON at
// selection_out() and returns its byte length.
selection_info :: proc "c" (ids: [^]u8, size: i32) -> i32 {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	write_selection(string(ids[:size]))
	return i32(strings.builder_len(inspect_out))
}

selection_out :: proc "c" () -> rawptr {
	return raw_data(inspect_out.buf)
}

write_selection :: proc(ids: string) {
	b := &inspect_out
	strings.builder_reset(b)
	alloc := context.temp_allocator

	nodes := make([dynamic]string, 0, 8, alloc)
	names := make([dynamic]string, 0, 8, alloc)
	values := make([dynamic]Node_Values, 0, 8, alloc)
	text_nodes := make([dynamic]string, 0, 8, alloc)
	text_values := make([dynamic]Node_Values, 0, 8, alloc)
	texts_listed := make(map[string]struct{}, 16, alloc)
	all_root, placed, boxes, painted, svgs, images := true, true, true, true, true, true
	stroke, shadow, rich := true, true, false
	kind: Maybe(Node_Kind)
	mixed_kind := false
	icon: Maybe(string)
	fills: bit_set[Fill_Kind]
	more_shadows := 0
	first: Node_Ref

	// A set: marquees select thousands of nodes.
	listed := make(map[string]struct{}, 16, alloc)
	rest := ids
	for id in strings.split_lines_iterator(&rest) {
		ref, found := st.node_ids[id]
		if !found || id in listed {
			continue
		}
		listed[id] = {}
		fr := &st.frames[ref.frame]
		n := &fr.nodes[ref.node]
		root := ref.node == 0

		v := node_values(fr, int(ref.node), alloc)
		if len(nodes) == 0 {
			first = ref
		}
		append(&nodes, id)
		append(&names, v.values[.Name])
		append(&values, v)

		if k, ok := kind.?; ok && k != n.kind {
			mixed_kind = true
		}
		kind = n.kind
		all_root = all_root && root
		placed = placed && (root || n.absolute)
		boxes = boxes && n.kind == .Box
		svgs = svgs && n.kind == .Svg
		images = images && n.kind == .Image
		is_painted := n.kind == .Box || n.kind == .Rect || n.kind == .Image
		painted = painted && is_painted
		node_icon := layer_icon(fr, int(ref.node))
		if prev, ok := icon.?; ok && prev != node_icon {
			node_icon = "frame"
		}
		icon = node_icon
		if n.kind == .Text {
			rich = n.span_count > 0
		}
		if is_painted {
			fills += {n.fill_kind}
			stroke = stroke && n.stroke_width > 0
			shadow = shadow && n.shadow_count > 0
		}
		more_shadows = n.shadow_count > 1 ? int(n.shadow_count) - 1 : 0

		for j in int(ref.node) ..< int(n.end) {
			if fr.nodes[j].kind != .Text {
				continue
			}
			text_id := str_get(fr, fr.nodes[j].id)
			if text_id in texts_listed {
				continue
			}
			texts_listed[text_id] = {}
			append(&text_nodes, text_id)
			append(&text_values, j == int(ref.node) ? v : node_values(fr, j, alloc))
		}
	}
	if len(nodes) != 1 {
		more_shadows = 0
	}

	type_name := ""
	if k, ok := kind.?; ok && !mixed_kind {
		type_name = NODE_KIND_NAMES[k]
	}
	label := "Mixed"
	switch {
	case len(nodes) > 0 && all_root:
		label = "Frame"
	case type_name == "svg":
		label = "SVG"
	case type_name != "":
		label = strings.concatenate({strings.to_upper(type_name[:1], alloc), type_name[1:]}, alloc)
	}
	fill := ""
	if card(fills) == 1 {
		for f in fills {
			fill = FILL_KIND_NAMES[f]
		}
	}

	strings.write_string(b, `{"nodes":`)
	json_strings(b, nodes[:])
	strings.write_string(b, `,"names":`)
	json_strings(b, names[:])
	strings.write_string(b, `,"text_nodes":`)
	json_strings(b, text_nodes[:])
	strings.write_string(b, `,"title":`)
	if len(nodes) == 1 {
		json_string(b, names[0])
	} else {
		title := strings.builder_make(alloc)
		strings.write_int(&title, len(nodes))
		strings.write_string(&title, " layers")
		json_string(b, strings.to_string(title))
	}
	strings.write_string(b, `,"type":`)
	json_string(b, type_name)
	strings.write_string(b, `,"label":`)
	json_string(b, label)
	strings.write_string(b, `,"icon":`)
	json_string(b, icon.? or_else "frame")
	strings.write_string(b, `,"fill":`)
	json_string(b, fill)
	has := len(nodes) > 0
	flags := [?]struct {
		key: string,
		on:  bool,
	} {
		{"frame", has && all_root},
		{"placed", has && placed},
		{"boxes", has && boxes},
		{"painted", has && painted},
		{"texts", len(text_nodes) > 0},
		{"svgs", has && svgs},
		{"images", has && images},
		{"stroke", has && stroke},
		{"shadow", has && shadow},
		{"rich", rich},
	}
	for f in flags {
		strings.write_string(b, `,"`)
		strings.write_string(b, f.key)
		strings.write_string(b, f.on ? `":true` : `":false`)
	}
	strings.write_string(b, `,"more_shadows":`)
	strings.write_int(b, more_shadows)

	// One node's laid-out box in its parent (the frame's on the canvas), for the inspector's
	// read-only values. The box is always an object, so signals bound to its keys stay bound.
	strings.write_string(b, `,"box":`)
	if len(nodes) == 1 {
		layout_dirty_frames()
		fr := &st.frames[first.frame]
		i := int(first.node)
		box := fr.nodes[i].box
		if i != 0 {
			p := fr.nodes[parent_of(fr, i)].box
			box.x -= p.x
			box.y -= p.y
		} else {
			box.x, box.y = f32(fr.x), f32(fr.y)
		}
		strings.write_byte(b, '{')
		keys := [4]string{`"x":`, `,"y":`, `,"w":`, `,"h":`}
		nums := [4]f32{box.x, box.y, box.w, box.h}
		for k in 0 ..< 4 {
			strings.write_string(b, keys[k])
			svg_num(b, nums[k])
		}
		strings.write_byte(b, '}')
	} else {
		strings.write_string(b, `{"x":"","y":"","w":"","h":""}`)
	}

	// Every key is written, so a selection's props replace the last one's whole.
	mixed: bit_set[Field]
	strings.write_string(b, `,"v":{`)
	for field in Field {
		if field != min(Field) {
			strings.write_byte(b, ',')
		}
		json_string(b, FIELD_KEYS[field])
		strings.write_byte(b, ':')
		from := values[:]
		if field in TYPOGRAPHY && len(text_nodes) > 0 {
			from = text_values[:]
		}
		value, shared := shared_value(from, field)
		if !shared {
			mixed += {field}
			value = ""
		}
		json_string(b, value)
	}
	strings.write_string(b, `},"m":{`)
	for field in Field {
		if field != min(Field) {
			strings.write_byte(b, ',')
		}
		json_string(b, FIELD_KEYS[field])
		strings.write_string(b, field in mixed ? ":true" : ":false")
	}
	strings.write_string(b, "}}")
}

// The scene JSON's node types, as design.TypeOf (internal/design/tree.go) writes them.
NODE_KIND_NAMES := [Node_Kind]string {
	.Box   = "box",
	.Rect  = "rect",
	.Text  = "text",
	.Image = "image",
	.Svg   = "svg",
}

ALIGN_ITEMS := [Align]string {
	.Start    = "flex-start",
	.Center   = "center",
	.End      = "flex-end",
	.Stretch  = "stretch",
	.Baseline = "baseline",
}

JUSTIFY_CONTENT := [Justify]string {
	.Start         = "flex-start",
	.Center        = "center",
	.End           = "flex-end",
	.Space_Between = "space-between",
	.Space_Around  = "space-around",
	.Space_Evenly  = "space-evenly",
}

OBJECT_FIT := [Image_Fit]string {
	.Cover   = "cover",
	.Contain = "contain",
	.Fill    = "fill",
}

TEXT_ALIGN := [Text_Align]string {
	.Left   = "left",
	.Center = "center",
	.Right  = "right",
}

FILL_KIND_NAMES := [Fill_Kind]string {
	.None     = "none",
	.Solid    = "solid",
	.Gradient = "gradient",
	.Image    = "image",
}

// The first node's value, and whether every node has the same one. A field no node has is
// shared and empty.
shared_value :: proc(values: []Node_Values, field: Field) -> (string, bool) {
	if len(values) == 0 {
		return "", true
	}
	has := false
	for v in values {
		has = has || field in v.set
	}
	if !has {
		return "", true
	}
	first := values[0]
	if field not_in first.set {
		return "", false
	}
	for v in values[1:] {
		if field not_in v.set || v.values[field] != first.values[field] {
			return "", false
		}
	}
	return first.values[field], true
}

// node_values is what the inspector shows for one node.
node_values :: proc(fr: ^Frame, i: int, alloc: runtime.Allocator) -> (v: Node_Values) {
	n := &fr.nodes[i]
	put :: proc(v: ^Node_Values, field: Field, value: string) {
		v.set += {field}
		v.values[field] = value
	}
	num :: proc(x: f32, alloc: runtime.Allocator) -> string {
		b := strings.builder_make(alloc)
		svg_num(&b, x)
		return strings.to_string(b)
	}

	put(&v, .Name, layer_name(fr, n))
	put(&v, .Opacity, num(math.round(n.opacity * 100), alloc))
	if i == 0 {
		put(&v, .Name, str_get(fr, fr.name))
		put(&v, .X, num64(math.round(fr.x), alloc))
		put(&v, .Y, num64(math.round(fr.y), alloc))
	} else if n.absolute {
		border := inside_stroke(&fr.nodes[parent_of(fr, i)])
		put(&v, .X, .Left in n.anchors ? num(n.x - border[3], alloc) : "")
		put(&v, .Y, .Top in n.anchors ? num(n.y - border[0], alloc) : "")
	}

	sizes := [2]struct {
		size, mode: Field,
		px:         f32,
		m:          Size_Mode,
	}{{.W, .Wmode, n.w, n.w_mode}, {.H, .Hmode, n.h, n.h_mode}}
	for s in sizes {
		switch s.m {
		case .Fixed:
			put(&v, s.size, num(s.px, alloc))
			put(&v, s.mode, "fixed")
		case .Hug:
			put(&v, s.size, "")
			put(&v, s.mode, "hug")
		case .Fill:
			put(&v, s.size, "")
			put(&v, s.mode, "fill")
		}
	}

	switch n.kind {
	case .Box:
		box_values(&v, fr, n, alloc)
		put(&v, .Flex_Direction, n.layout == .Row ? "row" : "column")
		put(&v, .Gap, num(n.gap, alloc))
		border := inside_stroke(n)
		sides := [4]Field{.Padding_Top, .Padding_Right, .Padding_Bottom, .Padding_Left}
		for side, k in sides {
			put(&v, side, num(max(n.padding[k] - border[k], 0), alloc))
		}
		put(&v, .Align_Items, ALIGN_ITEMS[n.align])
		put(&v, .Justify_Content, JUSTIFY_CONTENT[n.justify])
		put(&v, .Flex_Wrap, n.wrap ? "wrap" : "")
		put(&v, .Overflow, n.clip && i != 0 ? "hidden" : "")
	case .Rect:
		box_values(&v, fr, n, alloc)
	case .Image:
		box_values(&v, fr, n, alloc)
		put(&v, .Object_Fit, OBJECT_FIT[n.fit])
	case .Text:
		put(&v, .Color, hex(n.fill, alloc))
		put(&v, .Font_Family, str_get(fr, n.family))
		weight := i32(400)
		if int(n.font) < len(st.styles) {
			weight = st.styles[n.font].weight
		}
		wb := strings.builder_make(alloc)
		strings.write_int(&wb, int(weight))
		put(&v, .Font_Weight, strings.to_string(wb))
		put(&v, .Font_Size, num(n.font_size, alloc))
		put(&v, .Line_Height, n.line_height > 0 ? num(n.line_height, alloc) : "normal")
		put(&v, .Letter_Spacing, num(n.letter_spacing, alloc))
		put(&v, .Text_Align, TEXT_ALIGN[n.text_align])
		put(&v, .Text, n.source.len > 0 ? str_get(fr, n.source) : str_get(fr, n.text))
	case .Svg:
		color := Color{0, 0, 0, 255}
		if n.svg >= 0 && int(n.svg) < len(st.svgs) {
			color = st.svgs[n.svg].color
		}
		put(&v, .Color, hex(color, alloc))
	}
	return v
}

box_values :: proc(v: ^Node_Values, fr: ^Frame, n: ^Node, alloc: runtime.Allocator) {
	put :: proc(v: ^Node_Values, field: Field, value: string) {
		v.set += {field}
		v.values[field] = value
	}
	if n.fill_kind == .Solid {
		put(v, .Background_Color, hex(n.fill, alloc))
	}
	put(v, .Border_Radius, join_numbers(n.radius, alloc))
	if n.stroke_width > 0 {
		put(v, .Stroke_Color, hex(n.stroke, alloc))
		put(v, .Stroke_Width, join_numbers(n.stroke_widths, alloc))
	}
	if n.shadow_count > 0 {
		s := fr.shadows[n.shadow_first]
		fields := [4]Field{.Shadow_X, .Shadow_Y, .Shadow_Blur, .Shadow_Spread}
		nums := [4]f32{s.x, s.y, s.blur, s.spread}
		for f, k in fields {
			b := strings.builder_make(alloc)
			svg_num(&b, nums[k])
			put(v, f, strings.to_string(b))
		}
		put(v, .Shadow_Color, hex(s.color, alloc))
	}
}

// One number when all four are equal, else the four.
join_numbers :: proc(q: [4]f32, alloc: runtime.Allocator) -> string {
	b := strings.builder_make(alloc)
	if q[0] == q[1] && q[1] == q[2] && q[2] == q[3] {
		svg_num(&b, q[0])
		return strings.to_string(b)
	}
	for x, k in q {
		if k > 0 {
			strings.write_byte(&b, ' ')
		}
		svg_num(&b, x)
	}
	return strings.to_string(b)
}

num64 :: proc(x: f64, alloc: runtime.Allocator) -> string {
	b := strings.builder_make(alloc)
	strings.write_i64(&b, i64(x))
	return strings.to_string(b)
}

// Lowercase #rrggbb, with the alpha when it isn't opaque.
hex :: proc(c: Color, alloc: runtime.Allocator) -> string {
	digits := "0123456789abcdef"
	b := strings.builder_make(alloc)
	strings.write_byte(&b, '#')
	count := c.a == 255 ? 3 : 4
	for k in 0 ..< count {
		strings.write_byte(&b, digits[c[k] >> 4])
		strings.write_byte(&b, digits[c[k] & 15])
	}
	return strings.to_string(b)
}

// The widths of an inside stroke, which the scene keeps in the node's padding and offsets.
inside_stroke :: proc(n: ^Node) -> [4]f32 {
	if n.stroke_width <= 0 || n.stroke_align != .Inside {
		return {}
	}
	return n.stroke_widths
}

// The parent's index without waiting for layout's link_parents: the nearest node before i whose
// subtree holds it.
parent_of :: proc(fr: ^Frame, i: int) -> int {
	for j := i - 1; j >= 0; j -= 1 {
		if int(fr.nodes[j].end) > i {
			return j
		}
	}
	return 0
}

json_strings :: proc(b: ^strings.Builder, list: []string) {
	strings.write_byte(b, '[')
	for s, k in list {
		if k > 0 {
			strings.write_byte(b, ',')
		}
		json_string(b, s)
	}
	strings.write_byte(b, ']')
}

json_string :: proc(b: ^strings.Builder, s: string) {
	digits := "0123456789abcdef"
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(b, `\"`)
		case '\\':
			strings.write_string(b, `\\`)
		case '\n':
			strings.write_string(b, `\n`)
		case '\r':
			strings.write_string(b, `\r`)
		case '\t':
			strings.write_string(b, `\t`)
		case 0 ..< 0x20:
			strings.write_string(b, `\u00`)
			strings.write_byte(b, digits[c >> 4])
			strings.write_byte(b, digits[c & 15])
		case:
			strings.write_byte(b, c)
		}
	}
	strings.write_byte(b, '"')
}

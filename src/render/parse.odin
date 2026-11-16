package renderer

import "core:encoding/json"
import "core:mem"
import "core:slice"
import "core:strconv"
import "core:strings"

// Streaming reader over the scene JSON: values go straight into frame arrays, with no
// generic value tree and no allocation per token. The tokenizer only knows strict JSON, which is
// what the server stores, so it is a few branches per byte.
Reader :: struct {
	data:      string,
	pos:       int, // first byte after the current token
	kind:      Token,
	text:      string, // current token: a string's contents without quotes, a number's digits
	escaped:   bool, // the current string has backslash escapes
	fr:        ^Frame,
	err:       string,
	scratch:   mem.Allocator,
	// Span styles may reference node fields that come later in the object, so they are
	// resolved when the node closes.
	span_meta: [dynamic]Span_Meta,
}

Token :: enum u8 {
	EOF,
	Invalid,
	Open_Brace,
	Close_Brace,
	Open_Bracket,
	Close_Bracket,
	Colon,
	Comma,
	String,
	Number,
	True,
	False,
	Null,
}

Span_Meta :: struct {
	family:     string,
	source:     string, // the span's text before textTransform
	weight:     i32, // 0 = inherit
	italic:     i8, // -1 = inherit
	has_color:  bool,
	color:      Color,
	decoration: Text_Deco,
	features:   Maybe(string), // nil = inherit
}

reader_make :: proc(data: string, fr: ^Frame) -> Reader {
	scratch := mem.dynamic_arena_allocator(&st.parse_arena)
	r := Reader {
		data      = data,
		fr        = fr,
		scratch   = scratch,
		span_meta = make([dynamic]Span_Meta, 0, 0, scratch),
	}
	advance(&r)
	return r
}

advance :: proc(r: ^Reader) {
	data := r.data
	i := r.pos
	for i < len(data) && (data[i] == ' ' || data[i] == '\n' || data[i] == '\r' || data[i] == '\t') {
		i += 1
	}
	if i >= len(data) {
		r.kind, r.pos = .EOF, i
		return
	}
	start := i
	switch data[i] {
	case '{':
		r.kind = .Open_Brace
		i += 1
	case '}':
		r.kind = .Close_Brace
		i += 1
	case '[':
		r.kind = .Open_Bracket
		i += 1
	case ']':
		r.kind = .Close_Bracket
		i += 1
	case ':':
		r.kind = .Colon
		i += 1
	case ',':
		r.kind = .Comma
		i += 1
	case '"':
		i += 1
		escaped := false
		for i < len(data) && data[i] != '"' {
			if data[i] == '\\' {
				escaped = true
				i += 1
			}
			i += 1
		}
		if i >= len(data) {
			r.kind, r.pos = .Invalid, i
			return
		}
		r.kind, r.text, r.escaped = .String, data[start + 1:i], escaped
		i += 1
	case '-', '0' ..= '9':
		i += 1
		for i < len(data) {
			switch data[i] {
			case '0' ..= '9', '.', 'e', 'E', '+', '-':
				i += 1
				continue
			}
			break
		}
		r.kind, r.text = .Number, data[start:i]
	case 't':
		r.kind, i = literal(data[start:], "true", .True), start + 4
	case 'f':
		r.kind, i = literal(data[start:], "false", .False), start + 5
	case 'n':
		r.kind, i = literal(data[start:], "null", .Null), start + 4
	case:
		r.kind = .Invalid
	}
	r.pos = min(i, len(data))
}

literal :: #force_inline proc(rest, word: string, kind: Token) -> Token {
	return kind if strings.has_prefix(rest, word) else .Invalid
}

// Consumes a comma; false at the end of the object or array.
comma :: #force_inline proc(r: ^Reader) -> bool {
	if r.kind != .Comma {
		return false
	}
	advance(r)
	return true
}

fail :: proc(r: ^Reader, msg: string) -> bool {
	if r.err == "" {
		r.err = msg
	}
	return false
}

expect :: proc(r: ^Reader, kind: Token) -> bool {
	if r.kind != kind {
		return fail(r, "scene: unexpected token")
	}
	advance(r)
	return true
}

peek :: #force_inline proc(r: ^Reader) -> Token {
	return r.kind
}

read_string :: proc(r: ^Reader) -> (string, bool) {
	if r.kind != .String {
		return "", fail(r, "scene: expected string")
	}
	inner, escaped := r.text, r.escaped
	advance(r)
	if !escaped {
		return inner, true
	}
	quoted := r.data[mem.ptr_sub(raw_data(inner), raw_data(r.data)) - 1:][:len(inner) + 2]
	s, err := json.unquote_string({kind = .String, text = quoted}, .JSON, r.scratch)
	if err != nil {
		return "", fail(r, "scene: bad string escape")
	}
	return s, true
}

read_number :: proc(r: ^Reader) -> (f32, bool) {
	if r.kind != .Number {
		return 0, fail(r, "scene: expected number")
	}
	text := r.text
	advance(r)
	// Most numbers in a scene are small integers (sizes, padding, weights).
	if len(text) <= 9 {
		v, neg := 0, text[0] == '-'
		digits := text[1:] if neg else text
		integer := len(digits) > 0
		for c in transmute([]u8)digits {
			if c < '0' || c > '9' {
				integer = false
				break
			}
			v = v * 10 + int(c - '0')
		}
		if integer {
			return f32(-v if neg else v), true
		}
	}
	v, ok := strconv.parse_f64(text)
	if !ok {
		return 0, fail(r, "scene: bad number")
	}
	return f32(v), true
}

read_bool :: proc(r: ^Reader) -> (bool, bool) {
	#partial switch r.kind {
	case .True:
		advance(r)
		return true, true
	case .False:
		advance(r)
		return false, true
	}
	return false, fail(r, "scene: expected boolean")
}

read_color :: proc(r: ^Reader) -> (c: Color, ok: bool) {
	s := read_string(r) or_return
	c, ok = parse_color(s)
	if !ok {
		return {}, fail(r, "scene: bad color")
	}
	return c, true
}

skip :: proc(r: ^Reader) -> bool {
	#partial switch peek(r) {
	case .Open_Brace:
		advance(r)
		for peek(r) != .Close_Brace {
			expect(r, .String) or_return
			expect(r, .Colon) or_return
			skip(r) or_return
			if !comma(r) {
				break
			}
		}
		return expect(r, .Close_Brace)
	case .Open_Bracket:
		advance(r)
		for peek(r) != .Close_Bracket {
			skip(r) or_return
			if !comma(r) {
				break
			}
		}
		return expect(r, .Close_Bracket)
	case .String, .Number, .True, .False, .Null:
		advance(r)
		return true
	}
	return fail(r, "scene: malformed value")
}

// Calls `field` for every key of the object at the cursor.
read_object :: proc(r: ^Reader, data: rawptr, field: proc(r: ^Reader, key: string, data: rawptr) -> bool) -> bool {
	expect(r, .Open_Brace) or_return
	for peek(r) != .Close_Brace {
		key := read_string(r) or_return
		expect(r, .Colon) or_return
		if peek(r) == .Null && key != "fill" {
			advance(r)
		} else {
			field(r, key, data) or_return
		}
		if !comma(r) {
			break
		}
	}
	return expect(r, .Close_Brace)
}

read_array :: proc(r: ^Reader, data: rawptr, item: proc(r: ^Reader, index: int, data: rawptr) -> bool) -> bool {
	expect(r, .Open_Bracket) or_return
	i := 0
	for peek(r) != .Close_Bracket {
		item(r, i, data) or_return
		i += 1
		if !comma(r) {
			break
		}
	}
	return expect(r, .Close_Bracket)
}

// Accepts a number or an array of 1, 2 or 4 numbers (CSS shorthand order).
read_quad :: proc(r: ^Reader) -> (q: [4]f32, ok: bool) {
	if peek(r) != .Open_Bracket {
		v := read_number(r) or_return
		return {v, v, v, v}, true
	}
	vals: [4]f32
	n := 0
	expect(r, .Open_Bracket) or_return
	for peek(r) != .Close_Bracket {
		v := read_number(r) or_return
		if n < 4 {
			vals[n] = v
		}
		n += 1
		if !comma(r) {
			break
		}
	}
	expect(r, .Close_Bracket) or_return
	switch n {
	case 1:
		return {vals[0], vals[0], vals[0], vals[0]}, true
	case 2:
		return {vals[0], vals[1], vals[0], vals[1]}, true
	case 3:
		return {vals[0], vals[1], vals[2], vals[1]}, true
	case 4:
		return vals, true
	}
	return {}, fail(r, "scene: expected 1 to 4 numbers")
}

// A percentage comes back as a fraction in pct, with the node hugging until layout resolves it.
// Like read_quad, where a value may also be "auto".
read_margin :: proc(r: ^Reader) -> (q: [4]f32, auto: bit_set[0 ..< 4;u8], ok: bool) {
	vals: [4]f32
	autos: [4]bool
	n := 0
	read_one :: proc(r: ^Reader, v: ^f32, auto: ^bool) -> bool {
		if peek(r) == .String {
			s := read_string(r) or_return
			auto^ = s == "auto"
			return auto^ || fail(r, "scene: margin must be a number or \"auto\"")
		}
		v^ = read_number(r) or_return
		return true
	}
	if peek(r) != .Open_Bracket {
		read_one(r, &vals[0], &autos[0]) or_return
		n = 1
	} else {
		expect(r, .Open_Bracket) or_return
		for peek(r) != .Close_Bracket {
			v: f32
			a: bool
			read_one(r, &v, &a) or_return
			if n < 4 {
				vals[n], autos[n] = v, a
			}
			n += 1
			if !comma(r) {
				break
			}
		}
		expect(r, .Close_Bracket) or_return
	}
	// CSS shorthand order: 1 to 4 values.
	order: [4]int
	switch n {
	case 1:
		order = {0, 0, 0, 0}
	case 2:
		order = {0, 1, 0, 1}
	case 3:
		order = {0, 1, 2, 1}
	case 4:
		order = {0, 1, 2, 3}
	case:
		return {}, {}, fail(r, "scene: margin takes 1 to 4 values")
	}
	for side in 0 ..< 4 {
		q[side] = vals[order[side]]
		if autos[order[side]] {
			auto += {side}
		}
	}
	return q, auto, true
}

// A number of px, or a percentage string returned as a fraction with pct set.
read_length :: proc(r: ^Reader) -> (v: f32, pct: bool, ok: bool) {
	if peek(r) == .String {
		s := read_string(r) or_return
		if strings.has_suffix(s, "%") {
			if p, parsed := strconv.parse_f32(s[:len(s) - 1]); parsed {
				return p / 100, true, true
			}
		}
		return 0, false, fail(r, "scene: length must be a number or a percentage")
	}
	v = read_number(r) or_return
	return v, false, true
}

// ["translate", x, y], ["scale", x, y], ["rotate", deg, 0] or ["skew", deg, deg].
read_transform_fn :: proc(r: ^Reader) -> (f: Transform_Fn, ok: bool) {
	expect(r, .Open_Bracket) or_return
	k := read_enum(r, {"translate", "scale", "rotate", "skew"}) or_return
	f.kind = Transform_Kind(k)
	for axis in 0 ..< 2 {
		if !comma(r) {
			return f, fail(r, "scene: transform takes [name, x, y]")
		}
		v, pct := read_length(r) or_return
		f.v[axis] = v
		if pct {
			f.pct += {axis}
		}
	}
	expect(r, .Close_Bracket) or_return
	return f, true
}

// A grid track as the server writes it (internal/design/grid.go): 240 for px, "1fr", "auto",
// "50%", [min, max] for minmax, or {"autoFill": track}.
read_track :: proc(r: ^Reader) -> (t: Track, ok: bool) {
	switch peek(r) {
	case .Open_Brace:
		read_object(r, &t, proc(r: ^Reader, key: string, data: rawptr) -> bool {
			t := (^Track)(data)
			repeat: Track_Repeat
			switch key {
			case "autoFill":
				repeat = .Fill
			case "autoFit":
				repeat = .Fit
			case:
				return fail(r, "scene: a repeated track is {\"autoFill\": track} or {\"autoFit\": track}")
			}
			t^ = read_track(r) or_return
			t.repeat = repeat
			return true
		}) or_return
		return t, true
	case .Open_Bracket:
		expect(r, .Open_Bracket) or_return
		t.min = read_track_size(r) or_return
		if !comma(r) {
			return {}, fail(r, "scene: minmax takes 2 sizes")
		}
		t.max = read_track_size(r) or_return
		expect(r, .Close_Bracket) or_return
		return t, true
	case .EOF, .Invalid, .Close_Brace, .Close_Bracket, .Colon, .Comma, .String, .Number, .True, .False, .Null:
	}
	size := read_track_size(r) or_return
	return {min = size, max = size}, true
}

read_track_size :: proc(r: ^Reader) -> (size: Track_Size, ok: bool) {
	if peek(r) != .String {
		return {.Px, read_number(r) or_return}, true
	}
	s := read_string(r) or_return
	switch s {
	case "auto":
		return {.Auto, 0}, true
	case "min-content":
		return {.Min_Content, 0}, true
	case "max-content":
		return {.Max_Content, 0}, true
	}
	unit, number := Track_Unit.Fr, s
	switch {
	case strings.has_suffix(s, "fr"):
		number = s[:len(s) - 2]
	case strings.has_suffix(s, "%"):
		unit, number = .Percent, s[:len(s) - 1]
	case:
		return {}, fail(r, "scene: a track size is px, %, fr, auto, min-content or max-content")
	}
	v, parsed := strconv.parse_f32(number)
	if !parsed || v < 0 {
		return {}, fail(r, "scene: bad track size")
	}
	return {unit, unit == .Percent ? v / 100 : v}, true
}

read_tracks :: proc(r: ^Reader) -> (tracks: Track_Range, ok: bool) {
	first := len(r.fr.tracks)
	read_array(r, nil, proc(r: ^Reader, _: int, _: rawptr) -> bool {
		t := read_track(r) or_return
		append(&r.fr.tracks, t)
		return true
	}) or_return
	return {u32(first), u32(len(r.fr.tracks) - first)}, true
}

// CSS grid-column or grid-row as {"start", "end", "span"}: start line, end line, span.
read_grid_place :: proc(r: ^Reader) -> (p: [3]i16, ok: bool) {
	read_object(r, &p, proc(r: ^Reader, key: string, data: rawptr) -> bool {
		p := (^[3]i16)(data)
		k: int
		switch key {
		case "start":
			k = 0
		case "end":
			k = 1
		case "span":
			k = 2
		case:
			return skip(r)
		}
		p[k] = i16(clamp(read_number(r) or_return, -1000, 1000))
		return true
	}) or_return
	return p, true
}

read_size :: proc(r: ^Reader) -> (v: f32, mode: Size_Mode, pct: f32, ok: bool) {
	if peek(r) == .String {
		s := read_string(r) or_return
		switch s {
		case "hug":
			return 0, .Hug, 0, true
		case "fill":
			return 0, .Fill, 0, true
		}
		if strings.has_suffix(s, "%") {
			if p, parsed := strconv.parse_f32(s[:len(s) - 1]); parsed && p >= 0 {
				return 0, .Hug, p / 100, true
			}
		}
		return 0, .Fixed, 0, fail(r, "scene: size must be a number, a percentage, \"hug\" or \"fill\"")
	}
	v = read_number(r) or_return
	return v, .Fixed, 0, true
}

// Unknown values fall back to the first (default) name so newer documents still render.
read_enum :: proc(r: ^Reader, names: []string) -> (v: int, ok: bool) {
	s := read_string(r) or_return
	s = strings.trim_prefix(s, "flex-")
	for name, i in names {
		if s == name {
			return i, true
		}
	}
	return 0, true
}

// The CSS shorthand as the design engine writes it: "underline double #ff0000 2px".
read_decoration :: proc(r: ^Reader) -> (d: Text_Deco, ok: bool) {
	s := read_string(r) or_return
	for part in strings.split_iterator(&s, " ") {
		switch part {
		case "underline":
			d.lines += {.Underline}
		case "line-through":
			d.lines += {.Line_Through}
		case "overline":
			d.lines += {.Overline}
		case "solid":
			d.style = .Solid
		case "double":
			d.style = .Double
		case "dotted":
			d.style = .Dotted
		case "dashed":
			d.style = .Dashed
		case "wavy":
			d.style = .Wavy
		case:
			if strings.has_suffix(part, "px") {
				d.thickness = f32(strconv.parse_f64(part[:len(part) - 2]) or_else 0)
			} else if c, is_color := parse_color(part); is_color {
				d.color, d.has_color = c, true
			}
		}
	}
	return d, true
}

parse_scene :: proc(data: string, out: ^[dynamic]Frame, background: ^Color) -> string {
	Ctx :: struct {
		out:        ^[dynamic]Frame,
		background: ^Color,
	}
	r := reader_make(data, nil)
	ctx := Ctx{out, background}
	read_object(&r, &ctx, proc(r: ^Reader, key: string, data: rawptr) -> bool {
		ctx := (^Ctx)(data)
		switch key {
		case "background":
			ctx.background^ = read_color(r) or_return
			return true
		case "frames":
			return read_array(r, ctx.out, proc(r: ^Reader, _: int, data: rawptr) -> bool {
				out := (^[dynamic]Frame)(data)
				append(out, frame_make(context.allocator))
				r.fr = &out[len(out) - 1]
				return read_node(r, true)
			})
		}
		return skip(r)
	})
	return r.err
}

parse_frame_json :: proc(data: string, fr: ^Frame) -> string {
	r := reader_make(data, fr)
	read_node(&r, true)
	return r.err
}

parse_node_json :: proc(data: string, fr: ^Frame) -> string {
	r := reader_make(data, fr)
	read_node(&r, false)
	if r.err == "" && str_get(fr, fr.nodes[0].id) == "" {
		return "node_replace: node needs an id"
	}
	return r.err
}

Node_Ctx :: struct {
	index:      int,
	is_frame:   bool,
	has_w:      bool,
	has_h:      bool,
	hug_w:      bool, // a frame that fits its content on that axis, as instances of it do
	hug_h:      bool,
	fill_set:   bool,
	color_set:  bool, // `color` key: text color, or currentColor for svg
	color:      Color,
	has_spans:  bool,
	meta_first: int,
	svg:        string,
	family:     string,
	weight:     i32,
	italic:     bool,
	row_gap:    bool,
}

read_node :: proc(r: ^Reader, is_frame: bool) -> bool {
	fr := r.fr
	index := len(fr.nodes)
	append(
		&fr.nodes,
		Node {
			kind        = .Box,
			w_mode      = .Hug,
			h_mode      = .Hug,
			opacity     = 1,
			font_size   = 16,
			line_height = 0, // normal
			fill        = {0, 0, 0, 255},
			max_w       = max(f32),
			max_h       = max(f32),
			image       = -1,
			image_pos   = {0.5, 0.5},
			svg         = -1,
			origin      = {0.5, 0.5},
			origin_pct  = {0, 1},
			xf          = XFORM_IDENTITY,
		},
	)
	c := Node_Ctx {
		index    = index,
		is_frame = is_frame,
		family   = "Inter",
		weight   = 400,
	}

	read_object(
		r,
		&c,
		proc(r: ^Reader, key: string, data: rawptr) -> bool {
			c := (^Node_Ctx)(data)
			fr := r.fr
			// Children append to fr.nodes, so re-take the pointer after every field.
			n := &fr.nodes[c.index]
			switch key {
			case "id":
				s := read_string(r) or_return
				n.id = str_put(fr, s)
			case "name":
				s := read_string(r) or_return
				n.name = str_put(fr, s)
				if c.is_frame {
					fr.name = str_put(fr, s)
				}
			case "type":
				k := read_enum(r, slice.enumerated_array(&NODE_KIND_NAMES)) or_return
				n.kind = Node_Kind(k)
			case "x", "left":
				n.x = read_number(r) or_return
				n.anchors += {.Left}
				if c.is_frame {
					fr.x = f64(n.x)
					n.x = 0
				}
			case "y", "top":
				n.y = read_number(r) or_return
				n.anchors += {.Top}
				if c.is_frame {
					fr.y = f64(n.y)
					n.y = 0
				}
			case "right":
				n.right = read_number(r) or_return
				n.anchors += {.Right}
			case "bottom":
				n.bottom = read_number(r) or_return
				n.anchors += {.Bottom}
			case "w":
				n.w, n.w_mode, n.pct_w = read_size(r) or_return
				c.has_w = true
			case "h":
				n.h, n.h_mode, n.pct_h = read_size(r) or_return
				c.has_h = true
			case "grow":
				n.grow = read_number(r) or_return
			case "hugW":
				c.hug_w = read_bool(r) or_return
			case "hugH":
				c.hug_h = read_bool(r) or_return
			case "minW":
				n.min_w = read_number(r) or_return
				n.min_w_set = true
			case "maxW":
				n.max_w = read_number(r) or_return
			case "minH":
				n.min_h = read_number(r) or_return
			case "maxH":
				n.max_h = read_number(r) or_return
			case "layout":
				k := read_enum(r, {"none", "row", "column", "grid"}) or_return
				n.layout = Layout_Mode(k)
			case "gap":
				n.gap = read_number(r) or_return
			case "padding":
				n.padding = read_quad(r) or_return
			case "margin":
				n.margin, n.margin_auto = read_margin(r) or_return
			case "z":
				n.z = i32(read_number(r) or_return)
				n.z_set = true
			case "isolate":
				n.isolate = read_bool(r) or_return
			case "rowGap":
				n.row_gap = read_number(r) or_return
				c.row_gap = true
			case "columns":
				n.cols = read_tracks(r) or_return
			case "rows":
				n.rows = read_tracks(r) or_return
			case "autoRows":
				n.auto_row = read_track(r) or_return
			case "justifyItems":
				k := read_enum(r, {"start", "center", "end", "stretch", "baseline"}) or_return
				n.justify_items = Align(k)
			case "alignContent":
				k := read_enum(
					r,
					{"start", "center", "end", "space-between", "space-around", "space-evenly"},
				) or_return
				n.align_content = Justify(k)
				n.align_content_set = true
			case "gridColumn":
				n.grid_col = read_grid_place(r) or_return
			case "gridRow":
				n.grid_row = read_grid_place(r) or_return
			case "justifySelf":
				k := read_enum(r, {"auto", "start", "center", "end", "stretch", "baseline"}) or_return
				n.justify_self = Align_Self(k)
			case "transform":
				n.transform_first = u32(len(fr.transforms))
				read_array(r, rawptr(uintptr(c.index)), proc(r: ^Reader, _: int, data: rawptr) -> bool {
					f := read_transform_fn(r) or_return
					append(&r.fr.transforms, f)
					r.fr.nodes[int(uintptr(data))].transform_count += 1
					return true
				}) or_return
			case "origin":
				expect(r, .Open_Bracket) or_return
				for axis in 0 ..< 2 {
					if axis > 0 && !comma(r) {
						return fail(r, "scene: origin takes [x, y]")
					}
					v, pct := read_length(r) or_return
					n.origin[axis] = v
					n.origin_pct = pct ? n.origin_pct + {axis} : n.origin_pct - {axis}
				}
				expect(r, .Close_Bracket) or_return
			case "align":
				k := read_enum(r, {"start", "center", "end", "stretch", "baseline"}) or_return
				n.align = Align(k)
			case "alignSelf":
				k := read_enum(r, {"auto", "start", "center", "end", "stretch", "baseline"}) or_return
				n.align_self = Align_Self(k)
			case "justify":
				k := read_enum(
					r,
					{"start", "center", "end", "space-between", "space-around", "space-evenly"},
				) or_return
				n.justify = Justify(k)
			case "wrap":
				n.wrap = read_bool(r) or_return
			case "absolute":
				n.absolute = read_bool(r) or_return
			case "clip":
				n.clip = read_bool(r) or_return
			case "opacity":
				n.opacity = read_number(r) or_return
			case "radius":
				n.radius = read_quad(r) or_return
			case "fill":
				c.fill_set = true
				read_fill(r, c.index) or_return
			case "color":
				c.color = read_color(r) or_return
				c.color_set = true
			case "stroke":
				read_object(r, rawptr(uintptr(c.index)), proc(r: ^Reader, key: string, data: rawptr) -> bool {
					n := &r.fr.nodes[int(uintptr(data))]
					switch key {
					case "color":
						n.stroke = read_color(r) or_return
					case "colors":
						n.stroke_multi = true
						read_array(r, data, proc(r: ^Reader, i: int, data: rawptr) -> bool {
							c := read_color(r) or_return
							if i < 4 {
								r.fr.nodes[int(uintptr(data))].stroke_colors[i] = c
							}
							return true
						}) or_return
					case "width":
						w := read_quad(r) or_return
						n.stroke_widths = w
						n.stroke_width = max(w[0], w[1], w[2], w[3])
						n.stroke_sides = w[0] != w[1] || w[1] != w[2] || w[2] != w[3]
					case "align":
						k := read_enum(r, {"inside", "center", "outside"}) or_return
						n.stroke_align = Stroke_Align(k)
					case "style":
						k := read_enum(r, {"solid", "dashed", "dotted"}) or_return
						n.stroke_style = Stroke_Style(k)
					case:
						return skip(r)
					}
					return true
				}) or_return
			case "shadows":
				n.shadow_first = u32(len(fr.shadows))
				read_array(r, rawptr(uintptr(c.index)), proc(r: ^Reader, _: int, data: rawptr) -> bool {
					append(&r.fr.shadows, Shadow{color = {0, 0, 0, 64}})
					r.fr.nodes[int(uintptr(data))].shadow_count += 1
					return read_object(r, nil, proc(r: ^Reader, key: string, _: rawptr) -> bool {
						s := &r.fr.shadows[len(r.fr.shadows) - 1]
						switch key {
						case "x":
							s.x = read_number(r) or_return
						case "y":
							s.y = read_number(r) or_return
						case "blur":
							s.blur = read_number(r) or_return
						case "spread":
							s.spread = read_number(r) or_return
						case "inset":
							s.inset = read_bool(r) or_return
						case "color":
							s.color = read_color(r) or_return
						case:
							return skip(r)
						}
						return true
					})
				}) or_return
			case "text":
				s := read_string(r) or_return
				if !c.has_spans {
					n.text = str_put(fr, s)
				}
			case "source":
				s := read_string(r) or_return
				if !c.has_spans {
					n.source = str_put(fr, s)
				}
			case "spans":
				read_spans(r, c) or_return
			case "nowrap":
				n.nowrap = read_bool(r) or_return
			case "maxLines":
				n.max_lines = u16(clamp(read_number(r) or_return, 0, 65535))
			case "decoration":
				n.decoration = read_decoration(r) or_return
			case "fontFamily":
				c.family = read_string(r) or_return
			case "fontWeight":
				c.weight = i32(read_number(r) or_return)
			case "italic":
				c.italic = read_bool(r) or_return
			case "fontSize":
				n.font_size = read_number(r) or_return
			case "lineHeight":
				n.line_height = read_number(r) or_return
			case "letterSpacing":
				n.letter_spacing = read_number(r) or_return
			case "fontFeatures":
				n.features = feature_intern(read_string(r) or_return)
			case "direction":
				k := read_enum(r, {"auto", "ltr", "rtl"}) or_return
				n.direction = Text_Dir(k)
			case "textAlign":
				s := read_string(r) or_return
				switch s {
				case "center":
					n.text_align = .Center
				case "right", "end":
					n.text_align = .Right
				case:
					n.text_align = .Left
				}
			case "src":
				s := read_string(r) or_return
				n.image = i32(image_intern(s))
			case "fit":
				k := read_enum(r, {"cover", "contain", "fill"}) or_return
				n.fit = Image_Fit(k)
			case "position":
				q := read_quad(r) or_return
				n.image_pos = {q[0], q[1]}
			case "svg":
				c.svg = read_string(r) or_return
			case "children":
				read_array(r, nil, proc(r: ^Reader, _: int, _: rawptr) -> bool {
					return read_node(r, false)
				}) or_return
			case:
				return skip(r)
			}
			return true
		},
	) or_return

	n := &fr.nodes[index]
	n.end = u32(len(fr.nodes))
	if is_frame {
		n.kind = .Box
		if !c.has_w {
			n.w_mode, n.w = .Fixed, 1440
		}
		if !c.fill_set && !c.color_set {
			n.fill_kind, n.fill = .Solid, {255, 255, 255, 255}
			c.fill_set = true
		}
		n.clip = true
		if c.hug_w {
			n.w_mode = .Hug
		}
		if c.hug_h {
			n.h_mode = .Hug
		}
	}
	if c.color_set && n.kind != .Svg {
		n.fill, n.fill_kind = c.color, .Solid
		c.fill_set = true
	}
	switch n.kind {
	case .Text:
		n.font = u16(font_intern(c.family, c.weight, c.italic))
		n.family = str_put(fr, c.family)
		if !c.fill_set {
			n.fill_kind = .Solid
		}
		resolve_spans(r, &c, n)
	case .Rect, .Image, .Svg:
		if !c.has_w {
			n.w_mode = .Fixed
		}
		if !c.has_h {
			n.h_mode = .Fixed
		}
		if n.kind != .Rect && !c.fill_set {
			n.fill_kind = .None
		}
		if n.kind == .Svg && c.svg != "" {
			n.svg = i32(svg_intern(c.svg, c.color_set ? c.color : Color{0, 0, 0, 255}))
		}
	case .Box:
		if !c.fill_set {
			n.fill_kind = .None
		}
	}
	if n.stroke_multi {
		n.stroke_sides = true
	}
	if n.stroke_sides {
		n.stroke_align = .Inside
	}
	if !c.row_gap {
		n.row_gap = n.gap
	}
	return r.err == ""
}

// Span texts go into the pool back to back, so the node's text is their concatenation and the
// plain-text paths (measuring, breaking) work unchanged.
read_spans :: proc(r: ^Reader, c: ^Node_Ctx) -> bool {
	fr := r.fr
	n := &fr.nodes[c.index]
	c.has_spans = true
	c.meta_first = len(r.span_meta)
	n.span_first = u32(len(fr.spans))
	n.span_count = 0
	n.text = {u32(len(fr.strings)), 0}
	read_array(r, c, proc(r: ^Reader, _: int, data: rawptr) -> bool {
		c := (^Node_Ctx)(data)
		fr := r.fr
		at := u32(len(fr.strings)) - fr.nodes[c.index].text.off
		append(&fr.spans, Span{start = at, end = at})
		append(&r.span_meta, Span_Meta{italic = -1})
		fr.nodes[c.index].span_count += 1
		return read_object(r, nil, proc(r: ^Reader, key: string, _: rawptr) -> bool {
			fr := r.fr
			sp := &fr.spans[len(fr.spans) - 1]
			m := &r.span_meta[len(r.span_meta) - 1]
			switch key {
			case "text":
				s := read_string(r) or_return
				str_put(fr, s)
				sp.end = sp.start + u32(len(s))
			case "fontWeight":
				m.weight = i32(read_number(r) or_return)
			case "italic":
				b := read_bool(r) or_return
				m.italic = b ? 1 : 0
			case "fontFamily":
				m.family = read_string(r) or_return
			case "source":
				m.source = read_string(r) or_return
			case "color":
				m.color = read_color(r) or_return
				m.has_color = true
			case "decoration":
				m.decoration = read_decoration(r) or_return
			case "fontFeatures":
				m.features = read_string(r) or_return
			case:
				return skip(r)
			}
			return true
		})
	}) or_return
	n = &fr.nodes[c.index]
	n.text.len = u32(len(fr.strings)) - n.text.off
	n.source = {}

	metas := r.span_meta[c.meta_first:]
	transformed := false
	for m in metas {
		transformed = transformed || m.source != ""
	}
	if transformed {
		// A copy: appending to the pool may move it.
		text := strings.clone(str_get(fr, n.text), mem_scratch())
		off := len(fr.strings)
		for sp, i in fr.spans[n.span_first:][:n.span_count] {
			if metas[i].source != "" {
				append(&fr.strings, metas[i].source)
			} else {
				append(&fr.strings, text[sp.start:sp.end])
			}
		}
		n = &fr.nodes[c.index]
		n.source = {u32(off), u32(len(fr.strings) - off)}
	}
	return true
}

resolve_spans :: proc(r: ^Reader, c: ^Node_Ctx, n: ^Node) {
	if !c.has_spans {
		return
	}
	spans := r.fr.spans[n.span_first:][:n.span_count]
	metas := r.span_meta[c.meta_first:][:n.span_count]
	for &sp, i in spans {
		m := metas[i]
		family := m.family != "" ? m.family : c.family
		weight := m.weight != 0 ? m.weight : c.weight
		italic := m.italic >= 0 ? m.italic == 1 : c.italic
		sp.font = u16(font_intern(family, weight, italic))
		sp.color = m.has_color ? m.color : n.fill
		// CSS decorations propagate to descendants and cannot be removed by them.
		sp.decoration = m.decoration.lines != {} ? m.decoration : n.decoration
		sp.decoration.lines += n.decoration.lines
		sp.features = n.features
		if f, ok := m.features.?; ok {
			sp.features = feature_intern(f)
		}
	}
}

Fill_Ctx :: struct {
	index:    int,
	kind:     string,
	src:      string,
	fit:      Image_Fit,
	pos:      [2]f32,
	gradient: int,
}

// A fill is a color string, null, a linear gradient or an image ({type: "image", src, fit}).
// Unknown fill types (e.g. radial) fall back to their first stop as a solid color.
read_fill :: proc(r: ^Reader, index: int) -> bool {
	if peek(r) == .String {
		c := read_color(r) or_return
		n := &r.fr.nodes[index]
		n.fill, n.fill_kind = c, .Solid
		return true
	}
	if peek(r) == .Null {
		advance(r)
		r.fr.nodes[index].fill_kind = .None
		return true
	}
	append(&r.fr.gradients, Gradient{angle = 180})
	ctx := Fill_Ctx {
		index    = index,
		kind     = "linear",
		gradient = len(r.fr.gradients) - 1,
	}
	read_object(r, &ctx, proc(r: ^Reader, key: string, data: rawptr) -> bool {
		ctx := (^Fill_Ctx)(data)
		g := &r.fr.gradients[ctx.gradient]
		switch key {
		case "type":
			ctx.kind = read_string(r) or_return
		case "src":
			ctx.src = read_string(r) or_return
		case "fit":
			k := read_enum(r, {"cover", "contain", "fill"}) or_return
			ctx.fit = Image_Fit(k)
		case "position":
			q := read_quad(r) or_return
			ctx.pos = {q[0], q[1]}
		case "angle":
			g.angle = read_number(r) or_return
		case "stops":
			return read_array(r, ctx, proc(r: ^Reader, i: int, data: rawptr) -> bool {
				ctx := (^Fill_Ctx)(data)
				g := &r.fr.gradients[ctx.gradient]
				if i >= MAX_STOPS {
					return skip(r)
				}
				g.stops[i].pos = -1
				g.count = u32(i + 1)
				return read_object(r, ctx, proc(r: ^Reader, key: string, data: rawptr) -> bool {
					ctx := (^Fill_Ctx)(data)
					g := &r.fr.gradients[ctx.gradient]
					s := &g.stops[g.count - 1]
					switch key {
					case "color":
						s.color = read_color(r) or_return
					case "pos":
						s.pos = read_number(r) or_return
					case:
						return skip(r)
					}
					return true
				})
			})
		case:
			return skip(r)
		}
		return true
	}) or_return

	n := &r.fr.nodes[index]
	g := r.fr.gradients[ctx.gradient]
	switch ctx.kind {
	case "image":
		pop(&r.fr.gradients)
		n.fill_kind = .None
		if ctx.src != "" {
			n.fill_kind = .Image
			n.image = i32(image_intern(ctx.src))
			n.fit = ctx.fit
			n.image_pos = ctx.pos
		}
		return true
	case "linear":
	case:
		pop(&r.fr.gradients)
		n.fill_kind = .None
		if g.count > 0 {
			n.fill, n.fill_kind = g.stops[0].color, .Solid
		}
		return true
	}

	if g.count == 0 {
		pop(&r.fr.gradients)
		n.fill_kind = .None
		return true
	}
	n.fill_kind = .Gradient
	n.gradient = u32(ctx.gradient)
	// Missing positions are spread evenly, as in CSS.
	gp := &r.fr.gradients[ctx.gradient]
	for i in 0 ..< int(gp.count) {
		if gp.stops[i].pos < 0 {
			gp.stops[i].pos = gp.count == 1 ? 0 : f32(i) / f32(gp.count - 1)
		}
	}
	return true
}

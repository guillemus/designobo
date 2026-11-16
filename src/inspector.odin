package designobo

import "core:strconv"
import "core:strings"
import "core:mem/virtual"
import r "render"

// The inspector of the selection, on the right in Full mode.

Inspector :: struct {
	key:   string, // node id and doc it was read from
	doc:   rawptr,
	arena: virtual.Arena,
	node:  ^Json_Object,
}

insp_node :: proc(id: string) -> ^Json_Object {
	fid := frame_of_node(id)
	i := frame_index(fid)
	if i < 0 do return nil
	doc := raw_data(app.frames[i].doc)
	ins := &panels.insp
	if ins.key == id && ins.doc == doc do return ins.node
	virtual.arena_destroy(&ins.arena)
	_ = virtual.arena_init_growing(&ins.arena)
	context.allocator = virtual.arena_allocator(&ins.arena)
	ins.key = strings.clone(id)
	ins.doc = doc
	v, ok := json_parse(app.frames[i].doc)
	root, _ := v.(^Json_Object)
	if !ok || root == nil {
		ins.node = nil
		return nil
	}
	ins.node, _, _ = doc_node(root, id)
	return ins.node
}

// Laid out like the web app's inspector: a header with the layer's icon, name and type, then
// sections of boxed fields.
right_panel :: proc() {
	p := Rect{plat.w - RIGHT_W, 0, RIGHT_W, plat.h}
	rect(p, PANEL)
	vline(p.x, 0, plat.h, LINE)
	block(p)
	x := p.x + 16
	fw := p.w - 32
	if len(app.selection) > 1 {
		mid_text(x, HEADER_H / 2, tprintf("%d layers", len(app.selection)), BODY, TEXT, .Semibold)
		mid_text(p.x + p.w - 16 - measure("Mixed", SMALL), HEADER_H / 2, "Mixed", SMALL, MUTED)
		hline(p.x, p.x + p.w, HEADER_H, LINE)
		return
	}
	id := app.selection[0]
	o := insp_node(id)
	if o == nil do return
	root := is_root(id)
	kind := root ? "Frame" : json_str(o, "type")
	if kind == "" do kind = "Box"
	name := root ? app.frames[frame_index(frame_of_node(id))].name : json_str(o, "name")
	ic, c := layer_icon(Layer_Row{icon = root ? "frame" : json_str(o, "type"), states = root && frame_of_node(id) in app.states})
	icon_in(ic, {x, 0, 16, HEADER_H}, c)
	label := strings.to_pascal_case(kind, frame_alloc())
	lw := measure(label, SMALL)
	mid_text(p.x + p.w - 16 - lw, HEADER_H / 2, label, SMALL, MUTED)
	if nm, ok := field(id_of("insp-name"), {x + 20, 12, p.w - 56 - lw - 8, 32}, name, weight = .Semibold, pad = 4, label = "Name"); ok && nm != name do rename_node(id, nm)
	hline(p.x, p.x + p.w, HEADER_H, LINE)
	y := HEADER_H + 1

	b, _ := r.node_world_rect(id)
	ref := r.st.node_ids[id]
	fr := &r.st.frames[ref.frame]
	n := &fr.nodes[ref.node]
	parent := fr.nodes[n.parent].box
	px := root ? b[0] : f64(n.box.x - parent.x)
	py := root ? b[1] : f64(n.box.y - parent.y)
	col := (fw - 8) / 2

	section(p, &y, "Position and size")
	if v, ok := num_field("X", id_of("insp-x"), {x, y, col, 32}, px, "X"); ok {
		if root do move_frames_by({id}, v - b[0], 0)
		else if n.absolute do set_prop(id, "x", json_number(v))
	}
	if v, ok := num_field("Y", id_of("insp-y"), {x + col + 8, y, col, 32}, py, "Y"); ok {
		if root do move_frames_by({id}, 0, v - b[1])
		else if n.absolute do set_prop(id, "y", json_number(v))
	}
	y += 40
	if v, ok := num_field("W", id_of("insp-w"), {x, y, col, 32}, b[2], "Width"); ok && v >= 1 {
		if root do commit_frame_box(frame_of_node(id), b[0], b[1], v, b[3])
		else do set_prop(id, "w", json_number(v))
	}
	if v, ok := num_field("H", id_of("insp-h"), {x + col + 8, y, col, 32}, b[3], "Height"); ok && v >= 1 {
		if root do commit_frame_box(frame_of_node(id), b[0], b[1], b[2], v)
		else do set_prop(id, "h", json_number(v))
	}
	y += 32
	section_end(p, &y)

	is_text := json_str(o, "type") == "text"
	if !is_text {
		if layout := json_str(o, "layout"); layout != "" {
			section(p, &y, tprintf("Layout · %s", layout))
			gap, _ := json_num(o, "gap")
			if v, ok := num_field("G", id_of("insp-gap"), {x, y, col, 32}, gap, "Gap"); ok do set_prop(id, "gap", json_number(max(v, 0)))
			pad := padding_of(o)
			if v, ok := num_field("P", id_of("insp-pad"), {x + col + 8, y, col, 32}, pad, "Padding"); ok do set_prop(id, "padding", json_number(max(v, 0)))
			y += 32
			section_end(p, &y)
		}
		section(p, &y, "Fill")
		y = color_row(id, o, "fill", x, y, fw)
		section_end(p, &y)
		section(p, &y, "Corner radius")
		radius, _ := json_num(o, "radius")
		if v, ok := num_field("R", id_of("insp-radius"), {x, y, col, 32}, radius, "Radius"); ok do set_prop(id, "radius", json_number(max(v, 0)))
		y += 32
		section_end(p, &y)
	} else {
		section(p, &y, "Typography")
		size := text_num(fr, n, o, "fontSize", f64(n.font_size))
		if v, ok := num_field("S", id_of("insp-size"), {x, y, col, 32}, size, "Font size"); ok && v > 0 do set_prop(id, "fontSize", json_number(v))
		weight, has_w := json_num(o, "fontWeight")
		if !has_w do weight = 400
		if v, ok := num_field("W", id_of("insp-weight"), {x + col + 8, y, col, 32}, weight, "Font weight"); ok do set_prop(id, "fontWeight", json_number(clamp(v, 100, 900)))
		y += 40
		y = color_row(id, o, "color", x, y, fw)
		content := json_str(o, "text")
		if content == "" do content = spans_text(o)
		y += 8
		for line in strings.split_lines(fit_lines(content, BODY, fw, 6), frame_alloc()) {
			mid_text(x, y + 10, line, BODY, MUTED)
			y += 21
		}
		section_end(p, &y)
	}
	opacity, has_o := json_num(o, "opacity")
	if !has_o do opacity = 1
	section(p, &y, "Appearance")
	if v, ok := num_field("%", id_of("insp-opacity"), {x, y, col, 32}, opacity * 100, "Opacity"); ok {
		v := clamp(v, 0, 100) / 100
		set_prop(id, "opacity", v >= 1 ? nil : Json(json_number(v)))
	}
	y += 32
	section_end(p, &y)
}

section :: proc(p: Rect, y: ^f32, label: string) {
	y^ += 12
	mid_text(p.x + 16, y^ + 9, label, SMALL, TEXT, .Semibold)
	y^ += 26
}

section_end :: proc(p: Rect, y: ^f32) {
	y^ += 16
	hline(p.x, p.x + p.w, y^, LINE)
	y^ += 1
}

text_num :: proc(fr: ^r.Frame, n: ^r.Node, o: ^Json_Object, key: string, fallback: f64) -> f64 {
	if v, ok := json_num(o, key); ok do return v
	return fallback
}

padding_of :: proc(o: ^Json_Object) -> f64 {
	if v, ok := json_num(o, "padding"); ok do return v
	v, _ := json_get(o, "padding")
	if a, ok := v.(^Json_Array); ok && len(a.items) > 0 {
		if n, is := a.items[0].(Json_Number); is {
			f, _ := strconv.parse_f64(string(n))
			return f
		}
	}
	return 0
}

spans_text :: proc(o: ^Json_Object) -> string {
	v, _ := json_get(o, "spans")
	a, _ := v.(^Json_Array)
	if a == nil do return ""
	b := strings.builder_make(frame_alloc())
	for s in a.items do if so, ok := s.(^Json_Object); ok do strings.write_string(&b, json_str(so, "text"))
	return strings.to_string(b)
}

// Wraps s into at most max lines of width w.
fit_lines :: proc(s: string, size, w: f32, max_lines: int) -> string {
	b := strings.builder_make(frame_alloc())
	lines := 0
	line := strings.builder_make(frame_alloc())
	for word in strings.fields(s, frame_alloc()) {
		try := strings.builder_len(line) == 0 ? word : tprintf("%s %s", strings.to_string(line), word)
		if measure(try, size) > w && strings.builder_len(line) > 0 {
			lines += 1
			if lines == max_lines {
				strings.write_string(&b, "…")
				return strings.to_string(b)
			}
			strings.write_string(&b, strings.to_string(line))
			strings.write_byte(&b, '\n')
			strings.builder_reset(&line)
			strings.write_string(&line, word)
		} else {
			strings.builder_reset(&line)
			strings.write_string(&line, try)
		}
	}
	strings.write_string(&b, strings.to_string(line))
	return strings.to_string(b)
}

// A boxed number field with a one-letter prefix, like the web inspector's.
num_field :: proc(label: string, fid: u64, a: Rect, v: f64, name := "") -> (f64, bool) {
	box_field(fid, a)
	lw: f32 = 0
	if label != "" {
		lw = 20
		mid_text(a.x + 8 + (12 - measure(label, SMALL)) / 2, a.y + a.h / 2, label, SMALL, MUTED)
	}
	s, done := field(fid, {a.x + lw, a.y, a.w - lw, a.h}, format_num(v), pad = 8, frame = false, label = name)
	if !done do return 0, false
	f, ok := strconv.parse_f64(strings.trim_space(s))
	return f, ok && f != v
}

format_num :: proc(v: f64) -> string {
	if v == f64(i64(v)) do return tprintf("%d", i64(v))
	return tprintf("%.2f", v)
}

box_field :: proc(fid: u64, a: Rect) {
	rrect(a, 6, PANEL)
	stroke(a, 6, 1, ui.focus == fid ? ACCENT : LINE)
}

color_row :: proc(id: string, o: ^Json_Object, key: string, x, y, w: f32) -> f32 {
	v, has := json_get(o, key)
	hex, _ := v.(string)
	cid := id_of("insp-color", len(key))
	box_field(cid, {x, y, w, 32})
	sw := Rect{x + 6, y + 6, 20, 20}
	c, ok := parse_hex(hex)
	if ok {
		checker(sw)
		rrect(sw, 4, c)
	}
	stroke(sw, 4, 1, LINE)
	shown := hex
	if !has || hex == "" {
		_, is_obj := v.(^Json_Object)
		shown = is_obj ? "Gradient" : "None"
	}
	if s, done := field(cid, {x + 28, y, w - 28, 32}, shown, pad = 4, frame = false, label = key); done && s != shown {
		s := strings.trim_space(s)
		if s == "" || strings.equal_fold(s, "none") {
			set_prop(id, key, nil)
		} else {
			if s[0] != '#' do s = tprintf("#%s", s)
			if _, valid := parse_hex(s); valid do set_prop(id, key, strings.to_lower(s, frame_alloc()))
		}
	}
	return y + 32
}

checker :: proc(a: Rect) {
	rrect(a, 4, PANEL)
	for i in 0 ..< 4 do for j in 0 ..< 4 do if (i + j) % 2 == 0 do rect({a.x + f32(i) * 5, a.y + f32(j) * 5, 5, 5}, rgb(0xe5e7eb))
}

parse_hex :: proc(s: string) -> (Color, bool) {
	if len(s) < 4 || s[0] != '#' do return {}, false
	h := s[1:]
	if len(h) == 3 || len(h) == 4 {
		b := strings.builder_make(frame_alloc())
		for ch in transmute([]u8)h {
			strings.write_byte(&b, ch)
			strings.write_byte(&b, ch)
		}
		h = strings.to_string(b)
	}
	if len(h) != 6 && len(h) != 8 do return {}, false
	v, ok := strconv.parse_u64(h, 16)
	if !ok do return {}, false
	if len(h) == 6 do return rgb(u32(v)), true
	return {u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)}, true
}


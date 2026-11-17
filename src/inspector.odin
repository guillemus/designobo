package designobo

import "core:strconv"
import "core:strings"
import d "design"
import r "render"

// The inspector of the selection, on the right in Full mode.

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
	f := find_design(app.designs, frame_of_node(id))
	if f == nil || !read_design(app.designs, f) do return

	// Layers drawn from a component or in a state aren't the frame's own: nothing to edit.
	node := node_of(f, id)
	if node == nil do return

	root := is_root(id)
	kind := root ? "Frame" : d.type_of(node)
	name := root ? f.name : d.base_of(node).name
	ic, c := layer_icon(Layer_Row{icon = root ? "frame" : d.type_of(node), states = root && f.id in app.states})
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
		else if n.absolute do set_css(id, "left", d.css_px(v, frame_alloc()))
	}
	if v, ok := num_field("Y", id_of("insp-y"), {x + col + 8, y, col, 32}, py, "Y"); ok {
		if root do move_frames_by({id}, 0, v - b[1])
		else if n.absolute do set_css(id, "top", d.css_px(v, frame_alloc()))
	}
	y += 40

	if v, ok := num_field("W", id_of("insp-w"), {x, y, col, 32}, b[2], "Width"); ok && v >= 1 {
		if root do commit_frame_box(f.id, b[0], b[1], v, b[3])
		else do set_css(id, "width", d.css_px(v, frame_alloc()))
	}
	if v, ok := num_field("H", id_of("insp-h"), {x + col + 8, y, col, 32}, b[3], "Height"); ok && v >= 1 {
		if root do commit_frame_box(f.id, b[0], b[1], b[2], v)
		else do set_css(id, "height", d.css_px(v, frame_alloc()))
	}
	y += 32
	section_end(p, &y)

	switch v in node {
	case ^d.Text:
		section(p, &y, "Typography")
		if s, ok := num_field("S", id_of("insp-size"), {x, y, col, 32}, v.font_size, "Font size"); ok && s > 0 do set_css(id, "font-size", d.css_px(s, frame_alloc()))
		if w, ok := num_field("W", id_of("insp-weight"), {x + col + 8, y, col, 32}, f64(v.font_weight), "Font weight"); ok do set_css(id, "font-weight", tprintf("%d", int(clamp(w, 100, 900))))
		y += 40

		y = color_row(id, "color", d.Solid{v.color}, x, y, fw)
		y += 8

		for line in strings.split_lines(fit_lines(d.plain_text(v), BODY, fw, 6), frame_alloc()) {
			mid_text(x, y + 10, line, BODY, MUTED)
			y += 21
		}

		section_end(p, &y)

	case ^d.Box:
		if v.layout != .None {
			section(p, &y, tprintf("Layout · %v", v.layout))
			if g, ok := num_field("G", id_of("insp-gap"), {x, y, col, 32}, v.gap, "Gap"); ok do set_css(id, "gap", d.css_px(max(g, 0), frame_alloc()))
			if pad, ok := num_field("P", id_of("insp-pad"), {x + col + 8, y, col, 32}, v.padding[0], "Padding"); ok do set_css(id, "padding", d.css_px(max(pad, 0), frame_alloc()))
			y += 32
			section_end(p, &y)
		}

		paint_rows(p, &y, id, v.paint, x, fw, col)

	case ^d.Rect:
		paint_rows(p, &y, id, v.paint, x, fw, col)
	case ^d.Image:
		paint_rows(p, &y, id, v.paint, x, fw, col)
	case ^d.SVG, ^d.Instance:
	}

	opacity := d.base_of(node).opacity.? or_else 1
	section(p, &y, "Appearance")
	if v, ok := num_field("%", id_of("insp-opacity"), {x, y, col, 32}, opacity * 100, "Opacity"); ok {
		v := clamp(v, 0, 100) / 100
		set_css(id, "opacity", v >= 1 ? "" : d.css_format_number(v))
	}
	y += 32
	section_end(p, &y)
}

paint_rows :: proc(p: Rect, y: ^f32, id: string, paint: d.Paint, x, fw, col: f32) {
	section(p, y, "Fill")
	y^ = color_row(id, "background", paint.fill, x, y^, fw)
	section_end(p, y)

	section(p, y, "Corner radius")
	if v, ok := num_field("R", id_of("insp-radius"), {x, y^, col, 32}, paint.radius[0], "Radius"); ok do set_css(id, "border-radius", d.css_px(max(v, 0), frame_alloc()))
	y^ += 32
	section_end(p, y)
}

set_css :: proc(id, prop, value: string) {
	context.allocator = design_alloc()
	styles := make(d.Styles)
	styles[strings.clone(prop)] = strings.clone(value)
	set_styles(id, styles)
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

color_row :: proc(id, prop: string, fill: d.Fill, x, y, w: f32) -> f32 {
	cid := id_of("insp-color", len(prop))
	box_field(cid, {x, y, w, 32})
	sw := Rect{x + 6, y + 6, 20, 20}
	shown := "None"

	switch v in fill {
	case d.Solid:
		shown = d.color_hex(v.color)
		checker(sw)
		rrect(sw, 4, {v.color.r, v.color.g, v.color.b, v.color.a})

	case d.Linear_Gradient:
		shown = "Gradient"

	case d.Image_Fill:
		shown = "Image"
	}

	stroke(sw, 4, 1, LINE)
	if s, done := field(cid, {x + 28, y, w - 28, 32}, shown, pad = 4, frame = false, label = prop);
	   done && s != shown {
		s := strings.trim_space(s)
		if s == "" || strings.equal_fold(s, "none") {
			set_css(id, prop, prop == "color" ? "#000000" : "")
		} else {
			if s[0] != '#' do s = tprintf("#%s", s)
			if _, valid := d.parse_color(s); valid do set_css(id, prop, strings.to_lower(s, frame_alloc()))
		}
	}

	return y + 32
}

checker :: proc(a: Rect) {
	rrect(a, 4, PANEL)
	for i in 0 ..< 4 do for j in 0 ..< 4 do if (i + j) % 2 == 0 do rect({a.x + f32(i) * 5, a.y + f32(j) * 5, 5, 5}, rgb(0xe5e7eb))
}

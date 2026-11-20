package designobo

import "core:strconv"
import "core:strings"
import d "design"
import r "render"
import "theme"
import "ui"

// The inspector of the selection, on the right in Full mode.

// Laid out like the web app's inspector: a header with the layer's icon, name and type, then
// sections of boxed fields.
right_panel :: proc() {
	if ui.open(
		{width = ui.fixed(RIGHT_W), height = ui.grow(), fill = theme.CANVAS, line = theme.LINE, edges = {.Left}},
	) {
		inspector()
	}
}

@(private = "file", deferred_out = ui.close)
header :: proc(loc := #caller_location) -> bool {
	ui.enter(
		{
			dir = .Row,
			width = ui.grow(),
			height = ui.fixed(HEADER_H + 1),
			padding = {x = 16, bottom = 1},
			gap = 4,
			align = .Center,
			line = theme.LINE,
			edges = {.Bottom},
		},
		loc,
	)
	return true
}

@(private = "file")
inspector :: proc() {
	if len(app.selection) > 1 {
		if header() {
			ui.label(tprintf("%d layers", len(app.selection)), {weight = .Semibold, width = ui.grow()})
			ui.label("Mixed", {variant = .Label, tone = .Muted})
		}
		return
	}

	id := app.selection[0]
	f := find_design(app.designs, frame_of_node(id))
	if f == nil || !read_design(app.designs, f) do return

	// Layers drawn from a component or in a state aren't the frame's own: nothing to edit.
	node := node_of(f, id)
	if node == nil {
		drawn_layer(id)
		return
	}

	root := is_root(id)
	kind := root ? "Frame" : d.type_of(node)
	name := root ? f.name : d.base_of(node).name
	ic, c := layer_icon(Layer_Row{icon = root ? "frame" : d.type_of(node), states = root && f.id in app.states})

	if header() {
		ui.icon(ic, c)
		if nm, ok := ui.field(name, {name = "insp-name", weight = .Semibold, pad = 4, label = "Name"}); ok && nm != name do rename_node(id, nm)
		ui.gap(8)
		ui.label(strings.to_pascal_case(kind, frame_alloc()), {variant = .Label, tone = .Muted})
	}

	b, _ := r.node_world_rect(id)
	ref, _ := r.node_ref(id)
	fr := &r.st.frames[ref.frame]
	n := &fr.nodes[ref.node]
	parent := fr.nodes[n.parent].box
	px := root ? b[0] : f64(n.box.x - parent.x)
	py := root ? b[1] : f64(n.box.y - parent.y)

	if ui.open({name = "inspector", width = ui.grow(), height = ui.grow(), scroll = true}) {
		if section("Position and size") {
			if pair() {
				if v, ok := num_field("X", "insp-x", px, "X"); ok {
					if root do move_frames_by({id}, v - b[0], 0)
					else if n.absolute do set_css(id, "left", d.css_px(v, frame_alloc()))
				}
				if v, ok := num_field("Y", "insp-y", py, "Y"); ok {
					if root do move_frames_by({id}, 0, v - b[1])
					else if n.absolute do set_css(id, "top", d.css_px(v, frame_alloc()))
				}
			}
			if pair() {
				if v, ok := num_field("W", "insp-w", b[2], "Width"); ok && v >= 1 {
					if root do commit_frame_box(f.id, b[0], b[1], v, b[3])
					else do set_css(id, "width", d.css_px(v, frame_alloc()))
				}
				if v, ok := num_field("H", "insp-h", b[3], "Height"); ok && v >= 1 {
					if root do commit_frame_box(f.id, b[0], b[1], b[2], v)
					else do set_css(id, "height", d.css_px(v, frame_alloc()))
				}
			}
		}

		switch v in node {
		case ^d.Text:
			if section("Typography") {
				if pair() {
					if s, ok := num_field("S", "insp-size", v.font_size, "Font size"); ok && s > 0 do set_css(id, "font-size", d.css_px(s, frame_alloc()))
					if w, ok := num_field("W", "insp-weight", f64(v.font_weight), "Font weight"); ok do set_css(id, "font-weight", tprintf("%d", int(clamp(w, 100, 900))))
				}
				color_row(id, "color", d.Solid{v.color})
				ui.text(d.plain_text(v), {tone = .Muted, lines = 6, width = ui.grow()})
			}

		case ^d.Box:
			if v.layout != .None {
				if section(tprintf("Layout · %v", v.layout)) {
					if pair() {
						if g, ok := num_field("G", "insp-gap", v.gap, "Gap"); ok do set_css(id, "gap", d.css_px(max(g, 0), frame_alloc()))
						if pad, ok := num_field("P", "insp-pad", v.padding[0], "Padding"); ok do set_css(id, "padding", d.css_px(max(pad, 0), frame_alloc()))
					}
				}
			}
			paint_rows(id, v.paint)

		case ^d.Rect:
			paint_rows(id, v.paint)
		case ^d.Image:
			paint_rows(id, v.paint)
		case ^d.SVG, ^d.Instance:
		}

		opacity := d.base_of(node).opacity.? or_else 1
		if section("Appearance") {
			if pair() {
				if v, ok := num_field("%", "insp-opacity", opacity * 100, "Opacity"); ok {
					v := clamp(v, 0, 100) / 100
					set_css(id, "opacity", v >= 1 ? "" : d.css_format_number(v))
				}
				ui.spacer()
			}
		}
	}
}

paint_rows :: proc(id: string, paint: d.Paint) {
	if section("Fill") do color_row(id, "background", paint.fill)

	if section("Corner radius") {
		if pair() {
			if v, ok := num_field("R", "insp-radius", paint.radius[0], "Radius"); ok do set_css(id, "border-radius", d.css_px(max(v, 0), frame_alloc()))
			ui.spacer()
		}
	}
}

@(private = "file")
drawn_layer :: proc(id: string) {
	ref, ok := r.node_ref(id)
	if !ok do return
	fr := &r.st.frames[ref.frame]
	ic, c := layer_icon(Layer_Row{icon = r.layer_icon(fr, int(ref.node))})
	if header() {
		ui.icon(ic, c)
		ui.gap(8)
		ui.label(r.layer_name(fr, &fr.nodes[ref.node]), {weight = .Semibold, width = ui.grow()})
	}
	if ui.open({width = ui.grow(), padding = {x = 16, y = 16}}) {
		ui.text("This layer comes from a component or a state. Edit it there.", {tone = .Muted})
	}
}

@(deferred_out = ui.close)
section :: proc(label: string, loc := #caller_location) -> bool {
	ui.enter(
		{width = ui.grow(), padding = {x = 16, top = 12, bottom = 16}, gap = 8, line = theme.LINE, edges = {.Bottom}},
		loc,
	)
	if ui.open({height = ui.fixed(18), justify = .Center}) {
		ui.label(label, {variant = .Label, weight = .Semibold})
	}
	return true
}

@(deferred_out = ui.close)
pair :: proc(loc := #caller_location) -> bool {
	ui.enter({dir = .Row, width = ui.grow(), gap = 8}, loc)
	return true
}

set_css :: proc(id, prop, value: string) {
	context.allocator = design_alloc()
	styles := make(d.Styles)
	styles[strings.clone(prop)] = strings.clone(value)
	set_styles(id, styles)
}

// A boxed number field with a one-letter prefix, like the web inspector's.
num_field :: proc(prefix, name: string, v: f64, label := "") -> (f64, bool) {
	s, done := ui.field(
		format_num(v),
		{name = name, prefix = prefix, style = .Boxed, label = label, width = ui.percent(0.5)},
	)
	if !done do return 0, false

	f, ok := strconv.parse_f64(strings.trim_space(s))
	return f, ok && f != v
}

format_num :: proc(v: f64) -> string {
	if v == f64(i64(v)) do return tprintf("%d", i64(v))
	return tprintf("%.2f", v)
}

color_row :: proc(id, prop: string, fill: d.Fill) {
	shown := "None"
	swatch: Color

	switch v in fill {
	case d.Solid:
		shown = d.color_hex(v.color)
		swatch = {v.color.r, v.color.g, v.color.b, v.color.a}
	case d.Linear_Gradient:
		shown = "Gradient"
	case d.Image_Fill:
		shown = "Image"
	}

	if s, done := ui.field(
		shown,
		{name = tprintf("insp-color-%s", prop), swatch = swatch, style = .Boxed, pad = 4, label = prop},
	); done && s != shown {
		s := strings.trim_space(s)
		if s == "" || strings.equal_fold(s, "none") {
			set_css(id, prop, prop == "color" ? "#000000" : "")
		} else {
			if s[0] != '#' do s = tprintf("#%s", s)
			if _, valid := d.parse_color(s); valid do set_css(id, prop, strings.to_lower(s, frame_alloc()))
		}
	}
}

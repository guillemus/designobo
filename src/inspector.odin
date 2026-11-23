package designobo

import "core:strings"
import "design"
import "render"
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
	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil || !read_design(app.designs, frame) {
		return
	}

	// Layers drawn from a component aren't the frame's own: nothing to edit.
	node := node_of(frame, id)
	if node == nil {
		drawn_layer(id)
		return
	}

	root := is_root(id)
	kind := "Frame"
	name := frame.name
	icon_name := "frame"
	if !root {
		kind = design.type_of(node)
		name = design.base_of(node).name
		icon_name = design.type_of(node)
	}
	icon, icon_color := layer_icon(Layer_Row{icon = icon_name})

	if header() {
		ui.icon(icon, icon_color)

		new_name, name_done := ui.field(name, {name = "insp-name", weight = .Semibold, pad = 4, label = "Name"})
		if name_done && new_name != name && strings.trim_space(new_name) != "" {
			rename_node(id, new_name)
		}

		ui.gap(8)
		ui.label(strings.to_pascal_case(kind, tick_alloc()), {variant = .Label, tone = .Muted})
	}

	world_box, _ := render.node_world_rect(id)
	ref, _ := render.node_ref(id)
	drawn_frame := &render.state.frames[ref.frame]
	drawn_node := &drawn_frame.nodes[ref.node]
	parent_box := drawn_frame.nodes[drawn_node.parent].box

	shown_x := world_box[0]
	shown_y := world_box[1]
	if !root {
		shown_x = f64(drawn_node.box.x - parent_box.x)
		shown_y = f64(drawn_node.box.y - parent_box.y)
	}

	if ui.open({name = "inspector", width = ui.grow(), height = ui.grow(), scroll = true}) {
		if section("Position and size") {
			if pair() {
				if new_x, ok := num_field("X", "insp-x", shown_x, "X"); ok {
					if root {
						move_frames_by({id}, new_x - world_box[0], 0)
					} else if drawn_node.absolute {
						set_css(id, "left", design.css_px(new_x, tick_alloc()))
					}
				}

				if new_y, ok := num_field("Y", "insp-y", shown_y, "Y"); ok {
					if root {
						move_frames_by({id}, 0, new_y - world_box[1])
					} else if drawn_node.absolute {
						set_css(id, "top", design.css_px(new_y, tick_alloc()))
					}
				}
			}

			if pair() {
				new_w, w_ok := num_field("W", "insp-w", world_box[2], "Width")
				if w_ok && new_w >= 1 {
					if root {
						commit_frame_box(frame.id, world_box[0], world_box[1], new_w, world_box[3])
					} else {
						set_css(id, "width", design.css_px(new_w, tick_alloc()))
					}
				}

				new_h, h_ok := num_field("H", "insp-h", world_box[3], "Height")
				if h_ok && new_h >= 1 {
					if root {
						commit_frame_box(frame.id, world_box[0], world_box[1], world_box[2], new_h)
					} else {
						set_css(id, "height", design.css_px(new_h, tick_alloc()))
					}
				}
			}
		}

		switch layer in node {
		case ^design.Text:
			if section("Typography") {
				if pair() {
					new_size, size_ok := num_field("S", "insp-size", layer.font_size, "Font size")
					if size_ok && new_size > 0 {
						set_css(id, "font-size", design.css_px(new_size, tick_alloc()))
					}

					if new_weight, ok := num_field("W", "insp-weight", f64(layer.font_weight), "Font weight"); ok {
						font_weight := int(clamp(new_weight, 100, 900))
						set_css(id, "font-weight", tprintf("%d", font_weight))
					}
				}

				color_row(id, "color", design.Solid{layer.color})
				ui.text(design.plain_text(layer), {tone = .Muted, lines = 6, width = ui.grow()})
			}

		case ^design.Box:
			if layer.layout != .None {
				if section(tprintf("Layout · %v", layer.layout)) {
					if pair() {
						if new_gap, ok := num_field("G", "insp-gap", layer.gap, "Gap"); ok {
							set_css(id, "gap", design.css_px(max(new_gap, 0), tick_alloc()))
						}

						if new_padding, ok := num_field("P", "insp-pad", layer.padding[0], "Padding"); ok {
							set_css(id, "padding", design.css_px(max(new_padding, 0), tick_alloc()))
						}
					}
				}
			}

			paint_rows(id, layer.paint)

		case ^design.Rect:
			paint_rows(id, layer.paint)
		case ^design.Image:
			paint_rows(id, layer.paint)
		case ^design.SVG, ^design.Instance:
		}

		opacity := design.base_of(node).opacity.? or_else 1
		if section("Appearance") {
			if pair() {
				if new_percent, ok := num_field("%", "insp-opacity", opacity * 100, "Opacity"); ok {
					new_opacity := clamp(new_percent, 0, 100) / 100

					opacity_css := ""
					if new_opacity < 1 {
						opacity_css = design.css_format_number(new_opacity)
					}
					set_css(id, "opacity", opacity_css)
				}

				ui.spacer()
			}
		}
	}
}

paint_rows :: proc(id: string, paint: design.Paint) {
	if section("Fill") {
		color_row(id, "background", paint.fill)
	}

	if section("Corner radius") {
		if pair() {
			if new_radius, ok := num_field("R", "insp-radius", paint.radius[0], "Radius"); ok {
				set_css(id, "border-radius", design.css_px(max(new_radius, 0), tick_alloc()))
			}

			ui.spacer()
		}
	}
}

@(private = "file")
drawn_layer :: proc(id: string) {
	ref, ok := render.node_ref(id)
	if !ok {
		return
	}

	drawn_frame := &render.state.frames[ref.frame]
	icon_name := render.layer_icon(drawn_frame, int(ref.node))
	icon, icon_color := layer_icon(Layer_Row{icon = icon_name})

	if header() {
		ui.icon(icon, icon_color)
		ui.gap(8)

		layer_name := render.layer_name(drawn_frame, &drawn_frame.nodes[ref.node])
		ui.label(layer_name, {weight = .Semibold, width = ui.grow()})
	}

	if ui.open({width = ui.grow(), padding = {x = 16, y = 16}}) {
		ui.text("This layer comes from a component. Edit it there.", {tone = .Muted})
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
	styles := make(design.Styles)
	styles[strings.clone(prop)] = strings.clone(value)
	set_styles(id, styles)
}

NUM_FIELD_MAX :: 1_000_000

// A boxed number field with a one-letter prefix, like the web inspector's.
num_field :: proc(prefix, name: string, value: f64, label := "") -> (f64, bool) {
	typed, done := ui.field(
		format_num(value),
		{name = name, prefix = prefix, style = .Boxed, label = label, width = ui.percent(0.5)},
	)
	if !done {
		return 0, false
	}

	number, ok := design.css_number(typed)
	if !ok {
		return 0, false
	}

	number = clamp(number, -NUM_FIELD_MAX, NUM_FIELD_MAX)
	return number, number != value
}

format_num :: proc(value: f64) -> string {
	if value == f64(i64(value)) {
		return tprintf("%d", i64(value))
	}

	return tprintf("%.2f", value)
}

color_row :: proc(id, prop: string, fill: design.Fill) {
	shown := "None"
	swatch: Color

	switch paint_fill in fill {
	case design.Solid:
		shown = design.color_hex(paint_fill.color)
		swatch = {paint_fill.color.r, paint_fill.color.g, paint_fill.color.b, paint_fill.color.a}
	case design.Linear_Gradient:
		shown = "Gradient"
	case design.Image_Fill:
		shown = "Image"
	}

	typed, done := ui.field(
		shown,
		{name = tprintf("insp-color-%s", prop), swatch = swatch, style = .Boxed, pad = 4, label = prop},
	)
	if !done || typed == shown {
		return
	}

	color_text := strings.trim_space(typed)
	if color_text == "" || strings.equal_fold(color_text, "none") {
		cleared := ""
		if prop == "color" {
			cleared = "#000000"
		}
		set_css(id, prop, cleared)
		return
	}

	if color_text[0] != '#' {
		color_text = tprintf("#%s", color_text)
	}

	if _, valid := design.parse_color(color_text); valid {
		set_css(id, prop, strings.to_lower(color_text, tick_alloc()))
	}
}

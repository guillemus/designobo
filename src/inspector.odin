package designobo

import "core:fmt"
import "core:math"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "design"
import "render"
import "theme"
import "ui"

// The inspector, a floating panel on the right in Full mode, as tall as what it shows: the page's
// color with nothing selected, else the selected layer's sections of fields.

Inspector :: struct {
	hidden_fills: map[string]string,
	hidden_arena: virtual.Arena,
}

inspector_state: Inspector

right_panel :: proc() {
	rect := inspector_rect()
	if ui.open(
		{
			name = "inspector-panel",
			float = {to = .Rect, rect = rect},
			width = ui.fixed(rect.w),
			height = ui.fit(0, rect.h),
			fill = theme.SURFACE,
			line = theme.LINE,
			line_w = hairline(),
			radius = theme.RADIUS_XL,
			clip = true,
			scroll = true,
		},
	) {
		if len(app.selection) == 0 {
			page_section()
		} else {
			inspector()
		}
	}

	color_picker()
}

@(private = "file")
page_section :: proc() {
	page_name := ""
	for listed_page in app.pages {
		if listed_page.id == app.page {
			page_name = listed_page.name
		}
	}
	title_row(.Folder, theme.INK_SECONDARY, page_name, "Page")

	if section("Background") {
		background := render.state.background
		if color_bar(picker_targets(.Page, "", "")) {
			color_swatch(background, .Page, "", "", "Background")
			if typed, ok := hex_field("insp-page-color", background, "Background"); ok {
				set_canvas_color(typed, true)
			}
			ui.label("100%", {variant = .Compact})
		}
	}
}

color_bar_id: u64

@(deferred_out = ui.close)
color_bar :: proc(open_picker := false, loc := #caller_location) -> bool {
	color_bar_id = ui.enter(
		{
			dir = .Row,
			width = ui.grow(),
			height = ui.fixed(ROW_H),
			padding = {left = 6, right = 8},
			gap = 8,
			align = .Center,
			radius = theme.RADIUS_MD,
			fill = theme.SURFACE_RAISED,
			line = open_picker ? theme.ACCENT : {},
		},
		loc,
	)
	return true
}

@(private = "file")
title_row :: proc(icon: ui.Icon, icon_color: Color, name, kind: string, editable_id := "") {
	if ui.open({dir = .Row, width = ui.grow(), height = ui.fixed(48), padding = {x = 12}, gap = 8, align = .Center}) {
		ui.icon(icon, icon_color, 16)

		if editable_id == "" {
			ui.label(name, {variant = .Compact, weight = .Semibold, size = 14, width = ui.grow()})
		} else {
			name_field := ui.Field {
				name    = "insp-name",
				variant = .Compact,
				weight  = .Semibold,
				size    = 14,
				pad     = 4,
				label   = "Name",
				height  = ui.fixed(ROW_H),
			}
			new_name, name_done := ui.field(name, name_field)
			if name_done && new_name != name && strings.trim_space(new_name) != "" {
				rename_node(editable_id, new_name)
			}
		}

		ui.label(kind, {variant = .Label, tone = .Muted})
	}
}

@(private = "file")
inspector :: proc() {
	if len(app.selection) > 1 {
		title_row(.Frame, theme.MUTED, tprintf("%d layers", len(app.selection)), "Mixed")
		return
	}

	id := app.selection[0]
	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil || !read_design(app.designs, frame) {
		return
	}

	node := node_of(frame, id)
	if node == nil {
		drawn_layer(id)
		return
	}

	root := is_root(id)
	kind := "Frame"
	name := frame.name
	icon_name := "frame"
	if root && panels.placed[frame.id] {
		icon_name = "component"
		kind = "Component"
	}
	if !root {
		kind = strings.to_pascal_case(design.type_of(node), tick_alloc())
		name = design.base_of(node).name
		icon_name = design.type_of(node)
	}
	icon, icon_color := layer_icon(Layer_Row{icon = icon_name})
	title_row(icon, icon_color, name, kind, id)

	if instance, is_instance := node.(^design.Instance); is_instance {
		component_link(instance.component, frame_key(instance.component))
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

	if section("Position") {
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
	}

	if text, is_text := node.(^design.Text); is_text {
		typography_section(id, text)
	}

	if section("Layout") {
		if group("Dimensions") {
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

		if box, is_box := node.(^design.Box); is_box && box.layout != .None {
			if group(tprintf("Auto layout · %v", box.layout)) {
				if pair() {
					if new_gap, ok := num_field("Gap", "insp-gap", box.gap, "Gap"); ok {
						set_css(id, "gap", design.css_px(max(new_gap, 0), tick_alloc()))
					}

					if new_padding, ok := num_field("Padding", "insp-pad", box.padding[0], "Padding"); ok {
						set_css(id, "padding", design.css_px(max(new_padding, 0), tick_alloc()))
					}
				}
			}
		}
	}

	paint: ^design.Paint
	#partial switch layer in node {
	case ^design.Box:
		paint = &layer.paint
	case ^design.Rect:
		paint = &layer.paint
	case ^design.Image:
		paint = &layer.paint
	}

	opacity := design.base_of(node).opacity.? or_else 1
	if section("Appearance") {
		if pair() {
			if group("Opacity", HALF_W) {
				typed, done := ui.field(
					tprintf("%d%%", int(math.round(opacity * 100))),
					{
						name = "insp-opacity",
						prefix_icon = .Opacity,
						style = .Filled,
						variant = .Compact,
						label = "Opacity",
						height = ui.fixed(ROW_H),
					},
				)
				if new_percent, ok := percent_of(typed, done); ok {
					new_opacity := clamp(new_percent, 0, 100) / 100

					opacity_css := ""
					if new_opacity < 1 {
						opacity_css = design.css_format_number(new_opacity)
					}
					set_css(id, "opacity", opacity_css)
				}
			}

			if paint != nil {
				if group("Corner radius", HALF_W) {
					typed, done := ui.field(
						format_num(paint.radius[0]),
						{
							name = "insp-radius",
							prefix_icon = .Radius,
							style = .Filled,
							variant = .Compact,
							label = "Corner radius",
							height = ui.fixed(ROW_H),
						},
					)
					if new_radius, ok := number_of(typed, done, paint.radius[0]); ok {
						set_css(id, "border-radius", design.css_px(max(new_radius, 0), tick_alloc()))
					}
				}
			} else {
				ui.spacer()
			}
		}
	}

	if paint == nil {
		return
	}

	hidden_fill, fill_hidden := inspector_state.hidden_fills[id]
	has_fill := paint.fill != nil
	fill_added := false
	if section("Fill", add = !has_fill && !fill_hidden, added = &fill_added) {
		if fill_hidden && !has_fill {
			hidden_color, _ := design.parse_color(hidden_fill)
			fill_row(id, design.Solid{hidden_color}, true)
		} else if has_fill {
			fill_row(id, paint.fill, false)
		}
	}
	if fill_added {
		set_css(id, "background", "#ffffff")
	}

	stroke, has_stroke := paint.stroke.?
	stroke_added := false
	if section("Stroke", add = !has_stroke, added = &stroke_added) {
		if has_stroke {
			stroke_row(id, stroke)
		}
	}
	if stroke_added {
		set_css(id, "border", "1px solid #000000")
	}
}

@(private = "file")
fill_row :: proc(id: string, fill: design.Fill, hidden: bool) {
	if ui.open({dir = .Row, width = ui.grow(), gap = 8, align = .Center}) {
		color_row(id, "background", fill, "Fill", hidden)

		eye_icon := ui.Icon.Eye
		eye_tip := "Hide fill"
		if hidden {
			eye_icon = .Eye_Off
			eye_tip = "Show fill"
		}
		if row_action(eye_icon, eye_tip) {
			if hidden {
				set_css(id, "background", inspector_state.hidden_fills[id])
				delete_key(&inspector_state.hidden_fills, id)
			} else if solid, ok := fill.(design.Solid); ok {
				hidden_alloc := virtual.arena_allocator(&inspector_state.hidden_arena)
				owned_id := strings.clone(id, hidden_alloc)
				inspector_state.hidden_fills[owned_id] = strings.clone(css_color(solid.color), hidden_alloc)
				set_css(id, "background", "")
			}
		}
	}
}

@(private = "file")
stroke_row :: proc(id: string, stroke: design.Stroke) {
	if ui.open({dir = .Row, width = ui.grow(), gap = 8, align = .Center}) {
		color_row(id, "border-color", design.Solid{stroke.color}, "Stroke")

		typed, done := ui.field(
			format_num(stroke.width[0]),
			{
				name = "insp-stroke-w",
				prefix = "W",
				style = .Filled,
				variant = .Compact,
				label = "Stroke width",
				width = ui.fixed(64),
				height = ui.fixed(ROW_H),
			},
		)
		if new_width, ok := number_of(typed, done, stroke.width[0]); ok {
			set_css(id, "border-width", design.css_px(max(new_width, 0), tick_alloc()))
		}

		if row_action(.Minus, "Remove stroke") {
			set_css(id, "border", "")
		}
	}
}

@(private = "file")
row_action :: proc(icon: ui.Icon, tip: string, loc := #caller_location) -> bool {
	hit := false
	if ui.open(
		{
			dir = .Row,
			width = ui.fixed(20),
			height = ui.fixed(ROW_H),
			align = .Center,
			justify = .End,
			role = "button",
			label = tip,
		},
		loc,
	) {
		hit = ui.clicked()
		ui.clickable()
		color := theme.MUTED
		if ui.is_hot() {
			color = theme.INK
		}
		ui.icon(icon, color, 16)
		ui.tooltip(tip)
	}
	return hit
}

FONT_WEIGHTS :: [9]string {
	"Thin",
	"Extra light",
	"Light",
	"Regular",
	"Medium",
	"Semibold",
	"Bold",
	"Extra bold",
	"Black",
}

weight_name :: proc(weight: int) -> string {
	names := FONT_WEIGHTS
	return names[clamp((weight + 50) / 100, 1, 9) - 1]
}

@(private = "file")
typography_section :: proc(id: string, text: ^design.Text) {
	if section("Typography") {

		typed_family, family_done := ui.field(
			text.font_family,
			{name = "insp-family", style = .Filled, variant = .Compact, label = "Font", height = ui.fixed(ROW_H)},
		)
		new_family := strings.trim_space(typed_family)
		if family_done && new_family != "" && new_family != text.font_family {
			set_css(id, "font-family", new_family)
		}

		if pair() {
			if ui.open(
				{
					dir = .Row,
					width = HALF_W,
					height = ui.fixed(ROW_H),
					padding = {x = 8},
					gap = 8,
					align = .Center,
					radius = theme.RADIUS_MD,
					fill = theme.SURFACE_RAISED,
					role = "button",
					label = "Font weight",
				},
			) {
				if ui.pressed() {
					ui.toggle_menu("font-weight", anchor = ui.current())
				}
				ui.clickable()
				if ui.is_hot() || ui.menu_open("font-weight") {
					ui.line(theme.LINE)
				}
				ui.label(weight_name(text.font_weight), {variant = .Compact, width = ui.grow()})
				ui.icon(.Chevron_Down, theme.MUTED, 14)
			}

			new_size, size_ok := num_field("Size", "insp-size", text.font_size, "Font size")
			if size_ok && new_size > 0 {
				set_css(id, "font-size", design.css_px(new_size, tick_alloc()))
			}
		}

		if ui.menu("font-weight", 160) {
			for name, i in FONT_WEIGHTS {
				if ui.item(name, checked = weight_name(text.font_weight) == name) {
					set_css(id, "font-weight", tprintf("%d", (i + 1) * 100))
				}
			}
		}

		if pair() {
			if group("Line height", HALF_W) {
				shown := "Auto"
				if text.line_height > 0 {
					shown = format_num(math.round(text.line_height * 100) / 100)
				}
				typed, done := ui.field(
					shown,
					{
						name = "insp-lh",
						style = .Filled,
						variant = .Compact,
						label = "Line height",
						height = ui.fixed(ROW_H),
					},
				)
				if done {
					trimmed := strings.trim_space(typed)
					if strings.to_lower(trimmed, tick_alloc()) == "auto" {
						set_css(id, "line-height", "")
					} else if number, ok := design.css_number(trimmed);
					   ok && number > 0 && number != text.line_height {
						set_css(id, "line-height", design.css_format_number(number))
					}
				}
			}

			if group("Letter spacing", HALF_W) {
				typed, done := ui.field(
					format_num(math.round(text.letter_spacing * 100) / 100),
					{
						name = "insp-ls",
						style = .Filled,
						variant = .Compact,
						label = "Letter spacing",
						height = ui.fixed(ROW_H),
					},
				)
				if new_spacing, ok := number_of(typed, done, text.letter_spacing); ok {
					set_css(id, "letter-spacing", design.css_px(new_spacing, tick_alloc()))
				}
			}
		}

		if group("Color") {
			color_row(id, "color", design.Solid{text.color}, "Text color")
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
	layer_name := render.layer_name(drawn_frame, &drawn_frame.nodes[ref.node])
	title_row(icon, icon_color, layer_name, "")

	source := id
	if slash := strings.last_index_byte(id, '/'); slash >= 0 {
		source = id[slash + 1:]
	}
	component, _ := strconv.parse_i64(strings.truncate_to_byte(source, '-'))
	component_link(component, source, "This layer comes from a component.")
}

// A button that opens the component on its page and selects node there, under note if any.
@(private = "file")
component_link :: proc(component: i64, node: string, note := "") {
	if ui.open(
		{
			dir = .Column,
			width = ui.grow(),
			padding = {x = 12, top = 12, bottom = 14},
			gap = 10,
			line = theme.LINE_SUBTLE,
			line_w = hairline(),
			edges = {.Top},
		},
	) {
		if note != "" {
			ui.text(note, {variant = .Compact, tone = .Muted})
		}
		if ui.button("Go to component", icon_kind = .Component, width = ui.grow(), height = ROW_H) {
			go_to_component(component, node)
		}
	}
}

@(deferred_out = ui.close)
section :: proc(label: string, add := false, added: ^bool = nil, loc := #caller_location) -> bool {
	ui.enter(
		{
			width = ui.grow(),
			padding = {left = 12, right = 12, top = 12, bottom = 14},
			gap = 8,
			line = theme.LINE_SUBTLE,
			line_w = hairline(),
			edges = {.Top},
		},
		loc,
	)

	if ui.open({dir = .Row, width = ui.grow(), height = ui.fixed(20), align = .Center}) {
		ui.label(label, {variant = .Label, weight = .Semibold, tone = .Secondary, width = ui.grow()})
		if add {
			if ui.open(
				{
					dir = .Row,
					width = ui.fixed(20),
					height = ui.fixed(20),
					align = .Center,
					justify = .End,
					role = "button",
					label = tprintf("Add %s", strings.to_lower(label, tick_alloc())),
				},
			) {
				if ui.clicked() && added != nil {
					added^ = true
				}
				ui.clickable()
				color := theme.MUTED
				if ui.is_hot() {
					color = theme.INK
				}
				ui.icon(.Plus, color, 16)
			}
		}
	}

	return true
}

@(deferred_out = ui.close)
group :: proc(label: string, width := ui.Size{}, loc := #caller_location) -> bool {
	ui.enter({width = width == {} ? ui.grow() : width, gap = 6}, loc)
	ui.label(label, {variant = .Meta, weight = .Medium, tone = .Muted})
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

HALF_W :: ui.Size{.Fixed, (PANEL_W - 24 - 8) / 2, (PANEL_W - 24 - 8) / 2, (PANEL_W - 24 - 8) / 2}

// A filled number field with a one-letter prefix.
num_field :: proc(prefix, name: string, value: f64, label := "") -> (f64, bool) {
	typed, done := ui.field(
		format_num(value),
		{name = name, prefix = prefix, style = .Filled, variant = .Compact, label = label, height = ui.fixed(ROW_H)},
	)
	return number_of(typed, done, value)
}

number_of :: proc(typed: string, done: bool, value: f64) -> (f64, bool) {
	if !done {
		return 0, false
	}

	number, ok := design.css_number(strings.trim_space(typed))
	if !ok {
		return 0, false
	}

	number = clamp(number, -NUM_FIELD_MAX, NUM_FIELD_MAX)
	return number, number != value
}

percent_of :: proc(typed: string, done: bool) -> (f64, bool) {
	if !done {
		return 0, false
	}

	trimmed := strings.trim_space(strings.trim_right(strings.trim_space(typed), "%"))
	number, ok := design.css_number(trimmed)
	return number, ok
}

format_num :: proc(value: f64) -> string {
	if value == f64(i64(value)) {
		return tprintf("%d", i64(value))
	}

	return tprintf("%.2f", value)
}

css_color :: proc(color: design.Color) -> string {
	if color.a == 255 {
		return tprintf("#%02x%02x%02x", color.r, color.g, color.b)
	}

	return tprintf("#%02x%02x%02x%02x", color.r, color.g, color.b, color.a)
}

hex_text :: proc(color: Color) -> string {
	return tprintf("%02X%02X%02X", color.r, color.g, color.b)
}

alpha_text :: proc(alpha: u8) -> string {
	return tprintf("%d%%", int(math.round(f32(alpha) / 255 * 100)))
}

hex_field :: proc(name: string, color: Color, label := "Color") -> (Color, bool) {
	typed, done := ui.field(
		hex_text(color),
		{name = name, style = .Bare, variant = .Compact, pad = 0, label = label, height = ui.fixed(28)},
	)
	if !done {
		return {}, false
	}

	text := strings.trim_space(typed)
	if text == "" {
		return {}, false
	}
	if text[0] != '#' {
		text = tprintf("#%s", text)
	}

	parsed, valid := design.parse_color(text)
	if !valid {
		return {}, false
	}

	new_color := Color{parsed.r, parsed.g, parsed.b, parsed.a}
	if len(text) == 7 || len(text) == 4 {
		new_color.a = color.a
	}
	return new_color, new_color != color
}

alpha_field :: proc(name: string, alpha: u8) -> (u8, bool) {
	typed, done := ui.field(
		alpha_text(alpha),
		{
			name = name,
			style = .Bare,
			variant = .Compact,
			pad = 0,
			align_right = true,
			label = "Opacity",
			width = ui.fixed(44),
			height = ui.fixed(28),
		},
	)
	percent, ok := percent_of(typed, done)
	if !ok {
		return 0, false
	}

	new_alpha := u8(math.round(clamp(percent, 0, 100) / 100 * 255))
	return new_alpha, new_alpha != alpha
}

color_swatch :: proc(color: Color, target: Picker_Target, id, prop, title: string, enabled := true) {
	if ui.open(
		{
			width = ui.fixed(16),
			height = ui.fixed(16),
			radius = theme.RADIUS_SM,
			role = "button",
			label = tprintf("Pick %s color", strings.to_lower(title, tick_alloc())),
		},
	) {
		if enabled && ui.pressed() {
			anchor, _ := ui.rect_of(color_bar_id)
			color_picker_toggle(target, id, prop, title, color, anchor)
		}
		if enabled {
			ui.clickable()
		}
		ui.paint({width = ui.grow(), height = ui.grow()}, color, ui.swatch_paint)
	}
}

color_row :: proc(id, prop: string, fill: design.Fill, title: string, hidden := false) {
	shown := "None"
	swatch: Color
	solid := false

	switch paint_fill in fill {
	case design.Solid:
		swatch = {paint_fill.color.r, paint_fill.color.g, paint_fill.color.b, paint_fill.color.a}
		solid = true
	case design.Linear_Gradient:
		shown = "Gradient"
	case design.Image_Fill:
		shown = "Image"
	}

	if color_bar(picker_targets(.Css, id, prop)) {
		color_swatch(swatch, .Css, id, prop, title, solid && !hidden)
		if !solid || hidden {
			label := shown
			if hidden {
				label = hex_text(swatch)
			}
			ui.label(label, {variant = .Compact, tone = .Muted, width = ui.grow()})
			if hidden {
				ui.label(alpha_text(swatch.a), {variant = .Compact, tone = .Muted})
			}
			return
		}

		if new_color, ok := hex_field(tprintf("insp-hex-%s", prop), swatch, title); ok {
			set_css(id, prop, css_color({new_color.r, new_color.g, new_color.b, new_color.a}))
		}

		if new_alpha, ok := alpha_field(tprintf("insp-alpha-%s", prop), swatch.a); ok {
			set_css(id, prop, css_color({swatch.r, swatch.g, swatch.b, new_alpha}))
		}
	}
}

set_canvas_color :: proc(color: Color, save: bool) {
	opaque := Color{color.r, color.g, color.b, 255}
	render.state.background = opaque
	render.state.dirty = true
	if !save {
		return
	}

	pref_value := ""
	hex := u32(opaque.r) << 16 | u32(opaque.g) << 8 | u32(opaque.b)
	if hex != DEFAULT_CANVAS {
		pref_value = fmt.tprintf("%06x", hex)
	}
	pref_set("canvas_color", pref_value)
}

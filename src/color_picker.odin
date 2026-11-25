package designobo

import "core:math"
import "core:slice"
import "core:strings"
import "design"
import "platform"
import "render"
import "theme"
import "ui"
import sdl "vendor:sdl3"

PICKER_W :: f32(300)
PICKER_AREA_W :: f32(276)
PICKER_AREA_H :: f32(150)
PICKER_BAR_H :: f32(10)
PICKER_PAGE_COLORS :: 8
PICKER_WALK_MAX :: 20_000

Picker_Target :: enum u8 {
	None,
	Page,
	Css,
}

Picker_Drag :: enum u8 {
	None,
	Area,
	Hue,
	Alpha,
}

Picker :: struct {
	target:      Picker_Target,
	id, prop:    string,
	title:       string,
	mem:         Swap,
	anchor:      Rect,
	page:        i64,
	hue, sat:    f32,
	value:       f32,
	alpha:       f32,
	drag:        Picker_Drag,
	eyedropping: bool,
	page_colors: [PICKER_PAGE_COLORS]Color,
	page_count:  int,
	opened_tick: u64,
}

picker: Picker

color_picker_toggle :: proc(target: Picker_Target, id, prop, title: string, color: Color, anchor: Rect) {
	if picker.target == target && picker.id == id && picker.prop == prop {
		color_picker_close()
		return
	}

	picker_alloc := swap(&picker.mem)
	picker.target = target
	picker.id = strings.clone(id, picker_alloc)
	picker.prop = strings.clone(prop, picker_alloc)
	picker.title = strings.clone(title, picker_alloc)
	picker.anchor = anchor
	picker.page = app.page
	picker.drag = .None
	picker.eyedropping = false
	picker.opened_tick = ui.tick_count
	picker_set(color)
	picker_collect_page_colors()
}

picker_targets :: proc(target: Picker_Target, id, prop: string) -> bool {
	return picker.target == target && picker.id == id && picker.prop == prop
}

color_picker_close :: proc() {
	picker.target = .None
	picker.drag = .None
	picker.eyedropping = false
}

@(private = "file")
picker_set :: proc(color: Color) {
	picker.hue, picker.sat, picker.value = rgb_to_hsv(color)
	picker.alpha = f32(color.a) / 255
}

@(private = "file")
picker_color :: proc() -> Color {
	color := hsv_to_rgb(picker.hue, picker.sat, picker.value)
	color.a = u8(math.round(clamp(picker.alpha, 0, 1) * 255))
	return color
}

@(private = "file")
picker_apply :: proc() {
	color := picker_color()
	switch picker.target {
	case .None:
	case .Page:
		set_canvas_color(color, true)
	case .Css:
		set_css(picker.id, picker.prop, css_color({color.r, color.g, color.b, color.a}))
	}
}

@(private = "file")
picker_still_valid :: proc() -> bool {
	if picker.page != app.page || app.focus {
		return false
	}

	switch picker.target {
	case .None:
		return false
	case .Page:
		return len(app.selection) == 0
	case .Css:
		return len(app.selection) == 1 && app.selection[0] == picker.id
	}
	return false
}

color_picker :: proc() {
	if picker.target == .None {
		return
	}

	if !picker_still_valid() {
		color_picker_close()
		return
	}

	if ui.key(sdl.K_ESCAPE) {
		if picker.eyedropping {
			picker.eyedropping = false
		} else {
			color_picker_close()
			return
		}
	}

	picker_rect, has_rect := ui.rect_of(ui.id("color-picker"))
	panel_rect, _ := ui.rect_of(ui.id("inspector-panel"))
	mouse := platform.state.mouse
	pressed_outside :=
		platform.state.pressed &&
		has_rect &&
		!contains(picker_rect, mouse) &&
		!contains(panel_rect, mouse) &&
		!picker.eyedropping &&
		ui.tick_count != picker.opened_tick
	if pressed_outside {
		color_picker_close()
		return
	}

	picker_h := f32(346)
	if picker.page_count == 0 {
		picker_h -= 56
	}
	picker_x := inspector_rect().x - INSET - PICKER_W
	picker_y := clamp(picker.anchor.y, TITLE_H, max(platform.state.h - picker_h - INSET, TITLE_H))

	if ui.open(
		{
			name = "color-picker",
			float = {to = .Rect, rect = {picker_x, picker_y, PICKER_W, picker_h}, z = 5},
			width = ui.fixed(PICKER_W),
			padding = ui.all(12),
			gap = 12,
			fill = theme.SURFACE,
			line = theme.LINE,
			line_w = hairline(),
			radius = theme.RADIUS_XL,
			shadow = {{0, 12}, 32, {0, 0, 0, 90}},
			block = true,
		},
	) {
		if ui.open({dir = .Row, width = ui.grow(), height = ui.fixed(20), gap = 4, align = .Center}) {
			ui.label(picker.title, {variant = .Label, weight = .Semibold, tone = .Secondary, width = ui.grow()})
			if ui.icon_button(.Eyedropper, "Pick a color from the canvas", on = picker.eyedropping, size = 20) {
				picker.eyedropping = !picker.eyedropping
			}
			if ui.icon_button(.Close, "Close", size = 20) {
				color_picker_close()
			}
		}

		picker_area()
		picker_hue_bar()
		picker_alpha_bar()
		picker_value_row()
		picker_page_row()
	}

	if picker.drag != .None && !platform.state.down {
		picker.drag = .None
		picker_apply()
	}
}

@(private = "file")
picker_area :: proc() {
	if ui.open(
		{
			width = ui.fixed(PICKER_AREA_W),
			height = ui.fixed(PICKER_AREA_H),
			role = "slider",
			label = "Saturation and brightness",
		},
	) {
		area := ui.rect()
		if ui.pressed() {
			picker.drag = .Area
		}
		if picker.drag == .Area && platform.state.down && area.w > 0 {
			mouse := platform.state.mouse
			picker.sat = clamp((mouse.x - area.x) / area.w, 0, 1)
			picker.value = 1 - clamp((mouse.y - area.y) / area.h, 0, 1)
			picker_live()
		}

		Area_Paint :: struct {
			hue, sat, value: f32,
		}
		draw :: proc(box: Rect, data: ^Area_Paint) {
			base := hsv_to_rgb(data.hue, 1, 1)
			ui.paint_rect(box, base, 6)
			ui.paint_gradient(box, theme.WHITE, {255, 255, 255, 0}, 6, 90)
			ui.paint_gradient(box, {0, 0, 0, 0}, theme.BLACK, 6, 180)

			handle_x := box.x + data.sat * box.w
			handle_y := box.y + (1 - data.value) * box.h
			handle := Rect{handle_x - 6, handle_y - 6, 12, 12}
			ui.paint_shadow(handle, {{0, 1}, 3, {0, 0, 0, 128}}, 6)
			ui.paint_stroke(handle, theme.WHITE, 6, 2)
		}
		ui.background(Area_Paint{picker.hue, picker.sat, picker.value}, draw)
	}
}

@(private = "file")
HUE_STOPS := [7]Color {
	{255, 0, 0, 255},
	{255, 255, 0, 255},
	{0, 255, 0, 255},
	{0, 255, 255, 255},
	{0, 0, 255, 255},
	{255, 0, 255, 255},
	{255, 0, 0, 255},
}

@(private = "file")
picker_hue_bar :: proc() {
	if ui.open({width = ui.fixed(PICKER_AREA_W), height = ui.fixed(PICKER_BAR_H), role = "slider", label = "Hue"}) {
		bar := ui.rect()
		if ui.pressed() {
			picker.drag = .Hue
		}
		if picker.drag == .Hue && platform.state.down && bar.w > 0 {
			inner_w := bar.w - PICKER_BAR_H
			picker.hue = clamp((platform.state.mouse.x - bar.x - PICKER_BAR_H / 2) / inner_w, 0, 1) * 360
			picker_live()
		}

		draw :: proc(box: Rect, hue: ^f32) {
			radius := box.h / 2
			ui.paint_rect({box.x, box.y, box.h, box.h}, HUE_STOPS[0], radius)
			ui.paint_rect({box.x + box.w - box.h, box.y, box.h, box.h}, HUE_STOPS[6], radius)

			inner_x := box.x + radius
			inner_w := box.w - box.h
			segment_w := inner_w / 6
			for i in 0 ..< 6 {
				segment := Rect{inner_x + f32(i) * segment_w, box.y, segment_w + 0.5, box.h}
				ui.paint_gradient(segment, HUE_STOPS[i], HUE_STOPS[i + 1])
			}

			handle_x := inner_x + hue^ / 360 * inner_w
			handle := Rect{handle_x - 7, box.y + box.h / 2 - 7, 14, 14}
			ui.paint_shadow(handle, {{0, 1}, 3, {0, 0, 0, 128}}, 7)
			ui.paint_rect(handle, hsv_to_rgb(hue^, 1, 1), 7)
			ui.paint_stroke(handle, theme.WHITE, 7, 2)
		}
		ui.background(picker.hue, draw)
	}
}

@(private = "file")
picker_alpha_bar :: proc() {
	if ui.open(
		{width = ui.fixed(PICKER_AREA_W), height = ui.fixed(PICKER_BAR_H), role = "slider", label = "Opacity"},
	) {
		bar := ui.rect()
		if ui.pressed() {
			picker.drag = .Alpha
		}
		if picker.drag == .Alpha && platform.state.down && bar.w > 0 {
			inner_w := bar.w - PICKER_BAR_H
			picker.alpha = clamp((platform.state.mouse.x - bar.x - PICKER_BAR_H / 2) / inner_w, 0, 1)
			picker_live()
		}

		Alpha_Paint :: struct {
			color: Color,
			alpha: f32,
		}
		draw :: proc(box: Rect, data: ^Alpha_Paint) {
			radius := box.h / 2
			ui.paint_rect(box, theme.SURFACE, radius)
			clear_color := data.color
			clear_color.a = 0
			solid := data.color
			solid.a = 255
			ui.paint_gradient(box, clear_color, solid, radius)
			ui.paint_stroke(box, theme.LINE, radius)

			handle_x := box.x + radius + data.alpha * (box.w - box.h)
			handle := Rect{handle_x - 7, box.y + box.h / 2 - 7, 14, 14}
			shown := solid
			shown.a = u8(data.alpha * 255)
			ui.paint_shadow(handle, {{0, 1}, 3, {0, 0, 0, 128}}, 7)
			ui.paint_rect(handle, theme.SURFACE, 7)
			ui.paint_rect(handle, shown, 7)
			ui.paint_stroke(handle, theme.WHITE, 7, 2)
		}
		ui.background(Alpha_Paint{picker_color(), picker.alpha}, draw)
	}
}

@(private = "file")
picker_value_row :: proc() {
	color := picker_color()
	if ui.open(
		{
			dir = .Row,
			width = ui.grow(),
			height = ui.fixed(ROW_H),
			padding = {left = 6, right = 8},
			gap = 8,
			align = .Center,
			radius = theme.RADIUS_MD,
			fill = theme.SURFACE_RAISED,
		},
	) {
		ui.paint({width = ui.fixed(16), height = ui.fixed(16)}, color, ui.swatch_paint)

		if new_color, ok := hex_field("picker-hex", color, "Hex"); ok {
			picker_set(new_color)
			picker_apply()
		}

		if new_alpha, ok := alpha_field("picker-alpha", color.a); ok {
			picker.alpha = f32(new_alpha) / 255
			picker_apply()
		}
	}
}

@(private = "file")
picker_page_row :: proc() {
	if picker.page_count == 0 {
		return
	}

	current := picker_color()
	if ui.open({width = ui.grow(), gap = 6}) {
		ui.label("On this page", {variant = .Meta, weight = .Medium, tone = .Muted})
		if ui.open({dir = .Row, gap = 4}) {
			for color, i in picker.page_colors[:picker.page_count] {
				if ui.open(
					{
						width = ui.fixed(22),
						height = ui.fixed(22),
						align = .Center,
						justify = .Center,
						radius = theme.RADIUS_MD,
						key = i,
						role = "button",
						label = hex_text(color),
					},
				) {
					if ui.pressed() {
						picker_set(color)
						picker_apply()
					}
					ui.clickable()
					if color == current {
						ui.line(theme.ACCENT)
						ui.line_width(1.5)
					} else if ui.is_hot() {
						ui.line(theme.LINE)
					}
					ui.paint({width = ui.fixed(16), height = ui.fixed(16)}, color, ui.swatch_paint)
					ui.tooltip(hex_text(color))
				}
			}
		}
	}
}

@(private = "file")
picker_live :: proc() {
	if picker.target == .Page {
		set_canvas_color(picker_color(), false)
	}
}

color_picker_eyedrop :: proc(inside: bool) -> bool {
	if picker.target == .None || !picker.eyedropping {
		return false
	}

	if !platform.state.pressed || !inside {
		return false
	}

	mouse := platform.state.mouse
	picked := render.state.background
	_, _, picked_id := render.pick(f64(mouse.x), f64(mouse.y), "", {.Deep})
	if ref, ok := render.node_ref(picked_id); ok {
		drawn_frame := &render.state.frames[ref.frame]
		for node_index := int(ref.node); node_index >= 0; {
			node := &drawn_frame.nodes[node_index]
			if node.fill.a > 0 {
				picked = node.fill
				break
			}
			if node.stroke.a > 0 && node.stroke_width > 0 {
				picked = node.stroke
				break
			}
			if node_index == 0 {
				break
			}
			node_index = int(node.parent)
		}
	}

	picker.eyedropping = false
	picker_set(picked)
	picker_apply()
	return true
}

@(private = "file")
picker_collect_page_colors :: proc() {
	Counted :: struct {
		color: Color,
		count: int,
	}

	counts := make(map[Color]int, allocator = tick_alloc())
	walked := 0

	count_color :: proc(counts: ^map[Color]int, color: design.Color) {
		if color.a == 0 {
			return
		}
		counts[Color{color.r, color.g, color.b, color.a}] += 1
	}

	count_paint :: proc(counts: ^map[Color]int, paint: design.Paint) {
		if solid, ok := paint.fill.(design.Solid); ok {
			count_color(counts, solid.color)
		}
		if stroke, ok := paint.stroke.?; ok {
			count_color(counts, stroke.color)
		}
	}

	walk :: proc(counts: ^map[Color]int, node: design.Node, walked: ^int) {
		walked^ += 1
		if walked^ > PICKER_WALK_MAX {
			return
		}

		#partial switch layer in node {
		case ^design.Box:
			count_paint(counts, layer.paint)
			for child in layer.children {
				walk(counts, child, walked)
			}
		case ^design.Rect:
			count_paint(counts, layer.paint)
		case ^design.Image:
			count_paint(counts, layer.paint)
		case ^design.Text:
			count_color(counts, layer.color)
		}
	}

	for frame in app.frames {
		if frame.read != .Read || frame.doc.root == nil {
			continue
		}
		walk(&counts, frame.doc.root, &walked)
	}

	ranked := make([dynamic]Counted, tick_alloc())
	for color, count in counts {
		append(&ranked, Counted{color, count})
	}
	slice.sort_by(ranked[:], proc(a, b: Counted) -> bool {
		if a.count != b.count {
			return a.count > b.count
		}
		return transmute(u32)a.color < transmute(u32)b.color
	})

	picker.page_count = min(len(ranked), PICKER_PAGE_COLORS)
	for i in 0 ..< picker.page_count {
		picker.page_colors[i] = ranked[i].color
	}
}

rgb_to_hsv :: proc(color: Color) -> (hue, sat, value: f32) {
	r := f32(color.r) / 255
	g := f32(color.g) / 255
	b := f32(color.b) / 255
	high := max(r, g, b)
	low := min(r, g, b)
	delta := high - low

	value = high
	if high > 0 {
		sat = delta / high
	}
	if delta == 0 {
		return picker.hue, sat, value
	}

	switch high {
	case r:
		hue = 60 * math.mod((g - b) / delta, 6)
	case g:
		hue = 60 * ((b - r) / delta + 2)
	case:
		hue = 60 * ((r - g) / delta + 4)
	}
	if hue < 0 {
		hue += 360
	}
	return
}

hsv_to_rgb :: proc(hue, sat, value: f32) -> Color {
	h := math.mod(hue, 360) / 60
	chroma := value * sat
	x := chroma * (1 - abs(math.mod(h, 2) - 1))
	r, g, b: f32
	switch {
	case h < 1:
		r, g, b = chroma, x, 0
	case h < 2:
		r, g, b = x, chroma, 0
	case h < 3:
		r, g, b = 0, chroma, x
	case h < 4:
		r, g, b = 0, x, chroma
	case h < 5:
		r, g, b = x, 0, chroma
	case:
		r, g, b = chroma, 0, x
	}
	m := value - chroma
	return {u8(math.round((r + m) * 255)), u8(math.round((g + m) * 255)), u8(math.round((b + m) * 255)), 255}
}

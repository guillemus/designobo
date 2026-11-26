package designobo

import "../vendor/doui"
import sdl "../vendor/doui/vendor/sdl3"
import "core:math"
import "core:slice"
import "core:strings"
import "design"
import "look"
import "platform"
import "render"
import "theme"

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
	Theme_Var,
}

Picker_Tab :: enum u8 {
	Theme,
	Custom,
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
	tab:         Picker_Tab,
	eyedropping: bool,
	page_colors: [PICKER_PAGE_COLORS]Color,
	page_count:  int,
	opened_tick: u64,
	rect:        Rect,
}

picker: Picker

color_picker_toggle :: proc(target: Picker_Target, id, prop, title: string, color: Color, anchor: Rect) {
	if picker.target == target && picker.id == id && picker.prop == prop {
		color_picker_close()
		return
	}

	font_picker_close()
	picker_alloc := swap(&picker.mem)
	picker.target = target
	picker.id = strings.clone(id, picker_alloc)
	picker.prop = strings.clone(prop, picker_alloc)
	picker.title = strings.clone(title, picker_alloc)
	picker.anchor = anchor
	picker.page = app.page
	picker.drag = .None
	picker.eyedropping = false
	picker.opened_tick = clock.ticks
	picker.tab = .Custom
	if picker_themed() && (current_token(id, prop) != "" || color.a == 0) {
		picker.tab = .Theme
	}
	picker_set(color)
	picker_collect_page_colors()
}

picker_themed :: proc() -> bool {
	return picker.target == .Css && app_theme() != nil
}

picker_targets :: proc(target: Picker_Target, id, prop: string) -> bool {
	return picker.target == target && picker.id == id && picker.prop == prop
}

color_picker_contains :: proc(point: [2]f32) -> bool {
	return picker.target != .None && picker.rect.w > 0 && contains(picker.rect, point)
}

color_picker_close :: proc() {
	picker.target = .None
	picker.rect = {}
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
		value := css_color({color.r, color.g, color.b, color.a})
		if picker.prop == "border-color" && !node_has_stroke(picker.id) {
			set_css(picker.id, "border", tprintf("1px solid %s", value))
		} else {
			set_css(picker.id, picker.prop, value)
		}
	case .Theme_Var:
		theme_editor_pick(picker.prop, color)
	}
}

@(private = "file")
picker_still_valid :: proc() -> bool {
	if picker.target == .Theme_Var {
		return theme_editor.open && (picker.prop != "shadow-color" || theme_editor.pop == .Shadows)
	}
	if picker.page != app.page || app.focus || theme_editor.open {
		return false
	}

	switch picker.target {
	case .None:
		return false
	case .Page:
		return len(app.selection) == 0
	case .Css:
		return len(app.selection) == 1 && app.selection[0] == picker.id
	case .Theme_Var:
	}
	return false
}

@(private = "file")
picker_escape :: proc() -> bool {
	for &event in platform.state.events {
		if event.kind == .Key && !event.used && event.key == sdl.K_ESCAPE && event.mods == {} {
			event.used = true
			return true
		}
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

	if picker.target != .Theme_Var && picker_escape() {
		if picker.eyedropping {
			picker.eyedropping = false
		} else {
			color_picker_close()
			return
		}
	}

	ctx := &doui_host.ctx
	id := doui.make_id(ctx, #location(), 0)
	previous, has_rect := ctx.previous[id]
	mouse := ctx.pointer.pos
	pressed_outside :=
		ctx.pointer.pressed[.Left] &&
		has_rect &&
		!doui.rect_contains(previous.rect, mouse) &&
		(picker.target == .Theme_Var || !contains(inspector_state.panel, mouse)) &&
		!picker.eyedropping &&
		clock.ticks != picker.opened_tick
	if pressed_outside {
		color_picker_close()
		return
	}

	picker_h := f32(346)
	if picker.page_count == 0 {
		picker_h -= 56
	}
	if picker_themed() {
		picker_h += 44
	}
	if has_rect {
		picker_h = previous.rect.h
		picker.rect = doui_rect(previous.rect)
	}
	picker_x := inspector_rect().x - INSET - PICKER_W
	picker_y := clamp(picker.anchor.y, TITLE_H, max(platform.state.h - picker_h - INSET, TITLE_H))
	if picker.target == .Theme_Var {
		picker_x = picker.anchor.x + picker.anchor.w + 8
		if picker_x + PICKER_W > platform.state.w - INSET {
			picker_x = picker.anchor.x - PICKER_W - 8
		}
	}

	panel := doui.Box {
		width = doui.fixed(PICKER_W),
		padding = doui.pad(12, 12),
		gap = 12,
		fill = theme.SURFACE,
		border = theme.LINE,
		border_width = hairline(),
		radius = theme.RADIUS_XL,
		shadow = {offset = {0, 12}, blur = 32, color = {0, 0, 0, 90}},
		block_pointer = true,
	}
	anchor := doui.Anchor {
		mode = .Rect,
		rect = {picker_x + PICKER_W, picker_y, 0, 0},
		side = .Left,
	}
	doui.layer_begin(ctx, id, {anchor = anchor, keep_focus = true, box = panel})
	title_row := doui.Box {
		width  = doui.grow(),
		height = doui.fixed(20),
		gap    = 4,
		align  = .Center,
	}
	custom := !picker_themed() || picker.tab == .Custom
	if doui.row(ctx, title_row) {
		dk_label(picker.title, {variant = .Label, weight = .Semibold, tone = .Secondary, width = doui.grow()})
		if picker.target == .Theme_Var {
			dk_label(
				tprintf("--%s · %s", picker.prop, theme_editor.dark ? "dark" : "light"),
				{variant = .Label, tone = .Muted},
			)
		} else {
			if custom &&
			   dk_icon_button(.Eyedropper, "Pick a color from the canvas", on = picker.eyedropping, size = 20) {
				picker.eyedropping = !picker.eyedropping
			}
			if dk_icon_button(.Close, "Close", size = 20) {
				color_picker_close()
			}
		}
	}

	if picker_themed() {
		picked := Picker_Tab(dk_segmented({"Theme", "Custom"}, int(picker.tab)))
		if picked != picker.tab {
			picker.tab = picked
			picker.eyedropping = false
		}
	}

	if custom {
		picker_area()
		picker_hue_bar()
		if picker.target != .Theme_Var {
			picker_alpha_bar()
		}
		picker_value_row()
		if picker.target != .Theme_Var {
			picker_page_row()
		}
	} else {
		picker_theme_list()
	}
	doui.layer_end(ctx)

	if picker.drag != .None && !platform.state.down {
		picker.drag = .None
		picker_apply()
	}
}

@(private = "file")
picker_slider :: proc(
	label: string,
	height: f32,
	drag: Picker_Drag,
	draw: proc(rect: Rect, data: rawptr),
	data: rawptr,
	loc := #caller_location,
) -> (
	Rect,
	bool,
) {
	ctx := &doui_host.ctx
	box := doui.Box {
		width     = doui.fixed(PICKER_AREA_W),
		height    = doui.fixed(height),
		clickable = true,
		role      = .Slider,
		label     = label,
	}
	result := dk_host(box, draw, data, loc)
	if result.pressed && ctx.pointer.pressed[.Left] {
		picker.drag = drag
	}
	rect := doui_rect(result.rect)
	return rect, picker.drag == drag && platform.state.down && rect.w > 0
}

@(private = "file")
Area_Paint :: struct {
	hue, sat, value: f32,
}

@(private = "file")
area_draw :: proc(box: Rect, raw: rawptr) {
	data := (^Area_Paint)(raw)
	base := hsv_to_rgb(data.hue, 1, 1)
	look.paint_rect(box, base, 6)
	look.paint_gradient(box, theme.WHITE, {255, 255, 255, 0}, 6, 90)
	look.paint_gradient(box, {0, 0, 0, 0}, theme.BLACK, 6, 180)

	handle_x := box.x + data.sat * box.w
	handle_y := box.y + (1 - data.value) * box.h
	handle := Rect{handle_x - 6, handle_y - 6, 12, 12}
	look.paint_shadow(handle, {{0, 1}, 3, {0, 0, 0, 128}}, 6)
	look.paint_stroke(handle, theme.WHITE, 6, 2)
}

@(private = "file")
picker_area :: proc() {
	paint := new_clone(Area_Paint{picker.hue, picker.sat, picker.value}, tick_alloc())
	area, dragging := picker_slider("Saturation and brightness", PICKER_AREA_H, .Area, area_draw, paint)
	if dragging {
		mouse := platform.state.mouse
		picker.sat = clamp((mouse.x - area.x) / area.w, 0, 1)
		picker.value = 1 - clamp((mouse.y - area.y) / area.h, 0, 1)
		picker_live()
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
hue_draw :: proc(box: Rect, raw: rawptr) {
	hue := (^f32)(raw)^
	radius := box.h / 2
	look.paint_rect({box.x, box.y, box.h, box.h}, HUE_STOPS[0], radius)
	look.paint_rect({box.x + box.w - box.h, box.y, box.h, box.h}, HUE_STOPS[6], radius)

	inner_x := box.x + radius
	inner_w := box.w - box.h
	segment_w := inner_w / 6
	for i in 0 ..< 6 {
		segment := Rect{inner_x + f32(i) * segment_w, box.y, segment_w + 0.5, box.h}
		look.paint_gradient(segment, HUE_STOPS[i], HUE_STOPS[i + 1])
	}

	handle_x := inner_x + hue / 360 * inner_w
	handle := Rect{handle_x - 7, box.y + box.h / 2 - 7, 14, 14}
	look.paint_shadow(handle, {{0, 1}, 3, {0, 0, 0, 128}}, 7)
	look.paint_rect(handle, hsv_to_rgb(hue, 1, 1), 7)
	look.paint_stroke(handle, theme.WHITE, 7, 2)
}

@(private = "file")
picker_hue_bar :: proc() {
	bar, dragging := picker_slider("Hue", PICKER_BAR_H, .Hue, hue_draw, new_clone(picker.hue, tick_alloc()))
	if dragging {
		inner_w := bar.w - PICKER_BAR_H
		picker.hue = clamp((platform.state.mouse.x - bar.x - PICKER_BAR_H / 2) / inner_w, 0, 1) * 360
		picker_live()
	}
}

@(private = "file")
Alpha_Paint :: struct {
	color: Color,
	alpha: f32,
}

@(private = "file")
alpha_draw :: proc(box: Rect, raw: rawptr) {
	data := (^Alpha_Paint)(raw)
	radius := box.h / 2
	look.paint_rect(box, theme.SURFACE, radius)
	clear_color := data.color
	clear_color.a = 0
	solid := data.color
	solid.a = 255
	look.paint_gradient(box, clear_color, solid, radius)
	look.paint_stroke(box, theme.LINE, radius)

	handle_x := box.x + radius + data.alpha * (box.w - box.h)
	handle := Rect{handle_x - 7, box.y + box.h / 2 - 7, 14, 14}
	shown := solid
	shown.a = u8(data.alpha * 255)
	look.paint_shadow(handle, {{0, 1}, 3, {0, 0, 0, 128}}, 7)
	look.paint_rect(handle, theme.SURFACE, 7)
	look.paint_rect(handle, shown, 7)
	look.paint_stroke(handle, theme.WHITE, 7, 2)
}

@(private = "file")
picker_alpha_bar :: proc() {
	paint := new_clone(Alpha_Paint{picker_color(), picker.alpha}, tick_alloc())
	bar, dragging := picker_slider("Opacity", PICKER_BAR_H, .Alpha, alpha_draw, paint)
	if dragging {
		inner_w := bar.w - PICKER_BAR_H
		picker.alpha = clamp((platform.state.mouse.x - bar.x - PICKER_BAR_H / 2) / inner_w, 0, 1)
		picker_live()
	}
}

@(private = "file")
picker_value_row :: proc() {
	color := picker_color()
	row := doui.Box {
		width = doui.grow(),
		height = doui.fixed(ROW_H),
		padding = {left = 6, right = 8},
		gap = 8,
		align = .Center,
		radius = theme.RADIUS_MD,
		fill = theme.SURFACE_RAISED,
	}
	if doui.row(&doui_host.ctx, row) {
		dk_host({width = doui.fixed(16), height = doui.fixed(16)}, swatch_draw, new_clone(color, tick_alloc()))

		if new_color, ok := hex_input("picker-hex", color, "Hex"); ok {
			picker_set(new_color)
			picker_apply()
		}

		if !(picker.target == .Theme_Var && picker.prop == "shadow-color") {
			if new_alpha, ok := alpha_input("picker-alpha", color.a); ok {
				picker.alpha = f32(new_alpha) / 255
				picker_apply()
			}
		}
	}
}

@(private = "file")
picker_page_row :: proc() {
	if picker.page_count == 0 {
		return
	}

	ctx := &doui_host.ctx
	current := picker_color()
	if doui.column(ctx, {width = doui.grow(), gap = 6}) {
		dk_label("On this page", {variant = .Meta, weight = .Medium, tone = .Muted})
		if doui.row(ctx, {gap = 4}) {
			for color, i in picker.page_colors[:picker.page_count] {
				hex := hex_text(color)
				id := doui.make_id(ctx, #location(), u64(i))
				result := doui.interact(ctx, id)
				if result.pressed && ctx.pointer.pressed[.Left] {
					picker_set(color)
					picker_apply()
				}
				box := doui.Box {
					width     = doui.fixed(22),
					height    = doui.fixed(22),
					align     = .Center,
					justify   = .Center,
					radius    = theme.RADIUS_MD,
					clickable = true,
					cursor    = .Pointer,
					role      = .Button,
					label     = hex,
				}
				if color == current {
					box.border = theme.ACCENT
					box.border_width = 1.5
				} else if result.hovered {
					box.border = theme.LINE
					box.border_width = 1
				}
				doui.enter_node(ctx, id, box)
				dk_host({width = doui.fixed(16), height = doui.fixed(16)}, swatch_draw, new_clone(color, tick_alloc()))
				doui.leave(ctx)
				dk_tooltip(hex, id)
			}
		}
	}
}


@(private = "file")
picker_live :: proc() {
	#partial switch picker.target {
	case .Page:
		set_canvas_color(picker_color(), false)
	case .Theme_Var:
		picker_apply()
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

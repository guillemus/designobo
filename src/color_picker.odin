package designobo

import "app:design"
import "app:platform"
import "app:render"
import "app:theme"
import "core:slice"
import "core:strings"
import "libs:dui"

PICKER_W :: f32(300)
PICKER_AREA_W :: f32(276)
PICKER_AREA_H :: f32(150)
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

Picker :: struct {
	target:      Picker_Target,
	id, prop:    string,
	title:       string,
	mem:         Swap,
	anchor:      Rect,
	page:        i64,
	color:       Color,
	dragging:    bool,
	tab:         Picker_Tab,
	eyedropping: bool,
	page_colors: [PICKER_PAGE_COLORS]Color,
	page_count:  int,
	opened_tick: u64,
	rect:        Rect,
}

picker: Picker

color_picker_toggle :: proc(
	target: Picker_Target,
	id, prop, title: string,
	color: Color,
	anchor: Rect,
) {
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
	picker.dragging = false
	picker.eyedropping = false
	picker.opened_tick = clock.ticks
	picker.tab = .Custom
	if picker_themed() && (current_token(id, prop) != "" || color.a == 0) {
		picker.tab = .Theme
	}
	picker.color = color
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
	picker.dragging = false
	picker.eyedropping = false
}

@(private = "file")
picker_apply :: proc() {
	color := picker.color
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
		shown := theme_editor.open || theme_tab_shown()
		return shown && (picker.prop != "shadow-color" || theme_editor.pop == .Shadows)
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
		return inspector_shows(picker.id)
	case .Theme_Var:
	}
	return false
}

// color_picker_shown says whether the picker is open, and so takes Escape.
color_picker_shown :: proc() -> bool {
	return picker.target != .None && picker_still_valid()
}

color_picker :: proc() {
	if picker.target == .None do return

	if !picker_still_valid() {
		color_picker_close()
		return
	}

	in_sheet := picker.target == .Theme_Var && theme_editor.open
	if !in_sheet && !dui_typing() && take_key(.Escape) {
		if picker.eyedropping {
			picker.eyedropping = false
		} else {
			color_picker_close()
			return
		}
	}

	ui := dui_host.ui
	id := dui.make_id(ui, #location(), 0)
	previous, has_rect := dui.prev_get(ui, id)
	keep := inspector_state.panel
	if in_sheet do keep = {}

	if !picker.eyedropping && panel_pressed_outside(id, picker.opened_tick, keep) {
		color_picker_close()
		return
	}

	picker_h := f32(326)
	if picker.page_count == 0 do picker_h -= 34
	if picker_themed() do picker_h += 44
	if has_rect {
		picker_h = previous.rect.h
		picker.rect = dui_rect(previous.rect)
	}
	picker_x := inspector_rect().x - INSET - PICKER_W
	picker_y := clamp(picker.anchor.y, TITLE_H, max(platform.state.h - picker_h - INSET, TITLE_H))
	if picker.target == .Theme_Var && picker.prop == "shadow-color" {
		picker_x -= EDITOR_POP_W + INSET
	}
	if in_sheet {
		picker_x = picker.anchor.x + picker.anchor.w + 8
		if picker_x + PICKER_W > platform.state.w - INSET {
			picker_x = picker.anchor.x - PICKER_W - 8
		}
	}

	panel := dui.Box {
		width = dui.fixed(PICKER_W),
		padding = dui.pad(12, 12),
		gap = 12,
		fill = theme.SURFACE,
		border = theme.LINE,
		border_width = hairline(),
		radius = theme.RADIUS_XL,
		shadow = {offset = {0, 12}, blur = 32, color = {0, 0, 0, 90}},
		block_pointer = true,
	}
	anchor := dui.Anchor {
		mode = .Rect,
		rect = {picker_x + PICKER_W, picker_y, 0, 0},
		side = .Left,
	}
	dui.layer_begin(ui, id, {anchor = anchor, keep_focus = true, box = panel})
	title_row := dui.Box {
		width  = dui.grow(),
		height = dui.fixed(20),
		gap    = 4,
		align  = .Center,
	}
	custom := !picker_themed() || picker.tab == .Custom
	if dui.row(ui, title_row) {
		dk_label(
			picker.title,
			{variant = .Label, weight = .Semibold, tone = .Secondary, width = dui.grow()},
		)
		if in_sheet {
			mode := "light"
			if theme_editor.dark do mode = "dark"

			dk_label(tprintf("--%s · %s", picker.prop, mode), {variant = .Label, tone = .Muted})
		} else {
			if custom && picker.target != .Theme_Var {
				clicked := dk_icon_button(
					.Eyedropper,
					"Pick a color from the canvas",
					on = picker.eyedropping,
					size = 20,
				)
				if clicked do picker.eyedropping = !picker.eyedropping
			}
			if dk_icon_button(.Close, "Close", size = 20) do color_picker_close()
		}
	}

	if picker_themed() {
		tab := int(picker.tab)
		if dui.segmented(ui, &tab, {"Theme", "Custom"}, dk_segments()).changed {
			picker.tab = Picker_Tab(tab)
			picker.eyedropping = false
		}
	}

	if custom {
		picker_editor()
		picker_value_row()
	} else {
		picker_theme_list()
	}
	dui.layer_end(ui)

	if picker.dragging && !ui.pointer.down[.Left] {
		picker.dragging = false
		picker_apply()
	}
}

// A press outside the floating panel `id` this frame, outside `keep` too, and not the press
// that opened it.
panel_pressed_outside :: proc(id: dui.Id, opened_tick: u64, keep: Rect = {}) -> bool {
	ui := dui_host.ui
	previous, has_rect := dui.prev_get(ui, id)
	mouse := dui.pointer_pos(ui)
	return(
		ui.pointer.pressed[.Left] &&
		has_rect &&
		!dui.rect_contains(previous.rect, mouse) &&
		!(keep.w > 0 && contains(keep, mouse)) &&
		clock.ticks != opened_tick \
	)
}

// Area, hue and alpha bars and the page's colours. Drags show live and apply when they end.
@(private = "file")
picker_editor :: proc() {
	ui := dui_host.ui
	layer_target := picker.target != .Theme_Var
	swatches: []dui.Swatch
	if layer_target && picker.page_count > 0 {
		swatches = make([]dui.Swatch, picker.page_count, tick_alloc())
		for color, i in picker.page_colors[:picker.page_count] {
			swatches[i] = {hex_text(color), color}
		}
	}
	editor := dui.Color_Editor {
		no_alpha    = !layer_target,
		swatches    = swatches,
		width       = PICKER_AREA_W,
		height      = PICKER_AREA_H,
		alpha_label = "Opacity",
	}
	if !dui.color_editor(ui, &picker.color, editor).changed {
		return
	}

	if ui.pointer.down[.Left] {
		picker.dragging = true
		picker_live()
	} else {
		picker_apply()
	}
}

@(private = "file")
picker_value_row :: proc() {
	color := picker.color
	row := dui.Box {
		width = dui.grow(),
		height = dui.fixed(ROW_H),
		padding = {left = 6, right = 8},
		gap = 8,
		align = .Center,
		radius = theme.RADIUS_MD,
		fill = theme.SURFACE_RAISED,
	}
	if dui.row(dui_host.ui, row) {
		dk_host(
			{width = dui.fixed(16), height = dui.fixed(16)},
			swatch_draw,
			new_clone(color, tick_alloc()),
		)

		if new_color, ok := hex_input("picker-hex", color, "Hex"); ok {
			picker.color = new_color
			picker_apply()
		}

		if !(picker.target == .Theme_Var && picker.prop == "shadow-color") {
			if new_alpha, ok := alpha_input("picker-alpha", color.a); ok {
				picker.color.a = u8(new_alpha)
				picker_apply()
			}
		}
	}
}

@(private = "file")
picker_live :: proc() {
	#partial switch picker.target {
	case .Page:
		set_canvas_color(picker.color, false)
	case .Theme_Var:
		picker_apply()
	}
}

color_picker_eyedrop :: proc(pressed: bool, mouse: [2]f32) -> bool {
	if picker.target == .None || !picker.eyedropping || !pressed {
		return false
	}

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
			if node_index == 0 do break

			node_index = int(node.parent)
		}
	}

	picker.eyedropping = false
	picker.color = picked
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
		if color.a == 0 do return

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
		if walked^ > PICKER_WALK_MAX do return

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

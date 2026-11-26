package designobo

import "../vendor/doui"
import sdl "../vendor/doui/vendor/sdl3"
import "base:runtime"
import "core:strings"
import "design"
import "look"
import "platform"
import "render"
import "theme"

FP_W :: f32(780)
FP_H :: f32(560)
FP_HEAD_H :: f32(52)
FP_SAMPLE :: "Grow a garden that grows with you"
FP_UPPER :: "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
FP_LOWER :: "abcdefghijklmnopqrstuvwxyz 0123456789 & ?!"
FP_SPECIMEN_FILL :: Color{0x1f, 0x21, 0x26, 255}
FP_PICKED :: Color{0x20, 0x3a, 0x52, 255}
FP_META :: theme.TYPE_META
FP_UI :: theme.TYPE_BODY
FP_NAME :: theme.TYPE_EMPHASIS
FP_SAMPLE_TYPE :: theme.TYPE_HEADING

Font_Picker :: struct {
	open:        bool,
	id:          string,
	page:        i64,
	anchor:      Rect,
	opened_tick: u64,
	query:       strings.Builder,
	family:      string,
	weight:      int,
	used_family: string,
	used_weight: int,
}

font_picker: Font_Picker

FP_WEIGHT_NAMES := [9]string {
	"Thin",
	"ExtraLight",
	"Light",
	"Regular",
	"Medium",
	"SemiBold",
	"Bold",
	"ExtraBold",
	"Black",
}

font_picker_toggle :: proc(id, family: string, weight: int, anchor: Rect) {
	if font_picker.open && font_picker.id == id {
		font_picker_close()
		return
	}

	color_picker_close()
	font_picker.open = true
	fp_set(&font_picker.id, id)
	font_picker.page = app.page
	font_picker.anchor = anchor
	font_picker.opened_tick = clock.ticks
	fp_set(&font_picker.family, family)
	font_picker.weight = weight
	fp_set(&font_picker.used_family, family)
	font_picker.used_weight = weight
	strings.builder_reset(&font_picker.query)
}

font_picker_close :: proc() {
	font_picker.open = false
}

@(private = "file")
fp_set :: proc(field: ^string, value: string) {
	if field^ == value {
		return
	}
	old := field^
	field^ = strings.clone(value, runtime.heap_allocator())
	delete(old, runtime.heap_allocator())
}

font_picker_targets :: proc(id: string) -> bool {
	return font_picker.open && font_picker.id == id
}

@(private = "file")
fp_still_valid :: proc() -> bool {
	if font_picker.page != app.page || app.focus || theme_editor.open {
		return false
	}
	return len(app.selection) == 1 && app.selection[0] == font_picker.id
}

@(private = "file")
fp_escape :: proc() -> bool {
	for &event in platform.state.events {
		if event.kind == .Key && !event.used && event.key == sdl.K_ESCAPE && event.mods == {} {
			event.used = true
			return true
		}
	}
	return false
}

@(private = "file")
fp_category_label :: proc(category: string) -> string {
	switch category {
	case "sans":
		return "Sans serif"
	case "serif":
		return "Serif"
	case "display":
		return "Display"
	case "handwriting":
		return "Handwriting"
	case "mono":
		return "Mono"
	}
	return ""
}

@(private = "file")
fp_use :: proc(family: string, weight: int) {
	styles := make(design.Styles, allocator = tick_alloc())
	styles["font-family"] = family
	styles["font-weight"] = tprintf("%d", weight)
	set_styles(font_picker.id, styles)
	font_picker_close()
}

@(private = "file")
fp_font :: proc(family: string, weight: int) -> doui.Font {
	if family == "" {
		return doui_font(.Regular)
	}
	return doui.Font(render.font_intern(family, i32(weight), false) + 1)
}

@(private = "file")
fp_text :: proc(
	content: string,
	type: theme.Type,
	color: Color,
	family := "",
	weight := 400,
	wrap := false,
	width := doui.Size{},
	key := 0,
	loc := #caller_location,
) {
	options := doui.Text_Options {
		font        = fp_font(family, weight),
		size        = type.size,
		line_height = type.line_height,
		color       = color,
		nowrap      = !wrap,
		ellipsis    = !wrap,
		width       = width,
		key         = u64(key),
	}
	if family == "" {
		ui_weight := look.Weight.Regular
		if weight >= 600 {
			ui_weight = .Semibold
		} else if weight >= 500 {
			ui_weight = .Medium
		}
		options.font = doui_font(ui_weight)
	}
	_ = doui.text(&doui_host.ctx, content, options, loc)
}

font_picker_ui :: proc() {
	if !font_picker.open do return


	if !fp_still_valid() {
		font_picker_close()
		return
	}

	if fp_escape() {
		font_picker_close()
		return
	}

	ctx := &doui_host.ctx
	id := doui.make_id(ctx, #location(), 0)
	previous, has_rect := ctx.previous[id]
	mouse := ctx.pointer.pos
	pressed_outside :=
		ctx.pointer.pressed[.Left] &&
		has_rect &&
		!doui.rect_contains(previous.rect, mouse) &&
		!contains(inspector_state.panel, mouse) &&
		clock.ticks != font_picker.opened_tick
	if pressed_outside {
		font_picker_close()
		return
	}

	panel_x := max(inspector_rect().x - INSET - FP_W, INSET)
	panel_y := clamp(font_picker.anchor.y - 80, TITLE_H, max(platform.state.h - FP_H - INSET, TITLE_H))

	panel := doui.Box {
		dir = .Column,
		width = doui.fixed(FP_W),
		height = doui.fixed(FP_H),
		fill = theme.SURFACE,
		border = theme.LINE,
		border_width = hairline(),
		radius = theme.RADIUS_XL,
		shadow = {offset = {0, 12}, blur = 32, color = {0, 0, 0, 90}},
		clip = true,
		block_pointer = true,
	}
	anchor := doui.Anchor {
		mode = .Rect,
		rect = {panel_x + FP_W, panel_y, 0, 0},
		side = .Left,
	}
	doui.layer_begin(ctx, id, {anchor = anchor, keep_focus = true, box = panel})
	fp_head()
	body := doui.Box {
		dir    = .Row,
		width  = doui.grow(),
		height = doui.grow(),
	}
	if doui.row(ctx, body) {
		fp_specimen()
	}
	doui.layer_end(ctx)
}

@(private = "file")
fp_head :: proc() {
	ctx := &doui_host.ctx
	head := doui.Box {
		width = doui.grow(),
		height = doui.fixed(FP_HEAD_H),
		padding = doui.all(10),
		gap = 10,
		align = .Center,
		border = theme.LINE_SUBTLE,
		border_width = hairline(),
		border_sides = {bottom = 1},
	}
	if doui.row(ctx, head) {
		field_style := new_clone(ctx.styles.field, tick_alloc())
		field_style.height = 32
		field_style.padding = {
			left  = 10,
			right = 10,
		}
		field_style.gap = 8
		field_style.fill = theme.SURFACE_RAISED
		field_style.border = {}
		field_style.border_width = 1
		field_style.focus_border = theme.ACCENT
		field_style.text = doui_text_style({variant = .Body})
		field := doui.Field {
			width            = doui.grow(),
			label            = "Search fonts",
			placeholder      = "Search fonts",
			autofocus        = true,
			style            = field_style,
			revert_on_escape = true,
		}
		result := doui.field_begin(ctx, &font_picker.query, field)
		dk_icon(.Search, theme.MUTED, 14)
		doui.field_text(ctx)
		doui.field_end(ctx)
		if result.cancelled {
			font_picker_close()
		}
		if result.submitted {
			if font_picker.family != "" {
				fp_use(font_picker.family, font_picker.weight)
			}
		}

		if dk_icon_button(.Close, "Close", size = 28) {
			font_picker_close()
		}
	}
}

@(private = "file")
fp_specimen :: proc() {
	ctx := &doui_host.ctx
	pane := doui.Box {
		dir    = .Column,
		width  = doui.grow(),
		height = doui.grow(),
		fill   = FP_SPECIMEN_FILL,
	}
	doui.enter(ctx, pane)
	defer doui.leave(ctx)

	family := font_picker.family
	font, known := design.lookup_font(family)

	body := doui.Box {
		dir     = .Column,
		width   = doui.grow(),
		height  = doui.grow(),
		padding = doui.all(16),
		gap     = 0,
	}
	if doui.column(ctx, body) {
		fp_text(family, FP_NAME, theme.INK, weight = 600, width = doui.grow())
		fp_text(known ? fp_category_label(font.category) : "", FP_META, theme.MUTED)
		fp_ready(family, font, known)
	}

	foot := doui.Box {
		width = doui.grow(),
		height = doui.fixed(52),
		padding = doui.pad(12, 0),
		gap = 8,
		align = .Center,
		justify = .End,
		border = theme.LINE_SUBTLE,
		border_width = hairline(),
		border_sides = {top = 1},
	}
	if doui.row(ctx, foot) {
		if fp_use_button(family != "") {
			fp_use(family, font_picker.weight)
		}
	}
}

@(private = "file")
fp_use_button :: proc(enabled: bool, loc := #caller_location) -> bool {
	if enabled {
		return dk_button("Use font", .Primary, pad = 12, height = 30, loc = loc)
	}

	ctx := &doui_host.ctx
	box := doui.Box {
		width   = doui.fit(),
		height  = doui.fixed(30),
		padding = doui.pad(12, 0),
		align   = .Center,
		radius  = theme.RADIUS_MD,
		fill    = doui.with_alpha(theme.ACCENT, 50),
		role    = .Button,
		label   = "Use font",
	}
	if doui.row(ctx, box, loc) {
		fp_text("Use font", FP_UI, doui.with_alpha(theme.WHITE, 90), weight = 600)
	}
	return false
}

@(private = "file")
fp_ready :: proc(family: string, font: design.Font, known: bool) {
	ctx := &doui_host.ctx
	weight := font_picker.weight
	if doui.column(ctx, {width = doui.grow(), padding = {top = 16}, gap = 12}) {
		fp_text(FP_SAMPLE, FP_SAMPLE_TYPE, theme.INK, family, weight, wrap = true, width = doui.grow())
		if doui.column(ctx, {width = doui.grow(), gap = 0}) {
			fp_text(FP_UPPER, FP_UI, theme.INK_SECONDARY, family, weight, wrap = true, width = doui.grow())
			fp_text(FP_LOWER, FP_UI, theme.INK_SECONDARY, family, weight, wrap = true, width = doui.grow())
		}
	}

	weights := known ? font.weights : nil
	if len(weights) == 0 {
		return
	}

	grid := doui.Box {
		width = doui.grow(),
		padding = {top = 16},
		gap = 6,
		wrap = true,
		row_gap = 6,
	}
	if doui.row(ctx, grid) {
		for tile_weight in weights {
			fp_weight_tile(family, tile_weight)
		}
	}
}

@(private = "file")
fp_weight_tile :: proc(family: string, weight: int) {
	ctx := &doui_host.ctx
	id := doui.make_id(ctx, #location(), u64(weight))
	result := doui.interact(ctx, id)
	picked := font_picker.weight == weight
	name := FP_WEIGHT_NAMES[clamp(weight / 100, 1, 9) - 1]
	box := doui.Box {
		dir       = .Column,
		width     = doui.fixed(80),
		height    = doui.fixed(56),
		padding   = doui.pad(10, 6),
		gap       = 0,
		radius    = theme.RADIUS_MD,
		fill      = theme.SURFACE_RAISED,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = name,
	}
	if picked {
		box.fill = FP_PICKED
		box.border = theme.ACCENT
		box.border_width = 1
	} else if result.hovered {
		box.fill = theme.SURFACE_PRESSED
	}
	doui.enter_node(ctx, id, box)
	fp_text("Aa", FP_NAME, theme.INK, family, weight, key = weight)
	fp_text(name, FP_META, theme.MUTED, key = weight)
	doui.leave(ctx)

	if result.clicked {
		font_picker.weight = weight
	}
	if result.double_clicked {
		fp_use(family, weight)
	}
}

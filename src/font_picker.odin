package designobo

import "../vendor/doui"
import sdl "../vendor/doui/vendor/sdl3"
import "base:runtime"
import "core:strings"
import "platform"
import "theme"

FP_W :: f32(780)
FP_H :: f32(560)
FP_HEAD_H :: f32(52)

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

		if dk_icon_button(.Close, "Close", size = 28) {
			font_picker_close()
		}
	}
}

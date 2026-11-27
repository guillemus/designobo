package designobo

import "../vendor/dui"
import sdl "../vendor/dui/vendor/sdl3"
import "core:mem"
import "core:strings"
import "look"
import "platform"
import "render"
import "theme"

// dui draws Designobo's UI: it reads the platform's input each tick, shapes with the renderer's
// shaper and draws its commands into the renderer's batch.

Dui :: struct {
	ctx:      dui.Context,
	inited:   bool,
	out:      ^dui.Output,
	pointer:  [2]f32,
	down:     bool,
	ime_on:   bool,
	ime_rect: dui.Rect,
	composed: string,
	alpha:    [dynamic]f32,
	smooth:   f32,
}

dui_host: Dui

DUI_ASCENT :: 0.96
DUI_DESCENT :: 0.24

DUI_WHEEL_NOTCH :: 4
DUI_WHEEL_SMOOTH :: 0.04

Dui_Host_Draw :: struct {
	draw: proc(rect: Rect, data: rawptr),
	data: rawptr,
}

dui_font :: proc(weight: look.Weight) -> dui.Font {
	return dui.Font(look.font_of(weight) + 1)
}

dui_family_font :: proc(family: string, weight: look.Weight) -> dui.Font {
	if family == "" {
		return dui_font(weight)
	}
	return dui.Font(render.font_intern(family, look.WEIGHTS[weight], false) + 1)
}

@(private = "file")
dui_shape :: proc(user: rawptr, font: dui.Font, size: f32, text: string, rtl: bool, out: ^dui.Shaped) {
	font_idx := int(font) - 1
	shaped := render.shape_plain(font_idx, text)
	if shaped.pending || !render.font_drawable(font_idx) {
		clock.busy = true
		out.pending = true
	}

	out.ascent = DUI_ASCENT * size
	out.descent = DUI_DESCENT * size
	pen: f32
	current: i32 = -1
	for glyph in render.shaped_glyphs(shaped) {
		if i32(glyph.cluster) > current {
			current = i32(glyph.cluster)
			append(&out.clusters, dui.Cluster{offset = current, x = pen * size})
		}
		pen += glyph.advance
	}
	out.width = pen * size

	for &cluster, i in out.clusters {
		cluster_end := out.width
		if i + 1 < len(out.clusters) {
			cluster_end = out.clusters[i + 1].x
		}
		cluster.w = max(cluster_end - cluster.x, 0)
	}
}

@(private = "file")
dui_clipboard_get :: proc(user: rawptr, allocator: mem.Allocator) -> string {
	return platform.clipboard_get(allocator)
}

@(private = "file")
dui_clipboard_set :: proc(user: rawptr, text: string) {
	platform.clipboard_set(text)
}

@(private = "file")
dui_image :: proc(user: rawptr, src: string) -> dui.Image_Info {
	return {state = .Failed}
}

dui_init :: proc() {
	host := dui.Host {
		platform      = .Mac,
		shape         = dui_shape,
		clipboard_get = dui_clipboard_get,
		clipboard_set = dui_clipboard_set,
		image         = dui_image,
	}
	dui.context_init(&dui_host.ctx, host)
	dui_host.ctx.styles = dui_styles()
	dui_host.ctx.fonts = dui.Font_Set {
		regular = dui_font(.Regular),
		medium  = dui_font(.Semibold),
		bold    = dui_font(.Bold),
	}
	dui_host.alpha = make([dynamic]f32, 0, 8)
	dui_host.inited = true
	dui_read_prefs()
}

dui_read_prefs :: proc() {
	dui_host.ctx.prefers_dark = dui.system_prefers_dark()
	dui_host.ctx.prefers_reduced_motion = dui.system_prefers_reduced_motion()
}

dui_styles :: proc() -> dui.Styles {
	text_size := theme.TYPE_BODY.size
	small_size := theme.TYPE_LABEL.size
	radius := theme.RADIUS_MD
	radius_sm := theme.RADIUS_SM
	radius_lg := theme.RADIUS_LG
	control_h: f32 = 36

	bg := theme.SURFACE
	fg := theme.INK
	muted := theme.SURFACE
	muted_fg := theme.MUTED
	border := theme.LINE
	input := theme.LINE
	ring := theme.ACCENT
	primary := theme.ACCENT
	primary_fg := theme.WHITE
	primary_hover := theme.ACCENT_HOVER
	secondary := theme.SURFACE
	secondary_hover := theme.SURFACE_RAISED
	hover := theme.SURFACE_RAISED
	danger := theme.DANGER_FILL
	danger_hover := theme.DANGER_FILL_HOVER
	danger_fg := theme.WHITE
	popover_bg := theme.SURFACE_RAISED
	selection := theme.ACCENT_SOFT
	overlay := dui.Color{0, 0, 0, 140}
	shadow := theme.SHADOW_DIALOG.color

	s := dui.default_styles()
	s.background = bg
	s.text.size = text_size
	s.text.color = fg
	s.selection = selection
	s.focus_ring.color = ring
	s.label.size = text_size
	s.muted = {
		color = muted_fg,
		size  = small_size + 1,
	}
	s.divider.color = border
	s.drag.lift.shadow.color = shadow

	variants: [dui.Variant]dui.Variant_Look
	variants[.Default] = {
		fill         = bg,
		border       = input,
		border_width = 1,
		hover        = hover,
		pressed      = secondary_hover,
	}
	variants[.Outline] = variants[.Default]
	variants[.Primary] = {
		fill  = primary,
		text  = primary_fg,
		hover = primary_hover,
	}
	variants[.Secondary] = {
		fill  = secondary,
		hover = secondary_hover,
	}
	variants[.Ghost] = {
		hover   = hover,
		pressed = secondary_hover,
	}
	variants[.Danger] = {
		fill  = danger,
		text  = danger_fg,
		hover = danger_hover,
	}
	variants[.Link] = {
		text = ring,
	}
	s.button.variants = variants
	s.button.sizes[.Medium].height = control_h
	s.button.sizes[.Icon].height = control_h
	s.button.selected = secondary_hover
	s.button.radius = radius
	s.badge.variants = variants
	s.badge.text.size = small_size

	control_ring := dui.Shadow {
		color  = ring,
		spread = 2,
	}
	s.checkbox.ring = control_ring
	s.toggle.off = input
	s.toggle.on = primary
	s.toggle.knob = bg
	s.toggle.knob_shadow.color = shadow
	s.toggle.ring = control_ring
	s.radio.fill = bg
	s.radio.border = input
	s.radio.on_border = primary
	s.radio.dot = primary
	s.radio.ring = control_ring
	s.slider.track = secondary_hover
	s.slider.fill = primary
	s.slider.thumb = bg
	s.slider.thumb_border = primary
	s.slider.ring = dui.with_alpha(ring, 70)
	s.slider.thumb_shadow.color = shadow
	s.progress.track = secondary_hover
	s.progress.fill = primary

	s.kbd.surface.fill = muted
	s.kbd.surface.border = border
	s.kbd.text.size = small_size
	s.kbd.text.color = muted_fg
	s.card.surface.fill = bg
	s.card.surface.border = border
	s.card.surface.radius = radius_lg
	s.card.surface.shadow.color = dui.with_alpha(shadow, shadow.a / 3)
	s.link.color = ring
	s.link.hover = primary_hover
	s.disclosure.radius = radius_sm
	s.disclosure.hover = hover
	s.disclosure.chevron = muted_fg

	popup := s.select.popup
	popup.fill = popover_bg
	popup.border = border
	popup.radius = radius
	popup.shadow.color = shadow
	s.select.popup = popup
	s.combobox.popup = popup
	s.popover.surface.fill = popover_bg
	s.popover.surface.border = border
	s.popover.surface.radius = radius
	s.popover.surface.shadow.color = shadow

	s.menubar.bar.border = border
	s.menubar.bar.radius = radius
	s.menubar.trigger_radius = radius_sm
	s.menubar.hover = hover
	s.menubar.open = hover

	s.dialog.scrim = overlay
	s.dialog.description.color = muted_fg
	s.dialog.close_radius = radius_sm
	s.dialog.close_hover = hover
	s.dialog.close_icon = muted_fg

	option := s.listbox.option
	option.radius = radius_sm
	option.selected = secondary_hover
	option.highlight = hover
	option.hover = hover
	option.hint.color = muted_fg
	option.hint.size = small_size
	s.listbox.option = option
	s.listbox.surface.border = border
	s.listbox.surface.radius = radius
	s.select.option = option
	s.combobox.option = option
	s.select.trigger = variants[.Outline]
	s.select.height = control_h
	s.select.radius = radius
	s.select.placeholder = muted_fg
	s.select.chevron = muted_fg
	s.combobox.empty = muted_fg

	s.tabs.list.fill = muted
	s.tabs.list.radius = radius
	s.tabs.tab_radius = radius_sm
	s.tabs.text.color = muted_fg
	s.tabs.hover_text = fg
	s.tabs.selected_text = fg
	s.tabs.selected_fill = bg
	s.tabs.selected_shadow.color = dui.with_alpha(shadow, shadow.a / 2)

	s.field.height = control_h
	s.field.radius = radius
	s.field.fill = bg
	s.field.border = input
	s.field.focus_border = ring
	s.field.invalid_border = danger
	s.field.ring = dui.with_alpha(ring, 60)
	s.field.invalid_ring = dui.with_alpha(danger, 60)
	s.field.adornment = muted_fg
	s.field.placeholder = muted_fg
	s.field.caret = fg
	s.field.selection = selection
	s.field.selection_unfocused = dui.with_alpha(selection, 120)

	s.transition = {}
	s.field.text = {}
	s.field.ring_spread = 0

	s.dialog.gap = 0
	s.dialog.panel = dui_surface(.Dialog)
	s.dialog.panel.padding = dui.all(24)
	s.dialog.scrim_padding = 16
	s.dialog.slide = 24

	s.tooltip.surface = dui_surface(.Tip)
	s.tooltip.surface.padding = {8, 4, 8, 4}
	s.tooltip.text = dui_text_style({variant = .Label})
	s.tooltip.max_width = 0
	s.tooltip.delay = 0.45

	s.menu.panel = dui_surface(.Popover)
	s.menu.panel.padding = dui.pad(4, 5)
	s.menu.min_width = 200
	s.menu.offset = 4
	s.menu.context_offset = 0
	s.menu.item_height = 32
	s.menu.item_padding = dui.pad(8, 0)
	s.menu.item_radius = 6
	s.menu.item_gap = 10
	s.menu.item_text = dui_text_style({})
	s.menu.highlight = theme.FILL_STRONG
	s.menu.danger = theme.DANGER
	s.menu.disabled = theme.FAINT
	s.menu.icon = theme.MUTED
	s.menu.chevron = theme.MUTED
	s.menu.check_trailing = true
	s.menu.check = theme.INK
	s.menu.tick_svg = look.ICON_SVG[.Check]
	s.menu.shortcut = dui_text_style({tone = .Muted, variant = .Label})
	s.menu.separator = theme.LINE
	s.menu.separator_px = 1
	s.menu.separator_before = 0
	s.menu.separator_after = 8
	s.menu.label = dui_text_style({tone = .Muted, variant = .Label, weight = .Medium})
	s.menu.placement = .Shift

	s.checkbox.size = 16
	s.checkbox.radius = theme.RADIUS_SM
	s.checkbox.border_width = 1
	s.checkbox.fill = {}
	s.checkbox.border = theme.LINE_STRONG
	s.checkbox.on_fill = theme.ACCENT
	s.checkbox.on_border = {}
	s.checkbox.mark = theme.WHITE
	s.checkbox.tick_svg = look.ICON_SVG[.Check]
	s.checkbox.tick_inset = 2
	s.checkbox.disabled_on = {
		fill = theme.FILL_STRONG,
		mark = theme.INK_SECONDARY,
	}

	s.scrollbar.thumb = look.shade(theme.WHITE, 32)
	s.scrollbar.thumb_hover = look.shade(theme.WHITE, 70)
	s.scrollbar.band = {}
	s.scrollbar.width = 6
	s.scrollbar.active_width = 6
	s.scrollbar.track_width = 13
	s.scrollbar.inset = 3
	s.scrollbar.end_inset = 3
	s.scrollbar.min_thumb = 32
	s.scrollbar.visible_for = 0.8
	s.scrollbar.fade = 0
	s.scrollbar.on_hover = false
	s.scrollbar.smooth = 0
	return s
}

dui_surface :: proc(surface: look.Surface) -> dui.Surface {
	style := look.surface_style(surface)
	return {
		fill = style.fill,
		border = style.line,
		border_width = style.line.a > 0 ? 1 : 0,
		radius = style.radius,
		shadow = {color = style.shadow.color, offset = style.shadow.offset, blur = style.shadow.blur},
	}
}

dui_text_style :: proc(text_style: look.Text) -> dui.Text_Style {
	style := look.resolve(text_style)
	return {font = dui_font(style.weight), size = style.size, line_height = style.line, color = style.color}
}

@(private = "file")
dui_key :: proc(keycode: sdl.Keycode) -> dui.Key {
	switch keycode {
	case sdl.K_A ..= sdl.K_Z:
		return dui.Key(int(dui.Key.A) + int(keycode - sdl.K_A))
	case sdl.K_0 ..= sdl.K_9:
		return dui.Key(int(dui.Key.N0) + int(keycode - sdl.K_0))
	case sdl.K_RETURN, sdl.K_KP_ENTER:
		return .Enter
	case sdl.K_ESCAPE:
		return .Escape
	case sdl.K_TAB:
		return .Tab
	case sdl.K_BACKSPACE:
		return .Backspace
	case sdl.K_DELETE:
		return .Delete
	case sdl.K_SPACE:
		return .Space
	case sdl.K_LEFT:
		return .Left
	case sdl.K_RIGHT:
		return .Right
	case sdl.K_UP:
		return .Up
	case sdl.K_DOWN:
		return .Down
	case sdl.K_HOME:
		return .Home
	case sdl.K_END:
		return .End
	case sdl.K_PAGEUP:
		return .Page_Up
	case sdl.K_PAGEDOWN:
		return .Page_Down
	case sdl.K_F10:
		return .F10
	case sdl.K_COMMA:
		return .Comma
	case sdl.K_PERIOD:
		return .Period
	case sdl.K_SLASH:
		return .Slash
	case sdl.K_MINUS:
		return .Minus
	case sdl.K_EQUALS:
		return .Equals
	case sdl.K_APPLICATION:
		return .Menu
	case sdl.K_INSERT:
		return .Insert
	}
	return .None
}

@(private = "file")
dui_mods :: proc(mods: platform.Mods) -> dui.Mods {
	out: dui.Mods
	if .Shift in mods {
		out += {.Shift}
	}
	if .Ctrl in mods {
		out += {.Ctrl}
	}
	if .Alt in mods {
		out += {.Alt}
	}
	if .Cmd in mods {
		out += {.Cmd}
	}
	return out
}

// Whether dui takes the keyboard this tick: a dui field or control has focus, or a dui overlay
// without keep_focus is open. Its events are then hidden from the app's own shortcuts.
dui_owns_keys :: proc() -> bool {
	return dui_host.inited && dui.layer_takes_keys(&dui_host.ctx)
}

dui_typing :: proc() -> bool {
	if !dui_host.inited {
		return false
	}
	focused, ok := dui_host.ctx.previous[dui_host.ctx.focus]
	return dui_host.ime_on || (ok && .Text_Input in focused.flags)
}

// Whether the pointer is over something dui drew last tick, or an overlay without keep_focus is
// open, so the canvas must not see it.
dui_owns_pointer :: proc() -> bool {
	return dui_host.inited && dui.layer_takes_pointer(&dui_host.ctx)
}

dui_hovered :: proc() -> bool {
	return dui_host.inited && len(dui_host.ctx.chain) > 0
}

dui_begin :: proc() {
	if !dui_host.inited {
		dui_init()
	}
	ctx := &dui_host.ctx
	state := &platform.state
	ctx.density = look.pixel_ratio()
	if state.prefs_changed {
		state.prefs_changed = false
		dui_read_prefs()
	}

	pointer := dui.Vec2(state.mouse)
	if pointer != dui_host.pointer {
		dui.input_pointer_move(ctx, pointer)
		dui_host.pointer = pointer
	}
	if state.pressed {
		dui.input_pointer_button(ctx, .Left, true, pointer)
	}
	if state.released || (!state.down && ctx.pointer.down[.Left]) {
		dui.input_pointer_button(ctx, .Left, false, pointer)
	}
	if state.right_pressed {
		dui.input_pointer_button(ctx, .Right, true, pointer)
		dui.input_pointer_button(ctx, .Right, false, pointer)
	}
	if state.wheel != {} && .Cmd not_in state.wheel_mods {
		wheel := state.wheel
		dui_host.smooth = 0
		if state.wheel_step {
			wheel *= DUI_WHEEL_NOTCH
			dui_host.smooth = DUI_WHEEL_SMOOTH
		}
		dui.input_wheel(ctx, {-wheel.x, wheel.y}, pointer)
	}

	owns_keys := dui_owns_keys()
	for &event in state.events {
		if event.used {
			continue
		}
		switch event.kind {
		case .Key:
			key := dui_key(event.key)
			if key != .None {
				dui.input_key(ctx, key, dui_mods(event.mods), true, event.repeat)
			}
		case .Text:
			dui.input_text(ctx, event.text)
		}
		if owns_keys {
			event.used = true
		}
	}
	if state.ime != dui_host.composed {
		dui_host.composed = strings.clone(state.ime)
		dui.input_compose(ctx, dui_host.composed, len(dui_host.composed))
	}

	if dui_owns_pointer() {
		state.pressed = false
		state.right_pressed = false
		state.wheel = {}
	}

	dui.frame_begin(ctx, {state.w, state.h}, clock.time)
}

dui_end :: proc() {
	out := dui.frame_end(&dui_host.ctx)
	dui_host.out = out
	if out.rerun {
		clock.busy = true
	}
	if out.wake_at > 0 {
		wake_in(out.wake_at - clock.time)
	}
	if out.cursor != .Default {
		platform.state.cursor_want = dui_cursor(out.cursor)
	}

	if out.ime.active != dui_host.ime_on || out.ime.rect != dui_host.ime_rect {
		dui_host.ime_on = out.ime.active
		dui_host.ime_rect = out.ime.rect
		if out.ime.active {
			r := out.ime.rect
			area := sdl.Rect{i32(r.x), i32(r.y), i32(max(r.w, 1)), i32(r.h)}
			_ = sdl.SetTextInputArea(platform.state.window, &area, 0)
		}
	}

	dui_no_drag()
	dui_paint(out.commands)
}

@(private = "file")
dui_no_drag :: proc() {
	slot := 0
	for slot < len(platform.state.no_drag) && platform.state.no_drag[slot].w > 0 {
		slot += 1
	}
	for hit in dui_host.ctx.hits {
		if .Clickable not_in hit.flags || slot >= len(platform.state.no_drag) {
			continue
		}
		rect := dui_rect(hit.rect)
		for drag_rect in platform.state.drag {
			overlap := look.intersect(drag_rect, rect)
			if drag_rect.w > 0 && overlap.w > 0 && overlap.h > 0 {
				platform.state.no_drag[slot] = rect
				slot += 1
				break
			}
		}
	}
}

@(private = "file")
dui_cursor :: proc(cursor: dui.Cursor) -> platform.Cursor {
	switch cursor {
	case .Default, .Not_Allowed:
		return .Default
	case .Pointer:
		return .Pointer
	case .Text:
		return .Text
	case .Grab:
		return .Grab
	case .Grabbing:
		return .Grabbing
	case .Move:
		return .Move
	case .Resize_EW:
		return .Resize_EW
	case .Resize_NS:
		return .Resize_NS
	}
	return .Default
}

@(private = "file")
dui_fade :: proc(color: dui.Color) -> dui.Color {
	if len(dui_host.alpha) == 0 {
		return color
	}
	return look.fade(color, dui_host.alpha[len(dui_host.alpha) - 1])
}

dui_rect :: proc(r: dui.Rect) -> Rect {
	return {r.x, r.y, r.w, r.h}
}

dui_paint :: proc(commands: []dui.Command) {
	saved_clip := look.paint_clip
	defer look.paint_clip = saved_clip
	look.paint_clip = look.NO_CLIP
	clear(&dui_host.alpha)

	for command in commands {
		switch command.kind {
		case .Rect:
			area := dui_rect(command.rect)
			if command.gradient != nil && command.gradient.count > 0 {
				dui_gradient(area, command.gradient^, command.radius)
			} else {
				look.paint_rect(area, dui_fade(command.color), command.radius)
			}
			sides := command.border_sides
			if command.border_style != .Solid && (sides != {} || command.border_width > 0) {
				dui_dashed(command)
			} else if sides != {} {
				border := dui_fade(command.border)
				edges := [4]Rect {
					{area.x, area.y, area.w, sides.top},
					{area.x, area.y + area.h - sides.bottom, area.w, sides.bottom},
					{area.x, area.y, sides.left, area.h},
					{area.x + area.w - sides.right, area.y, sides.right, area.h},
				}
				for edge in edges {
					if edge.w > 0 && edge.h > 0 {
						look.paint_rect(edge, border)
					}
				}
			} else if command.border_width > 0 {
				look.paint_stroke(area, dui_fade(command.border), command.radius, command.border_width)
			}
		case .Shadow:
			dui_shadow(command)
		case .Line:
			dui_line(command)
		case .Text:
			dui_text(command)
		case .Clip:
			if command.rect.w < 0 {
				look.paint_clip = look.NO_CLIP
			} else {
				look.paint_clip = dui_rect(command.rect)
			}
		case .Group_Begin:
			parent: f32 = 1
			if len(dui_host.alpha) > 0 {
				parent = dui_host.alpha[len(dui_host.alpha) - 1]
			}
			append(&dui_host.alpha, parent * command.opacity)
		case .Group_End:
			if len(dui_host.alpha) > 0 {
				pop(&dui_host.alpha)
			}
		case .Svg:
			color := dui_fade(command.color)
			color.a = u8(f32(color.a) * max(command.opacity, 0))
			svg_id := render.svg_intern(command.text, color)
			render.state.svgs[svg_id].pinned = true
			ratio := look.pixel_ratio()
			clip_frame := render.Clip_Frame {
				clip    = look.device_clip(),
				opacity = 1,
			}
			r := command.rect
			render.draw_svg_id(svg_id, {r.x * ratio, r.y * ratio, r.w * ratio, r.h * ratio}, &clip_frame, 1)
		case .Image:
		case .Host:
			if command.user != nil {
				host_draw := (^Dui_Host_Draw)(command.user)
				host_draw.draw(dui_rect(command.rect), host_draw.data)
			}
		}
	}
}

@(private = "file")
dui_gradient :: proc(area: Rect, source: dui.Gradient, radius: f32) {
	ratio := look.pixel_ratio()
	gradient := render.Gradient {
		angle = source.angle,
		count = source.count,
	}
	for stop_idx in 0 ..< int(source.count) {
		stop := source.stops[stop_idx]
		gradient.stops[stop_idx] = {stop.pos, dui_fade(stop.color)}
	}
	w := area.w * ratio
	h := area.h * ratio
	instance := render.Instance {
		rect   = {area.x * ratio, area.y * ratio, w, h},
		radii  = radius * ratio,
		clip   = look.device_clip(),
		params = {1, 0, 0, 1},
		uv     = render.gradient_line(source.angle, w, h),
		extra  = {render.ramp_row(&render.state.ramps, &gradient), 0},
		meta   = {u8(render.Instance_Kind.Rect), u8(render.Instance_Fill.Gradient), 0, 0},
	}
	render.batch_push(&render.state.batch, instance)
}

@(private = "file")
dui_dashed :: proc(command: dui.Command) {
	color := dui_fade(command.border)
	if color.a == 0 {
		return
	}
	ratio := look.pixel_ratio()
	r := command.rect
	sides := command.border_sides
	width := command.border_width
	align := u8(render.Stroke_Align.Inside)
	uv: [4]f32
	if sides != {} {
		width = max(sides.left, sides.top, sides.right, sides.bottom)
		align = render.STROKE_SIDES
		uv = {sides.top, sides.right, sides.bottom, sides.left} * ratio
	}
	style := u16(render.Stroke_Style.Dashed)
	if command.border_style == .Dotted {
		style = u16(render.Stroke_Style.Dotted)
	}
	if width < 3 {
		style |= render.STROKE_THIN
	}
	instance := render.Instance {
		rect   = {r.x * ratio, r.y * ratio, r.w * ratio, r.h * ratio},
		radii  = command.radius * ratio,
		clip   = look.device_clip(),
		color1 = color,
		params = {1, width * ratio, 0, 1},
		uv     = uv,
		meta   = {u8(render.Instance_Kind.Rect), u8(render.Instance_Fill.None), 0, align},
		extra  = {0, style},
	}
	render.batch_push(&render.state.batch, instance)
}

@(private = "file")
dui_shadow :: proc(command: dui.Command) {
	ratio := look.pixel_ratio()
	sigma := command.width * 0.5 * ratio
	r := command.rect
	box := command.uv
	if box == {} {
		box = r
	}
	instance := render.Instance {
		rect   = {r.x * ratio, r.y * ratio, r.w * ratio, r.h * ratio},
		radii  = command.radius * ratio,
		clip   = look.device_clip(),
		uv     = {box.x * ratio, box.y * ratio, box.w * ratio, box.h * ratio},
		color0 = dui_fade(command.color),
		params = {3 * sigma + 1, 0, sigma, 1},
		meta   = {u8(render.Instance_Kind.Shadow), 0, 0, 0},
	}
	render.batch_push(&render.state.batch, instance)
}

@(private = "file")
dui_line :: proc(command: dui.Command) {
	a := command.a
	b := command.b
	color := dui_fade(command.color)
	if a.x == b.x || a.y == b.y {
		x0 := min(a.x, b.x)
		y0 := min(a.y, b.y)
		w := max(abs(b.x - a.x), command.width)
		h := max(abs(b.y - a.y), command.width)
		if a.x == b.x {
			x0 -= command.width / 2
		} else {
			y0 -= command.width / 2
		}
		look.paint_rect({x0, y0, w, h}, color)
		return
	}

	steps := int(max(abs(b.x - a.x), abs(b.y - a.y)))
	steps = max(steps, 1)
	for i in 0 ..= steps {
		t := f32(i) / f32(steps)
		p := a + (b - a) * t
		half := command.width / 2
		look.paint_rect({p.x - half, p.y - half, command.width, command.width}, color, half)
	}
}

@(private = "file")
dui_text :: proc(command: dui.Command) {
	font_idx := int(command.font) - 1
	if font_idx < 0 || !render.font_drawable(font_idx) {
		clock.busy = true
		return
	}
	shaped := render.shape_plain(font_idx, command.text)
	if shaped.pending {
		clock.busy = true
	}
	baseline := command.rect.y + DUI_ASCENT * command.size
	render.state.ui_text = true
	defer render.state.ui_text = false
	_ = look.paint_glyphs(
		font_idx,
		shaped,
		0,
		int(shaped.count),
		command.rect.x,
		baseline,
		command.size,
		dui_fade(command.color),
	)
}

dui_modal :: proc() -> bool {
	for layer in dui_host.ctx.layers {
		if layer.modal {
			return true
		}
	}
	return false
}

// Whether anything dui drew last tick covers the rect's center.
dui_covers :: proc(rect: Rect) -> bool {
	center := dui.Vec2{rect.x + rect.w / 2, rect.y + rect.h / 2}
	for hit in dui_host.ctx.prev_hits {
		if dui.rect_contains(hit.rect, center) {
			return true
		}
	}
	return false
}

@(private = "file")
dui_role :: proc(role: dui.Role) -> string {
	#partial switch role {
	case .Button:
		return "button"
	case .Link:
		return "link"
	case .Checkbox:
		return "checkbox"
	case .Switch:
		return "switch"
	case .Radio:
		return "radio"
	case .Slider:
		return "slider"
	case .Text_Field, .Text_Area, .Password_Field, .Combobox:
		return "field"
	case .Static_Text:
		return "text"
	case .Heading:
		return "heading"
	case .Tab:
		return "tab"
	case .Menu_Item:
		return "menuitem"
	case .Option:
		return "option"
	case .Dialog:
		return "dialog"
	case .Tooltip:
		return "tooltip"
	case .Image:
		return "image"
	case .Status:
		return "status"
	case .Banner:
		return "banner"
	}
	return ""
}

// dui's accessibility tree as the script driver's targets, topmost first.
dui_targets :: proc(out: ^[dynamic]Target) {
	if dui_host.out == nil {
		return
	}
	for node in dui_host.out.a11y {
		role := dui_role(node.role)
		if node.role_name != "" {
			role = node.role_name
		}
		if role == "" || role == DK_LABEL || node.label == "" || node.rect.w <= 0 || node.rect.h <= 0 {
			continue
		}
		target := Target {
			id    = u64(node.id),
			rect  = {node.rect.x, node.rect.y, node.rect.w, node.rect.h},
			role  = role,
			label = strings.clone(node.label, tick_alloc()),
		}
		append(out, target)
	}
}

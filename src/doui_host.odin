package designobo

import "../vendor/doui"
import sdl "../vendor/doui/vendor/sdl3"
import "core:mem"
import "core:strings"
import "look"
import "platform"
import "render"
import "theme"

// doui draws Designobo's UI: it reads the platform's input each tick, shapes with the renderer's
// shaper and draws its commands into the renderer's batch.

Doui :: struct {
	ctx:      doui.Context,
	inited:   bool,
	out:      ^doui.Output,
	pointer:  [2]f32,
	down:     bool,
	ime_on:   bool,
	ime_rect: doui.Rect,
	composed: string,
	alpha:    [dynamic]f32,
	smooth:   f32,
}

doui_host: Doui

DOUI_ASCENT :: 0.96
DOUI_DESCENT :: 0.24

DOUI_WHEEL_NOTCH :: 4
DOUI_WHEEL_SMOOTH :: 0.04

Doui_Host_Draw :: struct {
	draw: proc(rect: Rect, data: rawptr),
	data: rawptr,
}

doui_font :: proc(weight: look.Weight) -> doui.Font {
	return doui.Font(look.font_of(weight) + 1)
}

doui_family_font :: proc(family: string, weight: look.Weight) -> doui.Font {
	if family == "" {
		return doui_font(weight)
	}
	return doui.Font(render.font_intern(family, look.WEIGHTS[weight], false) + 1)
}

@(private = "file")
doui_shape :: proc(user: rawptr, font: doui.Font, size: f32, text: string, rtl: bool, out: ^doui.Shaped) {
	font_idx := int(font) - 1
	shaped := render.shape_plain(font_idx, text)
	if shaped.pending || !render.font_drawable(font_idx) {
		clock.busy = true
		out.pending = true
	}

	out.ascent = DOUI_ASCENT * size
	out.descent = DOUI_DESCENT * size
	pen: f32
	current: i32 = -1
	for glyph in render.shaped_glyphs(shaped) {
		if i32(glyph.cluster) > current {
			current = i32(glyph.cluster)
			append(&out.clusters, doui.Cluster{offset = current, x = pen * size})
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
doui_clipboard_get :: proc(user: rawptr, allocator: mem.Allocator) -> string {
	return platform.clipboard_get(allocator)
}

@(private = "file")
doui_clipboard_set :: proc(user: rawptr, text: string) {
	platform.clipboard_set(text)
}

@(private = "file")
doui_image :: proc(user: rawptr, src: string) -> doui.Image_Info {
	return {state = .Failed}
}

doui_init :: proc() {
	host := doui.Host {
		platform      = .Mac,
		shape         = doui_shape,
		clipboard_get = doui_clipboard_get,
		clipboard_set = doui_clipboard_set,
		image         = doui_image,
	}
	when ODIN_OS != .Darwin {
		host.platform = .Linux
	}
	doui.context_init(&doui_host.ctx, host)
	doui_host.ctx.styles = doui_styles()
	doui_host.ctx.fonts = doui.Font_Set {
		regular = doui_font(.Regular),
		medium  = doui_font(.Semibold),
		bold    = doui_font(.Bold),
	}
	doui_host.alpha = make([dynamic]f32, 0, 8)
	doui_host.inited = true
	doui_read_prefs()
}

doui_read_prefs :: proc() {
	doui_host.ctx.prefers_dark = doui.system_prefers_dark()
	doui_host.ctx.prefers_reduced_motion = doui.system_prefers_reduced_motion()
}

doui_styles :: proc() -> doui.Styles {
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
	overlay := doui.Color{0, 0, 0, 140}
	shadow := theme.SHADOW_DIALOG.color

	s := doui.default_styles()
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

	variants: [doui.Variant]doui.Variant_Look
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

	control_ring := doui.Shadow {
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
	s.slider.ring = doui.with_alpha(ring, 70)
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
	s.card.surface.shadow.color = doui.with_alpha(shadow, shadow.a / 3)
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
	s.tabs.selected_shadow.color = doui.with_alpha(shadow, shadow.a / 2)

	s.field.height = control_h
	s.field.radius = radius
	s.field.fill = bg
	s.field.border = input
	s.field.focus_border = ring
	s.field.invalid_border = danger
	s.field.ring = doui.with_alpha(ring, 60)
	s.field.invalid_ring = doui.with_alpha(danger, 60)
	s.field.adornment = muted_fg
	s.field.placeholder = muted_fg
	s.field.caret = fg
	s.field.selection = selection
	s.field.selection_unfocused = doui.with_alpha(selection, 120)

	s.transition = {}
	s.field.text = {}
	s.field.ring_spread = 0

	s.dialog.gap = 0
	s.dialog.panel = doui_surface(.Dialog)
	s.dialog.panel.padding = doui.all(24)
	s.dialog.scrim_padding = 16
	s.dialog.slide = 24

	s.tooltip.surface = doui_surface(.Tip)
	s.tooltip.surface.padding = {8, 4, 8, 4}
	s.tooltip.text = doui_text_style({variant = .Label})
	s.tooltip.max_width = 0
	s.tooltip.delay = 0.45

	s.menu.panel = doui_surface(.Popover)
	s.menu.panel.padding = doui.pad(4, 5)
	s.menu.min_width = 200
	s.menu.offset = 4
	s.menu.context_offset = 0
	s.menu.item_height = 32
	s.menu.item_padding = doui.pad(8, 0)
	s.menu.item_radius = 6
	s.menu.item_gap = 10
	s.menu.item_text = doui_text_style({})
	s.menu.highlight = theme.FILL_STRONG
	s.menu.danger = theme.DANGER
	s.menu.disabled = theme.FAINT
	s.menu.icon = theme.MUTED
	s.menu.chevron = theme.MUTED
	s.menu.check_trailing = true
	s.menu.check = theme.INK
	s.menu.tick_svg = look.ICON_SVG[.Check]
	s.menu.shortcut = doui_text_style({tone = .Muted, variant = .Label})
	s.menu.separator = theme.LINE
	s.menu.separator_px = 1
	s.menu.separator_before = 0
	s.menu.separator_after = 8
	s.menu.label = doui_text_style({tone = .Muted, variant = .Label, weight = .Medium})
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

doui_surface :: proc(surface: look.Surface) -> doui.Surface {
	style := look.surface_style(surface)
	return {
		fill = style.fill,
		border = style.line,
		border_width = style.line.a > 0 ? 1 : 0,
		radius = style.radius,
		shadow = {color = style.shadow.color, offset = style.shadow.offset, blur = style.shadow.blur},
	}
}

doui_text_style :: proc(text_style: look.Text) -> doui.Text_Style {
	style := look.resolve(text_style)
	return {font = doui_font(style.weight), size = style.size, line_height = style.line, color = style.color}
}

@(private = "file")
doui_key :: proc(keycode: sdl.Keycode) -> doui.Key {
	switch keycode {
	case sdl.K_A ..= sdl.K_Z:
		return doui.Key(int(doui.Key.A) + int(keycode - sdl.K_A))
	case sdl.K_0 ..= sdl.K_9:
		return doui.Key(int(doui.Key.N0) + int(keycode - sdl.K_0))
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
doui_mods :: proc(mods: platform.Mods) -> doui.Mods {
	out: doui.Mods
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

// Whether doui takes the keyboard this tick: a doui field or control has focus, or a doui overlay
// without keep_focus is open. Its events are then hidden from the app's own shortcuts.
doui_owns_keys :: proc() -> bool {
	return doui_host.inited && doui.layer_takes_keys(&doui_host.ctx)
}

doui_typing :: proc() -> bool {
	if !doui_host.inited {
		return false
	}
	focused, ok := doui_host.ctx.previous[doui_host.ctx.focus]
	return doui_host.ime_on || (ok && .Text_Input in focused.flags)
}

// Whether the pointer is over something doui drew last tick, or an overlay without keep_focus is
// open, so the canvas must not see it.
doui_owns_pointer :: proc() -> bool {
	return doui_host.inited && doui.layer_takes_pointer(&doui_host.ctx)
}

doui_hovered :: proc() -> bool {
	return doui_host.inited && len(doui_host.ctx.chain) > 0
}

doui_begin :: proc() {
	if !doui_host.inited {
		doui_init()
	}
	ctx := &doui_host.ctx
	state := &platform.state
	ctx.density = look.pixel_ratio()
	if state.prefs_changed {
		state.prefs_changed = false
		doui_read_prefs()
	}

	pointer := doui.Vec2(state.mouse)
	if pointer != doui_host.pointer {
		doui.input_pointer_move(ctx, pointer)
		doui_host.pointer = pointer
	}
	if state.pressed {
		doui.input_pointer_button(ctx, .Left, true, pointer)
	}
	if state.released || (!state.down && ctx.pointer.down[.Left]) {
		doui.input_pointer_button(ctx, .Left, false, pointer)
	}
	if state.right_pressed {
		doui.input_pointer_button(ctx, .Right, true, pointer)
		doui.input_pointer_button(ctx, .Right, false, pointer)
	}
	if state.wheel != {} && .Cmd not_in state.wheel_mods {
		wheel := state.wheel
		doui_host.smooth = 0
		if state.wheel_step {
			wheel *= DOUI_WHEEL_NOTCH
			doui_host.smooth = DOUI_WHEEL_SMOOTH
		}
		doui.input_wheel(ctx, {-wheel.x, wheel.y}, pointer)
	}

	owns_keys := doui_owns_keys()
	for &event in state.events {
		if event.used {
			continue
		}
		switch event.kind {
		case .Key:
			key := doui_key(event.key)
			if key != .None {
				doui.input_key(ctx, key, doui_mods(event.mods), true, event.repeat)
			}
		case .Text:
			doui.input_text(ctx, event.text)
		}
		if owns_keys {
			event.used = true
		}
	}
	if state.ime != doui_host.composed {
		doui_host.composed = strings.clone(state.ime)
		doui.input_compose(ctx, doui_host.composed, len(doui_host.composed))
	}

	if doui_owns_pointer() {
		state.pressed = false
		state.right_pressed = false
		state.wheel = {}
	}

	doui.frame_begin(ctx, {state.w, state.h}, clock.time)
}

doui_end :: proc() {
	out := doui.frame_end(&doui_host.ctx)
	doui_host.out = out
	if out.rerun {
		clock.busy = true
	}
	if out.wake_at > 0 {
		wake_in(out.wake_at - clock.time)
	}
	if out.cursor != .Default {
		platform.state.cursor_want = doui_cursor(out.cursor)
	}

	if out.ime.active != doui_host.ime_on || out.ime.rect != doui_host.ime_rect {
		doui_host.ime_on = out.ime.active
		doui_host.ime_rect = out.ime.rect
		if out.ime.active {
			r := out.ime.rect
			area := sdl.Rect{i32(r.x), i32(r.y), i32(max(r.w, 1)), i32(r.h)}
			_ = sdl.SetTextInputArea(platform.state.window, &area, 0)
		}
	}

	doui_no_drag()
	doui_paint(out.commands)
}

@(private = "file")
doui_no_drag :: proc() {
	slot := 0
	for slot < len(platform.state.no_drag) && platform.state.no_drag[slot].w > 0 {
		slot += 1
	}
	for hit in doui_host.ctx.hits {
		if .Clickable not_in hit.flags || slot >= len(platform.state.no_drag) {
			continue
		}
		rect := doui_rect(hit.rect)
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
doui_cursor :: proc(cursor: doui.Cursor) -> platform.Cursor {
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
doui_fade :: proc(color: doui.Color) -> doui.Color {
	if len(doui_host.alpha) == 0 {
		return color
	}
	return look.fade(color, doui_host.alpha[len(doui_host.alpha) - 1])
}

doui_rect :: proc(r: doui.Rect) -> Rect {
	return {r.x, r.y, r.w, r.h}
}

doui_paint :: proc(commands: []doui.Command) {
	saved_clip := look.paint_clip
	defer look.paint_clip = saved_clip
	look.paint_clip = look.NO_CLIP
	clear(&doui_host.alpha)

	for command in commands {
		switch command.kind {
		case .Rect:
			area := doui_rect(command.rect)
			if command.gradient != nil && command.gradient.count > 0 {
				doui_gradient(area, command.gradient^, command.radius)
			} else {
				look.paint_rect(area, doui_fade(command.color), command.radius)
			}
			sides := command.border_sides
			if command.border_style != .Solid && (sides != {} || command.border_width > 0) {
				doui_dashed(command)
			} else if sides != {} {
				border := doui_fade(command.border)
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
				look.paint_stroke(area, doui_fade(command.border), command.radius, command.border_width)
			}
		case .Shadow:
			doui_shadow(command)
		case .Line:
			doui_line(command)
		case .Text:
			doui_text(command)
		case .Clip:
			if command.rect.w < 0 {
				look.paint_clip = look.NO_CLIP
			} else {
				look.paint_clip = doui_rect(command.rect)
			}
		case .Group_Begin:
			parent: f32 = 1
			if len(doui_host.alpha) > 0 {
				parent = doui_host.alpha[len(doui_host.alpha) - 1]
			}
			append(&doui_host.alpha, parent * command.opacity)
		case .Group_End:
			if len(doui_host.alpha) > 0 {
				pop(&doui_host.alpha)
			}
		case .Svg:
			color := doui_fade(command.color)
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
				host_draw := (^Doui_Host_Draw)(command.user)
				host_draw.draw(doui_rect(command.rect), host_draw.data)
			}
		}
	}
}

@(private = "file")
doui_gradient :: proc(area: Rect, source: doui.Gradient, radius: f32) {
	ratio := look.pixel_ratio()
	gradient := render.Gradient {
		angle = source.angle,
		count = source.count,
	}
	for stop_idx in 0 ..< int(source.count) {
		stop := source.stops[stop_idx]
		gradient.stops[stop_idx] = {stop.pos, doui_fade(stop.color)}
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
doui_dashed :: proc(command: doui.Command) {
	color := doui_fade(command.border)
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
doui_shadow :: proc(command: doui.Command) {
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
		color0 = doui_fade(command.color),
		params = {3 * sigma + 1, 0, sigma, 1},
		meta   = {u8(render.Instance_Kind.Shadow), 0, 0, 0},
	}
	render.batch_push(&render.state.batch, instance)
}

@(private = "file")
doui_line :: proc(command: doui.Command) {
	a := command.a
	b := command.b
	color := doui_fade(command.color)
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
doui_text :: proc(command: doui.Command) {
	font_idx := int(command.font) - 1
	if font_idx < 0 || !render.font_drawable(font_idx) {
		clock.busy = true
		return
	}
	shaped := render.shape_plain(font_idx, command.text)
	if shaped.pending {
		clock.busy = true
	}
	baseline := command.rect.y + DOUI_ASCENT * command.size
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
		doui_fade(command.color),
	)
}

doui_modal :: proc() -> bool {
	for layer in doui_host.ctx.layers {
		if layer.modal {
			return true
		}
	}
	return false
}

// Whether anything doui drew last tick covers the rect's center.
doui_covers :: proc(rect: Rect) -> bool {
	center := doui.Vec2{rect.x + rect.w / 2, rect.y + rect.h / 2}
	for hit in doui_host.ctx.prev_hits {
		if doui.rect_contains(hit.rect, center) {
			return true
		}
	}
	return false
}

@(private = "file")
doui_role :: proc(role: doui.Role) -> string {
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

// doui's accessibility tree as the script driver's targets, topmost first.
doui_targets :: proc(out: ^[dynamic]Target) {
	if doui_host.out == nil {
		return
	}
	for node in doui_host.out.a11y {
		role := doui_role(node.role)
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

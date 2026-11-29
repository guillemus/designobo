package designobo

import "app:db"
import "app:look"
import "app:platform"
import "app:render"
import "app:theme"
import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "libs:dui"
import sdl "libs:dui/libs/sdl3"

// dui runs Designobo (dui.run in main.odin): it owns the window, the GPU device and the loop,
// and gives macOS the IME area, VoiceOver's tree and native menus. Designobo's own renderer draws
// on dui's device: the canvas into a gpu_box (canvas.odin), and the UI's custom parts
// (Dui_Host_Draw) in place through draw_host.

Dui :: struct {
	ctx:          ^dui.Context,
	renderer:     ^dui.Renderer,
	fonts:        [look.Weight]dui.Font,
	// dui's font for a style of Designobo's renderer, by style.
	family_fonts: map[int]dui.Font,
}

dui_host: Dui

// What Designobo's renderer draws in a dui node, in place. A draw of nil draws nothing.
Dui_Host_Draw :: struct {
	draw: proc(rect: Rect, data: rawptr),
	data: rawptr,
}

dui_font :: proc(weight: look.Weight) -> dui.Font {
	return dui_host.fonts[weight]
}

dui_family_font :: proc(family: string, weight: look.Weight) -> dui.Font {
	if family == "" {
		return dui_font(weight)
	}
	return dui_weight_font(family, look.WEIGHTS[weight])
}

// The family's face in dui once Designobo's renderer has it; the UI font until then.
dui_weight_font :: proc(family: string, weight: i32) -> dui.Font {
	if family == "" {
		return dui_font(.Regular)
	}
	style := render.font_intern(family, weight, false)
	if font, ok := dui_host.family_fonts[style]; ok {
		return font
	}

	file, data, wght, done := render.font_face_bytes(style)
	if !done {
		clock.busy = true
		return dui_font(.Regular)
	}
	font := dui_font(.Regular)
	if len(data) > 0 {
		key := fmt.tprintf("designobo:%d", file)
		font = dui.font_load_bytes(dui_host.renderer, key, data, int(wght))
	}
	dui_host.family_fonts[style] = font
	return font
}

// After dui opens the GPU device, and again when it recreates a lost one: the UI's fonts, in the
// same order each time, and Designobo's renderer on the device.
dui_gpu_setup :: proc(ctx: ^dui.Context, renderer: ^dui.Renderer, _: rawptr) {
	dui_host.ctx = ctx
	dui_host.renderer = renderer
	render.sched = &renderer.sched
	bundled := FONTS
	for weight in look.Weight {
		dui_host.fonts[weight] = dui.font_load_bytes(
			renderer,
			"designobo:funnel",
			bundled[3],
			int(look.WEIGHTS[weight]),
		)
	}
	dui.font_fallback_bytes(renderer, "designobo:inter", bundled[0])
	dui.font_fallback_bytes(renderer, "designobo:emoji", bundled[2])
	ctx.fonts = dui.Font_Set {
		regular = dui_font(.Regular),
		medium  = dui_font(.Semibold),
		bold    = dui_font(.Bold),
	}
	if dui_host.family_fonts == nil {
		dui_host.family_fonts = make(map[int]dui.Font, 64, runtime.heap_allocator())
	}
	clear(&dui_host.family_fonts)

	if render.host.device == nil {
		render.host_init(renderer.device, renderer.format, bundled[:])
		render.host.font_resolve = render.families_resolve
		render.host.image_source = proc(url: string) -> []u8 {
			if strings.has_prefix(url, "data:") {
				return data_url_bytes(url)
			}
			if !db.reader_ready() {
				return nil
			}
			return db.image_bytes(url)
		}
		if !render.renderer_init(ctx.size.x, ctx.size.y, ctx.density) {
			log.error("the renderer failed to start")
			os.exit(1)
		}
	} else if render.host.device != renderer.device {
		die("the GPU device, after it was lost")
	}
}

// A Dui_Host_Draw: Designobo's renderer draws in the target dui is painting, in paint order.
dui_draw_host :: proc(renderer: ^dui.Renderer, rect_px: dui.Rect, density: f32, user: rawptr) {
	host_draw := (^Dui_Host_Draw)(user)
	if host_draw == nil || host_draw.draw == nil {
		return
	}

	target := dui.draw_target(renderer)
	texture := renderer.textures[target.texture].texture
	render.draw_begin(renderer.command_buffer, texture, target.size, {})
	saved_clip := look.paint_clip
	look.paint_clip = look.NO_CLIP
	if target.clip.z < 1e8 {
		clip := target.clip / density
		look.paint_clip = Rect{clip.x, clip.y, clip.z, clip.w}
	}
	rect := Rect {
		rect_px.x / density,
		rect_px.y / density,
		rect_px.w / density,
		rect_px.h / density,
	}
	host_draw.draw(rect, host_draw.data)
	look.paint_clip = saved_clip
	render.draw_end()
}

// Between drawing and presenting: the frame goes to a recording and a shot.
dui_rendered :: proc(_: ^dui.Context, renderer: ^dui.Renderer, _: rawptr) {
	frame := renderer.textures[renderer.main.texture].texture
	render.video_blit(renderer.command_buffer, frame, dui_frame_size())
	if render.host.capture {
		render.host.capture = !dui.texture_read_later(
			renderer,
			renderer.main.texture,
			dui_captured,
		)
	}
}

@(private = "file")
dui_captured :: proc(pixels: []u8, w, h: int, _: rawptr) {
	if pixels != nil {
		render.capture_keep(pixels, u32(w), u32(h))
	}
}

// The size in device pixels of the frame dui paints.
dui_frame_size :: proc() -> [2]u32 {
	return {dui_host.renderer.frame_w, dui_host.renderer.frame_h}
}

dui_event :: proc(_: ^dui.Context, event: ^sdl.Event, _: rawptr) {
	platform.platform_event(event)
	rec_event(event)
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
	s.scrollbar.smooth = 0.04
	return s
}

dui_surface :: proc(surface: look.Surface) -> dui.Surface {
	style := look.surface_style(surface)
	return {
		fill = style.fill,
		border = style.line,
		border_width = style.line.a > 0 ? 1 : 0,
		radius = style.radius,
		shadow = {
			color = style.shadow.color,
			offset = style.shadow.offset,
			blur = style.shadow.blur,
		},
	}
}

dui_text_style :: proc(text_style: look.Text) -> dui.Text_Style {
	style := look.resolve(text_style)
	return {
		font = dui_font(style.weight),
		size = style.size,
		line_height = style.line,
		color = style.color,
	}
}

dui_typing :: proc() -> bool {
	if dui_host.ctx == nil {
		return false
	}
	focused, ok := dui_host.ctx.previous[dui_host.ctx.focus]
	composing := dui_host.ctx.out.ime.active
	return composing || (ok && .Text_Input in focused.flags)
}

// Space held, which pans the canvas. dui lets go of it when the window loses focus.
dui_space_held :: proc() -> bool {
	return dui_host.ctx != nil && dui.key_down(dui_host.ctx, .Space)
}

// A dui overlay without keep_focus is open, which takes the keys from the canvas.
dui_layer_open :: proc() -> bool {
	for layer in dui_host.ctx.open_layers {
		if !layer.keep_focus {
			return true
		}
	}
	return false
}

dui_rect :: proc(r: dui.Rect) -> Rect {
	return {r.x, r.y, r.w, r.h}
}

dui_modal :: proc() -> bool {
	for layer in dui_host.ctx.layers {
		if layer.modal {
			return true
		}
	}
	return false
}

// Whether anything dui drew last tick over the canvas covers the rect's center.
dui_covers :: proc(rect: Rect) -> bool {
	center := dui.Vec2{rect.x + rect.w / 2, rect.y + rect.h / 2}
	for hit in dui_host.ctx.prev_hits {
		if hit.id != canvas.id && dui.rect_contains(hit.rect, center) {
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
	for node in dui_host.ctx.out.a11y {
		role := dui_role(node.role)
		if node.role_name != "" {
			role = node.role_name
		}
		if role == "" ||
		   role == DK_LABEL ||
		   node.label == "" ||
		   node.rect.w <= 0 ||
		   node.rect.h <= 0 {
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

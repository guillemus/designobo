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
	ui:           ^dui.UI,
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
	if family == "" do return dui_font(weight)

	return dui_weight_font(family, look.WEIGHTS[weight])
}

// The family's face in dui once Designobo's renderer has it; the UI font until then.
dui_weight_font :: proc(family: string, weight: i32) -> dui.Font {
	if family == "" do return dui_font(.Regular)

	style := render.font_intern(family, weight, false)
	if font, ok := dui_host.family_fonts[style]; ok {
		return font
	}

	file, data, font_weight, done := render.font_face_bytes(style)
	if !done {
		clock.busy = true
		return dui_font(.Regular)
	}
	font := dui_font(.Regular)
	if len(data) > 0 {
		key := fmt.tprintf("designobo:%d", file)
		font = dui.font_load_bytes(dui_host.renderer, key, data, int(font_weight))
	}
	dui_host.family_fonts[style] = font
	return font
}

// After dui opens the GPU device, and again when it recreates a lost one: the UI's fonts, in the
// same order each time, and Designobo's renderer on the device.
dui_gpu_setup :: proc(ui: ^dui.UI, renderer: ^dui.Renderer, _: rawptr) {
	dui_host.ui = ui
	dui_host.renderer = renderer
	render.sched = &renderer.sched
	trace_units()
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
	ui.fonts = dui.Font_Set {
		regular = dui_font(.Regular),
		medium  = dui_font(.Semibold),
		bold    = dui_font(.Bold),
	}
	if dui_host.family_fonts == nil {
		dui_host.family_fonts = make(map[int]dui.Font, 64, runtime.heap_allocator())
	}
	clear(&dui_host.family_fonts)

	if render.host.gpu == nil {
		if !renderer_start(renderer, ui.size, ui.density) {
			log.error("the renderer failed to start")
			os.exit(1)
		}
	} else if render.host.gpu != renderer {
		die("the GPU device, after it was lost")
	}
}

// Designobo's renderer on dui's: the window's in the app, an offscreen one in a CLI command.
renderer_start :: proc(gpu: ^dui.Renderer, size: [2]f32, density: f32, alone := false) -> bool {
	bundled := FONTS
	render.host_init(gpu, bundled[:], alone)
	render.host.font_resolve = render.families_resolve
	render.host.image_source = proc(url: string) -> []u8 {
		if strings.has_prefix(url, "data:") do return data_url_bytes(url)
		if db.reader_ready() != nil do return nil

		if strings.has_prefix(url, db.VIDEO_PREFIX) {
			return db.video_still(url[len(db.VIDEO_PREFIX):]) or_else nil
		}

		return db.image_bytes(url) or_else nil
	}
	return render.renderer_init(size.x, size.y, density)
}

// A Dui_Host_Draw: Designobo's renderer draws in the target dui is painting, in paint order.
dui_draw_host :: proc(renderer: ^dui.Renderer, rect_px: dui.Rect, density: f32, user: rawptr) {
	host_draw := (^Dui_Host_Draw)(user)
	if host_draw == nil || host_draw.draw == nil {
		return
	}

	target := dui.draw_target(renderer)
	render.draw_begin(target.texture, {})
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
dui_rendered :: proc(_: ^dui.UI, renderer: ^dui.Renderer, _: rawptr) {
	render.video_blit(renderer, renderer.main.texture, dui_frame_size())
	if render.host.capture {
		when DUI_TEST {
			test_gpu_app_drawing()
			if script_shot_early(renderer) do return
		}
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

dui_event :: proc(_: ^dui.UI, event: ^sdl.Event, _: rawptr) {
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

	styles := dui.default_styles()
	styles.background = bg
	styles.pointer_on_buttons = true
	styles.text.size = text_size
	styles.text.color = fg
	styles.selection = selection
	styles.focus_ring.color = ring
	styles.label.size = text_size
	styles.muted = {
		color = muted_fg,
		size  = small_size + 1,
	}
	styles.divider.color = border
	styles.drag.lift.shadow.color = shadow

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
	styles.button.variants = variants
	styles.button.sizes[.Medium].height = control_h
	styles.button.sizes[.Icon].height = control_h
	styles.button.selected = secondary_hover
	styles.button.radius = radius
	styles.badge.variants = variants
	styles.badge.text.size = small_size

	control_ring := dui.Shadow {
		color  = ring,
		spread = 2,
	}
	styles.checkbox.ring = control_ring
	styles.toggle.off = input
	styles.toggle.on = primary
	styles.toggle.knob = bg
	styles.toggle.knob_shadow.color = shadow
	styles.toggle.ring = control_ring
	styles.radio.fill = bg
	styles.radio.border = input
	styles.radio.on_border = primary
	styles.radio.dot = primary
	styles.radio.ring = control_ring
	styles.slider.track = secondary_hover
	styles.slider.fill = primary
	styles.slider.thumb = bg
	styles.slider.thumb_border = primary
	styles.slider.ring = dui.with_alpha(ring, 70)
	styles.slider.thumb_shadow.color = shadow
	styles.progress.track = secondary_hover
	styles.progress.fill = primary

	styles.kbd.surface.fill = muted
	styles.kbd.surface.border = border
	styles.kbd.text.size = small_size
	styles.kbd.text.color = muted_fg
	styles.card.surface.fill = bg
	styles.card.surface.border = border
	styles.card.surface.radius = radius_lg
	styles.card.surface.shadow.color = dui.with_alpha(shadow, shadow.a / 3)
	styles.link.color = ring
	styles.link.hover = primary_hover
	styles.disclosure.radius = radius_sm
	styles.disclosure.hover = hover
	styles.disclosure.chevron = muted_fg

	popup := styles.select.popup
	popup.fill = popover_bg
	popup.border = border
	popup.radius = radius
	popup.shadow.color = shadow
	styles.select.popup = popup
	styles.combobox.popup = popup
	styles.popover.surface.fill = popover_bg
	styles.popover.surface.border = border
	styles.popover.surface.radius = radius
	styles.popover.surface.shadow.color = shadow

	styles.menubar.bar.border = border
	styles.menubar.bar.radius = radius
	styles.menubar.trigger_radius = radius_sm
	styles.menubar.hover = hover
	styles.menubar.open = hover

	styles.dialog.scrim = overlay
	styles.dialog.description.color = muted_fg
	styles.dialog.close_radius = radius_sm
	styles.dialog.close_hover = hover
	styles.dialog.close_icon = muted_fg

	option := styles.listbox.option
	option.radius = radius_sm
	option.selected = secondary_hover
	option.highlight = hover
	option.hover = hover
	option.hint.color = muted_fg
	option.hint.size = small_size
	styles.listbox.option = option
	styles.listbox.surface.border = border
	styles.listbox.surface.radius = radius
	styles.select.option = option
	styles.combobox.option = option
	styles.select.trigger = variants[.Outline]
	styles.select.height = control_h
	styles.select.radius = radius
	styles.select.placeholder = muted_fg
	styles.select.chevron = muted_fg
	styles.combobox.empty = muted_fg

	styles.tabs.list.fill = muted
	styles.tabs.list.radius = radius
	styles.tabs.tab_radius = radius_sm
	styles.tabs.text.color = muted_fg
	styles.tabs.hover_text = fg
	styles.tabs.selected_text = fg
	styles.tabs.selected_fill = bg
	styles.tabs.selected_shadow.color = dui.with_alpha(shadow, shadow.a / 2)

	styles.field.height = control_h
	styles.field.radius = radius
	styles.field.fill = bg
	styles.field.border = input
	styles.field.focus_border = ring
	styles.field.invalid_border = danger
	styles.field.ring = dui.with_alpha(ring, 60)
	styles.field.invalid_ring = dui.with_alpha(danger, 60)
	styles.field.adornment = muted_fg
	styles.field.placeholder = muted_fg
	styles.field.caret = fg
	styles.field.selection = selection
	styles.field.selection_unfocused = dui.with_alpha(selection, 120)

	styles.transition = {}
	styles.field.text = {}
	styles.field.ring_spread = 0

	styles.dialog.gap = 0
	styles.dialog.panel = dui_surface(.Dialog)
	styles.dialog.panel.padding = dui.all(24)
	styles.dialog.scrim_padding = 16
	styles.dialog.slide = 24

	styles.tooltip.surface = dui_surface(.Tip)
	styles.tooltip.surface.padding = {8, 4, 8, 4}
	styles.tooltip.text = dui_text_style({variant = .Label})
	styles.tooltip.max_width = 0
	styles.tooltip.delay = 0.45

	styles.menu.panel = dui_surface(.Popover)
	styles.menu.panel.padding = dui.pad(4, 5)
	styles.menu.min_width = 200
	styles.menu.offset = 4
	styles.menu.context_offset = 0
	styles.menu.item_height = 32
	styles.menu.item_padding = dui.pad(8, 0)
	styles.menu.item_radius = 6
	styles.menu.item_gap = 10
	styles.menu.item_text = dui_text_style({})
	styles.menu.highlight = theme.FILL_STRONG
	styles.menu.danger = theme.DANGER
	styles.menu.disabled = theme.FAINT
	styles.menu.icon = theme.MUTED
	styles.menu.chevron = theme.MUTED
	styles.menu.check_trailing = true
	styles.menu.check = theme.INK
	styles.menu.tick_svg = look.ICON_SVG[.Check]
	styles.menu.shortcut = dui_text_style({tone = .Muted, variant = .Label})
	styles.menu.separator = theme.LINE
	styles.menu.separator_px = 1
	styles.menu.separator_before = 0
	styles.menu.separator_after = 8
	styles.menu.label = dui_text_style({tone = .Muted, variant = .Label, weight = .Medium})
	styles.menu.placement = .Shift

	styles.checkbox.size = 16
	styles.checkbox.radius = theme.RADIUS_SM
	styles.checkbox.border_width = 1
	styles.checkbox.fill = {}
	styles.checkbox.border = theme.LINE_STRONG
	styles.checkbox.on_fill = theme.ACCENT
	styles.checkbox.on_border = {}
	styles.checkbox.mark = theme.WHITE
	styles.checkbox.tick_svg = look.ICON_SVG[.Check]
	styles.checkbox.tick_inset = 2
	styles.checkbox.disabled_on = {
		fill = theme.FILL_STRONG,
		mark = theme.INK_SECONDARY,
	}

	styles.scrollbar.thumb = look.shade(theme.WHITE, 32)
	styles.scrollbar.thumb_hover = look.shade(theme.WHITE, 70)
	styles.scrollbar.band = {}
	styles.scrollbar.width = 6
	styles.scrollbar.active_width = 6
	styles.scrollbar.track_width = 13
	styles.scrollbar.inset = 3
	styles.scrollbar.end_inset = 3
	styles.scrollbar.min_thumb = 32
	styles.scrollbar.visible_for = 0.8
	styles.scrollbar.fade = 0
	styles.scrollbar.on_hover = false
	styles.scrollbar.smooth = 0.04
	styles.scrollbar.gutter = .Overlay
	return styles
}

dui_surface :: proc(surface: look.Surface) -> dui.Surface {
	style := look.surface_style(surface)

	border_width: f32 = 0
	if style.line.a > 0 do border_width = 1

	return {
		fill = style.fill,
		border = style.line,
		border_width = border_width,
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
	if dui_host.ui == nil do return false

	focused, ok := dui.prev_get(dui_host.ui, dui_host.ui.focus)
	composing := dui_host.ui.out.ime.active
	return composing || (ok && .Text_Input in focused.flags)
}

// Space held, which pans the canvas. dui lets go of it when the window loses focus.
dui_space_held :: proc() -> bool {
	return dui_host.ui != nil && dui.key_down(dui_host.ui, .Space)
}

// A dui overlay without keep_focus is open, which takes the keys from the canvas.
dui_layer_open :: proc() -> bool {
	for layer in dui_host.ui.open_layers {
		if !layer.keep_focus do return true
	}
	return false
}

dui_rect :: proc(r: dui.Rect) -> Rect {
	return {r.x, r.y, r.w, r.h}
}

dui_modal :: proc() -> bool {
	for layer in dui_host.ui.layers {
		if layer.modal do return true
	}
	return false
}

// Whether anything dui drew last tick over the canvas covers the rect's center.
dui_covers :: proc(rect: Rect) -> bool {
	center := dui.Vec2{rect.x + rect.w / 2, rect.y + rect.h / 2}
	for hit in dui_host.ui.prev_hits {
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
	for node in dui_host.ui.out.a11y {
		role := dui_role(node.role)
		if node.role_name != "" do role = node.role_name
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

package dui

import "core:math"
import "core:mem"

// The OS accent. App keeps the app's own colours, as macOS does under Multicolor.
Accent :: enum u8 {
	App,
	Blue,
	Purple,
	Pink,
	Red,
	Orange,
	Yellow,
	Green,
	Graphite,
}

ACCENT_NAMES := [Accent]string {
	.App      = "multicolor",
	.Blue     = "blue",
	.Purple   = "purple",
	.Pink     = "pink",
	.Red      = "red",
	.Orange   = "orange",
	.Yellow   = "yellow",
	.Green    = "green",
	.Graphite = "graphite",
}

Scrollbar_Mode :: enum u8 {
	Automatic,
	When_Scrolling,
	Always,
}

// OS display and input settings. dui reads them at launch and again when the OS says they
// changed; ui.system holds the current values.
System_Settings :: struct {
	accent:               Accent,
	highlight:            Accent,
	more_contrast:        bool,
	reduce_transparency:  bool,
	differentiate:        bool,
	forced_colors:        bool,
	bold_text:            bool,
	text_scale:           f32,
	caret_blink:          f64,
	double_click:         f64,
	key_repeat:           bool,
	full_keyboard_access: bool,
	scrollbars:           Scrollbar_Mode,
	mouse:                bool,
	// Windows "Automatically hide scroll bars": classic bars overlay and hide like mac ones.
	scrollbars_auto_hide: bool,
	// A click in the scroll track jumps to the spot instead of paging.
	scroll_jump_to_spot:  bool,
	hour_cycle:           int,
	// The menu bar hides until the pointer reaches the top of the screen.
	menubar_auto_hide:    bool,
}

default_system_settings :: proc() -> System_Settings {
	return {
		text_scale = 1,
		caret_blink = CARET_BLINK,
		key_repeat = true,
		full_keyboard_access = true,
		hour_cycle = 24,
	}
}

@(private)
ACCENT_LIGHT := [Accent]Color {
	.App      = {},
	.Blue     = {0x00, 0x7a, 0xff, 255},
	.Purple   = {0x95, 0x3d, 0x96, 255},
	.Pink     = {0xe4, 0x4c, 0x96, 255},
	.Red      = {0xe0, 0x38, 0x3e, 255},
	.Orange   = {0xf7, 0x82, 0x1b, 255},
	.Yellow   = {0xfc, 0xb8, 0x27, 255},
	.Green    = {0x62, 0xba, 0x46, 255},
	.Graphite = {0x8c, 0x8c, 0x8c, 255},
}

@(private)
ACCENT_DARK := [Accent]Color {
	.App      = {},
	.Blue     = {0x0a, 0x84, 0xff, 255},
	.Purple   = {0xa5, 0x50, 0xa7, 255},
	.Pink     = {0xf7, 0x4f, 0x9e, 255},
	.Red      = {0xff, 0x52, 0x57, 255},
	.Orange   = {0xf7, 0x82, 0x1b, 255},
	.Yellow   = {0xff, 0xc6, 0x00, 255},
	.Green    = {0x62, 0xba, 0x46, 255},
	.Graphite = {0x8c, 0x8c, 0x8c, 255},
}

@(private)
HIGHLIGHT_LIGHT := [Accent]Color {
	.App      = {},
	.Blue     = {0xb3, 0xd7, 0xff, 255},
	.Purple   = {0xdf, 0xb8, 0xe0, 255},
	.Pink     = {0xff, 0xbd, 0xdc, 255},
	.Red      = {0xff, 0xbc, 0xbc, 255},
	.Orange   = {0xff, 0xd6, 0xac, 255},
	.Yellow   = {0xff, 0xec, 0xa6, 255},
	.Green    = {0xc8, 0xec, 0xb6, 255},
	.Graphite = {0xd9, 0xd9, 0xd9, 255},
}

@(private)
INACTIVE_ACCENT :: Color{0x8c, 0x8c, 0x8c, 255}
@(private)
INACTIVE_SELECTION_LIGHT :: Color{0xdc, 0xdc, 0xdc, 255}
@(private)
INACTIVE_SELECTION_DARK :: Color{0x46, 0x46, 0x46, 255}
@(private)
MORE_CONTRAST_UI :: 3.2
@(private)
MORE_CONTRAST_TEXT :: 7
@(private)
MORE_CONTRAST_RING :: 4.8

accent_color :: proc(ui: ^UI, dark: bool) -> (Color, bool) {
	if ui.system.accent == .App do return {}, false

	accent_shade := ACCENT_LIGHT[ui.system.accent]
	if dark {
		accent_shade = ACCENT_DARK[ui.system.accent]
	}

	return accent_shade, true
}

@(private)
highlight_color :: proc(ui: ^UI, dark: bool, background: Color) -> (Color, bool) {
	pick := ui.system.highlight
	if pick == .App do pick = ui.system.accent
	if pick == .App do return {}, false

	if !dark do return HIGHLIGHT_LIGHT[pick], true

	return share_color(ACCENT_DARK[pick], background, 0.55), true
}

@(private)
share_color :: proc(a, b: Color, a_share: f32) -> Color {
	mix :: proc(x, y: u8, t: f32) -> u8 {
		return u8(math.round(f32(x) * t + f32(y) * (1 - t)))
	}
	return {mix(a.r, b.r, a_share), mix(a.g, b.g, a_share), mix(a.b, b.b, a_share), 255}
}

@(private)
color_luminance :: proc(c: Color) -> f32 {
	linear :: proc(v: u8) -> f32 {
		normalized := f32(v) / 255
		if normalized <= 0.04045 do return normalized / 12.92

		return math.pow((normalized + 0.055) / 1.055, 2.4)
	}
	return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
}

@(private)
contrast_ratio :: proc(a, b: Color) -> f32 {
	luminance_a := color_luminance(a)
	luminance_b := color_luminance(b)

	return (max(luminance_a, luminance_b) + 0.05) / (min(luminance_a, luminance_b) + 0.05)
}

// The colour as seen over the background, moved toward black or white until it reaches ratio.
@(private)
ensure_contrast :: proc(color, background: Color, ratio: f32) -> Color {
	if color.a == 0 do return color

	seen := share_color(color, background, f32(color.a) / 255)
	if contrast_ratio(seen, background) >= ratio {
		return color
	}

	black := Color{0, 0, 0, 255}
	toward := Color{255, 255, 255, 255}
	if contrast_ratio(black, background) > contrast_ratio(toward, background) {
		toward = black
	}

	for step in 1 ..= 20 {
		candidate := share_color(toward, seen, f32(step) / 20)
		if contrast_ratio(candidate, background) >= ratio {
			return candidate
		}
	}

	return toward
}

@(private)
system_look_active :: proc(ui: ^UI) -> bool {
	system := ui.system
	return(
		system.accent != .App ||
		system.highlight != .App ||
		system.more_contrast ||
		!ui.window_focused \
	)
}

@(private)
Look_Key :: struct {
	system:  System_Settings,
	focused: bool,
	dark:    bool,
}

// Swaps the app's styles for ones adjusted to the OS settings for the frame; frame_end puts the
// app's back unless the app replaced them meanwhile.
@(private)
system_look_begin :: proc(ui: ^UI) {
	key := Look_Key{ui.system, ui.window_focused, ui.prefers_dark}
	ui.look_snap = ui.frame > 1 && key != ui.look_key

	ui.look_key = key
	ui.look_applied = false
	if !system_look_active(ui) do return

	ui.look_base = ui.styles
	system_look(ui, &ui.styles)
	ui.look_adapted = ui.styles
	ui.look_applied = true
}

// Before layout: an app that replaced its styles during the frame gets a rerun with them adapted.
@(private)
system_look_check :: proc(ui: ^UI) {
	if !ui.look_applied do return

	if mem.compare_ptrs(&ui.styles, &ui.look_adapted, size_of(Styles)) != 0 {
		ui.look_applied = false
		ui.dirty = true
	}
}

@(private)
system_look_end :: proc(ui: ^UI) {
	if !ui.look_applied do return

	ui.look_applied = false
	ui.styles = ui.look_base
}

@(private)
system_look :: proc(ui: ^UI, styles: ^Styles) {
	background := styles.background
	dark := color_luminance(background) < 0.2
	focused := ui.window_focused

	if accent, ok := accent_color(ui, dark); ok {
		if !focused do accent = INACTIVE_ACCENT

		on_accent := Color{255, 255, 255, 255}
		if color_luminance(accent) > 0.45 {
			on_accent = Color{0, 0, 0, 255}
		}

		styles.focus_ring.color = accent
		styles.field.focus_border = accent
		styles.field.ring = with_alpha(accent, 90)
		styles.checkbox.on_fill = accent
		styles.checkbox.on_border = accent
		styles.checkbox.mark = on_accent
		styles.checkbox.ring.color = accent
		styles.toggle.on = accent
		styles.toggle.ring.color = accent
		styles.radio.on_border = accent
		styles.radio.dot = accent
		styles.radio.ring.color = accent
		styles.slider.fill = accent
		styles.slider.thumb_border = accent
		styles.slider.ring = with_alpha(accent, 70)
		styles.progress.fill = accent

		primary := &styles.button.variants[.Primary]
		primary.fill = accent
		primary.text = on_accent
		primary.hover = share_color(accent, on_accent, 0.85)
	}

	if highlight, ok := highlight_color(ui, dark, background); ok {
		styles.selection = highlight
		styles.field.selection = highlight
		styles.field.selection_unfocused = with_alpha(highlight, 120)
	}

	if !focused {
		gray := INACTIVE_SELECTION_LIGHT
		if dark do gray = INACTIVE_SELECTION_DARK

		styles.selection = gray
		styles.field.selection = gray
		styles.field.selection_unfocused = gray
	}

	if ui.system.more_contrast {
		more_contrast(styles, background)
	}
}

@(private)
more_contrast :: proc(styles: ^Styles, background: Color) {
	ui_edge :: proc(color: ^Color, background: Color) {
		color^ = ensure_contrast(color^, background, MORE_CONTRAST_UI)
	}
	text :: proc(color: ^Color, background: Color) {
		color^ = ensure_contrast(color^, background, MORE_CONTRAST_TEXT)
	}
	thicken :: proc(width: ^f32) {
		if width^ > 0 {
			width^ = max(width^, 2)
		}
	}

	for &variant, kind in styles.button.variants {
		if kind == .Default || kind == .Outline {
			ui_edge(&variant.border, background)
			thicken(&variant.border_width)
		}
	}

	ui_edge(&styles.select.trigger.border, background)
	thicken(&styles.select.trigger.border_width)
	ui_edge(&styles.field.border, background)
	ui_edge(&styles.field.hover_border, background)
	thicken(&styles.field.border_width)
	ui_edge(&styles.checkbox.border, background)
	thicken(&styles.checkbox.border_width)
	ui_edge(&styles.radio.border, background)
	thicken(&styles.radio.border_width)
	ui_edge(&styles.toggle.off, background)
	ui_edge(&styles.slider.track, background)
	ui_edge(&styles.progress.track, background)
	ui_edge(&styles.divider.color, background)
	ui_edge(&styles.card.surface.border, background)
	ui_edge(&styles.menu.panel.border, background)
	ui_edge(&styles.menu.separator, background)
	ui_edge(&styles.listbox.surface.border, background)
	ui_edge(&styles.menubar.bar.border, background)
	ui_edge(&styles.popover.surface.border, background)
	ui_edge(&styles.dialog.panel.border, background)
	ui_edge(&styles.kbd.surface.border, background)
	ui_edge(&styles.scrollbar.thumb, background)

	track := background
	if styles.tabs.list.fill.a > 0 {
		track = styles.tabs.list.fill
	}

	styles.tabs.segment_border = ensure_contrast(styles.tabs.text.color, track, MORE_CONTRAST_UI)

	text(&styles.muted.color, background)
	text(&styles.field.placeholder, background)
	text(&styles.field.adornment, background)
	text(&styles.menu.shortcut.color, background)
	text(&styles.menu.label.color, background)
	text(&styles.menu.chevron, background)
	text(&styles.tabs.text.color, background)
	text(&styles.select.placeholder, background)
	text(&styles.select.chevron, background)
	text(&styles.kbd.text.color, background)
	text(&styles.dialog.description.color, background)
	text(&styles.dialog.close_icon, background)
	text(&styles.disclosure.chevron, background)
	text(&styles.listbox.option.hint.color, background)
	text(&styles.combobox.empty, background)
	text(&styles.link.color, background)

	ring := ensure_contrast(styles.focus_ring.color, background, MORE_CONTRAST_RING)
	styles.focus_ring.color = ring
	styles.focus_ring.width = max(styles.focus_ring.width, 3)
	styles.field.focus_border = ring
	styles.field.ring = ring
	styles.field.ring_spread = max(styles.field.ring_spread, 3)
	styles.checkbox.ring = {
		color  = ring,
		spread = 3,
	}
	styles.toggle.ring = {
		color  = ring,
		spread = 3,
	}
	styles.radio.ring = {
		color  = ring,
		spread = 3,
	}
	styles.slider.ring = ring
	styles.slider.ring_spread = max(styles.slider.ring_spread, 3)
}

// Windows forced colours: every colour maps to the system contrast theme, the way browsers
// override author colours, so it also covers colours the app picked itself.
FORCED_CANVAS :: Color{0, 0, 0, 255}
FORCED_TEXT :: Color{255, 255, 255, 255}
FORCED_HIGHLIGHT :: Color{0x1a, 0xeb, 0xff, 255}

@(private)
FORCED_DISTINCT :: 1.2

// Fills that stood out from the window become outlined, so controls keep their shape.
@(private)
forced_colors_commands :: proc(ui: ^UI) {
	background := ui.styles.background

	for &command in ui.commands {
		#partial switch command.kind {
		case .Rect:
			fill := command.color
			selection :=
				fill == FORCED_HIGHLIGHT ||
				fill == ui.styles.field.selection ||
				fill == ui.styles.selection
			seen_fill := share_color(fill, background, f32(fill.a) / 255)
			stands_out := fill.a > 0 && contrast_ratio(seen_fill, background) >= FORCED_DISTINCT

			if fill.a > 0 {
				command.color = FORCED_CANVAS
				if selection do command.color = FORCED_HIGHLIGHT
			}
			command.gradient = nil
			if command.border.a > 0 {
				command.border = FORCED_TEXT
			} else if stands_out && !selection {
				command.border = FORCED_TEXT
				command.border_width = 1
			}
		case .Shadow:
			command.color = {}
		case .Text, .Line:
			command.color = FORCED_TEXT
		case .Svg:
			if command.color.a > 0 {
				command.color = FORCED_TEXT
			}
		}
	}
}

// The OS double-click interval, or dui's default when the OS gives none.
double_click_time :: proc(ui: ^UI) -> f64 {
	if ui.system.double_click > 0 {
		return ui.system.double_click
	}
	return DOUBLE_CLICK_TIME
}

// Automatic means legacy, always-shown bars while a mouse is connected and the style's own
// overlay behaviour otherwise.
scrollbar_mode :: proc(ui: ^UI) -> Scrollbar_Mode {
	if ui.system.scrollbars == .Automatic && ui.system.mouse {
		return .Always
	}
	return ui.system.scrollbars
}

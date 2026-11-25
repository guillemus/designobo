package ui

import "../platform"
import "../theme"
import "core:strings"

Button_Kind :: enum u8 {
	Secondary,
	Primary,
	Inverse,
	Danger,
	Ghost,
}

button :: proc(
	text: string,
	kind := Button_Kind.Secondary,
	icon_kind: Icon = .None,
	chevron := false,
	press := false,
	width := Size{},
	height: f32 = 36,
	pad: f32 = 14,
	tip := "",
	loc := #caller_location,
) -> bool {
	button_box := Element {
		dir = .Row,
		width = width,
		height = fixed(height),
		padding = {x = pad},
		gap = 8,
		align = .Center,
		justify = .Center,
		radius = theme.RADIUS_MD,
		role = "button",
		label = text,
	}

	hit := false
	if open(button_box, loc) {
		if press {
			hit = pressed()
		} else {
			hit = clicked()
		}
		button_hot := is_hot()

		background, foreground, border: Color
		switch kind {
		case .Secondary:
			background = theme.SURFACE
			if button_hot {
				background = theme.SURFACE_RAISED
			}
			foreground = theme.INK
			border = theme.LINE
		case .Primary:
			background = theme.ACCENT
			if button_hot {
				background = theme.ACCENT_HOVER
			}
			foreground = theme.WHITE
		case .Inverse:
			background = theme.INK
			if button_hot {
				background = theme.WHITE
			}
			foreground = theme.CANVAS
		case .Danger:
			background = theme.DANGER_FILL
			if button_hot {
				background = theme.DANGER_FILL_HOVER
			}
			foreground = theme.WHITE
		case .Ghost:
			if button_hot {
				background = theme.SURFACE_RAISED
			}
			foreground = theme.INK
		}
		fill(background)
		line(border)

		if icon_kind != .None {
			icon(icon_kind, foreground)
		}
		label(text, {weight = .Semibold, color = foreground})
		if chevron {
			icon(.Chevron_Down, foreground)
		}
		tooltip(tip)
	}

	return hit
}

Icon_Style :: enum u8 {
	Ghost,
	Secondary,
	Raised,
}

icon_button :: proc(
	icon_kind: Icon,
	tip := "",
	on := false,
	enabled := true,
	tip_above := false,
	style := Icon_Style.Ghost,
	press := false,
	size: f32 = 32,
	radius: f32 = theme.RADIUS_MD,
	color := Color{},
	loc := #caller_location,
) -> bool {
	name := tip
	if shortcut_at := strings.index(tip, "  "); shortcut_at >= 0 {
		name = tip[:shortcut_at]
	}

	button_box := Element {
		width   = fixed(size),
		height  = fixed(size),
		align   = .Center,
		justify = .Center,
		radius  = radius,
		role    = "button",
		label   = name,
	}

	hit := false
	if open(button_box, loc) {
		button_hot := false
		if enabled {
			if press {
				hit = pressed()
			} else {
				hit = clicked()
			}
			button_hot = is_hot()
		}

		foreground := theme.FAINT
		if enabled {
			foreground = theme.MUTED
		}
		switch style {
		case .Secondary:
			secondary_fill := theme.SURFACE
			if on {
				secondary_fill = theme.SURFACE_PRESSED
			} else if button_hot {
				secondary_fill = theme.SURFACE_RAISED
			}
			fill(secondary_fill)
			line(theme.LINE)

			foreground = theme.FAINT
			if enabled {
				foreground = theme.INK
			}
		case .Ghost:
			if on || button_hot {
				fill(theme.SURFACE_RAISED)
			}
		case .Raised:
			if on {
				fill(theme.SELECTED)
			} else if button_hot {
				fill(theme.SURFACE_RAISED)
			}
		}

		if on || button_hot {
			foreground = theme.INK
		}
		if color.a > 0 {
			foreground = color
		}
		icon(icon_kind, foreground)
		if enabled {
			tooltip(tip, tip_above)
		}
	}

	return hit
}

kbd :: proc(text: string, loc := #caller_location) {
	key_box := Element {
		height = fixed(20),
		padding = {x = 6},
		radius = theme.RADIUS_SM,
		fill = theme.FILL_STRONG,
		align = .Center,
		justify = .Center,
	}
	if open(key_box, loc) {
		label(text, {variant = .Label, tone = .Secondary})
	}
}

check :: proc(on: bool, locked := false, loc := #caller_location) {
	check_box := Element {
		width   = fixed(16),
		height  = fixed(16),
		radius  = theme.RADIUS_SM,
		align   = .Center,
		justify = .Center,
	}
	switch {
	case locked:
		check_box.fill = theme.FILL_STRONG
	case on:
		check_box.fill = theme.ACCENT
	case:
		check_box.line = theme.LINE_STRONG
	}

	if open(check_box, loc) {
		if locked {
			icon(.Check, theme.INK_SECONDARY, 12)
		} else if on {
			icon(.Check, theme.WHITE, 12)
		}
	}
}

segmented :: proc(
	labels: []string,
	selected: int,
	role := "tab",
	names: []string = nil,
	loc := #caller_location,
) -> int {
	picked := selected
	track := Element {
		dir     = .Row,
		width   = grow(),
		height  = fixed(32),
		padding = all(3),
		radius  = 7,
		fill    = theme.SURFACE,
		line    = theme.LINE,
	}
	if open(track, loc) {
		for segment_text, i in labels {
			segment_label := segment_text
			if names != nil {
				segment_label = names[i]
			}

			segment := Element {
				width   = grow(),
				height  = grow(),
				radius  = 5,
				align   = .Center,
				justify = .Center,
				key     = i,
				role    = role,
				label   = segment_label,
			}
			if open(segment) {
				if pressed() {
					picked = i
				}
				if i == selected {
					fill(theme.SELECTED)
				}

				segment_tone := Tone.Secondary
				if i == selected {
					segment_tone = .Ink
				}
				label(segment_text, {variant = .Label, tone = segment_tone})
			}
		}
	}

	return picked
}

@(deferred_out = close)
modal :: proc(
	width: f32,
	name := "modal",
	padding := Pad{x = 24, y = 24},
	gap: f32 = 0,
	loc := #caller_location,
) -> bool {
	backdrop := Element {
		float = {to = .Window, z = 200},
		width = fixed(platform.state.w),
		height = fixed(platform.state.h),
		fill = shade(theme.BLACK, 140),
		block = true,
	}
	enter(backdrop, loc)
	leave()

	dialog := Element {
		name = name,
		float = {to = .Window, on = .Center, self = .Center, z = 201},
		width = fixed(width),
		surface = .Dialog,
		padding = padding,
		gap = gap,
	}
	enter(dialog, loc)
	return true
}

modal_hovered :: proc(name := "modal") -> bool {
	return in_chain(id(name))
}

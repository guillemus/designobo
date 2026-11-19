package ui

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
	ic: Icon = .None,
	chevron := false,
	press := false,
	width := Size{},
	height: f32 = 36,
	pad: f32 = 14,
	tip := "",
	loc := #caller_location,
) -> bool {
	hit := false
	if open(
		{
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
		},
		loc,
	) {
		hit = press ? pressed() : clicked()
		hot := is_hot()
		bg, fg, ln: Color
		switch kind {
		case .Secondary:
			bg, fg, ln = hot ? theme.SURFACE_RAISED : theme.SURFACE, theme.INK, theme.LINE
		case .Primary:
			bg, fg = hot ? theme.ACCENT_HOVER : theme.ACCENT, theme.WHITE
		case .Inverse:
			bg, fg = hot ? theme.WHITE : theme.INK, theme.CANVAS
		case .Danger:
			bg, fg = hot ? theme.DANGER_FILL_HOVER : theme.DANGER_FILL, theme.WHITE
		case .Ghost:
			bg, fg = hot ? theme.SURFACE_RAISED : {}, theme.INK
		}
		fill(bg)
		line(ln)
		if ic != .None do icon(ic, fg)
		label(text, {weight = .Semibold, color = fg})
		if chevron do icon(.Chevron_Down, fg)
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
	ic: Icon,
	tip := "",
	on := false,
	enabled := true,
	tip_above := false,
	style := Icon_Style.Ghost,
	press := false,
	size: f32 = 32,
	color := Color{},
	loc := #caller_location,
) -> bool {
	name := tip
	if k := strings.index(tip, "  "); k >= 0 do name = tip[:k]
	hit := false
	if open(
		{
			width = fixed(size),
			height = fixed(size),
			align = .Center,
			justify = .Center,
			radius = theme.RADIUS_MD,
			role = "button",
			label = name,
		},
		loc,
	) {
		hot := false
		if enabled {
			hit = press ? pressed() : clicked()
			hot = is_hot()
		}
		fg := enabled ? theme.MUTED : theme.FAINT
		switch style {
		case .Secondary:
			fill(on ? theme.SURFACE_PRESSED : hot ? theme.SURFACE_RAISED : theme.SURFACE)
			line(theme.LINE)
			fg = enabled ? theme.INK : theme.FAINT
		case .Ghost:
			if on || hot do fill(theme.SURFACE_RAISED)
		case .Raised:
			if on || hot do fill(theme.FILL_STRONG)
		}
		if on || hot do fg = theme.INK
		if color.a > 0 do fg = color
		icon(ic, fg)
		if enabled do tooltip(tip, tip_above)
	}
	return hit
}

kbd :: proc(text: string, loc := #caller_location) {
	if open(
		{
			height = fixed(20),
			padding = {x = 6},
			radius = theme.RADIUS_SM,
			fill = theme.FILL_STRONG,
			align = .Center,
			justify = .Center,
		},
		loc,
	) {
		label(text, {variant = .Label, tone = .Secondary})
	}
}

check :: proc(on: bool, locked := false, loc := #caller_location) {
	e := Element {
		width   = fixed(16),
		height  = fixed(16),
		radius  = theme.RADIUS_SM,
		align   = .Center,
		justify = .Center,
	}
	switch {
	case locked:
		e.fill = theme.FILL_STRONG
	case on:
		e.fill = theme.ACCENT
	case:
		e.line = theme.LINE_STRONG
	}
	if open(e, loc) {
		if locked do icon(.Check, theme.INK_SECONDARY, 12)
		else if on do icon(.Check, theme.WHITE, 12)
	}
}

segmented :: proc(labels: []string, sel: int, role := "tab", names: []string = nil, loc := #caller_location) -> int {
	out := sel
	if open(
		{
			dir = .Row,
			width = grow(),
			height = fixed(32),
			padding = all(3),
			radius = 7,
			fill = theme.SURFACE,
			line = theme.LINE,
		},
		loc,
	) {
		for text, i in labels {
			if open(
				{
					width = grow(),
					height = grow(),
					radius = 5,
					align = .Center,
					justify = .Center,
					key = i,
					role = role,
					label = names != nil ? names[i] : text,
				},
			) {
				if pressed() do out = i
				if i == sel do fill(theme.SURFACE_RAISED)
				label(text, {variant = .Label, tone = i == sel ? .Ink : .Secondary})
			}
		}
	}
	return out
}

badge :: proc(text: string, color := theme.ACCENT, loc := #caller_location) {
	if open(
		{
			height = fixed(16),
			width = fit(16),
			padding = {x = 4},
			radius = 8,
			fill = color,
			align = .Center,
			justify = .Center,
			float = {to = .Parent, on = .Top_Right, self = .Top_Right, offset = {6, -6}},
		},
		loc,
	) {
		label(text, {variant = .Meta, weight = .Semibold, tone = .On_Accent})
	}
}

avatar :: proc(text: string, color: Color, size: f32 = 20, radius: f32 = 10, loc := #caller_location) {
	if open(
		{width = fixed(size), height = fixed(size), radius = radius, fill = color, align = .Center, justify = .Center},
		loc,
	) {
		label(text, {variant = .Label, weight = .Semibold, tone = .On_Accent})
	}
}

@(deferred_out = close)
modal :: proc(
	width: f32,
	name := "modal",
	padding := Pad{x = 24, y = 24},
	gap: f32 = 0,
	loc := #caller_location,
) -> bool {
	enter(
		{
			float = {to = .Window, z = 200},
			width = fixed(plat.w),
			height = fixed(plat.h),
			fill = shade(theme.BLACK, 140),
			block = true,
		},
		loc,
	)
	leave()
	enter(
		{
			name = name,
			float = {to = .Window, on = .Center, self = .Center, z = 201},
			width = fixed(width),
			surface = .Dialog,
			padding = padding,
			gap = gap,
		},
		loc,
	)
	return true
}

modal_hovered :: proc(name := "modal") -> bool {
	return in_chain(id(name))
}

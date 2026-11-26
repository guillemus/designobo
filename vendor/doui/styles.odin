package doui

Styles :: struct {
	background: Color,
	text:       Text_Style,
	selection:  Color,
	focus_ring: Focus_Ring,
	motion:     f32,
	transition: Transition,
	icon_size:  f32,
	label:      Text_Style,
	muted:      Text_Style,
	heading:    Text_Style,
	divider:    Divider_Style,
	drag:       Drag_Style,
	scrollbar:  Scrollbar_Style,
	button:     Button_Style,
	checkbox:   Check_Style,
	toggle:     Switch_Style,
	radio:      Radio_Style,
	slider:     Slider_Style,
	progress:   Progress_Style,
	badge:      Badge_Style,
	kbd:        Kbd_Style,
	card:       Card_Style,
	link:       Link_Style,
	disclosure: Disclosure_Style,
	menu:       Menu_Style,
	menubar:    Menubar_Style,
	popover:    Popover_Style,
	dialog:     Dialog_Style,
	tooltip:    Tooltip_Style,
	listbox:    Listbox_Style,
	select:     Select_Style,
	combobox:   Combobox_Style,
	tabs:       Tabs_Style,
	field:      Field_Style,
}

Font_Set :: struct {
	regular:     Font,
	medium:      Font,
	bold:        Font,
	mono:        Font,
	italic:      Font,
	bold_italic: Font,
}

Divider_Style :: struct {
	color: Color,
	width: f32,
}

Drag_Style :: struct {
	fade: f32,
	lift: Look,
}

Surface :: struct {
	fill:         Color,
	border:       Color,
	border_width: f32,
	radius:       f32,
	shadow:       Shadow,
	padding:      Pad,
}

Focus_Ring :: struct {
	color:  Color,
	width:  f32,
	offset: f32,
}

Variant_Look :: struct {
	fill:          Color,
	border:        Color,
	border_width:  f32,
	text:          Color,
	hover:         Color,
	hover_text:    Color,
	pressed:       Color,
	selected:      Color,
	selected_text: Color,
}

Button_Metrics :: struct {
	height:  f32,
	padding: f32,
}

Button_Style :: struct {
	variants:  [Variant]Variant_Look,
	sizes:     [Button_Size]Button_Metrics,
	selected:  Color,
	disabled:  Look,
	radius:    f32,
	gap:       f32,
	icon_size: f32,
	text:      Text_Style,
}

Check_Style :: struct {
	size:         f32,
	radius:       f32,
	gap:          f32,
	border_width: f32,
	fill:         Color,
	border:       Color,
	on_fill:      Color,
	on_border:    Color,
	mark:         Color,
	ring:         Shadow,
	tick:         Icon,
	tick_svg:     string,
	tick_inset:   f32,
	disabled:     Check_Look,
	disabled_on:  Check_Look,
}

Check_Look :: struct {
	fill:   Color,
	border: Color,
	mark:   Color,
	text:   Color,
}

Switch_Style :: struct {
	width:       f32,
	height:      f32,
	radius:      f32,
	gap:         f32,
	inset:       f32,
	knob_radius: f32,
	off:         Color,
	on:          Color,
	knob:        Color,
	knob_shadow: Shadow,
	ring:        Shadow,
}

Radio_Style :: struct {
	size:         f32,
	radius:       f32,
	gap:          f32,
	border_width: f32,
	dot_scale:    f32,
	dot_radius:   f32,
	column_gap:   f32,
	row_gap:      f32,
	fill:         Color,
	border:       Color,
	on_border:    Color,
	dot:          Color,
	ring:         Shadow,
}

Slider_Style :: struct {
	height:             f32,
	track_height:       f32,
	track_radius:       f32,
	thumb_size:         f32,
	thumb_radius:       f32,
	thumb_border_width: f32,
	ring_spread:        f32,
	track:              Color,
	fill:               Color,
	thumb:              Color,
	thumb_border:       Color,
	ring:               Color,
	thumb_shadow:       Shadow,
}

Progress_Style :: struct {
	height: f32,
	radius: f32,
	track:  Color,
	fill:   Color,
}

Badge_Style :: struct {
	variants: [Variant]Variant_Look,
	padding:  Pad,
	radius:   f32,
	text:     Text_Style,
}

Kbd_Style :: struct {
	surface: Surface,
	text:    Text_Style,
}

Card_Style :: struct {
	surface: Surface,
	gap:     f32,
}

Link_Style :: struct {
	color:     Color,
	hover:     Color,
	underline: f32,
}

Disclosure_Style :: struct {
	padding:      Pad,
	radius:       f32,
	gap:          f32,
	hover:        Color,
	chevron:      Color,
	chevron_size: f32,
	title:        Text_Style,
	body_padding: Pad,
	body_gap:     f32,
}

Menu_Style :: struct {
	panel:            Surface,
	min_width:        f32,
	offset:           f32,
	context_offset:   f32,
	submenu_offset:   f32,
	item_height:      f32,
	item_padding:     Pad,
	item_radius:      f32,
	item_gap:         f32,
	item_text:        Text_Style,
	highlight:        Color,
	danger:           Color,
	disabled:         Color,
	icon_size:        f32,
	icon:             Color,
	icon_hover:       Color,
	chevron:          Color,
	chevron_size:     f32,
	shortcut:         Text_Style,
	check_trailing:   bool,
	check:            Color,
	tick_svg:         string,
	tick_inset:       f32,
	separator:        Color,
	separator_width:  f32,
	separator_px:     f32,
	separator_before: f32,
	separator_after:  f32,
	label_padding:    Pad,
	label:            Text_Style,
	placement:        Placement,
}

Menubar_Style :: struct {
	bar:             Surface,
	gap:             f32,
	trigger_padding: Pad,
	trigger_radius:  f32,
	trigger_text:    Text_Style,
	hover:           Color,
	open:            Color,
}

Popover_Style :: struct {
	surface:   Surface,
	gap:       f32,
	offset:    f32,
	placement: Placement,
}

Dialog_Style :: struct {
	scrim:         Color,
	scrim_padding: f32,
	slide:         f32,
	width:         f32,
	panel:         Surface,
	gap:           f32,
	header_gap:    f32,
	title_gap:     f32,
	title:         Text_Style,
	description:   Text_Style,
	close_size:    f32,
	close_radius:  f32,
	close_inset:   f32,
	close_hover:   Color,
	close_icon:    Color,
}

Tooltip_Style :: struct {
	surface:   Surface,
	text:      Text_Style,
	max_width: f32,
	offset:    f32,
	delay:     f64,
	grace:     f64,
}

Option_Style :: struct {
	padding:    Pad,
	radius:     f32,
	gap:        f32,
	icon_size:  f32,
	check_size: f32,
	selected:   Color,
	highlight:  Color,
	hover:      Color,
	hint:       Text_Style,
}

Listbox_Style :: struct {
	surface: Surface,
	option:  Option_Style,
}

Select_Style :: struct {
	trigger:      Variant_Look,
	width:        f32,
	height:       f32,
	padding:      Pad,
	radius:       f32,
	gap:          f32,
	placeholder:  Color,
	chevron:      Color,
	chevron_size: f32,
	popup:        Surface,
	offset:       f32,
	max_height:   f32,
	option:       Option_Style,
}

Combobox_Style :: struct {
	width:         f32,
	popup:         Surface,
	offset:        f32,
	max_height:    f32,
	empty:         Color,
	empty_padding: Pad,
	option:        Option_Style,
}

Tabs_Style :: struct {
	list:            Surface,
	list_gap:        f32,
	panel_gap:       f32,
	tab_padding:     Pad,
	tab_radius:      f32,
	text:            Text_Style,
	hover_text:      Color,
	selected_text:   Color,
	selected_fill:   Color,
	selected_shadow: Shadow,
}

Field_Style :: struct {
	height:              f32,
	padding:             Pad,
	radius:              f32,
	border_width:        f32,
	fill:                Color,
	border:              Color,
	hover_fill:          Color,
	hover_border:        Color,
	focus_fill:          Color,
	focus_border:        Color,
	invalid_border:      Color,
	ring:                Color,
	invalid_ring:        Color,
	ring_spread:         f32,
	text:                Text_Style,
	align:               Align,
	gap:                 f32,
	adornment:           Color,
	placeholder:         Color,
	caret:               Color,
	caret_width:         f32,
	selection:           Color,
	selection_unfocused: Color,
	selection_radius:    f32,
	selection_pad:       f32,
}

Scrollbar_Style :: struct {
	thumb:              Color,
	thumb_hover:        Color,
	band:               Color,
	width:              f32,
	active_width:       f32,
	field_width:        f32,
	field_active_width: f32,
	track_width:        f32,
	inset:              f32,
	end_inset:          f32,
	min_thumb:          f32,
	visible_for:        f32,
	fade:               f32,
	on_hover:           bool,
	rounded:            bool,
	smooth:             f32,
}

@(private)
surface_box :: proc(box: ^Box, surface: Surface) {
	box.fill = surface.fill
	box.border = surface.border
	box.border_width = surface.border_width
	box.radius = surface.radius
	box.shadow = surface.shadow
	box.padding = surface.padding
}

default_styles :: proc() -> Styles {
	bg := rgb(0xffffff)
	fg := rgb(0x09090b)
	muted := rgb(0xf4f4f5)
	muted_fg := rgb(0x71717a)
	border := rgb(0xe4e4e7)
	input := rgb(0xd4d4d8)
	ring := rgb(0x3b82f6)
	primary := rgb(0x18181b)
	primary_fg := rgb(0xfafafa)
	primary_hover := rgb(0x3f3f46)
	secondary := rgb(0xf4f4f5)
	secondary_hover := rgb(0xe4e4e7)
	hover := Color{0, 0, 0, 12}
	danger := rgb(0xdc2626)
	danger_hover := rgb(0xb91c1c)
	danger_fg := rgb(0xffffff)
	popover_bg := rgb(0xffffff)
	selection := rgb(0xbfdbfe)
	overlay := rgb(0x000000, 110)
	shadow := rgb(0x000000, 40)
	scrollbar_thumb := rgb(0x000000, 70)
	radius: f32 = 6
	radius_sm: f32 = 4
	radius_lg: f32 = 10
	control_h: f32 = 32
	text_size: f32 = 14
	small_size: f32 = 12

	s: Styles
	s.background = bg
	s.text = {size = text_size, color = fg, weight = .Regular}
	s.motion = 1
	s.transition = {duration = 0.15, ease = EASE_OUT}

	s.focus_ring = {
		color  = ring,
		width  = 2,
		offset = 3,
	}

	variants: [Variant]Variant_Look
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

	s.button = {
		variants = variants,
		sizes = {.Medium = {control_h, 14}, .Small = {28, 10}, .Large = {40, 20}, .Icon = {control_h, 0}},
		selected = secondary_hover,
		radius = radius,
		gap = 6,
		icon_size = 16,
		text = {weight = .Medium},
	}

	control_ring := Shadow {
		color  = ring,
		spread = 2,
	}
	s.checkbox = {
		size         = 16,
		radius       = 4,
		gap          = 8,
		border_width = 1,
		fill         = bg,
		border       = input,
		on_fill      = primary,
		on_border    = primary,
		mark         = primary_fg,
		ring         = control_ring,
	}
	s.toggle = {
		width = 36,
		height = 20,
		radius = 10,
		gap = 8,
		inset = 2,
		knob_radius = 8,
		off = input,
		on = primary,
		knob = bg,
		knob_shadow = {color = shadow, offset = {0, 1}, blur = 3},
		ring = control_ring,
	}
	s.radio = {
		size         = 16,
		radius       = 8,
		gap          = 8,
		border_width = 1,
		dot_scale    = 0.5,
		dot_radius   = 4,
		column_gap   = 10,
		row_gap      = 16,
		fill         = bg,
		border       = input,
		on_border    = primary,
		dot          = primary,
		ring         = control_ring,
	}
	s.slider = {
		height = 20,
		track_height = 6,
		track_radius = 3,
		thumb_size = 16,
		thumb_radius = 8,
		thumb_border_width = 2,
		ring_spread = 4,
		track = secondary_hover,
		fill = primary,
		thumb = bg,
		thumb_border = primary,
		ring = with_alpha(ring, 70),
		thumb_shadow = {color = shadow, offset = {0, 1}, blur = 3},
	}
	s.progress = {
		height = 8,
		radius = 4,
		track  = secondary_hover,
		fill   = primary,
	}
	s.badge = {
		variants = variants,
		padding = {8, 2, 8, 2},
		radius = 999,
		text = {size = small_size, weight = .Medium},
	}
	s.kbd = {
		surface = {padding = {6, 1, 6, 1}, radius = 4, fill = muted, border = border, border_width = 1},
		text = {size = small_size, mono = true, color = muted_fg},
	}
	s.card = {
		surface = {
			padding = all(20),
			fill = bg,
			border = border,
			border_width = 1,
			radius = radius_lg,
			shadow = {color = with_alpha(shadow, shadow.a / 3), offset = {0, 1}, blur = 3},
		},
		gap = 12,
	}
	s.link = {
		color     = ring,
		hover     = primary_hover,
		underline = 1,
	}
	s.disclosure = {
		padding = {4, 6, 4, 6},
		radius = radius_sm,
		gap = 6,
		hover = hover,
		chevron = muted_fg,
		chevron_size = 14,
		title = {weight = .Medium},
		body_padding = {24, 4, 0, 4},
		body_gap = 8,
	}

	popup := Surface {
		fill = popover_bg,
		border = border,
		border_width = 1,
		radius = radius,
		shadow = {color = shadow, offset = {0, 4}, blur = 16},
		padding = all(4),
	}
	s.menu = {
		panel = popup,
		min_width = 180,
		offset = 4,
		context_offset = 2,
		submenu_offset = 2,
		item_height = 30,
		item_padding = {8, 0, 8, 0},
		item_radius = radius_sm,
		item_gap = 8,
		highlight = hover,
		danger = danger,
		icon_size = 16,
		chevron = muted_fg,
		chevron_size = 14,
		shortcut = {color = muted_fg, size = small_size},
		separator = border,
		separator_width = 1,
		separator_after = 4,
		label_padding = {8, 6, 8, 4},
		label = {size = small_size, weight = .Medium, color = muted_fg},
	}
	s.menubar = {
		bar = {padding = all(4), border = border, border_width = 1, radius = radius},
		gap = 2,
		trigger_padding = {10, 4, 10, 4},
		trigger_radius = radius_sm,
		trigger_text = {weight = .Medium},
		hover = hover,
		open = hover,
	}

	popover_surface := popup
	popover_surface.padding = all(16)
	s.popover = {
		surface = popover_surface,
		gap     = 8,
		offset  = 6,
	}
	s.dialog = {
		scrim = overlay,
		scrim_padding = 16,
		slide = 24,
		width = 440,
		panel = {
			padding = all(24),
			fill = bg,
			border = border,
			border_width = 1,
			radius = radius_lg,
			shadow = {color = shadow, offset = {0, 10}, blur = 30},
		},
		gap = 16,
		header_gap = 8,
		title_gap = 6,
		title = {size = 18, weight = .Bold},
		description = {color = muted_fg},
		close_size = 24,
		close_radius = radius_sm,
		close_inset = 4,
		close_hover = hover,
		close_icon = muted_fg,
	}
	s.tooltip = {
		surface = {padding = {8, 5, 8, 5}, fill = primary, radius = radius_sm},
		text = {color = primary_fg, size = small_size},
		max_width = 280,
		offset = 6,
		delay = 0.5,
		grace = 0.4,
	}

	option := Option_Style {
		padding = {8, 6, 8, 6},
		radius = radius_sm,
		gap = 8,
		icon_size = 16,
		check_size = 14,
		selected = secondary_hover,
		highlight = hover,
		hover = hover,
		hint = {color = muted_fg, size = small_size},
	}
	s.listbox = {
		surface = {padding = all(4), border = border, border_width = 1, radius = radius},
		option = option,
	}
	s.select = {
		trigger      = variants[.Outline],
		width        = 200,
		height       = control_h,
		padding      = {12, 0, 10, 0},
		radius       = radius,
		gap          = 8,
		placeholder  = muted_fg,
		chevron      = muted_fg,
		chevron_size = 14,
		popup        = popup,
		offset       = 4,
		max_height   = 280,
		option       = option,
	}
	s.combobox = {
		width         = 240,
		popup         = popup,
		offset        = 4,
		max_height    = 260,
		empty         = muted_fg,
		empty_padding = all(8),
		option        = option,
	}
	s.tabs = {
		list = {padding = all(4), fill = muted, radius = radius},
		list_gap = 4,
		panel_gap = 12,
		tab_padding = {12, 5, 12, 5},
		tab_radius = radius_sm,
		text = {weight = .Medium, color = muted_fg},
		hover_text = fg,
		selected_text = fg,
		selected_fill = bg,
		selected_shadow = {color = with_alpha(shadow, shadow.a / 2), offset = {0, 1}, blur = 2},
	}
	s.field = {
		height = control_h,
		padding = {10, 6, 10, 6},
		radius = radius,
		border_width = 1,
		fill = bg,
		border = input,
		focus_border = ring,
		invalid_border = danger,
		ring = with_alpha(ring, 60),
		invalid_ring = with_alpha(danger, 60),
		ring_spread = 3,
		text = {size = text_size},
		gap = 6,
		adornment = muted_fg,
		placeholder = muted_fg,
		caret = fg,
		caret_width = 1.5,
		selection = selection,
		selection_unfocused = with_alpha(selection, 120),
	}
	s.scrollbar = {
		thumb              = scrollbar_thumb,
		thumb_hover        = with_alpha(scrollbar_thumb, u8(min(255, int(scrollbar_thumb.a) * 2))),
		band               = with_alpha(scrollbar_thumb, scrollbar_thumb.a / 4),
		width              = 6,
		active_width       = 10,
		field_width        = 4,
		field_active_width = 6,
		track_width        = 16,
		inset              = 3,
		end_inset          = 2,
		min_thumb          = 40,
		visible_for        = 1.2,
		on_hover           = true,
		rounded            = true,
		smooth             = 0.045,
	}
	s.label = {weight = .Medium, size = text_size}
	s.muted = {color = muted_fg, size = small_size + 1}
	s.heading = {size = 20, weight = .Bold}
	s.selection = selection
	s.divider = {
		color = border,
		width = 1,
	}
	s.icon_size = 16
	s.drag = {
		fade = 0.75,
		lift = {shadow = {color = shadow, offset = {0, 8}, blur = 24}},
	}
	return s
}

resolve_font :: proc(ui: ^Context, style: Text_Style) -> Font {
	if style.font != 0 {
		return style.font
	}

	fonts := &ui.fonts
	if style.mono && fonts.mono != 0 {
		return fonts.mono
	}

	if style.italic {
		if style.weight == .Bold && fonts.bold_italic != 0 {
			return fonts.bold_italic
		}
		if style.weight != .Bold && fonts.italic != 0 {
			return fonts.italic
		}
	}

	#partial switch style.weight {
	case .Medium:
		if fonts.medium != 0 {
			return fonts.medium
		}
	case .Bold:
		if fonts.bold != 0 {
			return fonts.bold
		}
		if fonts.medium != 0 {
			return fonts.medium
		}
	}
	return fonts.regular
}

line_height_of :: proc(style: Text_Style) -> f32 {
	if style.line_height > 0 {
		return style.line_height
	}
	return f32(int(style.size * 1.43 + 0.5))
}

merge_style :: proc(parent, child: Text_Style) -> Text_Style {
	merged := parent
	if child.font != 0 {
		merged.font = child.font
	}
	if child.size != 0 {
		merged.size = child.size
	}
	if child.color.a != 0 {
		merged.color = child.color
	}
	if child.weight != .Inherit {
		merged.weight = child.weight
	}
	if child.line_height != 0 {
		merged.line_height = child.line_height
	}
	if child.mono {
		merged.mono = true
	}
	if child.italic {
		merged.italic = true
	}
	if child.dir != .Auto {
		merged.dir = child.dir
	}
	return merged
}

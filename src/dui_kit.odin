package designobo

import "app:look"
import "app:theme"
import "core:hash"
import "core:strings"
import "libs:dui"

// Designobo's look on dui widgets: text in its type scale, its buttons and its surfaces.

Dk_Text :: struct {
	family:  string,
	variant: look.Variant,
	weight:  look.Weight,
	tone:    look.Tone,
	color:   Color,
	size:    f32,
	align:   dui.Align,
	nowrap:  bool,
	width:   dui.Size,
	key:     int,
}

Button_Kind :: enum u8 {
	Secondary,
	Primary,
	Inverse,
	Danger,
	Ghost,
}

Field_Style :: enum u8 {
	Ghost,
	Boxed,
	Bare,
	Filled,
	Input,
}

Field :: struct {
	name:        string,
	style:       Field_Style,
	prefix:      string,
	prefix_icon: look.Icon,
	fill:        Color,
	placeholder: string,
	label:       string,
	weight:      look.Weight,
	variant:     look.Variant,
	size:        f32,
	family:      string,
	color:       Color,
	pad:         Maybe(f32),
	align_right: bool,
	autofocus:   bool,
	width:       dui.Size,
	height:      dui.Size,
	look:        ^dui.Field_Style,
	multiline:   bool,
	rows:        int,
	max_rows:    int,
	// A new revision takes value into the text being edited, unless that text already matches it.
	revision:    u64,
}

dk_text_options :: proc(text_style: Dk_Text) -> dui.Text_Options {
	style := look.resolve(
		{
			variant = text_style.variant,
			weight = text_style.weight,
			tone = text_style.tone,
			color = text_style.color,
			size = text_style.size,
		},
	)
	options := dui.Text_Options {
		font        = dui_family_font(text_style.family, style.weight),
		size        = style.size,
		line_height = style.line,
		color       = style.color,
		nowrap      = text_style.nowrap,
		align       = text_style.align,
		width       = text_style.width,
		key         = u64(text_style.key),
	}
	return options
}

DK_LABEL :: "label"

dk_label :: proc(content: string, text_style := Dk_Text{}, loc := #caller_location) -> dui.Result {
	options := dk_text_options(text_style)
	options.nowrap = true
	options.ellipsis = true
	options.role_name = DK_LABEL
	return dui.text(dui_host.ui, content, options, loc)
}

dk_text :: proc(content: string, text_style := Dk_Text{}, loc := #caller_location) -> dui.Result {
	return dui.text(dui_host.ui, content, dk_text_options(text_style), loc)
}

dk_button :: proc(
	text: string,
	kind := Button_Kind.Secondary,
	icon: look.Icon = .None,
	pad: f32 = 14,
	height: f32 = 36,
	width := dui.Size{},
	key := 0,
	chevron := false,
	press := false,
	loc := #caller_location,
) -> bool {
	ui := dui_host.ui
	style := new_clone(ui.styles.button, tick_alloc())
	style.sizes[.Medium] = {height, pad}
	style.radius = theme.RADIUS_MD
	style.gap = 8
	style.text = {}
	style.variants = {
		.Default = {fill = theme.INK, hover = theme.WHITE},
		.Primary = {fill = theme.ACCENT, hover = theme.ACCENT_HOVER},
		.Secondary = {
			fill = theme.SURFACE,
			hover = theme.SURFACE_RAISED,
			border = theme.LINE,
			border_width = 1,
		},
		.Outline = {},
		.Ghost = {hover = theme.SURFACE_RAISED},
		.Danger = {fill = theme.DANGER_FILL, hover = theme.DANGER_FILL_HOVER},
		.Link = {},
	}
	variant := dui.Variant.Secondary
	foreground := theme.INK
	switch kind {
	case .Secondary:
	case .Primary:
		variant = .Primary
		foreground = theme.WHITE
	case .Inverse:
		variant = .Default
		foreground = theme.CANVAS
	case .Danger:
		variant = .Danger
		foreground = theme.WHITE
	case .Ghost:
		variant = .Ghost
	}

	options := dui.Button {
		variant = variant,
		width   = width,
		key     = u64(key),
		label   = text,
		style   = style,
	}
	id: dui.Id
	hit := false
	if dui.button_box_begin(ui, options, loc) {
		id = ui.nodes[ui.stack[len(ui.stack) - 1]].id
		result := dui.interact(ui, id)
		hit = result.clicked
		if press do hit = dk_press(result)
		if icon != .None do dk_icon(icon, foreground)
		dk_label(text, {weight = .Semibold, color = foreground})
		if chevron do dk_icon(.Chevron_Down, foreground)
	}
	ui.last_id = id
	return hit
}

dk_icon_button :: proc(
	icon: look.Icon,
	tip := "",
	on := false,
	tip_above := false,
	raised := false,
	press := false,
	size: f32 = 32,
	radius: f32 = theme.RADIUS_MD,
	key := 0,
	loc := #caller_location,
) -> bool {
	ui := dui_host.ui
	name := tip
	shortcut_at := strings.index(tip, "  ")
	if shortcut_at >= 0 do name = tip[:shortcut_at]

	selected_fill := theme.SURFACE_RAISED
	if raised do selected_fill = theme.SELECTED

	style := new_clone(ui.styles.button, tick_alloc())
	style.sizes[.Icon] = {size, 0}
	style.radius = radius
	style.text = {}
	style.variants[.Ghost] = {
		text          = theme.MUTED,
		hover         = theme.SURFACE_RAISED,
		hover_text    = theme.INK,
		selected      = selected_fill,
		selected_text = theme.INK,
	}
	options := dui.Button {
		variant   = .Ghost,
		icon_svg  = look.ICON_SVG[icon],
		focusable = false,
		selected  = on,
		key       = u64(key),
		style     = style,
	}
	result := dui.icon_button(ui, .None, name, options, loc)
	if tip != "" {
		dk_tooltip(tip, result.id, tip_above)
	}
	ui.last_id = result.id
	if press do return dk_press(result)

	return result.clicked
}

dk_surface :: proc(surface: look.Surface) -> dui.Box {
	style := dui_surface(surface)
	return {
		fill = style.fill,
		border = style.border,
		border_width = style.border_width,
		radius = style.radius,
		shadow = style.shadow,
	}
}

dk_field_style :: proc(height, pad: f32, fill := theme.CANVAS, bare := false) -> ^dui.Field_Style {
	style := new_clone(dui_host.ui.styles.field, tick_alloc())
	style.height = height
	style.padding = dui.pad(pad, 0)
	style.fill = fill
	if bare {
		style.fill = {}
		style.border = {}
		style.focus_border = {}
		style.border_width = 0
	}
	return style
}

dk_icon :: proc(icon: look.Icon, color := theme.MUTED, size: f32 = 16, loc := #caller_location) {
	_ = dui.svg(
		dui_host.ui,
		look.ICON_SVG[icon],
		{width = dui.fixed(size), height = dui.fixed(size), color = color},
		loc,
	)
}

dk_kbd :: proc(text: string, loc := #caller_location) {
	key_box := dui.Box {
		height  = dui.fixed(20),
		padding = dui.pad(6, 0),
		radius  = theme.RADIUS_SM,
		fill    = theme.FILL_STRONG,
		align   = .Center,
		justify = .Center,
	}
	if dui.row(dui_host.ui, key_box, loc) {
		dk_keys(text, {variant = .Label, tone = .Secondary})
	}
}

// Keys written as "⇧⌘F". The app's fonts draw ⌃, ⌥ and ⇧ tiny or not at all, so those are icons.
dk_keys :: proc(text: string, text_style: Dk_Text, icon_size: f32 = 12) {
	color := dk_text_options(text_style).color
	rest := text
	for {
		icon := look.Icon.None
		mod_len := 0
		for mod in ([?]struct {
				glyph: string,
				icon:  look.Icon,
			}{{"⌃", .Key_Control}, {"⌥", .Key_Option}, {"⇧", .Key_Shift}}) {
			if strings.has_prefix(rest, mod.glyph) {
				icon = mod.icon
				mod_len = len(mod.glyph)
			}
		}
		if icon == .None do break

		if dui.row(dui_host.ui, {key = u64(len(rest))}) {
			dk_icon(icon, color, icon_size)
		}
		rest = rest[mod_len:]
	}

	if rest != "" do dk_label(rest, text_style)
}

dk_tooltip :: proc(tip: string, target: dui.Id, above := false, loc := #caller_location) {
	ui := dui_host.ui
	if target != 0 do ui.last_id = target
	dui.tooltip(ui, tip, {below = !above}, loc)
}

dk_host :: proc(
	box: dui.Box,
	draw: proc(rect: Rect, data: rawptr),
	data: rawptr = nil,
	loc := #caller_location,
) -> dui.Result {
	host := new(Dui_Host_Draw, tick_alloc())
	host^ = {draw, data}
	return dui.custom_raw(dui_host.ui, box, dk_host_draw, host, loc)
}

@(private = "file")
dk_host_draw :: proc(ui: ^dui.UI, rect: dui.Rect, data: rawptr) {
	dui.draw_host(ui, rect, data)
}

// Attach a painter to an existing container without adding a child to its layout.
dk_set_draw :: proc(
	node: ^dui.Node,
	draw: proc(ui: ^dui.UI, node: ^dui.Node),
	data: rawptr = nil,
) {
	ui := dui_host.ui
	if node.extra_idx < 0 {
		node.extra_idx = i32(len(ui.node_extras))
		append(&ui.node_extras, dui.Node_Extra{})
	}
	extra := &ui.node_extras[node.extra_idx]
	extra.draw = draw
	extra.draw_data = data
	node.bits += {.Has_Draw}
}

dk_background :: proc(node: ^dui.Node, draw: proc(rect: Rect, data: rawptr), data: rawptr = nil) {
	host := new(Dui_Host_Draw, tick_alloc())
	host^ = {draw, data}
	dk_set_draw(node, dk_background_draw, host)
}

@(private = "file")
dk_background_draw :: proc(ui: ^dui.UI, node: ^dui.Node) {
	dui.draw_host(ui, {node.x, node.y, node.w, node.h}, ui.node_extras[node.extra_idx].draw_data)
}

dk_scroll_at :: proc() -> (id: dui.Id, y: f32, view: Rect) {
	ui := dui_host.ui
	id = dui.current_node(ui).id
	return id, dk_scroll_y(id), dk_scroll_view(id)
}

dk_scroll_y :: proc(id: dui.Id) -> f32 {
	if state := dui.scroll_state(dui_host.ui, id); state != nil {
		return state.offset.y
	}

	return 0
}

dk_scroll_view :: proc(id: dui.Id) -> Rect {
	if previous, ok := dui.prev_get(dui_host.ui, id); ok {
		return dui_rect(previous.rect)
	}

	return {}
}

Dk_Field :: struct {
	editing: map[dui.Id]Dk_Edit,
	// left are fields that lost focus: dui reads their text until the end of that tick.
	left:    [dynamic]Dk_Edit,
	scope:   u64,
}

Dk_Edit :: struct {
	text:     strings.Builder,
	seen:     u64,
	revision: u64,
	scope:    u64,
}

dk_field_state: Dk_Field

// dk_field_editing says whether a field of scope was focused in the last tick.
dk_field_editing :: proc(scope: u64) -> bool {
	for _, edit in dk_field_state.editing {
		if edit.scope == scope && edit.seen + 1 >= clock.ticks do return true
	}
	return false
}

dk_field :: proc(value: string, options: Field, loc := #caller_location) -> (string, bool) {
	ui := dui_host.ui
	state := &dk_field_state
	id := dui.make_id(ui, loc, hash.fnv64a(transmute([]u8)options.name) ~ state.scope)

	for edit_id, &edit in state.editing {
		if edit.seen + 1 < clock.ticks {
			strings.builder_destroy(&edit.text)
			delete_key(&state.editing, edit_id)
		}
	}
	for i := len(state.left) - 1; i >= 0; i -= 1 {
		if state.left[i].seen < clock.ticks {
			strings.builder_destroy(&state.left[i].text)
			unordered_remove(&state.left, i)
		}
	}
	if ui.focus == id && id not_in state.editing {
		edit := Dk_Edit {
			text     = strings.builder_make(),
			revision = options.revision,
			scope    = state.scope,
		}
		strings.write_string(&edit.text, value)
		state.editing[id] = edit
	}

	buffer: ^strings.Builder
	edit, editing := &state.editing[id]
	if editing {
		edit.seen = clock.ticks
		buffer = &edit.text
		if edit.revision != options.revision {
			edit.revision = options.revision
			if strings.trim_space(value) != strings.trim_space(strings.to_string(edit.text)) {
				strings.builder_reset(&edit.text)
				strings.write_string(&edit.text, value)
			}
		}
	} else {
		buffer = new(strings.Builder, tick_alloc())
		buffer^ = strings.builder_make(tick_alloc())
		strings.write_string(buffer, value)
	}

	label := value
	if options.label != "" {
		label = options.label
	} else if options.placeholder != "" {
		label = options.placeholder
	}

	width := options.width
	if width == {} {
		width = dui.grow()
	}
	field_look := options.look
	if field_look == nil do field_look = dk_field_look(options)

	align := dui.Align.Start
	if options.align_right do align = .End

	field := dui.Field {
		id               = id,
		width            = width,
		label            = label,
		placeholder      = options.placeholder,
		autofocus        = options.autofocus,
		style            = field_look,
		align            = align,
		select_on_focus  = !options.multiline,
		revert_on_escape = !options.multiline,
		blur_on_enter    = !options.multiline,
		rows             = options.rows,
		max_rows         = options.max_rows,
	}

	result: dui.Result
	if options.multiline {
		result = dui.text_area(ui, buffer, field)
	} else if options.prefix == "" && options.prefix_icon == .None {
		result = dui.field(ui, buffer, field)
	} else {
		result = dui.field_begin(ui, buffer, field)
		if options.prefix != "" {
			if dui.column(ui, {width = dui.fit(12), justify = .Center, align = .Center}) {
				dk_label(options.prefix, {variant = .Label, weight = .Medium, tone = .Muted})
			}
		}
		if options.prefix_icon != .None {
			dk_icon(options.prefix_icon, theme.MUTED, 14)
		}
		dui.field_text(ui)
		dui.field_end(ui)
	}

	text := strings.to_string(buffer^)
	done := result.committed || (options.multiline && result.changed)
	if done {
		text = strings.clone(text, tick_alloc())
	}
	if editing && !result.focused {
		append(&state.left, edit^)
		delete_key(&state.editing, id)
	}
	return text, done
}

@(private = "file")
dk_field_look :: proc(options: Field) -> ^dui.Field_Style {
	style := new_clone(dui_host.ui.styles.field, tick_alloc())
	pad := options.pad.? or_else 8

	style.height = 32
	if options.height.kind == .Fixed {
		style.height = options.height.value
	}

	style.padding = {
		left  = pad,
		right = pad,
	}
	if options.align_right {
		style.padding.left = 0
	}
	if options.prefix != "" || options.prefix_icon != .None {
		style.padding.left = 8
	}
	style.gap = 8
	style.text = dui_text_style(
		{variant = options.variant, weight = options.weight, size = options.size},
	)
	style.text.font = dui_family_font(options.family, options.weight)
	if options.color.a > 0 {
		style.text.color = options.color
		style.caret = options.color
	}
	style.fill = {}
	style.border = {}
	style.border_width = 1
	style.focus_border = theme.ACCENT

	switch options.style {
	case .Ghost:
		style.focus_fill = theme.CANVAS
		style.hover_fill = theme.SURFACE_RAISED
		style.hover_border = theme.LINE
	case .Boxed:
		style.fill = theme.CANVAS
		style.border = theme.LINE
	case .Bare:
		style.border_width = 0
		style.focus_border = {}
	case .Filled:
		style.fill = theme.SURFACE_RAISED
		style.hover_border = theme.LINE
	case .Input:
		style.fill = theme.SURFACE_RAISED
		style.border = theme.LINE
		style.hover_border = theme.LINE_STRONG
		style.ring = dui.with_alpha(theme.ACCENT, 80)
		style.ring_spread = 2
	}
	if options.fill.a > 0 {
		style.fill = options.fill
		style.hover_fill = {}
		style.focus_fill = {}
	}
	return style
}

// dui.segmented's look in panels: a full-width track with the picked segment filled.
dk_segments :: proc() -> dui.Segmented {
	style := new_clone(dui_host.ui.styles.tabs, tick_alloc())
	style.list = {
		fill         = theme.SURFACE,
		border       = theme.LINE,
		border_width = 1,
		radius       = 7,
		padding      = dui.all(3),
	}
	style.list_gap = 0
	style.tab_padding = dui.pad(8, 4)
	style.tab_radius = 5
	style.text = dui_text_style({variant = .Label, tone = .Secondary})
	style.hover_text = style.text.color
	style.selected_text = look.resolve({variant = .Label, tone = .Ink}).color
	style.selected_fill = theme.SELECTED
	style.selected_border = {}
	style.selected_shadow = {}
	style.segment_border = {}
	return {width = dui.grow(), style = style}
}

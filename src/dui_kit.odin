package designobo

import "../vendor/dui"
import "core:hash"
import "core:strings"
import "look"
import "platform"
import "theme"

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
	return dui.text(&dui_host.ctx, content, options, loc)
}

dk_text :: proc(content: string, text_style := Dk_Text{}, loc := #caller_location) -> dui.Result {
	return dui.text(&dui_host.ctx, content, dk_text_options(text_style), loc)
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
	ctx := &dui_host.ctx
	style := new_clone(ctx.styles.button, tick_alloc())
	style.sizes[.Medium] = {height, pad}
	style.radius = theme.RADIUS_MD
	style.gap = 8
	style.text = {}
	style.variants = {
		.Default = {fill = theme.INK, hover = theme.WHITE},
		.Primary = {fill = theme.ACCENT, hover = theme.ACCENT_HOVER},
		.Secondary = {fill = theme.SURFACE, hover = theme.SURFACE_RAISED, border = theme.LINE, border_width = 1},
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
	if dui.button_box_begin(ctx, options, loc) {
		id = ctx.nodes[ctx.stack[len(ctx.stack) - 1]].id
		result := dui.interact(ctx, id)
		hit = result.clicked
		if press {
			hit = result.pressed && ctx.pointer.pressed[.Left]
		}
		if icon != .None {
			dk_icon(icon, foreground)
		}
		dk_label(text, {weight = .Semibold, color = foreground})
		if chevron {
			dk_icon(.Chevron_Down, foreground)
		}
	}
	ctx.last_id = id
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
	ctx := &dui_host.ctx
	name := tip
	if shortcut_at := strings.index(tip, "  "); shortcut_at >= 0 {
		name = tip[:shortcut_at]
	}

	style := new_clone(ctx.styles.button, tick_alloc())
	style.sizes[.Icon] = {size, 0}
	style.radius = radius
	style.text = {}
	style.variants[.Ghost] = {
		text          = theme.MUTED,
		hover         = theme.SURFACE_RAISED,
		hover_text    = theme.INK,
		selected      = raised ? theme.SELECTED : theme.SURFACE_RAISED,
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
	result := dui.icon_button(ctx, .None, name, options, loc)
	if tip != "" {
		dk_tooltip(tip, result.id, tip_above)
	}
	ctx.last_id = result.id
	if press {
		return result.pressed && ctx.pointer.pressed[.Left]
	}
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
	style := new_clone(dui_host.ctx.styles.field, tick_alloc())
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
		&dui_host.ctx,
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
	if dui.row(&dui_host.ctx, key_box, loc) {
		dk_label(text, {variant = .Label, tone = .Secondary})
	}
}

dk_tooltip :: proc(tip: string, target: dui.Id, above := false, loc := #caller_location) {
	ctx := &dui_host.ctx
	if target != 0 {
		ctx.last_id = target
	}
	dui.tooltip(ctx, tip, {below = !above}, loc)
}

dk_host :: proc(
	box: dui.Box,
	draw: proc(rect: Rect, data: rawptr),
	data: rawptr = nil,
	loc := #caller_location,
) -> dui.Result {
	host := new(Dui_Host_Draw, tick_alloc())
	host^ = {draw, data}
	return dui.custom_raw(&dui_host.ctx, box, dk_host_draw, host, loc)
}

@(private = "file")
dk_host_draw :: proc(ctx: ^dui.Context, rect: dui.Rect, data: rawptr) {
	dui.draw_host(ctx, rect, data)
}

dk_background :: proc(node: ^dui.Node, draw: proc(rect: Rect, data: rawptr), data: rawptr = nil) {
	host := new(Dui_Host_Draw, tick_alloc())
	host^ = {draw, data}
	node.draw = dk_background_draw
	node.draw_data = host
}

@(private = "file")
dk_background_draw :: proc(ctx: ^dui.Context, node: ^dui.Node) {
	dui.draw_host(ctx, {node.x, node.y, node.w, node.h}, node.draw_data)
}

dk_drag_window :: proc(rect: Rect) {
	for &drag_rect in platform.state.drag {
		if drag_rect.w == 0 {
			drag_rect = rect
			return
		}
	}
}

dk_scroll_at :: proc() -> (id: dui.Id, y: f32, view: Rect) {
	ctx := &dui_host.ctx
	id = dui.current_node(ctx).id
	return id, dk_scroll_y(id), dk_scroll_view(id)
}

dk_scroll_y :: proc(id: dui.Id) -> f32 {
	if state := dui.scroll_state(&dui_host.ctx, id); state != nil {
		return state.offset.y
	}
	return 0
}

dk_scroll_view :: proc(id: dui.Id) -> Rect {
	if previous, ok := dui_host.ctx.previous[id]; ok {
		return dui_rect(previous.rect)
	}
	return {}
}

Dk_Field :: struct {
	editing: map[dui.Id]Dk_Edit,
	scope:   u64,
}

Dk_Edit :: struct {
	text: strings.Builder,
	seen: u64,
}

dk_field_state: Dk_Field

dk_field :: proc(value: string, options: Field, loc := #caller_location) -> (string, bool) {
	ctx := &dui_host.ctx
	state := &dk_field_state
	id := dui.make_id(ctx, loc, hash.fnv64a(transmute([]u8)options.name) ~ state.scope)

	for edit_id, &edit in state.editing {
		if edit.seen + 1 < clock.ticks {
			strings.builder_destroy(&edit.text)
			delete_key(&state.editing, edit_id)
		}
	}
	if ctx.focus == id && id not_in state.editing {
		edit := Dk_Edit {
			text = strings.builder_make(),
		}
		strings.write_string(&edit.text, value)
		state.editing[id] = edit
	}

	buffer: ^strings.Builder
	edit, editing := &state.editing[id]
	if editing {
		edit.seen = clock.ticks
		buffer = &edit.text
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
	if field_look == nil {
		field_look = dk_field_look(options)
	}
	field := dui.Field {
		id               = id,
		width            = width,
		label            = label,
		placeholder      = options.placeholder,
		autofocus        = options.autofocus,
		style            = field_look,
		align            = options.align_right ? .End : .Start,
		select_on_focus  = !options.multiline,
		revert_on_escape = !options.multiline,
		blur_on_enter    = !options.multiline,
		rows             = options.rows,
		max_rows         = options.max_rows,
	}

	result: dui.Result
	if options.multiline {
		result = dui.text_area(ctx, buffer, field)
	} else if options.prefix == "" && options.prefix_icon == .None {
		result = dui.field(ctx, buffer, field)
	} else {
		result = dui.field_begin(ctx, buffer, field)
		if options.prefix != "" {
			if dui.column(ctx, {width = dui.fit(12), justify = .Center, align = .Center}) {
				dk_label(options.prefix, {variant = .Label, weight = .Medium, tone = .Muted})
			}
		}
		if options.prefix_icon != .None {
			dk_icon(options.prefix_icon, theme.MUTED, 14)
		}
		dui.field_text(ctx)
		dui.field_end(ctx)
	}

	text := strings.to_string(buffer^)
	done := result.committed || (options.multiline && result.changed)
	if done {
		text = strings.clone(text, tick_alloc())
	}
	if editing && !result.focused {
		strings.builder_destroy(&edit.text)
		delete_key(&state.editing, id)
	}
	return text, done
}

@(private = "file")
dk_field_look :: proc(options: Field) -> ^dui.Field_Style {
	style := new_clone(dui_host.ctx.styles.field, tick_alloc())
	pad := options.pad.? or_else 8
	style.height = options.height.kind == .Fixed ? options.height.value : 32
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
	style.text = dui_text_style({variant = options.variant, weight = options.weight, size = options.size})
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

dk_segmented :: proc(labels: []string, selected: int, loc := #caller_location) -> int {
	ctx := &dui_host.ctx
	picked := selected
	track := dui.Box {
		dir          = .Row,
		width        = dui.grow(),
		height       = dui.fixed(32),
		padding      = dui.all(3),
		radius       = 7,
		fill         = theme.SURFACE,
		border       = theme.LINE,
		border_width = 1,
	}
	if dui.row(ctx, track, loc) {
		for text, i in labels {
			id := dui.make_id(ctx, #location(), u64(i))
			result := dui.interact(ctx, id)
			if result.pressed && ctx.pointer.pressed[.Left] {
				picked = i
			}
			segment := dui.Box {
				width     = dui.grow(),
				height    = dui.grow(),
				radius    = 5,
				align     = .Center,
				justify   = .Center,
				fill      = i == selected ? theme.SELECTED : {},
				clickable = true,
				cursor    = .Pointer,
				role      = .Tab,
				label     = text,
			}
			dui.enter_node(ctx, id, segment)
			dk_label(text, {variant = .Label, tone = i == selected ? .Ink : .Secondary})
			dui.leave(ctx)
		}
	}
	return picked
}

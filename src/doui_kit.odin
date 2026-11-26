package designobo

import "../vendor/doui"
import "core:hash"
import "core:strings"
import "look"
import "platform"
import "theme"

// Designobo's look on doui widgets: text in its type scale, its buttons and its surfaces.

Dk_Text :: struct {
	family:  string,
	variant: look.Variant,
	weight:  look.Weight,
	tone:    look.Tone,
	color:   Color,
	size:    f32,
	align:   doui.Align,
	nowrap:  bool,
	width:   doui.Size,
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
	width:       doui.Size,
	height:      doui.Size,
	look:        ^doui.Field_Style,
	multiline:   bool,
	rows:        int,
	max_rows:    int,
}

dk_text_options :: proc(text_style: Dk_Text) -> doui.Text_Options {
	style := look.resolve(
		{
			variant = text_style.variant,
			weight = text_style.weight,
			tone = text_style.tone,
			color = text_style.color,
			size = text_style.size,
		},
	)
	options := doui.Text_Options {
		font        = doui_family_font(text_style.family, style.weight),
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

dk_label :: proc(content: string, text_style := Dk_Text{}, loc := #caller_location) -> doui.Result {
	options := dk_text_options(text_style)
	options.nowrap = true
	options.ellipsis = true
	options.role_name = DK_LABEL
	return doui.text(&doui_host.ctx, content, options, loc)
}

dk_text :: proc(content: string, text_style := Dk_Text{}, loc := #caller_location) -> doui.Result {
	return doui.text(&doui_host.ctx, content, dk_text_options(text_style), loc)
}

dk_button :: proc(
	text: string,
	kind := Button_Kind.Secondary,
	icon: look.Icon = .None,
	pad: f32 = 14,
	height: f32 = 36,
	width := doui.Size{},
	key := 0,
	chevron := false,
	press := false,
	loc := #caller_location,
) -> bool {
	ctx := &doui_host.ctx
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
	variant := doui.Variant.Secondary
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

	options := doui.Button {
		variant = variant,
		width   = width,
		key     = u64(key),
		label   = text,
		style   = style,
	}
	id: doui.Id
	hit := false
	if doui.button_box_begin(ctx, options, loc) {
		id = ctx.nodes[ctx.stack[len(ctx.stack) - 1]].id
		result := doui.interact(ctx, id)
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
	ctx := &doui_host.ctx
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
	options := doui.Button {
		variant   = .Ghost,
		icon_svg  = look.ICON_SVG[icon],
		focusable = false,
		selected  = on,
		key       = u64(key),
		style     = style,
	}
	result := doui.icon_button(ctx, .None, name, options, loc)
	if tip != "" {
		dk_tooltip(tip, result.id, tip_above)
	}
	ctx.last_id = result.id
	if press {
		return result.pressed && ctx.pointer.pressed[.Left]
	}
	return result.clicked
}

dk_surface :: proc(surface: look.Surface) -> doui.Box {
	style := doui_surface(surface)
	return {
		fill = style.fill,
		border = style.border,
		border_width = style.border_width,
		radius = style.radius,
		shadow = style.shadow,
	}
}

dk_field_style :: proc(height, pad: f32, fill := theme.CANVAS, bare := false) -> ^doui.Field_Style {
	style := new_clone(doui_host.ctx.styles.field, tick_alloc())
	style.height = height
	style.padding = doui.pad(pad, 0)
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
	_ = doui.svg(
		&doui_host.ctx,
		look.ICON_SVG[icon],
		{width = doui.fixed(size), height = doui.fixed(size), color = color},
		loc,
	)
}

dk_kbd :: proc(text: string, loc := #caller_location) {
	key_box := doui.Box {
		height  = doui.fixed(20),
		padding = doui.pad(6, 0),
		radius  = theme.RADIUS_SM,
		fill    = theme.FILL_STRONG,
		align   = .Center,
		justify = .Center,
	}
	if doui.row(&doui_host.ctx, key_box, loc) {
		dk_label(text, {variant = .Label, tone = .Secondary})
	}
}

dk_tooltip :: proc(tip: string, target: doui.Id, above := false, loc := #caller_location) {
	ctx := &doui_host.ctx
	if target != 0 {
		ctx.last_id = target
	}
	doui.tooltip(ctx, tip, {below = !above}, loc)
}

dk_host :: proc(
	box: doui.Box,
	draw: proc(rect: Rect, data: rawptr),
	data: rawptr = nil,
	loc := #caller_location,
) -> doui.Result {
	host := new(Doui_Host_Draw, tick_alloc())
	host^ = {draw, data}
	return doui.custom_raw(&doui_host.ctx, box, dk_host_draw, host, loc)
}

@(private = "file")
dk_host_draw :: proc(ctx: ^doui.Context, rect: doui.Rect, data: rawptr) {
	doui.draw_host(ctx, rect, data)
}

dk_background :: proc(node: ^doui.Node, draw: proc(rect: Rect, data: rawptr), data: rawptr = nil) {
	host := new(Doui_Host_Draw, tick_alloc())
	host^ = {draw, data}
	node.draw = dk_background_draw
	node.draw_data = host
}

@(private = "file")
dk_background_draw :: proc(ctx: ^doui.Context, node: ^doui.Node) {
	doui.draw_host(ctx, {node.x, node.y, node.w, node.h}, node.draw_data)
}

dk_drag_window :: proc(rect: Rect) {
	for &drag_rect in platform.state.drag {
		if drag_rect.w == 0 {
			drag_rect = rect
			return
		}
	}
}

dk_scroll_at :: proc() -> (id: doui.Id, y: f32, view: Rect) {
	ctx := &doui_host.ctx
	id = doui.current_node(ctx).id
	return id, dk_scroll_y(id), dk_scroll_view(id)
}

dk_scroll_y :: proc(id: doui.Id) -> f32 {
	if state := doui.scroll_state(&doui_host.ctx, id); state != nil {
		return state.offset.y
	}
	return 0
}

dk_scroll_view :: proc(id: doui.Id) -> Rect {
	if previous, ok := doui_host.ctx.previous[id]; ok {
		return doui_rect(previous.rect)
	}
	return {}
}

Dk_Field :: struct {
	editing: map[doui.Id]Dk_Edit,
	scope:   u64,
}

Dk_Edit :: struct {
	text: strings.Builder,
	seen: u64,
}

dk_field_state: Dk_Field

dk_field :: proc(value: string, options: Field, loc := #caller_location) -> (string, bool) {
	ctx := &doui_host.ctx
	state := &dk_field_state
	id := doui.make_id(ctx, loc, hash.fnv64a(transmute([]u8)options.name) ~ state.scope)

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
		width = doui.grow()
	}
	field_look := options.look
	if field_look == nil {
		field_look = dk_field_look(options)
	}
	field := doui.Field {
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

	result: doui.Result
	if options.multiline {
		result = doui.text_area(ctx, buffer, field)
	} else if options.prefix == "" && options.prefix_icon == .None {
		result = doui.field(ctx, buffer, field)
	} else {
		result = doui.field_begin(ctx, buffer, field)
		if options.prefix != "" {
			if doui.column(ctx, {width = doui.fit(12), justify = .Center, align = .Center}) {
				dk_label(options.prefix, {variant = .Label, weight = .Medium, tone = .Muted})
			}
		}
		if options.prefix_icon != .None {
			dk_icon(options.prefix_icon, theme.MUTED, 14)
		}
		doui.field_text(ctx)
		doui.field_end(ctx)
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
dk_field_look :: proc(options: Field) -> ^doui.Field_Style {
	style := new_clone(doui_host.ctx.styles.field, tick_alloc())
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
	style.text = doui_text_style({variant = options.variant, weight = options.weight, size = options.size})
	style.text.font = doui_family_font(options.family, options.weight)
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
		style.ring = doui.with_alpha(theme.ACCENT, 80)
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
	ctx := &doui_host.ctx
	picked := selected
	track := doui.Box {
		dir          = .Row,
		width        = doui.grow(),
		height       = doui.fixed(32),
		padding      = doui.all(3),
		radius       = 7,
		fill         = theme.SURFACE,
		border       = theme.LINE,
		border_width = 1,
	}
	if doui.row(ctx, track, loc) {
		for text, i in labels {
			id := doui.make_id(ctx, #location(), u64(i))
			result := doui.interact(ctx, id)
			if result.pressed && ctx.pointer.pressed[.Left] {
				picked = i
			}
			segment := doui.Box {
				width     = doui.grow(),
				height    = doui.grow(),
				radius    = 5,
				align     = .Center,
				justify   = .Center,
				fill      = i == selected ? theme.SELECTED : {},
				clickable = true,
				cursor    = .Pointer,
				role      = .Tab,
				label     = text,
			}
			doui.enter_node(ctx, id, segment)
			dk_label(text, {variant = .Label, tone = i == selected ? .Ink : .Secondary})
			doui.leave(ctx)
		}
	}
	return picked
}

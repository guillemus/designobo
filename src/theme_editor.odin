package designobo

import "../vendor/doui"
import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "db"
import "design"
import "look"
import "platform"
import "theme"

EDITOR_MAX_W :: f32(1240)
EDITOR_HEADER_H :: f32(56)
EDITOR_PAD_X :: f32(56)
EDITOR_GAP :: f32(12)
EDITOR_CARD_RADIUS :: f32(14)
EDITOR_POP_W :: f32(300)
EDITOR_POP_DEFAULT_H :: f32(240)
EDITOR_POP_MARGIN :: f32(16)
EDITOR_POP_OVERLAP :: f32(24)
EDITOR_SCREEN_MARGIN_X :: f32(64)
EDITOR_SCREEN_MARGIN_Y :: f32(96)
EDITOR_MIN_BODY_H :: f32(320)
EDITOR_FONT_SIZE :: 16
CHART_BAR_MAX_H :: f32(112)
FNV_OFFSET_BASIS :: u32(2166136261)
FNV_PRIME :: u32(16777619)

Editor_Pop :: enum u8 {
	None,
	Corners,
	Shadows,
}

Editor_Slider :: enum u8 {
	None,
	Radius,
	Softness,
	Strength,
}

Theme_Editor :: struct {
	open:       bool,
	creating:   bool,
	theme_id:   i64,
	name:       string,
	draft:      design.Theme,
	guidelines: [dynamic]string,
	dark:       bool,
	pop:        Editor_Pop,
	pop_anchor: Rect,
	pop_tick:   u64,
	dragging:   Editor_Slider,
	mem:        Swap,
}

theme_editor: Theme_Editor

COLOUR_CARDS := [?]string {
	"background",
	"card",
	"primary",
	"secondary",
	"muted",
	"accent",
	"destructive",
	"popover",
	"border",
	"input",
	"ring",
}

SIDEBAR_CARDS := [?]string{"sidebar", "sidebar-primary", "sidebar-accent", "sidebar-border", "sidebar-ring"}

FONT_ROWS := [?][3]string {
	{"font-sans", "Main font", "Ship the prototype before lunch"},
	{"font-serif", "Headline font", "A quieter way to plan your week"},
	{"font-mono", "Numbers and code font", "INV-2048 · $1,284.00 · 12:04"},
}

CORNER_ROWS := [?][2]string {
	{"radius-sm", "Small"},
	{"radius-md", "Medium"},
	{"radius-lg", "Large"},
	{"radius-xl", "Extra large"},
}

SHADOW_NAMES := [?]string{"Tiny", "Extra small", "Small", "Default", "Medium", "Large", "Extra large", "Huge"}

Shadow_Layer :: struct {
	y, blur, spread, alpha: f64,
}

SHADOW_LADDER := [8][]Shadow_Layer {
	{{1, 1, 0, 0.05}},
	{{1, 2, 0, 0.05}},
	{{1, 3, 0, 0.1}, {1, 2, -1, 0.1}},
	{{1, 3, 0, 0.1}, {1, 2, -1, 0.1}},
	{{4, 6, -1, 0.1}, {2, 4, -2, 0.1}},
	{{10, 15, -3, 0.1}, {4, 6, -4, 0.1}},
	{{20, 25, -5, 0.1}, {8, 10, -6, 0.1}},
	{{25, 50, -12, 0.25}},
}

CHART_BARS := [6][5]f32 {
	{0.52, 0.38, 0.27, 0.18, 0.3},
	{0.62, 0.45, 0.33, 0.22, 0.3},
	{0.72, 0.5, 0.36, 0.25, 0.28},
	{0.8, 0.58, 0.42, 0.28, 0.28},
	{0.88, 0.62, 0.5, 0.3, 0.32},
	{0.98, 0.72, 0.56, 0.36, 0.36},
}

theme_editor_open :: proc(theme_id: i64) {
	row, found := db.get_theme(theme_id)
	if !found do return

	allocator := swap(&theme_editor.mem)
	theme_editor.draft = design.Theme {
		name = strings.clone(row.name, allocator),
		vars = make(map[string]design.Theme_Var, allocator = allocator),
	}
	for value in db.theme_vars(theme_id, allocator) {
		theme_editor.draft.vars[value.name] = {value.light, value.dark}
	}
	theme_editor_load_guidelines(row.guidelines, allocator)

	theme_editor.name = theme_editor.draft.name
	theme_editor.theme_id = theme_id
	theme_editor.creating = false
	theme_editor.dark = theme_panel.dark
	theme_editor.pop = .None
	theme_editor.open = true
}

theme_editor_new :: proc(from: ^design.Theme, name: string, guidelines: string) {
	allocator := swap(&theme_editor.mem)
	theme_editor.draft = design.Theme {
		name = strings.clone(name, allocator),
		vars = make(map[string]design.Theme_Var, allocator = allocator),
	}
	for var_name, value in from.vars {
		var_name_copy := strings.clone(var_name, allocator)
		light := strings.clone(value.light, allocator)
		dark := strings.clone(value.dark, allocator)
		theme_editor.draft.vars[var_name_copy] = {light, dark}
	}
	theme_editor_load_guidelines(guidelines, allocator)

	theme_editor.name = theme_editor.draft.name
	theme_editor.theme_id = 0
	theme_editor.creating = true
	theme_editor.dark = theme_panel.dark
	theme_editor.pop = .None
	theme_editor.open = true
}

theme_editor_load_guidelines :: proc(text: string, allocator := context.allocator) {
	theme_editor.guidelines = make([dynamic]string, allocator)
	for line in strings.split_lines(text, tick_alloc()) {
		trimmed := strings.trim_space(line)
		if trimmed == "" do continue

		append(&theme_editor.guidelines, strings.clone(trimmed, allocator))
	}
}

theme_editor_set :: proc(name, value: string) {
	allocator := swap_alloc(&theme_editor.mem)
	current := theme_editor.draft.vars[name]

	has_dark_value := current.dark != "" || !is_mode_free(name)
	if theme_editor.dark && has_dark_value {
		current.dark = strings.clone(value, allocator)
	} else {
		current.light = strings.clone(value, allocator)
	}

	_, known := theme_editor.draft.vars[name]
	if !known {
		name_copy := strings.clone(name, allocator)
		theme_editor.draft.vars[name_copy] = current
		return
	}
	theme_editor.draft.vars[name] = current
}

is_mode_free :: proc(name: string) -> bool {
	return !is_color_token(name) && name != "shadow-color"
}

theme_editor_color :: proc(name: string) -> Color {
	color, _ := design.theme_color(&theme_editor.draft, name, theme_editor.dark)
	return {color.r, color.g, color.b, color.a}
}

editor_value :: proc(name: string) -> string {
	value, _ := design.theme_value(&theme_editor.draft, name, theme_editor.dark)
	return value
}

editor_px :: proc(name: string, fallback: f64 = 0) -> f64 {
	value, found := design.theme_value(&theme_editor.draft, name, theme_editor.dark)
	if !found {
		return fallback
	}

	resolved, _, resolved_ok := design.substitute_vars(value, &theme_editor.draft, theme_editor.dark)
	if !resolved_ok {
		return fallback
	}
	resolved = strings.trim_space(resolved)

	px: f64
	px_ok: bool
	if strings.has_prefix(resolved, "calc(") {
		px, px_ok = calc_px(resolved)
	} else {
		px, px_ok = design.lengths_px({font_size = EDITOR_FONT_SIZE}, resolved)
	}
	if !px_ok {
		return fallback
	}
	return px
}

calc_px :: proc(expression: string) -> (f64, bool) {
	without_calc := strings.trim_prefix(expression, "calc(")
	without_paren := strings.trim_suffix(without_calc, ")")
	inner := strings.trim_space(without_paren)

	operator_idx := -1
	operator: u8
	for char_idx in 1 ..< len(inner) {
		char := inner[char_idx]
		is_operator := char == '+' || char == '-'
		if is_operator && inner[char_idx - 1] == ' ' {
			operator_idx = char_idx
			operator = char
		}
	}
	if operator_idx < 0 {
		return design.lengths_px({font_size = EDITOR_FONT_SIZE}, inner)
	}

	left_text := strings.trim_space(inner[:operator_idx])
	right_text := strings.trim_space(inner[operator_idx + 1:])
	left, left_ok := design.lengths_px({font_size = EDITOR_FONT_SIZE}, left_text)
	right, right_ok := design.lengths_px({font_size = EDITOR_FONT_SIZE}, right_text)
	if !left_ok || !right_ok {
		return 0, false
	}

	if operator == '+' {
		return left + right, true
	}
	return left - right, true
}

editor_percent :: proc(name: string, fallback: f64) -> f64 {
	value := strings.trim_space(editor_value(name))
	without_percent := strings.trim_suffix(value, "%")
	number_text := strings.trim_space(without_percent)

	number, ok := strconv.parse_f64(number_text)
	if !ok {
		return fallback
	}
	return number
}

editor_family :: proc(name: string) -> string {
	return font_family_of(editor_value(name))
}

title_case :: proc(name: string) -> string {
	spaced, _ := strings.replace_all(name, "-", " ", tick_alloc())
	if spaced == "" {
		return spaced
	}

	first_letter := strings.to_upper(spaced[:1], tick_alloc())
	return strings.concatenate({first_letter, spaced[1:]}, tick_alloc())
}

theme_editor_save :: proc() {
	name := strings.trim_space(theme_editor.name)
	if name == "" {
		toast("A theme needs a name")
		return
	}

	other, taken := db.theme_named(name)
	if taken && other.id != theme_editor.theme_id {
		toast(tprintf("There's already a theme called %s", other.name))
		return
	}

	vars := theme_db_vars(theme_editor.draft.vars, tick_alloc())
	guidelines := strings.join(theme_editor.guidelines[:], "\n", tick_alloc())

	db.begin()
	if theme_editor.creating {
		new_theme_id := db.create_theme(name, vars, guidelines)
		db.set_project_theme(app.project.id, new_theme_id)
	} else {
		old_vars := db.theme_vars(theme_editor.theme_id, tick_alloc())
		for value in vars {
			changed := true
			for old_value in old_vars {
				if old_value == value {
					changed = false
				}
			}
			if changed {
				db.set_theme_var(theme_editor.theme_id, value)
			}
		}

		if row, found := db.get_theme(theme_editor.theme_id, tick_alloc()); found {
			if row.name != name {
				db.rename_theme(theme_editor.theme_id, name)
			}
			if row.guidelines != guidelines {
				db.set_theme_guidelines(theme_editor.theme_id, guidelines)
			}
		}
	}
	db.project_touch(app.project.id)
	db.commit()

	theme_editor.open = false
	theme_reload()
}

theme_editor_ui :: proc() {
	if !theme_editor.open do return

	ctx := &doui_host.ctx
	if !platform.state.down {
		theme_editor.dragging = .None
	}

	width := min(EDITOR_MAX_W, platform.state.w - EDITOR_SCREEN_MARGIN_X)
	body_h := max(platform.state.h - EDITOR_SCREEN_MARGIN_Y - EDITOR_HEADER_H, EDITOR_MIN_BODY_H)

	style := new_clone(ctx.styles.dialog, tick_alloc())
	style.panel.padding = {}
	style.gap = 0

	open := true
	if doui.dialog(ctx, &open, {width = width, no_close = true, alert = true, clip = true, style = style}) {
		theme_editor_body(width, body_h, style.panel.radius)
		editor_popover()
		color_picker()
	}

	if !open {
		switch {
		case picker.target == .Theme_Var:
			color_picker_close()
		case theme_editor.pop != .None:
			theme_editor.pop = .None
		case:
			theme_editor.open = false
		}
	}
}

theme_editor_body :: proc(width, body_h, radius: f32) {
	ctx := &doui_host.ctx
	editor_header()

	body := doui.Box {
		width  = doui.grow(),
		height = doui.fixed(body_h),
	}
	if doui.scroll(ctx, body, keys = .None, smooth = doui_host.smooth) {
		background_paint := new_clone(Top_Paint{theme_editor_color("background"), radius}, tick_alloc())
		dk_background(doui.current_node(ctx), bottom_paint, background_paint)

		content := doui.Box {
			width = doui.grow(),
			padding = {left = EDITOR_PAD_X, right = EDITOR_PAD_X, top = 40, bottom = 56},
			gap = 44,
		}
		if doui.column(ctx, content) {
			content_w := width - 2 * EDITOR_PAD_X
			colours_section(content_w)
			charts_section(content_w)
			sidebar_section(content_w)
			fonts_section()
			context_section(content_w)
			corners_section()
			shadows_section(content_w)
			spacing_section(content_w)
			guidelines_section()
		}
	}
}

editor_header :: proc() {
	ctx := &doui_host.ctx
	header := doui.Box {
		dir = .Row,
		width = doui.grow(),
		height = doui.fixed(EDITOR_HEADER_H),
		padding = doui.pad(16, 0),
		gap = 10,
		align = .Center,
		fill = theme.SURFACE,
		border = theme.LINE,
		border_sides = {bottom = hairline()},
	}
	if doui.row(ctx, header) {
		typed, done := dk_field(
			theme_editor.name,
			{
				name = "theme-name",
				style = .Filled,
				variant = .Compact,
				weight = .Semibold,
				label = "Theme name",
				autofocus = theme_editor.creating,
				width = doui.fixed(240),
				height = doui.fixed(32),
			},
		)
		if done && typed != theme_editor.name {
			theme_editor.name = strings.clone(typed, swap_alloc(&theme_editor.mem))
		}

		_ = doui.leaf(ctx, {width = doui.grow()})

		if doui.row(ctx, {width = doui.fixed(140)}) {
			selected_mode := 0
			if theme_editor.dark {
				selected_mode = 1
			}

			picked_mode := dk_segmented({"Light", "Dark"}, selected_mode)
			picked_dark := picked_mode == 1
			if picked_dark != theme_editor.dark {
				theme_editor.dark = picked_dark
				color_picker_close()
			}
		}

		if dk_button("Cancel", height = 32) {
			theme_editor.open = false
		}

		save_label := "Save"
		if theme_editor.creating {
			save_label = "Create theme"
		}
		if dk_button(save_label, .Inverse, height = 32) {
			theme_editor_save()
		}
	}
}

editor_ink :: proc() -> Color {
	return theme_editor_color("foreground")
}

editor_muted :: proc() -> Color {
	return theme_editor_color("muted-foreground")
}

editor_mono :: proc() -> string {
	if family := editor_family("font-mono"); family != "" {
		return family
	}
	return MONO_FONT
}

editor_sans :: proc() -> string {
	return editor_family("font-sans")
}

@(deferred_out = theme_end)
editor_section :: proc(title: string, loc := #caller_location) -> bool {
	doui.enter(&doui_host.ctx, {width = doui.grow(), gap = 14}, loc)
	dk_label(strings.to_upper(title, tick_alloc()), {family = editor_mono(), size = 12, color = editor_muted()})
	return true
}

has_var :: proc(name: string) -> bool {
	_, found := design.theme_value(&theme_editor.draft, name, false)
	return found
}

pair_of :: proc(name: string) -> (string, bool) {
	pair := tprintf("%s-foreground", name)
	return pair, has_var(pair)
}

colours_section :: proc(content_w: f32) {
	names := make([dynamic]string, tick_alloc())
	for name in COLOUR_CARDS {
		if has_var(name) {
			append(&names, name)
		}
	}
	if len(names) == 0 do return

	if editor_section("Colours") {
		card_grid(names[:], 4, content_w, 72, true)
	}
}

card_grid :: proc(names: []string, per_row: int, content_w: f32, top_h: f32, show_aa: bool) {
	ctx := &doui_host.ctx
	card_w := (content_w - EDITOR_GAP * f32(per_row - 1)) / f32(per_row)

	if doui.column(ctx, {width = doui.grow(), gap = EDITOR_GAP}) {
		for row_start := 0; row_start < len(names); row_start += per_row {
			row_end := min(row_start + per_row, len(names))
			if doui.row(ctx, {width = doui.grow(), gap = EDITOR_GAP, key = u64(row_start + 1)}) {
				for name in names[row_start:row_end] {
					colour_card(name, card_w, top_h, show_aa)
				}
			}
		}
	}
}

Top_Paint :: struct {
	fill:   Color,
	radius: f32,
}

top_paint :: proc(box: Rect, raw: rawptr) {
	data := (^Top_Paint)(raw)
	look.paint_rect(box, data.fill, data.radius)
	look.paint_rect({box.x, box.y + box.h / 2, box.w, box.h / 2}, data.fill, 0)
}

bottom_paint :: proc(box: Rect, raw: rawptr) {
	data := (^Top_Paint)(raw)
	look.paint_rect(box, data.fill, data.radius)
	look.paint_rect({box.x, box.y, box.w, box.h / 2}, data.fill, 0)
}

color_over :: proc(top, bottom: Color) -> Color {
	top_alpha := f32(top.a) / 255

	blended: Color
	for i in 0 ..< 3 {
		blended[i] = u8(f32(top[i]) * top_alpha + f32(bottom[i]) * (1 - top_alpha) + 0.5)
	}
	blended.a = bottom.a
	return blended
}

colour_card :: proc(name: string, width, top_h: f32, show_aa: bool) {
	ctx := &doui_host.ctx
	fill := theme_editor_color(name)
	background := theme_editor_color("background")
	ink := editor_ink()
	border := theme_editor_color("border")
	card_fill := theme_editor_color("card")

	pair, has_pair := pair_of(name)
	on_fill := readable_on(fill, background, ink, background)
	if has_pair {
		on_fill = theme_editor_color(pair)
	}

	picking_this := picker.prop == name || picker.prop == pair
	picking := picker.target == .Theme_Var && picking_this
	card_key := u64(hash_name(name))

	card_border := border
	card_border_width: f32 = 1
	if picking {
		card_border = theme.ACCENT
		card_border_width = 2
	}

	card := doui.Box {
		width        = doui.fixed(width),
		radius       = EDITOR_CARD_RADIUS,
		fill         = card_fill,
		border       = card_border,
		border_width = card_border_width,
		clip         = true,
		key          = card_key,
	}
	card_id := doui.enter(ctx, card)

	anchor: Rect
	if previous, ok := ctx.previous[card_id]; ok {
		anchor = doui_rect(previous.rect)
	}

	top_id := doui.make_id(ctx, #location(), card_key)
	top_interaction := doui.interact(ctx, top_id)
	top_box := doui.Box {
		dir = .Row,
		width = doui.grow(),
		height = doui.fixed(top_h),
		padding = {left = 16, right = 16, bottom = 10},
		align = .End,
		clickable = true,
		cursor = .Pointer,
		role = .Button,
		label = tprintf("Change %s", name),
	}
	doui.enter_node(ctx, top_id, top_box)

	top_fill := color_over(fill, card_fill)
	top_background := new_clone(Top_Paint{top_fill, EDITOR_CARD_RADIUS - 1}, tick_alloc())
	dk_background(doui.current_node(ctx), top_paint, top_background)

	aa_pressed := false
	if show_aa {
		aa_cursor: doui.Cursor = .Default
		if has_pair {
			aa_cursor = .Pointer
		}

		aa_id := doui.make_id(ctx, #location(), card_key)
		aa_interaction := doui.interact(ctx, aa_id)
		aa_box := doui.Box {
			padding = {left = 2, right = 2},
			clickable = has_pair,
			cursor = aa_cursor,
			role = .Button,
			label = tprintf("Change %s", pair),
		}
		doui.enter_node(ctx, aa_id, aa_box)
		dk_label("Aa", {family = editor_sans(), size = 15, weight = .Semibold, color = on_fill})
		doui.leave(ctx)

		aa_pressed = has_pair && dk_press(aa_interaction)
	}
	doui.leave(ctx)

	if aa_pressed {
		color_picker_toggle(.Theme_Var, "", pair, title_case(pair), on_fill, anchor)
	} else if dk_press(top_interaction) {
		color_picker_toggle(.Theme_Var, "", name, title_case(name), fill, anchor)
	}

	footer := doui.Box {
		dir = .Row,
		width = doui.grow(),
		padding = doui.pad(16, 12),
		gap = 8,
		align = .Center,
		border = border,
		border_sides = {top = 1},
	}
	if doui.row(ctx, footer) {
		dk_label(
			title_case(name),
			{
				family = editor_sans(),
				size = 14,
				weight = .Medium,
				color = theme_editor_color("card-foreground"),
				width = doui.grow(),
			},
		)
		dk_label(color_text(fill), {family = editor_mono(), size = 12, color = editor_muted()})
	}
	doui.leave(ctx)
}

hash_name :: proc(name: string) -> u32 {
	hash := FNV_OFFSET_BASIS
	for i in 0 ..< len(name) {
		hash = (hash ~ u32(name[i])) * FNV_PRIME
	}
	return hash
}

charts_section :: proc(content_w: f32) {
	names := make([dynamic]string, tick_alloc())
	for chart_number in 1 ..= 5 {
		name := tprintf("chart-%d", chart_number)
		if has_var(name) {
			append(&names, name)
		}
	}
	if len(names) == 0 do return

	if editor_section("Charts") {
		card_grid(names[:], len(names), content_w, 40, false)
		chart_card(names[:])
	}
}

chart_card :: proc(names: []string) {
	ctx := &doui_host.ctx
	card := doui.Box {
		dir = .Row,
		width = doui.grow(),
		height = doui.fixed(132),
		padding = {left = 24, right = 24, top = 20},
		align = .End,
		justify = .Between,
		radius = EDITOR_CARD_RADIUS,
		fill = theme_editor_color("card"),
		border = theme_editor_color("border"),
		border_width = 1,
		clip = true,
	}
	if doui.row(ctx, card) {
		for bar_group, group_idx in CHART_BARS {
			if doui.row(ctx, {gap = 4, align = .End, key = u64(group_idx + 1)}) {
				for share, bar_idx in bar_group {
					if bar_idx >= len(names) do continue

					bar := doui.Box {
						width  = doui.fixed(16),
						height = doui.fixed(share * CHART_BAR_MAX_H),
						radius = 3,
						fill   = theme_editor_color(names[bar_idx]),
						key    = u64(bar_idx),
					}
					_ = doui.leaf(ctx, bar)
				}
			}
		}
	}
}

sidebar_section :: proc(content_w: f32) {
	names := make([dynamic]string, tick_alloc())
	for name in SIDEBAR_CARDS {
		if has_var(name) {
			append(&names, name)
		}
	}
	if len(names) == 0 do return

	preview_w := f32(196)
	cards_w := content_w - preview_w - EDITOR_GAP
	if editor_section("Sidebar") {
		if doui.row(&doui_host.ctx, {width = doui.grow(), gap = EDITOR_GAP, align = .Start}) {
			sidebar_preview(preview_w)
			card_grid(names[:], 3, cards_w, 60, true)
		}
	}
}

sidebar_preview :: proc(width: f32) {
	ctx := &doui_host.ctx
	ink := theme_editor_color("sidebar-foreground")
	panel := doui.Box {
		width        = doui.fixed(width),
		padding      = doui.all(12),
		gap          = 4,
		radius       = EDITOR_CARD_RADIUS,
		fill         = theme_editor_color("sidebar"),
		border       = theme_editor_color("sidebar-border"),
		border_width = 1,
	}
	if doui.column(ctx, panel) {
		if doui.row(
			ctx,
			{width = doui.grow(), gap = 8, align = .Center, padding = {left = 4, right = 4, bottom = 10}},
		) {
			logo := doui.Box {
				width   = doui.fixed(20),
				height  = doui.fixed(20),
				radius  = 5,
				align   = .Center,
				justify = .Center,
				fill    = theme_editor_color("sidebar-primary"),
			}
			if doui.column(ctx, logo) {
				dk_label(
					"A",
					{
						family = editor_sans(),
						size = 11,
						weight = .Bold,
						color = theme_editor_color("sidebar-primary-foreground"),
					},
				)
			}
			dk_label("Acme", {family = editor_sans(), size = 14, weight = .Semibold, color = ink})
		}

		_ = doui.leaf(ctx, {width = doui.grow(), height = doui.fixed(1), fill = theme_editor_color("sidebar-border")})

		items := [4]string{"Overview", "Invoices", "Customers", "Settings"}
		for item, item_idx in items {
			item_fill: Color
			item_line: Color
			item_ink := ink
			switch item_idx {
			case 0:
				item_fill = theme_editor_color("sidebar-accent")
				item_ink = theme_editor_color("sidebar-accent-foreground")
			case 1:
				item_line = theme_editor_color("sidebar-ring")
			}

			item_line_width: f32 = 0
			if item_line.a > 0 {
				item_line_width = 1.5
			}

			entry := doui.Box {
				width        = doui.grow(),
				height       = doui.fixed(28),
				padding      = doui.pad(10, 0),
				justify      = .Center,
				radius       = 6,
				fill         = item_fill,
				border       = item_line,
				border_width = item_line_width,
				key          = u64(item_idx + 1),
			}
			if doui.column(ctx, entry) {
				dk_label(item, {family = editor_sans(), size = 13, color = item_ink})
			}
		}
	}
}

fonts_section :: proc() {
	ctx := &doui_host.ctx
	present := false
	for row in FONT_ROWS {
		if has_var(row[0]) {
			present = true
		}
	}
	if !present do return

	border := theme_editor_color("border")
	if editor_section("Fonts") {
		if doui.column(ctx, {width = doui.grow()}) {
			for row, row_idx in FONT_ROWS {
				var_name := row[0]
				label := row[1]
				sample := row[2]
				if !has_var(var_name) do continue

				line := doui.Box {
					dir = .Row,
					width = doui.grow(),
					padding = doui.pad(0, 14),
					gap = 16,
					align = .Center,
					border = border,
					border_sides = {top = 1},
					key = u64(row_idx + 1),
				}
				if doui.row(ctx, line) {
					if doui.column(ctx, {width = doui.fixed(180), gap = 2}) {
						dk_label(label, {family = editor_sans(), size = 13, weight = .Medium, color = editor_ink()})

						family := editor_family(var_name)
						typed, done := dk_field(
							family,
							{
								name = tprintf("theme-font-%s", var_name),
								style = .Bare,
								pad = 0,
								size = 12,
								family = editor_sans(),
								color = editor_muted(),
								label = label,
								height = doui.fixed(18),
							},
						)
						trimmed := strings.trim_space(typed)
						if done && trimmed != "" && trimmed != family {
							theme_editor_set(var_name, font_stack(trimmed, var_name))
						}
					}

					sample_size := f32(22)
					if var_name == "font-mono" {
						sample_size = 16
					}

					sample_weight := look.Weight.Regular
					if var_name == "font-sans" {
						sample_weight = .Semibold
					}

					dk_label(
						sample,
						{
							family = editor_family(var_name),
							size = sample_size,
							weight = sample_weight,
							color = editor_ink(),
							width = doui.grow(),
						},
					)
				}
			}
		}
	}
}

font_stack :: proc(family, name: string) -> string {
	fallback := "sans-serif"
	switch name {
	case "font-serif":
		fallback = "serif"
	case "font-mono":
		fallback = "monospace"
	}

	if strings.contains_any(family, ",'\"") {
		return family
	}
	if strings.contains(family, " ") {
		return tprintf("'%s', %s", family, fallback)
	}
	return tprintf("%s, %s", family, fallback)
}

context_section :: proc(content_w: f32) {
	ctx := &doui_host.ctx
	card_w := (content_w - 2 * 16) / 3
	if editor_section("In context") {
		if doui.row(ctx, {width = doui.grow(), gap = 16, align = .Start}) {
			if context_card(card_w, "Create your account", 1) {
				dk_text(
					"Start a 14-day trial. No card needed.",
					{family = editor_sans(), size = 13, color = editor_muted(), width = doui.grow()},
				)
				doui.gap(ctx, 4)

				dk_label("Email", {family = editor_sans(), size = 13, weight = .Medium, color = editor_ink()})
				input := doui.Box {
					dir          = .Row,
					width        = doui.grow(),
					height       = doui.fixed(34),
					padding      = doui.pad(12, 0),
					align        = .Center,
					radius       = f32(editor_px("radius-md", 8)),
					fill         = theme_editor_color("background"),
					border       = theme_editor_color("input"),
					border_width = 1,
				}
				if doui.row(ctx, input) {
					dk_label("you@company.com", {family = editor_sans(), size = 13, color = editor_muted()})
				}
				doui.gap(ctx, 6)

				if doui.row(ctx, {gap = 8}) {
					sample_button("Get started", "primary")
					sample_button("Sign in", "")
				}
			}

			if context_card(card_w, "Actions and labels", 2) {
				if doui.row(ctx, {gap = 8, align = .Center}) {
					sample_button("Primary", "primary")
					sample_button("Secondary", "secondary")
					sample_button("Ghost", "ghost")
				}
				if doui.row(ctx, {gap = 8, align = .Center}) {
					sample_button("Outline", "")
					sample_button("Delete", "destructive")
				}
				if doui.row(ctx, {gap = 6, align = .Center}) {
					sample_badge("New", "primary")
					sample_badge("Draft", "secondary")
					sample_badge("For you", "accent")
					sample_badge("Archived", "")
				}
			}

			if context_card(card_w, "Recent invoices", 3) {
				invoices := [3][2]string {
					{"Northwind", "$4,200.00"},
					{"Acme Studio", "$1,284.00"},
					{"Lumen Labs", "$960.50"},
				}
				for invoice, invoice_idx in invoices {
					customer := invoice[0]
					amount := invoice[1]
					line := doui.Box {
						dir = .Row,
						width = doui.grow(),
						padding = doui.pad(0, 8),
						align = .Center,
						border = theme_editor_color("border"),
						border_sides = {bottom = 1},
						key = u64(invoice_idx + 1),
					}
					if doui.row(ctx, line) {
						dk_label(
							customer,
							{
								family = editor_sans(),
								size = 13,
								color = theme_editor_color("card-foreground"),
								width = doui.grow(),
							},
						)
						dk_label(
							amount,
							{family = editor_mono(), size = 13, color = theme_editor_color("card-foreground")},
						)
					}
				}
			}
		}
	}
}

@(deferred_out = theme_end)
context_card :: proc(width: f32, title: string, key: int, loc := #caller_location) -> bool {
	shadow := theme_shadow(&theme_editor.draft, "shadow-sm", theme_editor.dark)
	shadow.fill = theme_editor_color("card")
	shadow.line = theme_editor_color("border")
	shadow.radius = f32(editor_px("radius-xl", 14))

	box := doui.Box {
		width   = doui.fixed(width),
		padding = doui.all(20),
		gap     = 10,
		key     = u64(key),
	}
	ctx := &doui_host.ctx
	doui.enter(ctx, box, loc)
	dk_background(doui.current_node(ctx), shadow_paint, new_clone(shadow, tick_alloc()))

	dk_label(
		title,
		{family = editor_sans(), size = 16, weight = .Semibold, color = theme_editor_color("card-foreground")},
	)
	return true
}

sample_button :: proc(text, kind: string, loc := #caller_location) {
	fill: Color
	line: Color
	color := theme_editor_color("foreground")
	switch kind {
	case "primary", "secondary", "destructive":
		fill = theme_editor_color(kind)
		color = theme_editor_color(tprintf("%s-foreground", kind))
	case "ghost":
	case:
		line = theme_editor_color("border")
		fill = theme_editor_color("background")
	}

	line_width: f32 = 0
	if line.a > 0 {
		line_width = 1
	}

	button := doui.Box {
		height       = doui.fixed(34),
		padding      = doui.pad(14, 0),
		justify      = .Center,
		radius       = f32(editor_px("radius-md", 8)),
		fill         = fill,
		border       = line,
		border_width = line_width,
	}
	if doui.column(&doui_host.ctx, button, loc) {
		dk_label(text, {family = editor_sans(), size = 13, weight = .Medium, color = color})
	}
}

sample_badge :: proc(text, kind: string, loc := #caller_location) {
	fill: Color
	line: Color
	color := theme_editor_color("foreground")
	switch kind {
	case "primary", "secondary", "accent":
		fill = theme_editor_color(kind)
		color = theme_editor_color(tprintf("%s-foreground", kind))
	case:
		line = theme_editor_color("border")
	}

	line_width: f32 = 0
	if line.a > 0 {
		line_width = 1
	}

	badge := doui.Box {
		height       = doui.fixed(22),
		padding      = doui.pad(9, 0),
		justify      = .Center,
		radius       = 11,
		fill         = fill,
		border       = line,
		border_width = line_width,
	}
	if doui.column(&doui_host.ctx, badge, loc) {
		dk_label(text, {family = editor_sans(), size = 11, weight = .Semibold, color = color})
	}
}

@(deferred_out = theme_end)
clickable_group :: proc(name: string, pop: Editor_Pop, loc := #caller_location) -> bool {
	ctx := &doui_host.ctx
	is_open := theme_editor.pop == pop
	id := doui.make_id(ctx, loc)
	interaction := doui.interact(ctx, id)

	if dk_press(interaction) {
		if is_open {
			theme_editor.pop = .None
		} else {
			theme_editor.pop = pop
			if previous, ok := ctx.previous[id]; ok {
				theme_editor.pop_anchor = doui_rect(previous.rect)
			}
			theme_editor.pop_tick = clock.ticks
			color_picker_close()
		}
	}

	group_border: Color
	if is_open {
		group_border = theme.ACCENT
	}

	box := doui.Box {
		dir          = .Row,
		width        = doui.grow(),
		padding      = doui.all(10),
		gap          = EDITOR_GAP,
		radius       = EDITOR_CARD_RADIUS + 4,
		border       = group_border,
		border_width = 2,
		clickable    = true,
		cursor       = .Pointer,
		role         = .Button,
		label        = name,
	}
	doui.enter_node(ctx, id, box)
	return true
}

corners_section :: proc() {
	if !has_var("radius") do return

	border := theme_editor_color("border")
	if editor_section("Corners") {
		if clickable_group("Corners", .Corners) {
			for row, row_idx in CORNER_ROWS {
				var_name := row[0]
				label := row[1]
				tile := doui.Box {
					width        = doui.fixed(150),
					height       = doui.fixed(88),
					gap          = 2,
					align        = .Center,
					justify      = .Center,
					radius       = f32(editor_px(var_name, 8)),
					fill         = theme_editor_color("card"),
					border       = border,
					border_width = 1,
					key          = u64(row_idx + 1),
				}
				if doui.column(&doui_host.ctx, tile) {
					dk_label(label, {family = editor_sans(), size = 12, color = editor_muted()})

					radius_px := format_num(math.round(editor_px(var_name, 0)))
					dk_label(
						tprintf("%spx", radius_px),
						{family = editor_sans(), size = 14, weight = .Medium, color = editor_ink()},
					)
				}
			}
		}
	}
}

shadows_section :: proc(content_w: f32) {
	if !has_var("shadow-sm") do return

	cell_w := min((content_w - 20 - EDITOR_GAP * 7) / 8, 140)
	if editor_section("Shadows") {
		if clickable_group("Shadows", .Shadows) {
			for level, level_idx in SHADOW_LEVELS {
				shadow := theme_shadow(&theme_editor.draft, level[0], theme_editor.dark)
				shadow.fill = theme_editor_color("card")
				shadow.line = theme_editor_color("border")
				shadow.line.a /= 2
				shadow.radius = 10

				cell := doui.Box {
					width   = doui.fixed(cell_w),
					height  = doui.fixed(88),
					align   = .Center,
					justify = .Center,
					key     = u64(level_idx + 1),
				}
				if shadow_box(cell, shadow) {
					dk_label(SHADOW_NAMES[level_idx], {family = editor_sans(), size = 12, color = editor_muted()})
				}
			}
		}
	}
}

spacing_section :: proc(content_w: f32) {
	ctx := &doui_host.ctx
	if !has_var("spacing") && !has_var("tracking-normal") do return

	card_w := (content_w - 16) / 2
	card := doui.Box {
		width        = doui.fixed(card_w),
		padding      = doui.all(20),
		gap          = 16,
		radius       = EDITOR_CARD_RADIUS,
		fill         = theme_editor_color("card"),
		border       = theme_editor_color("border"),
		border_width = 1,
	}
	if editor_section("Spacing and letters") {
		if doui.row(ctx, {width = doui.grow(), gap = 16, align = .Start}) {
			if has_var("spacing") {
				if doui.column(ctx, card) {
					value_header("Spacing", "spacing")

					unit := f32(editor_px("spacing", 4))
					primary := theme_editor_color("primary")
					soft := primary
					soft.a = 40

					if doui.row(ctx, {gap = 14, align = .End}) {
						steps := [7]f32{1, 2, 3, 4, 6, 8, 12}
						for step, step_idx in steps {
							if doui.column(ctx, {gap = 6, align = .Center, key = u64(step_idx + 1)}) {
								size := max(step * unit, 2)
								square := doui.Box {
									width        = doui.fixed(size),
									height       = doui.fixed(size),
									radius       = 2,
									fill         = soft,
									border       = primary,
									border_width = 1,
								}
								_ = doui.leaf(ctx, square)

								dk_label(
									format_num(f64(step)),
									{family = editor_mono(), size = 11, color = editor_muted()},
								)
							}
						}
					}
				}
			}

			if has_var("tracking-normal") {
				if doui.column(ctx, card) {
					value_header("Letter spacing", "tracking-normal")
					dk_label(
						"Ship the prototype before lunch",
						{family = editor_sans(), size = 22, weight = .Semibold, color = editor_ink()},
					)
				}
			}
		}
	}
}

value_header :: proc(title, name: string) {
	if doui.row(&doui_host.ctx, {width = doui.grow(), align = .Center}) {
		dk_label(
			title,
			{family = editor_sans(), size = 14, weight = .Medium, color = editor_ink(), width = doui.grow()},
		)

		value := editor_value(name)
		typed, done := dk_field(
			value,
			{
				name = tprintf("theme-var-%s", name),
				style = .Bare,
				pad = 0,
				size = 12,
				family = editor_mono(),
				color = editor_muted(),
				align_right = true,
				label = title,
				width = doui.fixed(90),
				height = doui.fixed(20),
			},
		)
		trimmed := strings.trim_space(typed)
		if done && trimmed != "" && trimmed != value {
			theme_editor_set(name, trimmed)
		}
	}
}

guidelines_section :: proc() {
	ctx := &doui_host.ctx
	ink := editor_ink()
	if editor_section("Guidelines for agents") {
		if doui.column(ctx, {width = doui.grow(), gap = 6}) {
			remove_idx := -1
			for guideline, guideline_idx in theme_editor.guidelines {
				if doui.row(ctx, {width = doui.grow(), gap = 8, align = .Center, key = u64(guideline_idx + 1)}) {
					dk_label("·", {family = editor_sans(), size = 15, color = ink})
					typed, done := dk_field(
						guideline,
						{
							name = tprintf("theme-guideline-%d", guideline_idx),
							style = .Bare,
							pad = 0,
							size = 15,
							family = editor_sans(),
							color = ink,
							label = "Guideline",
							height = doui.fixed(24),
						},
					)
					if done {
						trimmed := strings.trim_space(typed)
						if trimmed == "" {
							remove_idx = guideline_idx
						} else if trimmed != guideline {
							theme_editor.guidelines[guideline_idx] = strings.clone(
								trimmed,
								swap_alloc(&theme_editor.mem),
							)
						}
					}
				}
			}
			if remove_idx >= 0 {
				ordered_remove(&theme_editor.guidelines, remove_idx)
			}

			if doui.row(ctx, {width = doui.grow(), gap = 8, align = .Center}) {
				dk_label("·", {family = editor_sans(), size = 15, color = editor_muted()})
				typed, done := dk_field(
					"",
					{
						name = "theme-guideline-new",
						style = .Bare,
						pad = 0,
						size = 15,
						family = editor_sans(),
						color = ink,
						label = "New guideline",
						placeholder = "Add a guideline",
						height = doui.fixed(24),
					},
				)
				trimmed := strings.trim_space(typed)
				if done && trimmed != "" {
					append(&theme_editor.guidelines, strings.clone(trimmed, swap_alloc(&theme_editor.mem)))
				}
			}
		}
	}
}

editor_popover :: proc() {
	if theme_editor.pop == .None do return

	ctx := &doui_host.ctx
	id := doui.make_id(ctx, #location())
	previous, has_rect := ctx.previous[id]

	pressed_outside := ctx.pointer.pressed[.Left] && has_rect && !doui.rect_contains(previous.rect, ctx.pointer.pos)
	just_opened := clock.ticks == theme_editor.pop_tick
	if pressed_outside && !just_opened && theme_editor.dragging == .None {
		theme_editor.pop = .None
		return
	}

	anchor := theme_editor.pop_anchor
	height := EDITOR_POP_DEFAULT_H
	if has_rect {
		height = previous.rect.h
	}

	centered_x := anchor.x + anchor.w / 2 - EDITOR_POP_W / 2
	max_x := platform.state.w - EDITOR_POP_W - EDITOR_POP_MARGIN
	x := clamp(centered_x, EDITOR_POP_MARGIN, max_x)

	y := anchor.y + anchor.h - EDITOR_POP_OVERLAP
	if y + height > platform.state.h - EDITOR_POP_MARGIN {
		y = anchor.y - height + EDITOR_POP_OVERLAP
	}

	panel := doui.Box {
		width = doui.fixed(EDITOR_POP_W),
		padding = doui.all(16),
		gap = 12,
		fill = theme.SURFACE,
		border = theme.LINE,
		border_width = hairline(),
		radius = theme.RADIUS_XL,
		shadow = {offset = {0, 12}, blur = 32, color = {0, 0, 0, 90}},
		block_pointer = true,
	}
	layer_anchor := doui.Anchor {
		mode = .Rect,
		rect = {x + EDITOR_POP_W, y, 0, 0},
		side = .Left,
	}
	doui.layer_begin(ctx, id, {anchor = layer_anchor, keep_focus = true, box = panel})

	title := "Shadows"
	if theme_editor.pop == .Corners {
		title = "Corners"
	}
	if doui.row(ctx, {width = doui.grow(), height = doui.fixed(20), align = .Center}) {
		dk_label(title, {variant = .Label, weight = .Semibold, tone = .Ink, width = doui.grow()})
		if dk_icon_button(.Close, "Close", size = 20) {
			theme_editor.pop = .None
		}
	}

	switch theme_editor.pop {
	case .None:
	case .Corners:
		radius := editor_px("radius", 10)
		if value, changed := editor_slider("Radius", .Radius, radius, 0, 32, "px"); changed {
			theme_editor_set("radius", tprintf("%spx", format_num(math.round(value))))
		}
	case .Shadows:
		softness := editor_percent("shadow-softness", 50)
		strength := editor_percent("shadow-strength", 100)
		if value, changed := editor_slider("Softness", .Softness, softness, 0, 100, "%"); changed {
			shadows_set(math.round(value), strength, shadow_base_color())
		}
		if value, changed := editor_slider("Strength", .Strength, strength, 0, 200, "%"); changed {
			shadows_set(softness, math.round(value), shadow_base_color())
		}

		dk_label("Colour", {variant = .Meta, weight = .Medium, tone = .Secondary})
		color := shadow_base_color()
		swatch_row := doui.Box {
			dir     = .Row,
			width   = doui.grow(),
			height  = doui.fixed(ROW_H),
			padding = doui.pad(8, 0),
			gap     = 8,
			align   = .Center,
			radius  = theme.RADIUS_MD,
			fill    = theme.SURFACE_RAISED,
		}
		if doui.row(ctx, swatch_row) {
			token_swatch(color, 16)
			if new_color, ok := hex_input("shadow-hex", color, "Shadow colour"); ok {
				shadows_set(softness, strength, new_color)
			}
		}
	}
	doui.layer_end(ctx)
}

shadow_base_color :: proc() -> Color {
	if has_var("shadow-color") {
		return theme_editor_color("shadow-color")
	}
	return {0, 0, 0, 255}
}

shadows_set :: proc(softness, strength: f64, color: Color) {
	theme_editor_set("shadow-softness", tprintf("%s%%", format_num(softness)))
	theme_editor_set("shadow-strength", tprintf("%s%%", format_num(strength)))
	theme_editor_set("shadow-color", css_color({color.r, color.g, color.b, 255}))

	for level, level_idx in SHADOW_LEVELS {
		builder := strings.builder_make(tick_alloc())
		for layer, layer_idx in SHADOW_LADDER[level_idx] {
			if layer_idx > 0 {
				strings.write_string(&builder, ", ")
			}

			alpha := min(layer.alpha * strength / 100, 1)
			rounded_alpha := math.round(alpha * 1000) / 1000
			blur := math.round(layer.blur * softness / 50 * 10) / 10

			fmt.sbprintf(&builder, "0 %spx %spx", format_num(layer.y), format_num(blur))
			if layer.spread != 0 {
				fmt.sbprintf(&builder, " %spx", format_num(layer.spread))
			}
			fmt.sbprintf(&builder, " rgba(%d, %d, %d, %s)", color.r, color.g, color.b, format_num(rounded_alpha))
		}
		theme_editor_set(level[0], strings.to_string(builder))
	}
}

editor_slider :: proc(label: string, which: Editor_Slider, value, low, high: f64, unit: string) -> (f64, bool) {
	ctx := &doui_host.ctx
	new_value := value
	changed := false

	dk_label(label, {variant = .Meta, weight = .Medium, tone = .Secondary})
	if doui.row(ctx, {width = doui.grow(), gap = 12, align = .Center, key = u64(which)}) {
		id := doui.make_id(ctx, #location(), u64(which))
		interaction := doui.interact(ctx, id)

		track: Rect
		if previous, ok := ctx.previous[id]; ok {
			track = doui_rect(previous.rect)
		}

		if dk_press(interaction) {
			theme_editor.dragging = which
		}

		dragging_this := theme_editor.dragging == which && platform.state.down && track.w > 0
		if dragging_this {
			fraction := clamp(f64((platform.state.mouse.x - track.x) / track.w), 0, 1)
			new_value = low + fraction * (high - low)
			changed = math.round(new_value) != math.round(value)
		}

		box := doui.Box {
			width     = doui.grow(),
			height    = doui.fixed(20),
			clickable = true,
			cursor    = .Pointer,
			role      = .Slider,
			label     = label,
		}
		doui.enter_node(ctx, id, box)
		filled := f32(clamp((new_value - low) / (high - low), 0, 1))
		dk_background(doui.current_node(ctx), slider_paint, new_clone(Slider_Paint{filled}, tick_alloc()))
		doui.leave(ctx)

		typed, done := dk_field(
			format_num(math.round(new_value)),
			{
				name = tprintf("theme-slider-%d", int(which)),
				style = .Filled,
				variant = .Compact,
				prefix = unit,
				label = label,
				width = doui.fixed(72),
				height = doui.fixed(ROW_H),
			},
		)
		if number, ok := number_of(typed, done, value); ok {
			new_value = clamp(number, low, high)
			changed = true
		}
	}
	return new_value, changed
}

Slider_Paint :: struct {
	filled: f32,
}

slider_paint :: proc(box: Rect, raw: rawptr) {
	data := (^Slider_Paint)(raw)
	bar := Rect{box.x, box.y + box.h / 2 - 2, box.w, 4}
	look.paint_rect(bar, theme.FILL_STRONG, 2)
	look.paint_rect({bar.x, bar.y, bar.w * data.filled, 4}, theme.ACCENT, 2)

	handle := Rect{box.x + box.w * data.filled - 8, box.y + box.h / 2 - 8, 16, 16}
	look.paint_shadow(handle, {{0, 1}, 3, {0, 0, 0, 128}}, 8)
	look.paint_rect(handle, theme.WHITE, 8)
}

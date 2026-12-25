package designobo

import "app:db"
import "app:design"
import "app:look"
import "app:platform"
import "app:render"
import "app:theme"
import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "libs:dui"

EDITOR_MAX_W :: f32(1240)
EDITOR_HEADER_H :: f32(56)
EDITOR_PAD_X :: f32(56)
EDITOR_GAP :: f32(12)
EDITOR_CARD_RADIUS :: f32(14)
EDITOR_POP_W :: f32(300)
EDITOR_POP_DEFAULT_H :: f32(240)
EDITOR_POP_MARGIN :: f32(16)
EDITOR_POP_GAP :: f32(8)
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
	Font,
	Spacing,
	Tracking,
	Text,
}

Editor_Slider :: enum u8 {
	None,
	Radius,
	Softness,
	Strength,
	Spacing,
	Tracking,
}

SPACING_MIN_REM :: 0.1
SPACING_MAX_REM :: 0.5
TRACKING_MIN_EM :: -0.05
TRACKING_MAX_EM :: 0.2

Theme_Editor :: struct {
	open:                bool,
	creating:            bool,
	theme_id:            i64,
	name:                string,
	draft:               design.Theme,
	original:            map[string]design.Theme_Var,
	original_guidelines: string,
	guidelines:          string,
	email:               string,
	dark:                bool,
	pop:                 Editor_Pop,
	pop_var:             string, // the value it edits, for .Corners and .Text
	pop_anchor:          Rect,
	pop_tick:            u64,
	dragging:            Editor_Slider,
	mem:                 Swap,
	pop_mem:             Swap,
}

theme_editor: Theme_Editor

// The theme being edited: the sheet's on the dashboard, else the project's, in the Theme tab.
editor_theme :: proc() -> ^design.Theme {
	if theme_editor.open do return &theme_editor.draft

	return app_theme()
}

editor_dark :: proc() -> bool {
	if theme_editor.open do return theme_editor.dark

	return theme_panel.dark
}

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

SIDEBAR_CARDS := [?]string {
	"sidebar",
	"sidebar-primary",
	"sidebar-accent",
	"sidebar-border",
	"sidebar-ring",
}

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

SHADOW_NAMES := [?]string {
	"Tiny",
	"Extra small",
	"Small",
	"Default",
	"Medium",
	"Large",
	"Extra large",
	"Huge",
}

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
	row, err := db.theme_get(theme_id, tick_alloc())
	if !db_saved(err, "Can't read theme") do return

	allocator := swap(&theme_editor.mem)
	theme_editor.draft = design.Theme {
		name = strings.clone(row.name, allocator),
		vars = make(map[string]design.Theme_Var, allocator = allocator),
	}
	vars, read_err := db.theme_vars(theme_id, allocator)
	if !db_saved(read_err, "Can't read theme") do return
	theme_editor.original_guidelines = strings.clone(row.guidelines, allocator)
	theme_editor.original = make(map[string]design.Theme_Var, allocator)
	for value in vars {
		theme_editor.original[value.name] = {value.light, value.dark}
		theme_editor.draft.vars[value.name] = {value.light, value.dark}
	}
	theme_editor_load_guidelines(row.guidelines, allocator)

	theme_editor.name = theme_editor.draft.name
	theme_editor.theme_id = theme_id
	theme_editor.creating = false
	theme_editor.dark = theme_panel.dark
	theme_editor_reset_pop()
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
	theme_editor_reset_pop()
	theme_editor.open = true
}

theme_editor_reset_pop :: proc() {
	theme_editor.email = ""
	theme_editor.pop = .None
}

theme_editor_load_guidelines :: proc(text: string, allocator := context.allocator) {
	theme_editor.guidelines = strings.clone(guideline_lines(text), allocator)
}

guideline_lines :: proc(text: string) -> string {
	lines := make([dynamic]string, tick_alloc())
	for line in strings.split_lines(text, tick_alloc()) {
		trimmed := strings.trim_space(line)
		if trimmed != "" do append(&lines, trimmed)
	}
	return strings.join(lines[:], "\n", tick_alloc())
}

theme_editor_set :: proc(name, value: string) {
	if !theme_editor.open {
		theme_draft_set(name, value)
		return
	}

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
	color, _ := design.theme_color(editor_theme(), name, editor_dark())
	return {color.r, color.g, color.b, color.a}
}

editor_value :: proc(name: string) -> string {
	value, _ := design.theme_value(editor_theme(), name, editor_dark())
	return value
}

editor_px :: proc(name: string, fallback: f64 = 0) -> f64 {
	return theme_px(editor_theme(), name, editor_dark(), fallback)
}

theme_px :: proc(vars: ^design.Theme, name: string, dark: bool, fallback: f64 = 0) -> f64 {
	value, found := design.theme_value(vars, name, dark)
	if !found do return fallback

	resolved, _, resolved_ok := design.substitute_vars(value, vars, dark)
	if !resolved_ok do return fallback

	resolved = strings.trim_space(resolved)

	px: f64
	px_ok: bool
	if strings.has_prefix(resolved, "calc(") {
		px, px_ok = calc_px(resolved)
	} else {
		px, px_ok = design.lengths_px({font_size = EDITOR_FONT_SIZE}, resolved)
	}
	if !px_ok do return fallback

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
	if !left_ok || !right_ok do return 0, false

	if operator == '+' do return left + right, true

	return left - right, true
}

editor_percent :: proc(name: string, fallback: f64) -> f64 {
	value := strings.trim_space(editor_value(name))
	without_percent := strings.trim_suffix(value, "%")
	number_text := strings.trim_space(without_percent)

	number, ok := strconv.parse_f64(number_text)
	if !ok do return fallback

	return number
}

editor_family :: proc(name: string) -> string {
	return font_family_of(editor_value(name))
}

title_case :: proc(name: string) -> string {
	spaced, _ := strings.replace_all(name, "-", " ", tick_alloc())
	if spaced == "" do return spaced

	first_letter := strings.to_upper(spaced[:1], tick_alloc())
	return strings.concatenate({first_letter, spaced[1:]}, tick_alloc())
}

theme_editor_save :: proc() {
	name := strings.trim_space(theme_editor.name)
	if name == "" {
		toast("A theme needs a name")
		return
	}

	guidelines := guideline_lines(theme_editor.guidelines)

	ok, err := theme_save_tx(name, guidelines)
	if !db_saved(err, "Can't save theme") || !ok do return

	theme_editor.open = false
	open_dashboard()
}

@(private = "file")
theme_save_tx :: proc(name, guidelines: string) -> (ok: bool, err: db.Error) {
	db.begin() or_return
	defer if !ok || err != nil do db.rollback()

	renamed := name != strings.trim_space(theme_editor.draft.name)
	if theme_editor.creating || renamed {
		other, lookup_err := db.theme_named(name, tick_alloc())
		if lookup_err != nil && lookup_err != .No_Rows do return false, lookup_err
		if lookup_err == nil && other.id != theme_editor.theme_id {
			toast(tprintf("There's already a theme called %s", other.name))
			return false, nil
		}
	}

	if theme_editor.creating {
		vars := theme_db_vars(theme_editor.draft.vars, tick_alloc())
		_ = db.theme_create(name, vars, guidelines) or_return
	} else {
		changes := make(map[string]Theme_Edit, tick_alloc())
		for key, value in theme_editor.draft.vars {
			original, known := theme_editor.original[key]
			if known && value == original do continue
			edit: Theme_Edit
			if value.light != original.light do edit.light = value.light
			if value.dark != original.dark do edit.dark = value.dark
			changes[key] = edit
		}
		base := theme_editor.original_guidelines
		saved := theme_write_changes(
			theme_editor.theme_id,
			changes,
			guidelines != guideline_lines(base),
			base,
			guidelines,
		) or_return
		if !saved do return false, nil
		if renamed {
			db.theme_rename(theme_editor.theme_id, name) or_return
		}
	}
	return true, db.commit()
}

// The sheet the dashboard edits a theme in.
theme_editor_ui :: proc() {
	if !theme_editor.open {
		if font_picker_targets_any(.Theme_Var) do font_picker_close()
		return
	}

	ui := dui_host.ui
	if !platform.state.down do theme_editor.dragging = .None

	width := min(EDITOR_MAX_W, platform.state.w - EDITOR_SCREEN_MARGIN_X)
	body_h := max(platform.state.h - EDITOR_SCREEN_MARGIN_Y - EDITOR_HEADER_H, EDITOR_MIN_BODY_H)

	style := new_clone(ui.styles.dialog, tick_alloc())
	style.panel.padding = {}
	style.gap = 0

	open := true
	if dui.dialog(ui, &open, {width = width, no_close = true, clip = true, style = style}) {
		theme_editor_body(width, body_h, style.panel.radius)
		editor_popover()
		color_picker()
		font_picker_ui(.Theme_Var)
	}

	if !open {
		switch {
		case ui.pointer.pressed[.Left]:
			color_picker_close()
			theme_editor.pop = .None
			theme_editor.open = false
		case font_picker_targets_any(.Theme_Var):
			font_picker_close()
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
	ui := dui_host.ui
	editor_header()

	body := dui.Box {
		width  = dui.grow(),
		height = dui.fixed(body_h),
	}
	if dui.scroll(ui, body, keys = .None) {
		background_paint := new_clone(
			Top_Paint{theme_editor_color("background"), radius},
			tick_alloc(),
		)
		dk_background(dui.current_node(ui), bottom_paint, background_paint)

		content := dui.Box {
			width = dui.grow(),
			padding = {left = EDITOR_PAD_X, right = EDITOR_PAD_X, top = 40, bottom = 56},
			gap = 44,
		}
		if dui.column(ui, content) {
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
	ui := dui_host.ui
	header := dui.Box {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(EDITOR_HEADER_H),
		padding = dui.pad(16, 0),
		gap = 10,
		align = .Center,
		fill = theme.SURFACE,
		border = theme.LINE,
		border_sides = {bottom = hairline()},
	}
	if dui.row(ui, header) {
		typed, done := dk_field(
			theme_editor.name,
			{
				name = "theme-name",
				style = .Input,
				variant = .Compact,
				weight = .Semibold,
				label = "Theme name",
				autofocus = theme_editor.creating,
				width = dui.fixed(240),
				height = dui.fixed(32),
			},
		)
		if done && typed != theme_editor.name {
			theme_editor.name = strings.clone(typed, swap_alloc(&theme_editor.mem))
		}

		_ = dui.leaf(ui, {width = dui.grow()})

		if dui.row(ui, {width = dui.fixed(140)}) {
			selected_mode := int(theme_editor.dark)
			dui.segmented(ui, &selected_mode, {"Light", "Dark"}, dk_segments())
			picked_dark := selected_mode == 1
			if picked_dark != theme_editor.dark {
				theme_editor.dark = picked_dark
				color_picker_close()
			}
		}

		if dk_button("Cancel", height = 32) do theme_editor.open = false

		save_label := "Save"
		if theme_editor.creating do save_label = "Create theme"
		if dk_button(save_label, .Inverse, height = 32) do theme_editor_save()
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
	dui.enter(dui_host.ui, {width = dui.grow(), gap = 14}, loc)
	dk_label(
		strings.to_upper(title, tick_alloc()),
		{family = editor_mono(), size = 12, color = editor_muted()},
	)
	return true
}

has_var :: proc(name: string) -> bool {
	_, found := design.theme_value(editor_theme(), name, false)
	return found
}

pair_of :: proc(name: string) -> (string, bool) {
	pair := tprintf("%s-foreground", name)
	return pair, has_var(pair)
}

colours_section :: proc(content_w: f32) {
	names := make([dynamic]string, tick_alloc())
	for name in COLOUR_CARDS {
		if has_var(name) do append(&names, name)
	}
	if len(names) == 0 do return

	if editor_section("Colours") do card_grid(names[:], 4, content_w, 72, true)
}

card_grid :: proc(names: []string, per_row: int, content_w: f32, top_h: f32, show_aa: bool) {
	ui := dui_host.ui
	card_w := (content_w - EDITOR_GAP * f32(per_row - 1)) / f32(per_row)

	if dui.column(ui, {width = dui.grow(), gap = EDITOR_GAP}) {
		for row_start := 0; row_start < len(names); row_start += per_row {
			row_end := min(row_start + per_row, len(names))
			if dui.row(ui, {width = dui.grow(), gap = EDITOR_GAP, key = u64(row_start + 1)}) {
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
	ui := dui_host.ui
	fill := theme_editor_color(name)
	background := theme_editor_color("background")
	ink := editor_ink()
	border := theme_editor_color("border")
	card_fill := theme_editor_color("card")

	pair, has_pair := pair_of(name)
	on_fill := readable_on(fill, background, ink, background)
	if has_pair do on_fill = theme_editor_color(pair)

	picking_this := picker.prop == name || picker.prop == pair
	picking := picker.target == .Theme_Var && picking_this
	card_key := u64(hash_name(name))

	card_border := border
	card_border_width: f32 = 1
	if picking {
		card_border = theme.ACCENT
		card_border_width = 2
	}

	card := dui.Box {
		width        = dui.fixed(width),
		radius       = EDITOR_CARD_RADIUS,
		fill         = card_fill,
		border       = card_border,
		border_width = card_border_width,
		border_above = true,
		clip         = true,
		key          = card_key,
	}
	card_id := dui.enter(ui, card)

	anchor: Rect
	if previous, ok := dui.prev_get(ui, card_id); ok {
		anchor = dui_rect(previous.rect)
	}

	top_id := dui.make_id(ui, #location(), card_key)
	top_interaction := dui.interact(ui, top_id)
	top_box := dui.Box {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(top_h),
		padding = {left = 16, right = 16, bottom = 10},
		align = .End,
		clickable = true,
		cursor = .Pointer,
		role = .Button,
		label = tprintf("Change %s", name),
	}
	dui.enter_node(ui, top_id, top_box)

	top_fill := color_over(fill, card_fill)
	top_background := new_clone(Top_Paint{top_fill, EDITOR_CARD_RADIUS - 1}, tick_alloc())
	dk_background(dui.current_node(ui), top_paint, top_background)

	aa_pressed := false
	if show_aa {
		aa_cursor: dui.Cursor = .Default
		if has_pair do aa_cursor = .Pointer

		aa_id := dui.make_id(ui, #location(), card_key)
		aa_interaction := dui.interact(ui, aa_id)
		aa_box := dui.Box {
			padding = {left = 2, right = 2},
			clickable = has_pair,
			cursor = aa_cursor,
			role = .Button,
			label = tprintf("Change %s", pair),
		}
		dui.enter_node(ui, aa_id, aa_box)
		dk_label("Aa", {family = editor_sans(), size = 15, weight = .Semibold, color = on_fill})
		dui.leave(ui)

		aa_pressed = has_pair && dk_press(aa_interaction)
	}
	dui.leave(ui)

	if aa_pressed {
		color_picker_toggle(.Theme_Var, "", pair, title_case(pair), on_fill, anchor)
	} else if dk_press(top_interaction) {
		color_picker_toggle(.Theme_Var, "", name, title_case(name), fill, anchor)
	}

	footer := dui.Box {
		dir = .Row,
		width = dui.grow(),
		padding = dui.pad(16, 12),
		gap = 8,
		align = .Center,
		border = border,
		border_sides = {top = 1},
	}
	if dui.row(ui, footer) {
		dk_label(
			title_case(name),
			{
				family = editor_sans(),
				size = 14,
				weight = .Medium,
				color = theme_editor_color("card-foreground"),
				width = dui.grow(),
			},
		)
		dk_label(color_text(fill), {family = editor_mono(), size = 12, color = editor_muted()})
	}
	dui.leave(ui)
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
		if has_var(name) do append(&names, name)
	}
	if len(names) == 0 do return

	if editor_section("Charts") {
		card_grid(names[:], len(names), content_w, 40, false)
		chart_card(names[:])
	}
}

chart_card :: proc(names: []string) {
	ui := dui_host.ui
	card := dui.Box {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(132),
		padding = {left = 24, right = 24, top = 20},
		align = .End,
		justify = .Between,
		radius = EDITOR_CARD_RADIUS,
		fill = theme_editor_color("card"),
		border = theme_editor_color("border"),
		border_width = 1,
		clip = true,
	}
	if dui.row(ui, card) {
		for bar_group, group_idx in CHART_BARS {
			if dui.row(ui, {gap = 4, align = .End, key = u64(group_idx + 1)}) {
				for share, bar_idx in bar_group {
					if bar_idx >= len(names) do continue

					bar := dui.Box {
						width  = dui.fixed(16),
						height = dui.fixed(share * CHART_BAR_MAX_H),
						radius = 3,
						fill   = theme_editor_color(names[bar_idx]),
						key    = u64(bar_idx),
					}
					_ = dui.leaf(ui, bar)
				}
			}
		}
	}
}

sidebar_section :: proc(content_w: f32) {
	names := make([dynamic]string, tick_alloc())
	for name in SIDEBAR_CARDS {
		if has_var(name) do append(&names, name)
	}
	if len(names) == 0 do return

	preview_w := f32(196)
	cards_w := content_w - preview_w - EDITOR_GAP
	if editor_section("Sidebar") {
		if dui.row(dui_host.ui, {width = dui.grow(), gap = EDITOR_GAP, align = .Start}) {
			sidebar_preview(preview_w)
			card_grid(names[:], 3, cards_w, 60, true)
		}
	}
}

sidebar_preview :: proc(width: f32) {
	ui := dui_host.ui
	ink := theme_editor_color("sidebar-foreground")
	panel := dui.Box {
		width        = dui.fixed(width),
		padding      = dui.all(12),
		gap          = 4,
		radius       = EDITOR_CARD_RADIUS,
		fill         = theme_editor_color("sidebar"),
		border       = theme_editor_color("sidebar-border"),
		border_width = 1,
	}
	if dui.column(ui, panel) {
		if dui.row(
			ui,
			{
				width = dui.grow(),
				gap = 8,
				align = .Center,
				padding = {left = 4, right = 4, bottom = 10},
			},
		) {
			logo := dui.Box {
				width   = dui.fixed(20),
				height  = dui.fixed(20),
				radius  = 5,
				align   = .Center,
				justify = .Center,
				fill    = theme_editor_color("sidebar-primary"),
			}
			if dui.column(ui, logo) {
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

		_ = dui.leaf(
			ui,
			{
				width = dui.grow(),
				height = dui.fixed(1),
				fill = theme_editor_color("sidebar-border"),
			},
		)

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
			if item_line.a > 0 do item_line_width = 1.5

			entry := dui.Box {
				width        = dui.grow(),
				height       = dui.fixed(28),
				padding      = dui.pad(10, 0),
				justify      = .Center,
				radius       = 6,
				fill         = item_fill,
				border       = item_line,
				border_width = item_line_width,
				key          = u64(item_idx + 1),
			}
			if dui.column(ui, entry) {
				dk_label(item, {family = editor_sans(), size = 13, color = item_ink})
			}
		}
	}
}

fonts_section :: proc() {
	ui := dui_host.ui
	present := false
	for row in FONT_ROWS {
		if has_var(row[0]) do present = true
	}
	if !present do return

	border := theme_editor_color("border")
	if editor_section("Fonts") {
		if dui.column(ui, {width = dui.grow(), gap = 4}) {
			for row, row_idx in FONT_ROWS {
				var_name := row[0]
				label := row[1]
				sample := row[2]
				if !has_var(var_name) do continue

				_ = dui.leaf(
					ui,
					{
						width = dui.grow(),
						height = dui.fixed(1),
						fill = border,
						key = u64(row_idx + 1),
					},
				)

				line := dui.Box {
					dir     = .Row,
					width   = dui.grow(),
					padding = dui.pad(12, 12),
					gap     = 16,
					align   = .Center,
					radius  = 10,
					key     = u64(row_idx + 1),
				}
				editor_target(label, .Font, line, var_name)
				if dui.column(ui, {width = dui.fixed(180), gap = 2}) {
					dk_label(
						label,
						{
							family = editor_sans(),
							size = 13,
							weight = .Medium,
							color = editor_ink(),
						},
					)
					if dui.row(ui, {gap = 4, align = .Center}) {
						dk_label(
							editor_family(var_name),
							{family = editor_sans(), size = 12, color = editor_muted()},
						)
						dk_icon(.Chevron_Down, editor_muted(), 12)
					}
				}

				sample_size := f32(22)
				if var_name == "font-mono" do sample_size = 16

				sample_weight := look.Weight.Regular
				if var_name == "font-sans" do sample_weight = .Semibold

				dk_label(
					sample,
					{
						family = editor_family(var_name),
						size = sample_size,
						weight = sample_weight,
						color = editor_ink(),
						width = dui.grow(),
					},
				)
				dui.leave(ui)
			}
		}
	}
}

theme_font_use :: proc(slot, family: string) {
	theme_editor_set(slot, font_stack(family, slot))
}

font_stack :: proc(family, name: string) -> string {
	fallback := "sans-serif"
	switch name {
	case "font-serif":
		fallback = "serif"
	case "font-mono":
		fallback = "monospace"
	}

	if strings.contains_any(family, ",'\"") do return family
	if strings.contains(family, " ") do return tprintf("'%s', %s", family, fallback)

	return tprintf("%s, %s", family, fallback)
}

context_section :: proc(content_w: f32) {
	ui := dui_host.ui
	card_w := (content_w - 2 * 16) / 3
	if editor_section("In context") {
		if dui.row(ui, {width = dui.grow(), gap = 16, align = .Start}) {
			if context_card(card_w, "Create your account", 1) {
				dk_text(
					"Start a 14-day trial. No card needed.",
					{
						family = editor_sans(),
						size = 13,
						color = editor_muted(),
						width = dui.grow(),
					},
				)
				dui.gap(ui, 4)

				dk_label(
					"Email",
					{family = editor_sans(), size = 13, weight = .Medium, color = editor_ink()},
				)
				typed, _ := dk_field(
					theme_editor.email,
					{
						name = "theme-preview-email",
						label = "Email",
						placeholder = "you@company.com",
						height = dui.fixed(34),
						look = preview_input_look(),
					},
				)
				if typed != theme_editor.email {
					theme_editor.email = strings.clone(typed, swap_alloc(&theme_editor.mem))
				}
				dui.gap(ui, 6)

				if dui.row(ui, {gap = 8}) {
					sample_button("Get started", "primary")
					sample_button("Sign in", "")
				}
			}

			if context_card(card_w, "Actions and labels", 2) {
				if dui.row(ui, {gap = 8, align = .Center}) {
					sample_button("Primary", "primary")
					sample_button("Secondary", "secondary")
					sample_button("Ghost", "ghost")
				}
				if dui.row(ui, {gap = 8, align = .Center}) {
					sample_button("Outline", "")
					sample_button("Delete", "destructive")
				}
				if dui.row(ui, {gap = 6, align = .Center}) {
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
					line := dui.Box {
						dir = .Row,
						width = dui.grow(),
						padding = dui.pad(0, 8),
						align = .Center,
						border = theme_editor_color("border"),
						border_sides = {bottom = 1},
						key = u64(invoice_idx + 1),
					}
					if dui.row(ui, line) {
						dk_label(
							customer,
							{
								family = editor_sans(),
								size = 13,
								color = theme_editor_color("card-foreground"),
								width = dui.grow(),
							},
						)
						dk_label(
							amount,
							{
								family = editor_mono(),
								size = 13,
								color = theme_editor_color("card-foreground"),
							},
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

	box := dui.Box {
		width   = dui.fixed(width),
		padding = dui.all(20),
		gap     = 10,
		key     = u64(key),
	}
	ui := dui_host.ui
	dui.enter(ui, box, loc)
	dk_background(dui.current_node(ui), shadow_paint, new_clone(shadow, tick_alloc()))

	dk_label(
		title,
		{
			family = editor_sans(),
			size = 16,
			weight = .Semibold,
			color = theme_editor_color("card-foreground"),
		},
	)
	return true
}

sample_button :: proc(text, kind: string, loc := #caller_location) {
	ui := dui_host.ui
	id := dui.make_id(ui, loc)
	hovered := dui.interact(ui, id).hovered
	card := theme_editor_color("card")

	fill: Color
	line: Color
	color := theme_editor_color("foreground")
	hover_fill := theme_editor_color("accent")
	hover_color := theme_editor_color("accent-foreground")
	switch kind {
	case "primary", "secondary", "destructive":
		fill = theme_editor_color(kind)
		color = theme_editor_color(tprintf("%s-foreground", kind))

		opacity: f32 = 0.9
		if kind == "secondary" do opacity = 0.8

		faded := fill
		faded.a = u8(f32(fill.a) * opacity)
		hover_fill = color_over(faded, card)
		hover_color = color
	case "ghost":
	case:
		line = theme_editor_color("border")
		fill = theme_editor_color("background")
	}

	line_width: f32 = 0
	if line.a > 0 do line_width = 1

	button := dui.Box {
		height = dui.fixed(34),
		padding = dui.pad(14, 0),
		justify = .Center,
		radius = f32(editor_px("radius-md", 8)),
		fill = fill,
		border = line,
		border_width = line_width,
		hover = {fill = hover_fill},
		role = .Button,
		label = text,
	}
	if hovered do color = hover_color
	dui.enter_node(ui, id, button)
	dk_label(text, {family = editor_sans(), size = 13, weight = .Medium, color = color})
	dui.leave(ui)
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
	if line.a > 0 do line_width = 1

	badge := dui.Box {
		height       = dui.fixed(22),
		padding      = dui.pad(9, 0),
		justify      = .Center,
		radius       = 11,
		fill         = fill,
		border       = line,
		border_width = line_width,
	}
	if dui.column(dui_host.ui, badge, loc) {
		dk_label(text, {family = editor_sans(), size = 11, weight = .Semibold, color = color})
	}
}

editor_pop_is :: proc(pop: Editor_Pop) -> bool {
	return theme_editor.pop == pop
}

editor_pop_toggle :: proc(pop: Editor_Pop, anchor: Rect, var := "radius") {
	if editor_pop_is(pop) && theme_editor.pop_var == var {
		theme_editor.pop = .None
		return
	}

	theme_editor.pop = pop
	theme_editor.pop_var = swap_clone(&theme_editor.pop_mem, var)
	theme_editor.pop_anchor = anchor
	theme_editor.pop_tick = clock.ticks
	color_picker_close()
}

theme_font_pick :: proc(slot: string, anchor: Rect) {
	theme_editor.pop = .None
	font_picker_toggle(slot, editor_family(slot), 400, anchor, .Theme_Var)
}

editor_target :: proc(
	name: string,
	pop: Editor_Pop,
	box: dui.Box,
	slot := "",
	loc := #caller_location,
) {
	ui := dui_host.ui
	id := dui.make_id(ui, loc, box.key)
	interaction := dui.interact(ui, id)

	if dk_press(interaction) {
		anchor: Rect
		if previous, ok := dui.prev_get(ui, id); ok {
			anchor = dui_rect(previous.rect)
		}
		if pop == .Font {
			theme_font_pick(slot, anchor)
		} else {
			editor_pop_toggle(pop, anchor)
		}
	}

	target := box
	target.clickable = true
	target.cursor = .Pointer
	target.role = .Button
	target.label = name
	target.border_above = true
	target.border_width = max(target.border_width, 1)
	selected := editor_pop_is(pop)
	if pop == .Font do selected = font_picker_targets(slot, .Theme_Var)
	if selected {
		target.border = theme.ACCENT
		target.border_width = 2
	} else {
		target.hover = {
			border = editor_muted(),
		}
	}
	dui.enter_node(ui, id, target)
}

@(deferred_out = theme_end)
clickable_group :: proc(name: string, pop: Editor_Pop, loc := #caller_location) -> bool {
	box := dui.Box {
		dir          = .Row,
		width        = dui.grow(),
		padding      = dui.all(10),
		gap          = EDITOR_GAP,
		radius       = EDITOR_CARD_RADIUS + 4,
		border_width = 2,
	}
	editor_target(name, pop, box, loc = loc)
	return true
}

pop_chip :: proc(value: string) {
	chip := dui.Box {
		dir     = .Row,
		height  = dui.fixed(24),
		padding = dui.pad(8, 0),
		gap     = 4,
		align   = .Center,
		radius  = 6,
		fill    = theme_editor_color("muted"),
	}
	if dui.row(dui_host.ui, chip) {
		dk_label(value, {family = editor_mono(), size = 12, color = editor_ink()})
		dk_icon(.Chevron_Down, editor_muted(), 12)
	}
}

corners_section :: proc() {
	if !has_var("radius") do return

	tile_fill := theme_editor_color("muted")
	tile_line := editor_ink()
	if editor_section("Corners") {
		if clickable_group("Corners", .Corners) {
			for row, row_idx in CORNER_ROWS {
				var_name := row[0]
				label := row[1]
				radius_px := editor_px(var_name, 8)
				tile := dui.Box {
					width        = dui.fixed(150),
					height       = dui.fixed(88),
					gap          = 2,
					align        = .Center,
					justify      = .Center,
					radius       = f32(radius_px),
					fill         = tile_fill,
					border       = tile_line,
					border_width = 1.5,
					key          = u64(row_idx + 1),
				}
				if dui.column(dui_host.ui, tile) {
					dk_label(label, {family = editor_sans(), size = 12, color = editor_muted()})
					dk_label(
						tprintf("%spx", format_num(math.round(radius_px))),
						{
							family = editor_sans(),
							size = 14,
							weight = .Medium,
							color = editor_ink(),
						},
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

				cell := dui.Box {
					width   = dui.fixed(cell_w),
					height  = dui.fixed(88),
					align   = .Center,
					justify = .Center,
					key     = u64(level_idx + 1),
				}
				if shadow_box(cell, shadow) {
					dk_label(
						SHADOW_NAMES[level_idx],
						{family = editor_sans(), size = 12, color = editor_muted()},
					)
				}
			}
		}
	}
}

spacing_section :: proc(content_w: f32) {
	ui := dui_host.ui
	if !has_var("spacing") && !has_var("tracking-normal") do return

	card_w := (content_w - 16) / 2
	card := dui.Box {
		width        = dui.fixed(card_w),
		padding      = dui.all(20),
		gap          = 16,
		radius       = EDITOR_CARD_RADIUS,
		fill         = theme_editor_color("card"),
		border       = theme_editor_color("border"),
		border_width = 1,
	}
	if editor_section("Spacing and letters") {
		if dui.row(ui, {width = dui.grow(), gap = 16, align = .Start}) {
			if has_var("spacing") {
				card.key = 1
				editor_target("Spacing", .Spacing, card)
				value_header("Spacing", "spacing")

				unit := f32(editor_px("spacing", 4))
				primary := theme_editor_color("primary")
				soft := primary
				soft.a = 40

				if dui.row(ui, {gap = 14, align = .End}) {
					steps := [7]f32{1, 2, 3, 4, 6, 8, 12}
					for step, step_idx in steps {
						if dui.column(ui, {gap = 6, align = .Center, key = u64(step_idx + 1)}) {
							size := max(step * unit, 2)
							square := dui.Box {
								width        = dui.fixed(size),
								height       = dui.fixed(size),
								radius       = 2,
								fill         = soft,
								border       = primary,
								border_width = 1,
							}
							_ = dui.leaf(ui, square)

							dk_label(
								format_num(f64(step)),
								{family = editor_mono(), size = 11, color = editor_muted()},
							)
						}
					}
				}
				dui.leave(ui)
			}

			if has_var("tracking-normal") {
				card.key = 2
				editor_target("Letter spacing", .Tracking, card)
				value_header("Letter spacing", "tracking-normal")
				tracking_sample("Ship the prototype before lunch", 22)
				dui.leave(ui)
			}
		}
	}
}

Tracked_Paint :: struct {
	text:    string,
	family:  string,
	size:    f32,
	spacing: f32,
	color:   Color,
}

tracking_sample :: proc(text: string, size: f32) {
	em := clamp(
		editor_px("tracking-normal", 0) / EDITOR_FONT_SIZE,
		TRACKING_MIN_EM,
		TRACKING_MAX_EM,
	)
	paint := Tracked_Paint {
		text    = text,
		family  = editor_sans(),
		size    = size,
		spacing = f32(em) * size,
		color   = editor_ink(),
	}
	box := dui.Box {
		width  = dui.grow(),
		height = dui.fixed(size * 1.4),
		role   = .Static_Text,
		label  = text,
	}
	_ = dk_host(box, tracked_paint, new_clone(paint, tick_alloc()))
}

tracked_paint :: proc(box: Rect, raw: rawptr) {
	data := (^Tracked_Paint)(raw)
	weight := look.WEIGHTS[.Semibold]
	font := look.font_of(.Semibold)
	if data.family != "" {
		font = render.font_intern(data.family, weight, false)
	}

	shaped := render.shape_plain(font, data.text)
	if shaped.pending || !render.font_drawable(font) {
		clock.busy = true
		return
	}

	baseline := box.y + box.h / 2 + data.size * look.BASELINE_OFFSET
	_ = look.paint_glyphs(
		font,
		shaped,
		0,
		int(shaped.count),
		box.x,
		baseline,
		data.size,
		data.color,
		data.spacing,
	)
}

value_header :: proc(title, name: string) {
	if dui.row(dui_host.ui, {width = dui.grow(), align = .Center}) {
		dk_label(
			title,
			{
				family = editor_sans(),
				size = 14,
				weight = .Medium,
				color = editor_ink(),
				width = dui.grow(),
			},
		)
		pop_chip(editor_value(name))
	}
}

guidelines_section :: proc() {
	if editor_section("Guidelines for agents") {
		dk_label(
			"One guideline per line. Agents follow them when they design with this theme.",
			{family = editor_sans(), size = 13, color = editor_muted()},
		)
		typed, done := dk_field(
			theme_editor.guidelines,
			{
				name = "theme-guidelines",
				multiline = true,
				rows = 5,
				max_rows = 16,
				label = "Guidelines for agents",
				placeholder = "One primary button per screen.",
				look = editor_field_look(15),
			},
		)
		if done && typed != theme_editor.guidelines {
			theme_editor.guidelines = strings.clone(typed, swap_alloc(&theme_editor.mem))
		}
	}
}

editor_field_look :: proc(size: f32) -> ^dui.Field_Style {
	style := new_clone(dui_host.ui.styles.field, tick_alloc())
	ink := editor_ink()
	line := editor_muted()
	line.a = 110

	style.padding = dui.pad(14, 10)
	style.radius = 8
	style.border_width = 1
	style.fill = theme_editor_color("background")
	style.hover_fill = {}
	style.focus_fill = {}
	style.border = line
	style.hover_border = editor_muted()
	style.focus_border = theme.ACCENT
	style.ring = dui.with_alpha(theme.ACCENT, 70)
	style.ring_spread = 3
	style.text = dui_text_style({size = size})
	style.text.font = dui_family_font(editor_sans(), .Regular)
	style.text.color = ink
	style.placeholder = editor_muted()
	style.caret = ink
	style.caret_width = 1.5
	style.selection = dui.with_alpha(theme.ACCENT, 70)
	style.selection_unfocused = dui.with_alpha(theme.ACCENT, 35)
	return style
}

preview_input_look :: proc() -> ^dui.Field_Style {
	style := new_clone(dui_host.ui.styles.field, tick_alloc())
	ink := editor_ink()
	ring := theme_editor_color("ring")
	primary := theme_editor_color("primary")

	style.height = 34
	style.padding = dui.pad(12, 0)
	style.radius = f32(editor_px("radius-md", 8))
	style.border_width = 1
	style.fill = theme_editor_color("background")
	style.hover_fill = {}
	style.focus_fill = {}
	style.border = theme_editor_color("input")
	style.hover_border = {}
	style.focus_border = ring
	style.ring = dui.with_alpha(ring, 128)
	style.ring_spread = 3
	style.text = dui_text_style({size = 13})
	style.text.font = dui_family_font(editor_sans(), .Regular)
	style.text.color = ink
	style.placeholder = editor_muted()
	style.caret = ink
	style.caret_width = 1.5
	style.selection = dui.with_alpha(primary, 70)
	style.selection_unfocused = dui.with_alpha(primary, 35)
	return style
}

editor_popover :: proc() {
	if theme_editor.pop == .None do return

	in_sheet := theme_editor.open
	picking := picker.target != .None
	if !in_sheet && !picking && !dui_typing() && take_key(.Escape) {
		theme_editor.pop = .None
		return
	}

	ui := dui_host.ui
	id := dui.make_id(ui, #location())
	previous, has_rect := dui.prev_get(ui, id)

	mouse := dui.pointer_pos(ui)
	in_panel := !in_sheet && contains(inspector_state.panel, mouse)
	pressed_outside :=
		ui.pointer.pressed[.Left] &&
		has_rect &&
		!dui.rect_contains(previous.rect, mouse) &&
		!color_picker_contains(mouse) &&
		!in_panel
	just_opened := clock.ticks == theme_editor.pop_tick
	if pressed_outside && !just_opened && theme_editor.dragging == .None {
		theme_editor.pop = .None
		return
	}

	anchor := theme_editor.pop_anchor
	height := EDITOR_POP_DEFAULT_H
	if has_rect do height = previous.rect.h

	centered_x := anchor.x + anchor.w / 2 - EDITOR_POP_W / 2
	max_x := platform.state.w - EDITOR_POP_W - EDITOR_POP_MARGIN
	x := clamp(centered_x, EDITOR_POP_MARGIN, max_x)

	y := anchor.y + anchor.h + EDITOR_POP_GAP
	if y + height > platform.state.h - EDITOR_POP_MARGIN {
		y = max(anchor.y - height - EDITOR_POP_GAP, EDITOR_POP_MARGIN)
	}
	if !in_sheet {
		x = inspector_rect().x - INSET - EDITOR_POP_W
		y = clamp(anchor.y, TITLE_H, max(platform.state.h - height - INSET, TITLE_H))
	}

	panel := dui.Box {
		width = dui.fixed(EDITOR_POP_W),
		padding = dui.all(16),
		gap = 12,
		fill = theme.SURFACE,
		border = theme.LINE,
		border_width = hairline(),
		radius = theme.RADIUS_XL,
		shadow = {offset = {0, 12}, blur = 32, color = {0, 0, 0, 90}},
		block_pointer = true,
	}
	layer_anchor := dui.Anchor {
		mode = .Rect,
		rect = {x + EDITOR_POP_W, y, 0, 0},
		side = .Left,
	}
	dui.layer_begin(ui, id, {anchor = layer_anchor, keep_focus = true, box = panel})

	title: string
	switch theme_editor.pop {
	case .None, .Font:
	case .Corners:
		title = "Corners"
	case .Shadows:
		title = "Shadows"
	case .Spacing:
		title = "Spacing"
	case .Tracking:
		title = "Letter spacing"
	case .Text:
	}
	if !in_sheet && theme_editor.pop != .Shadows do title = theme_editor.pop_var
	if dui.row(ui, {width = dui.grow(), height = dui.fixed(20), align = .Center}) {
		dk_label(title, {variant = .Label, weight = .Semibold, tone = .Ink, width = dui.grow()})
		if dk_icon_button(.Close, "Close", size = 20) do theme_editor.pop = .None
	}

	switch theme_editor.pop {
	case .None, .Font:
	case .Corners:
		name := theme_editor.pop_var
		radius := editor_px(name, 10)
		if value, changed := editor_slider("Radius", .Radius, radius, 0, 32, "px"); changed {
			theme_editor_set(name, tprintf("%spx", trim_num(value)))
		}
	case .Text:
		editor_text_value(theme_editor.pop_var)
	case .Spacing:
		rem := editor_px("spacing", 4) / EDITOR_FONT_SIZE
		value, changed := editor_slider(
			"Base unit",
			.Spacing,
			rem,
			SPACING_MIN_REM,
			SPACING_MAX_REM,
			"rem",
			0.005,
		)
		if changed {
			theme_editor_set("spacing", tprintf("%srem", trim_num(value)))
		}
		dk_label("Gaps and padding are multiples of this.", {variant = .Meta, tone = .Muted})
	case .Tracking:
		em := editor_px("tracking-normal", 0) / EDITOR_FONT_SIZE
		value, changed := editor_slider(
			"Space between letters",
			.Tracking,
			em,
			TRACKING_MIN_EM,
			TRACKING_MAX_EM,
			"em",
			0.005,
		)
		if changed {
			theme_editor_set("tracking-normal", tprintf("%sem", trim_num(value)))
		}
	case .Shadows:
		softness := editor_percent("shadow-softness", 50)
		strength := editor_percent("shadow-strength", 100)
		if value, changed := editor_slider("Softness", .Softness, softness, 0, 100, "%"); changed {
			shadows_set(value, strength, shadow_base_color())
		}
		if value, changed := editor_slider("Strength", .Strength, strength, 0, 200, "%"); changed {
			shadows_set(softness, value, shadow_base_color())
		}

		dk_label("Colour", {variant = .Meta, weight = .Medium, tone = .Secondary})
		editor_color_bar("shadow-color", "Shadow colour", shadow_base_color(), x)
	}
	dui.layer_end(ui)
}

editor_text_value :: proc(name: string) {
	value := editor_value(name)
	typed, done := dk_field(
		value,
		{
			name = tprintf("theme-value-%s", name),
			style = .Input,
			variant = .Compact,
			label = tprintf("Value of %s", name),
			height = dui.fixed(ROW_H),
		},
	)

	new_value := strings.trim_space(typed)
	if done && new_value != "" && new_value != value do theme_editor_set(name, new_value)
}

editor_color_bar :: proc(name, title: string, color: Color, pop_x: f32) {
	ui := dui_host.ui
	id := dui.make_id(ui, #location(), u64(hash_name(name)))
	interaction := dui.interact(ui, id)
	picking := picker_targets(.Theme_Var, "", name)

	bar := dui.Box {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(ROW_H),
		padding = {left = 6, right = 8},
		gap = 8,
		align = .Center,
		radius = theme.RADIUS_MD,
		fill = theme.SURFACE_RAISED,
		border = theme.LINE,
		border_width = 1,
		clickable = true,
		cursor = .Pointer,
		role = .Button,
		label = tprintf("Pick %s", strings.to_lower(title, tick_alloc())),
	}
	if picking {
		bar.border = theme.ACCENT
	} else {
		bar.hover = {
			border = theme.MUTED,
		}
	}
	dui.enter_node(ui, id, bar)
	token_swatch(color, 16)
	dk_label(color_text(color), {variant = .Compact, width = dui.grow()})
	dk_icon(.Chevron_Down, theme.MUTED, 12)
	dui.leave(ui)

	if dk_press(interaction) {
		anchor: Rect
		if previous, ok := dui.prev_get(ui, id); ok {
			anchor = {pop_x, previous.rect.y, EDITOR_POP_W, previous.rect.h}
		}
		color_picker_toggle(.Theme_Var, "", name, title, color, anchor)
	}
}

theme_editor_pick :: proc(name: string, color: Color) {
	if name == "shadow-color" {
		if color.rgb == shadow_base_color().rgb do return

		softness := editor_percent("shadow-softness", 50)
		strength := editor_percent("shadow-strength", 100)
		shadows_set(softness, strength, color)
		return
	}

	value := css_color({color.r, color.g, color.b, color.a})
	if value == editor_value(name) do return

	theme_editor_set(name, value)
}

shadow_base_color :: proc() -> Color {
	if has_var("shadow-color") do return theme_editor_color("shadow-color")

	return {0, 0, 0, 255}
}

shadows_set :: proc(softness, strength: f64, color: Color) {
	theme_editor_set("shadow-softness", tprintf("%s%%", format_num(softness)))
	theme_editor_set("shadow-strength", tprintf("%s%%", format_num(strength)))
	theme_editor_set("shadow-color", css_color({color.r, color.g, color.b, 255}))

	for level, level_idx in SHADOW_LEVELS {
		builder := strings.builder_make(tick_alloc())
		for layer, layer_idx in SHADOW_LADDER[level_idx] {
			if layer_idx > 0 do strings.write_string(&builder, ", ")

			alpha := min(layer.alpha * strength / 100, 1)
			rounded_alpha := math.round(alpha * 1000) / 1000
			blur := math.round(layer.blur * softness / 50 * 10) / 10

			fmt.sbprintf(&builder, "0 %spx %spx", format_num(layer.y), format_num(blur))
			if layer.spread != 0 {
				fmt.sbprintf(&builder, " %spx", format_num(layer.spread))
			}
			fmt.sbprintf(
				&builder,
				" rgba(%d, %d, %d, %s)",
				color.r,
				color.g,
				color.b,
				format_num(rounded_alpha),
			)
		}
		theme_editor_set(level[0], strings.to_string(builder))
	}
}

editor_slider :: proc(
	label: string,
	which: Editor_Slider,
	value, low, high: f64,
	unit: string,
	step: f64 = 1,
) -> (
	f64,
	bool,
) {
	ui := dui_host.ui
	snap :: proc(number, step: f64) -> f64 {
		return math.round(number / step) * step
	}
	new_value := snap(value, step)
	changed := false

	dk_label(label, {variant = .Meta, weight = .Medium, tone = .Secondary})
	if dui.row(ui, {width = dui.grow(), gap = 12, align = .Center, key = u64(which)}) {
		id := dui.make_id(ui, #location(), u64(which))
		interaction := dui.interact(ui, id)

		track: Rect
		if previous, ok := dui.prev_get(ui, id); ok {
			track = dui_rect(previous.rect)
		}

		if dk_press(interaction) do theme_editor.dragging = which

		dragging_this := theme_editor.dragging == which && platform.state.down && track.w > 0
		if dragging_this {
			fraction := clamp(f64((platform.state.mouse.x - track.x) / track.w), 0, 1)
			new_value = clamp(snap(low + fraction * (high - low), step), low, high)
			changed = new_value != snap(value, step)
		}

		box := dui.Box {
			width     = dui.grow(),
			height    = dui.fixed(20),
			clickable = true,
			cursor    = .Pointer,
			role      = .Slider,
			label     = label,
		}
		dui.enter_node(ui, id, box)
		filled := f32(clamp((new_value - low) / (high - low), 0, 1))
		dk_background(
			dui.current_node(ui),
			slider_paint,
			new_clone(Slider_Paint{filled}, tick_alloc()),
		)
		dui.leave(ui)

		typed, done := dk_field(
			trim_num(new_value),
			{
				name = tprintf("theme-slider-%d", int(which)),
				style = .Input,
				variant = .Compact,
				prefix = unit,
				label = label,
				width = dui.fixed(92),
				height = dui.fixed(ROW_H),
			},
		)
		number_text := strings.trim_suffix(strings.trim_space(typed), unit)
		if number, ok := number_of(number_text, done, value); ok {
			new_value = clamp(snap(number, step), low, high)
			changed = true
		}
	}
	return new_value, changed
}

trim_num :: proc(value: f64) -> string {
	text := tprintf("%.3f", value)
	text = strings.trim_right(text, "0")
	text = strings.trim_suffix(text, ".")
	if text == "-0" do return "0"

	return text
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

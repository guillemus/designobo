package designobo

import "app:db"
import "app:design"
import "app:look"
import "app:theme"
import "core:slice"
import "core:strings"
import "libs:dui"

Inspector_Tab :: enum u8 {
	Design,
	Theme,
}

Token_Group :: struct {
	name:  string,
	names: []string,
}

TOKEN_GROUPS := [?]Token_Group {
	{
		"Brand",
		{
			"primary",
			"primary-foreground",
			"secondary",
			"secondary-foreground",
			"accent",
			"accent-foreground",
		},
	},
	{
		"Surfaces",
		{
			"background",
			"foreground",
			"card",
			"card-foreground",
			"popover",
			"popover-foreground",
			"muted",
			"muted-foreground",
		},
	},
	{"Lines", {"border", "input", "ring"}},
	{"Feedback", {"destructive", "destructive-foreground"}},
	{"Charts", {"chart-1", "chart-2", "chart-3", "chart-4", "chart-5"}},
	{
		"Sidebar",
		{
			"sidebar",
			"sidebar-foreground",
			"sidebar-primary",
			"sidebar-primary-foreground",
			"sidebar-accent",
			"sidebar-accent-foreground",
			"sidebar-border",
			"sidebar-ring",
		},
	},
}

MONO_FONT :: "JetBrains Mono"

OTHER_GROUPS :: [?]string{"Fonts", "Corners", "Shadows", "Spacing and letters", "Other"}

Theme_Choice :: struct {
	id:     i64,
	preset: int,
	name:   string,
	dots:   [4]Color,
}

// What the theme menu does to the project's theme, once its unsaved changes are saved or discarded.
Theme_Action :: enum u8 {
	Use,
	Duplicate,
	New,
	Paste,
}

Theme_Panel :: struct {
	tab:                 Inspector_Tab,
	dark:                bool,
	choices:             [dynamic]Theme_Choice,
	choice_mem:          Swap,
	naming:              bool, // the theme's name is a field
	naming_started:      bool,
	name_field:          strings.Builder,
	guidelines_revision: u64,
	action:              Theme_Action, // waiting for the leave dialog
	action_choice:       Theme_Choice,
}

THEME_SAVE_BAR_H :: f32(52)

theme_end :: proc(ok: bool) {
	if ok do dui.leave(dui_host.ui)
}

// Designobo's controls act as the left button goes down on them, or on dui's click from the
// keyboard or VoiceOver; a pointer's click comes with the release, after the press acted.
dk_press :: proc(result: dui.Result) -> bool {
	pointer := dui_host.ui.pointer
	if result.pressed && pointer.pressed[.Left] {
		return true
	}

	return result.clicked && !pointer.released[.Left]
}

dk_rule :: proc(color := theme.LINE, loc := #caller_location) {
	_ = dui.leaf(
		dui_host.ui,
		{width = dui.grow(), height = dui.fixed(hairline()), fill = color},
		loc,
	)
}

theme_panel: Theme_Panel

app_theme :: proc() -> ^design.Theme {
	if app.designs == nil do return nil

	return app.designs.library.theme
}

theme_tab_shown :: proc() -> bool {
	in_editor := app.screen == .Editor && inspector_shown()
	return in_editor && theme_panel.tab == .Theme && app_theme() != nil
}

other_group :: proc(name: string) -> string {
	switch {
	case strings.has_prefix(name, "font-"):
		return "Fonts"
	case strings.has_prefix(name, "radius"):
		return "Corners"
	case strings.has_prefix(name, "shadow"):
		return "Shadows"
	case strings.has_prefix(name, "spacing"), strings.has_prefix(name, "tracking"):
		return "Spacing and letters"
	}
	return "Other"
}

is_color_token :: proc(name: string) -> bool {
	for group in TOKEN_GROUPS {
		if slice.contains(group.names, name) {
			return true
		}
	}
	return false
}

theme_dots :: proc(vars: ^design.Theme, dark: bool) -> [4]Color {
	dots: [4]Color
	for name, i in ([4]string{"background", "primary", "foreground", "accent"}) {
		color, ok := design.theme_color(vars, name, dark)
		if ok {
			dots[i] = {color.r, color.g, color.b, color.a}
		}
	}

	return dots
}

draw_dots :: proc(dots: [4]Color) {
	ui := dui_host.ui
	if dui.row(ui, {gap = 2, align = .Center}) {
		for dot, dot_idx in dots {
			dot_box := dui.Box {
				width        = dui.fixed(10),
				height       = dui.fixed(10),
				radius       = 5,
				fill         = dot,
				border       = theme.LINE,
				border_width = hairline(),
				key          = u64(dot_idx),
			}
			_ = dui.leaf(ui, dot_box)
		}
	}
}

token_swatch :: proc(color: Color, size: f32 = 14, loc := #caller_location) {
	swatch_box := dui.Box {
		width  = dui.fixed(size),
		height = dui.fixed(size),
	}
	swatch_color := new_clone(color, tick_alloc())
	_ = dk_host(swatch_box, swatch_draw, swatch_color, loc)
}

theme_reload :: proc() {
	color_picker_close()
	reload_page()
}

theme_choices_load :: proc() {
	choice_allocator := swap(&theme_panel.choice_mem)
	theme_panel.choices = make([dynamic]Theme_Choice, choice_allocator)

	for row in db.theme_list(allocator = choice_allocator) or_else nil {
		vars := stored_theme(row, choice_allocator)

		choice := Theme_Choice {
			id     = row.id,
			preset = -1,
			name   = row.name,
			dots   = theme_dots(&vars, false),
		}
		append(&theme_panel.choices, choice)
	}

	for preset, preset_idx in PRESETS {
		parsed, _ := design.theme_from_css(preset.css, choice_allocator)
		vars := design.Theme {
			vars = parsed,
		}

		choice := Theme_Choice {
			preset = preset_idx,
			name   = preset.name,
			dots   = theme_dots(&vars, false),
		}
		append(&theme_panel.choices, choice)
	}
}

stored_theme :: proc(row: db.Theme, allocator := context.allocator) -> design.Theme {
	vars := design.Theme {
		name = row.name,
		vars = make(map[string]design.Theme_Var, allocator = allocator),
	}
	for value in db.theme_vars(row.id, allocator) or_else nil {
		vars.vars[value.name] = {value.light, value.dark}
	}

	return vars
}

free_theme_name :: proc(base: string) -> string {
	name := base
	for copy_number := 2;; copy_number += 1 {
		if _, err := db.theme_named(name, tick_alloc()); err != nil {
			return name
		}

		name = tprintf("%s %d", base, copy_number)
	}
}

use_theme_choice :: proc(choice: Theme_Choice) {
	if !db_saved(use_theme_tx(choice), "Can't use theme") do return
	theme_reload()
}

@(private = "file")
use_theme_tx :: proc(choice: Theme_Choice) -> (err: db.Error) {
	db.begin() or_return
	defer if err != nil do db.rollback()

	theme_id := choice.id
	if choice.preset >= 0 {
		preset := PRESETS[choice.preset]
		existing, find_err := db.theme_named(preset.name)
		if find_err == nil {
			theme_id = existing.id
		} else if find_err != .No_Rows {
			return find_err
		} else {
			vars, _ := design.theme_from_css(preset.css, tick_alloc())
			db_vars := theme_db_vars(vars, tick_alloc())
			theme_id = db.theme_create(preset.name, db_vars, PRESET_GUIDELINES) or_return
		}
	}

	db.project_set_theme(app.project.id, theme_id) or_return
	db.project_touch(app.project.id) or_return
	return db.commit()
}

theme_db_vars :: proc(
	vars: map[string]design.Theme_Var,
	allocator := context.allocator,
) -> []db.Theme_Var {
	db_vars := make([dynamic]db.Theme_Var, 0, len(vars), allocator)
	for name, value in vars {
		append(&db_vars, db.Theme_Var{name, value.light, value.dark})
	}

	return db_vars[:]
}

theme_action_start :: proc(action: Theme_Action, choice := Theme_Choice{}) {
	theme_panel.action = action
	theme_panel.action_choice = choice

	if theme_change_count() > 0 {
		color_picker_close()
		theme_editor.pop = .None
		open_dialog(.Leave_Theme, app.designs.theme_id, app_theme().name)
		return
	}
	theme_action_run()
}

theme_action_run :: proc() {
	switch theme_panel.action {
	case .Use:
		use_theme_choice(theme_panel.action_choice)
	case .Duplicate:
		vars := app_theme()
		theme_create(tprintf("%s copy", vars.name), vars.vars, app.designs.theme_guidelines)
	case .New:
		neutral, _ := design.theme_from_css(PRESETS[0].css, tick_alloc())
		theme_create("New theme", neutral, PRESET_GUIDELINES)
	case .Paste:
		parsed, err := design.theme_from_css(platform_clipboard(), tick_alloc())
		if err != "" {
			toast(tprintf("Copy shadcn CSS variables first: %s", err))
			return
		}
		theme_create("Imported theme", parsed, PRESET_GUIDELINES)
	}
}

// theme_create makes a theme for the project and leaves its name ready to type over.
@(private = "file")
theme_create :: proc(name: string, vars: map[string]design.Theme_Var, guidelines: string) {
	free_name := free_theme_name(name)
	db_vars := theme_db_vars(vars, tick_alloc())
	if !db_saved(theme_create_tx(free_name, db_vars, guidelines), "Can't create theme") do return

	theme_reload()
	theme_name_edit()
}

@(private = "file")
theme_create_tx :: proc(
	name: string,
	vars: []db.Theme_Var,
	guidelines: string,
) -> (
	err: db.Error,
) {
	db.begin() or_return
	defer if err != nil do db.rollback()

	theme_id := db.theme_create(name, vars, guidelines) or_return
	db.project_set_theme(app.project.id, theme_id) or_return
	db.project_touch(app.project.id) or_return
	return db.commit()
}

theme_name_edit :: proc() {
	vars := app_theme()
	if vars == nil do return

	theme_panel.naming = true
	theme_panel.naming_started = false
	strings.builder_reset(&theme_panel.name_field)
	strings.write_string(&theme_panel.name_field, vars.name)
}

@(private = "file")
theme_name_save :: proc(typed: string) {
	name := strings.trim_space(typed)
	if name == "" || name == app_theme().name do return

	theme_id := app.designs.theme_id
	other, err := db.theme_named(name, tick_alloc())
	if err == nil && other.id != theme_id {
		toast(tprintf("There's already a theme called %s", other.name))
		return
	}

	if !db_saved(db.theme_rename(theme_id, name), "Can't rename the theme") do return
	load_theme(app.designs)
	theme_stale_mark()
}

theme_leave_dialog :: proc() {
	ui := dui_host.ui
	open := true
	discard: bool
	cancel: bool
	save: bool

	// Enter presses the last button, Save.
	if dui.dialog(ui, &open, {no_close = true, width = DIALOG_WIDTH, alert = true}) {
		if dui.row(ui, {height = dui.fixed(24), align = .Center}) {
			dk_label(tprintf("Save changes to %s?", dialog_state.name), {weight = .Semibold})
		}

		dui.gap(ui, 8)
		message := "You changed 1 value."
		count := theme_change_count()
		if count != 1 do message = tprintf("You changed %d values.", count)
		dk_text(message, {tone = .Muted, width = dui.grow()})

		dui.gap(ui, 24)
		if dui.row(ui, {width = dui.grow(), gap = 8, justify = .End}) {
			discard = dk_button("Discard", .Ghost, pad = 16)
			cancel = dk_button("Cancel", pad = 16)
			save = dk_button("Save", .Inverse, pad = 16)
		}
	}

	if discard {
		theme_draft_drop()
	} else if save {
		if !theme_draft_save() do return
	} else {
		if cancel || !open do close_dialog()
		return
	}

	close_dialog()
	theme_action_run()
}

inspector_tabs :: proc() {
	ui := dui_host.ui
	bar := dui.Box {
		width = dui.grow(),
		height = dui.fixed(48),
		padding = dui.pad(8, 0),
		gap = 4,
		align = .Center,
		border = theme.LINE_SUBTLE,
		border_sides = {bottom = hairline()},
	}
	if dui.row(ui, bar) {
		for tab in Inspector_Tab {
			text := "Theme"
			if tab == .Design do text = "Design"

			tab_id := dui.make_id(ui, #location(), u64(tab))
			result := dui.interact(ui, tab_id)
			if dk_press(result) do theme_panel.tab = tab

			selected := theme_panel.tab == tab
			tab_fill: Color
			label_tone := look.Tone.Muted
			if selected {
				tab_fill = theme.SELECTED
				label_tone = .Ink
			}

			tab_box := dui.Box {
				height    = dui.fixed(30),
				dir       = .Row,
				padding   = dui.pad(10, 0),
				gap       = 6,
				align     = .Center,
				justify   = .Center,
				radius    = theme.RADIUS_MD,
				fill      = tab_fill,
				clickable = true,
				cursor    = .Pointer,
				role      = .Tab,
				label     = text,
			}
			dui.enter_node(ui, tab_id, tab_box)
			dk_label(text, {variant = .Compact, weight = .Semibold, tone = label_tone})
			if tab == .Theme && !selected && theme_change_count() > 0 do changed_dot()
			dui.leave(ui)
		}

		_ = dui.leaf(ui, {width = dui.grow()})
		if vars := app_theme(); vars != nil && theme_panel.tab == .Design {
			draw_dots(theme_dots(vars, false))
			dk_label(vars.name, {variant = .Compact, tone = .Muted})
		}
	}
}

theme_tab :: proc() {
	ui := dui_host.ui
	vars := app_theme()
	if dui.column(ui, {width = dui.grow(), padding = dui.all(12), gap = 8}) {
		if theme_panel.naming && vars != nil {
			theme_name_field(vars)
		} else {
			theme_picker(vars)
		}

		if vars != nil {
			if dui.row(ui, {width = dui.grow()}) {
				mode_idx := int(theme_panel.dark)
				dui.segmented(ui, &mode_idx, {"Light", "Dark"}, dk_segments())

				picked_dark := mode_idx == 1
				if picked_dark != theme_panel.dark {
					theme_panel.dark = picked_dark
					color_picker_close()
				}
			}
		}
	}

	if vars == nil do return

	for group, group_idx in TOKEN_GROUPS {
		present := false
		for name in group.names {
			if name in vars.vars do present = true
		}
		if !present do continue

		if token_section(group.name, u64(group_idx)) {
			if group.name == "Charts" {
				chart_strip(vars, theme_panel.dark)
				continue
			}
			for name, name_idx in group.names {
				if _, ok := vars.vars[name]; ok {
					theme_tab_color_row(vars, name, u64(name_idx))
				}
			}
		}
	}

	names := design.theme_names(vars, tick_alloc())
	for group_name, group_idx in OTHER_GROUPS {
		rows := make([dynamic]string, tick_alloc())
		for name in names {
			is_other_token := !is_color_token(name) && !is_shadow_setting(name)
			if is_other_token && other_group(name) == group_name {
				append(&rows, name)
			}
		}
		if len(rows) == 0 do continue

		if token_section(group_name, u64(100 + group_idx)) {
			if group_name == "Shadows" {
				shadow_strip(vars, theme_panel.dark)
				continue
			}
			for name, name_idx in rows {
				_, is_color := design.theme_color(vars, name, theme_panel.dark)
				if is_color {
					theme_tab_color_row(vars, name, u64(name_idx))
				} else {
					theme_tab_value_row(vars, name, u64(name_idx))
				}
			}
		}
	}

	if token_section("Guidelines for agents", 200) do theme_guidelines_field()
}

@(private = "file")
theme_picker :: proc(vars: ^design.Theme) {
	ui := dui_host.ui
	picker_id := dui.make_id(ui, #location())
	menu_id := dui.sub_id(picker_id, 1)
	result := dui.interact(ui, picker_id)
	picker_box := theme_picker_box()
	picker_box.clickable = true
	picker_box.cursor = .Pointer
	picker_box.role = .Button
	picker_box.label = "Choose theme"
	if result.hovered || dui.menu_open(ui, menu_id) {
		picker_box.border = theme.LINE
	}

	dui.enter_node(ui, picker_id, picker_box)
	if vars != nil {
		draw_dots(theme_dots(vars, false))
		dk_label(vars.name, {variant = .Compact, weight = .Semibold, width = dui.grow()})
	} else {
		dk_label("No theme", {variant = .Compact, tone = .Muted, width = dui.grow()})
	}
	dk_icon(.Chevron_Down, theme.MUTED, 12)
	dui.leave(ui)

	if dk_press(result) {
		theme_choices_load()
		dui.toggle_menu(ui, menu_id)
	}
	theme_menu(menu_id, picker_id)
}

@(private = "file")
theme_picker_box :: proc() -> dui.Box {
	return {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(32),
		padding = dui.pad(8, 0),
		gap = 8,
		align = .Center,
		radius = theme.RADIUS_MD,
		border_width = 1,
		fill = theme.SURFACE_RAISED,
	}
}

@(private = "file")
theme_name_field :: proc(vars: ^design.Theme) {
	ui := dui_host.ui
	box := theme_picker_box()
	box.border = theme.ACCENT
	if dui.row(ui, box) {
		draw_dots(theme_dots(vars, false))

		cancel := dui.key_pressed(ui, .Escape)
		field_id := dui.make_id(ui, #location())
		// As with the project's name: asked for until the field has it.
		if !theme_panel.naming_started do dui.focus(ui, field_id, prevent_scroll = true)

		style := dk_field_style(28, 0, bare = true)
		style.hover_fill = {}
		style.focus_fill = {}
		style.text = dui_text_style({variant = .Compact, weight = .Semibold})
		field := dui.Field {
			id              = field_id,
			width           = dui.grow(),
			style           = style,
			label           = "Theme name",
			select_on_focus = true,
		}
		result := dui.field(ui, &theme_panel.name_field, field)

		blurred := theme_panel.naming_started && !result.focused
		if result.focused do theme_panel.naming_started = true
		if result.submitted || blurred || cancel {
			theme_panel.naming = false
			if !cancel do theme_name_save(strings.to_string(theme_panel.name_field))
		}
	}
}

@(private = "file")
theme_guidelines_field :: proc() {
	style := new_clone(dui_host.ui.styles.field, tick_alloc())
	style.padding = dui.pad(10, 8)
	style.radius = theme.RADIUS_MD
	style.border_width = 1
	style.fill = theme.SURFACE_RAISED
	style.hover_fill = {}
	style.focus_fill = {}
	style.border = {}
	style.hover_border = theme.LINE
	style.focus_border = theme.ACCENT
	style.text = dui_text_style({variant = .Compact})

	guidelines := theme_guidelines()
	typed, done := dk_field(
		guidelines,
		{
			name = "theme-guidelines",
			multiline = true,
			rows = 3,
			max_rows = 12,
			label = "Guidelines for agents",
			placeholder = "One guideline per line.",
			look = style,
			revision = theme_panel.guidelines_revision,
		},
	)
	if done && typed != guidelines do theme_guidelines_set(typed)
}

theme_save_bar :: proc(change_count: int) {
	ui := dui_host.ui
	count_text := "1 change"
	if change_count != 1 do count_text = tprintf("%d changes", change_count)

	bar := dui.Box {
		width = dui.grow(),
		height = dui.fixed(THEME_SAVE_BAR_H),
		padding = {left = 20, right = 12},
		gap = 4,
		align = .Center,
		fill = theme.SURFACE_RAISED,
		border = theme.LINE,
		border_sides = {top = hairline()},
		role = .Status,
		label = count_text,
	}
	if dui.row(ui, bar) {
		dk_label(count_text, {variant = .Compact, tone = .Secondary, width = dui.grow()})

		if dk_button("Discard", .Ghost, height = 28) do theme_draft_drop()
		if dk_button("Save", .Inverse, height = 28) do theme_draft_save()
	}
}

changed_dot :: proc(loc := #caller_location) {
	dot := dui.Box {
		width  = dui.fixed(6),
		height = dui.fixed(6),
		radius = 3,
		fill   = theme.ACCENT,
	}
	_ = dui.leaf(dui_host.ui, dot, loc)
}

// theme_row opens a value's row and says whether it was pressed, and where it is. dui.leave
// closes it.
@(private = "file")
theme_row :: proc(
	label: string,
	box: dui.Box,
	selected: bool,
	loc := #caller_location,
) -> (
	pressed: bool,
	anchor: Rect,
) {
	ui := dui_host.ui
	id := dui.make_id(ui, loc, box.key)
	result := dui.interact(ui, id)
	if previous, ok := dui.prev_get(ui, id); ok {
		anchor = dui_rect(previous.rect)
	}

	row := box
	row.clickable = true
	row.cursor = .Pointer
	row.role = .Button
	row.label = tprintf("Change %s", label)
	row.border_width = 1
	if selected {
		row.border = theme.ACCENT
		if row.fill.a == 0 do row.fill = theme.ACCENT_SOFT
	} else if row.fill.a == 0 {
		row.hover = {
			fill = theme.SURFACE_RAISED,
		}
	} else {
		row.hover = {
			border = theme.MUTED,
		}
	}
	dui.enter_node(ui, id, row)

	return dk_press(result), anchor
}

@(private = "file")
theme_color_pick :: proc(name: string, color: Color, anchor: Rect) {
	theme_editor.pop = .None
	color_picker_toggle(.Theme_Var, "", name, name, color, anchor)
}

SHADOW_LEVELS := [?][2]string {
	{"shadow-2xs", "2xs"},
	{"shadow-xs", "xs"},
	{"shadow-sm", "sm"},
	{"shadow", "base"},
	{"shadow-md", "md"},
	{"shadow-lg", "lg"},
	{"shadow-xl", "xl"},
	{"shadow-2xl", "2xl"},
}

SHADOW_SETTINGS :: [?]string{"shadow-color", "shadow-strength", "shadow-softness"}

is_shadow_setting :: proc(name: string) -> bool {
	for setting in SHADOW_SETTINGS {
		if name == setting do return true
	}
	return false
}

Shadow_Paint :: struct {
	layers: [6]design.Shadow,
	count:  int,
	fill:   Color,
	line:   Color,
	radius: f32,
}

theme_shadow :: proc(vars: ^design.Theme, name: string, dark: bool) -> Shadow_Paint {
	paint: Shadow_Paint
	value, found := design.theme_value(vars, name, dark)
	if !found do return paint

	resolved, _, ok := design.substitute_vars(value, vars, dark)
	if !ok do return paint

	context.allocator = tick_alloc()
	shadows, _, parsed := design.parse_shadows(resolved, {font_size = 16}, {a = 255})
	if !parsed do return paint

	for shadow in shadows {
		if paint.count == len(paint.layers) do break

		if !shadow.inset {
			paint.layers[paint.count] = shadow
			paint.count += 1
		}
	}

	return paint
}

shadow_paint :: proc(box: Rect, raw: rawptr) {
	paint := (^Shadow_Paint)(raw)
	for layer in paint.layers[:paint.count] {
		spread := f32(layer.spread)
		area := Rect{box.x - spread, box.y - spread, box.w + 2 * spread, box.h + 2 * spread}
		color := Color{layer.color.r, layer.color.g, layer.color.b, layer.color.a}
		offset := [2]f32{f32(layer.x), f32(layer.y)}
		layer_radius := max(paint.radius + spread, 0)
		look.paint_shadow(area, {offset, f32(layer.blur), color}, layer_radius)
	}

	look.paint_rect(box, paint.fill, paint.radius)
	if paint.line.a > 0 {
		look.paint_stroke(box, paint.line, paint.radius)
	}
}

@(deferred_out = theme_end)
shadow_box :: proc(box: dui.Box, paint: Shadow_Paint, loc := #caller_location) -> bool {
	ui := dui_host.ui
	dui.enter(ui, box, loc)

	paint_copy := new_clone(paint, tick_alloc())
	dk_background(dui.current_node(ui), shadow_paint, paint_copy)

	return true
}

theme_tone :: proc(vars: ^design.Theme, name: string, dark: bool) -> Color {
	color, _ := design.theme_color(vars, name, dark)
	return {color.r, color.g, color.b, color.a}
}

CHART_COUNT :: 5

chart_strip :: proc(vars: ^design.Theme, dark: bool) {
	ui := dui_host.ui
	strip := dui.Box {
		width = dui.grow(),
		padding = {left = 4, right = 4, top = 4, bottom = 2},
		gap = 6,
	}
	if dui.row(ui, strip) {
		for chart_number in 1 ..= CHART_COUNT {
			name := tprintf("chart-%d", chart_number)
			if name not_in vars.vars do continue

			if dui.column(
				ui,
				{width = dui.grow(), gap = 4, align = .Center, key = u64(chart_number)},
			) {
				bar := dui.Box {
					width  = dui.grow(),
					height = dui.fixed(22),
					radius = 5,
					fill   = theme_tone(vars, name, dark),
				}
				pressed, anchor := theme_row(name, bar, picker_targets(.Theme_Var, "", name))
				dui.leave(ui)
				if pressed do theme_color_pick(name, bar.fill, anchor)

				if dui.row(ui, {gap = 4, align = .Center}) {
					dk_label(
						tprintf("%d", chart_number),
						{family = MONO_FONT, variant = .Label, tone = .Muted},
					)
					if theme_value_changed(name) do changed_dot()
				}
			}
		}
	}
}

shadow_strip :: proc(vars: ^design.Theme, dark: bool) {
	ui := dui_host.ui
	backdrop := theme_tone(vars, "muted", dark)
	card := theme_tone(vars, "card", dark)

	strip := dui.Box {
		dir = .Row,
		width = dui.grow(),
		padding = {left = 10, right = 10, top = 10, bottom = 6},
		radius = 8,
		fill = backdrop,
	}
	pressed, anchor := theme_row("shadows", strip, editor_pop_is(.Shadows))

	for level, level_idx in SHADOW_LEVELS {
		if dui.column(ui, {width = dui.grow(), gap = 6, align = .Center, key = u64(level_idx)}) {
			paint := theme_shadow(vars, level[0], dark)
			paint.fill = card
			paint.radius = 4

			if shadow_box({width = dui.fixed(22), height = dui.fixed(18)}, paint) {}
			dk_label(level[1], {family = MONO_FONT, size = 10, variant = .Label, tone = .Muted})
		}
	}
	dui.leave(ui)
	if pressed do editor_pop_toggle(.Shadows, anchor, "shadow")
}

font_family_of :: proc(value: string) -> string {
	first := value
	if comma := strings.index_byte(value, ','); comma >= 0 {
		first = value[:comma]
	}

	trimmed := strings.trim_space(first)
	return strings.trim(trimmed, "'\"")
}

theme_tab_value_row :: proc(vars: ^design.Theme, name: string, key: u64) {
	ui := dui_host.ui
	value, _ := design.theme_value(vars, name, theme_panel.dark)
	shown := value
	if strings.has_prefix(name, "font-") {
		shown = font_family_of(value)
	} else if name == "radius" {
		resolved, _, _ := design.substitute_vars(value, vars, theme_panel.dark)
		if px, ok := design.lengths_px({font_size = 16}, resolved); ok {
			shown = tprintf("%spx", format_num(px))
		}
	}

	is_font := strings.has_prefix(name, "font-")
	pop := Editor_Pop.Text
	pop_var := name
	switch {
	case is_font:
		pop = .Font
	case strings.has_prefix(name, "radius"):
		pop = .Corners
		if strings.contains(value, "var(--radius)") do pop_var = "radius"
	case name == "spacing":
		pop = .Spacing
	case name == "tracking-normal":
		pop = .Tracking
	}

	selected := editor_pop_is(pop) && theme_editor.pop_var == name
	if is_font do selected = font_picker_targets(name, .Theme_Var)

	row := dui.Box {
		dir     = .Row,
		width   = dui.grow(),
		height  = dui.fixed(30),
		padding = dui.pad(8, 0),
		gap     = 10,
		align   = .Center,
		radius  = theme.RADIUS_MD,
		key     = key,
	}
	pressed, anchor := theme_row(name, row, selected)

	icon_cell := dui.Box {
		width   = dui.fixed(28),
		align   = .Center,
		justify = .Center,
	}

	switch {
	case strings.has_prefix(name, "font-"):
		chip := icon_cell
		chip.height = dui.fixed(22)
		chip.radius = 5
		chip.fill = theme.SURFACE_RAISED
		if dui.column(ui, chip) {
			dk_label("Aa", {family = font_family_of(value), variant = .Compact})
		}
	case name == "radius":
		if dui.column(ui, icon_cell) {
			dk_icon(.Radius, theme.INK_SECONDARY, 16)
		}
	case strings.has_prefix(name, "spacing"):
		if dui.column(ui, icon_cell) {
			dk_icon(.Move_Horizontal, theme.MUTED, 16)
		}
	case strings.has_prefix(name, "tracking"):
		if dui.column(ui, icon_cell) {
			dk_label("Aa", {variant = .Compact, tone = .Muted})
		}
	}

	dk_label(name, {variant = .Compact, width = dui.grow()})
	if theme_value_changed(name) do changed_dot()
	dk_label(shown, {family = MONO_FONT, variant = .Label, tone = .Muted})
	dui.leave(ui)

	if !pressed do return
	if is_font {
		theme_font_pick(name, anchor)
	} else {
		editor_pop_toggle(pop, anchor, pop_var)
	}
}

@(deferred_out = theme_end)
token_section :: proc(label: string, key: u64, loc := #caller_location) -> bool {
	ui := dui_host.ui
	box := dui.Box {
		width = dui.grow(),
		padding = {left = 12, right = 12, top = 10, bottom = 10},
		gap = 2,
		border = theme.LINE_SUBTLE,
		border_sides = {top = hairline()},
		key = key,
	}
	dui.enter(ui, box, loc)

	heading := dui.Box {
		width   = dui.grow(),
		height  = dui.fixed(22),
		padding = dui.pad(8, 0),
		gap     = 6,
		align   = .Center,
	}
	if dui.row(ui, heading) {
		dk_label(label, {variant = .Label, weight = .Semibold, tone = .Secondary})
		if label == "Shadows" && theme_shadows_changed() do changed_dot()
	}

	return true
}

theme_tab_color_row :: proc(vars: ^design.Theme, name: string, key: u64) {
	color, _ := design.theme_color(vars, name, theme_panel.dark)
	shown := Color{color.r, color.g, color.b, color.a}

	row := dui.Box {
		dir     = .Row,
		width   = dui.grow(),
		height  = dui.fixed(30),
		padding = dui.pad(8, 0),
		gap     = 10,
		align   = .Center,
		radius  = theme.RADIUS_MD,
		key     = key,
	}
	pressed, anchor := theme_row(name, row, picker_targets(.Theme_Var, "", name))
	token_swatch(shown)
	dk_label(name, {variant = .Compact, width = dui.grow()})
	if theme_value_changed(name) do changed_dot()
	dk_label(color_text(shown), {family = MONO_FONT, variant = .Label, tone = .Muted})
	dui.leave(dui_host.ui)

	if pressed do theme_color_pick(name, shown, anchor)
}

theme_menu :: proc(menu_id, anchor: dui.Id) {
	ui := dui_host.ui
	picked: Maybe(Theme_Choice)
	if dui.menu(ui, {}, {id = menu_id, anchor = anchor, width = 268}) {
		current := app.designs.theme_id

		dui.menu_label(ui, "Your themes")
		for choice in theme_panel.choices {
			if choice.preset < 0 && theme_choice_row(choice, choice.id == current) {
				picked = choice
			}
		}

		dui.menu_label(ui, "Presets")
		for choice in theme_panel.choices {
			if choice.preset >= 0 && theme_choice_row(choice, false) {
				picked = choice
			}
		}

		dui.menu_separator(ui)
		if vars := app_theme(); vars != nil {
			rename_label := tprintf("Rename %s", vars.name)
			if dui.menu_item(ui, rename_label, {icon_svg = look.ICON_SVG[.Pencil]}) {
				theme_name_edit()
			}
			duplicate_label := tprintf("Duplicate %s", vars.name)
			if dui.menu_item(ui, duplicate_label, {icon_svg = look.ICON_SVG[.Copy]}) {
				theme_action_start(.Duplicate)
			}
		}
		if dui.menu_item(ui, "New theme", {icon_svg = look.ICON_SVG[.Plus]}) {
			theme_action_start(.New)
		}
		if dui.menu_item(ui, "Paste CSS variables", {icon_svg = look.ICON_SVG[.Clipboard]}) {
			theme_action_start(.Paste)
		}
	}

	if choice, ok := picked.?; ok {
		theme_action_start(.Use, choice)
	}
}

menu_heading :: proc(text: string, loc := #caller_location) {
	heading := dui.Box {
		width = dui.grow(),
		padding = {left = 8, right = 8, top = 8, bottom = 2},
	}
	if dui.row(dui_host.ui, heading, loc) {
		dk_label(text, {variant = .Label, tone = .Muted})
	}
}

theme_choice_row :: proc(choice: Theme_Choice, checked: bool) -> bool {
	ui := dui_host.ui
	key := u64(choice.id) * 16 + u64(choice.preset + 1)

	pressed := dui.menu_item_begin(ui, choice.name, {checked = checked, key = key})
	draw_dots(choice.dots)
	dui.menu_item_text(ui)
	dui.menu_item_end(ui)

	return pressed && !checked
}

frame_theme_section :: proc(frame: ^Design) {
	ui := dui_host.ui
	vars := app_theme()
	if vars == nil do return

	if section("Theme") {
		name_row := dui.Box {
			dir     = .Row,
			width   = dui.grow(),
			height  = dui.fixed(ROW_H),
			padding = dui.pad(8, 0),
			gap     = 8,
			align   = .Center,
			radius  = theme.RADIUS_MD,
			fill    = theme.SURFACE_RAISED,
		}
		if dui.row(ui, name_row) {
			draw_dots(theme_dots(vars, frame.doc.dark))
			dk_label(vars.name, {variant = .Compact, width = dui.grow()})
		}

		if dui.row(ui, {width = dui.grow(), gap = 8, align = .Center}) {
			dk_label("Mode", {variant = .Label, tone = .Muted, width = dui.fixed(56)})

			mode_idx := int(frame.doc.dark)
			dui.segmented(ui, &mode_idx, {"Light", "Dark"}, dk_segments())

			picked_dark := mode_idx == 1
			if picked_dark != frame.doc.dark {
				set_frame_mode(frame.id, picked_dark)
			}
		}
	}
}

set_frame_mode :: proc(frame_id: i64, dark: bool) {
	tx_begin()

	frame := editing(frame_id)
	if frame != nil {
		doc, err := design.set_mode(frame.doc, dark)
		edited(frame, doc, err)
	}

	tx_commit()
}

BACKGROUND_PROPS := [?]string{"background", "background-color"}
BORDER_PROPS := [?]string{"border", "border-color"}
COLOR_PROPS := [?]string{"color"}

token_props :: proc(prop: string) -> []string {
	switch prop {
	case "background":
		return BACKGROUND_PROPS[:]
	case "border-color":
		return BORDER_PROPS[:]
	}
	return COLOR_PROPS[:]
}

current_token :: proc(id, prop: string) -> string {
	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil || app_theme() == nil {
		return ""
	}

	return design.style_token(frame.doc, id, ..token_props(prop))
}

Token_List :: struct {
	name:  string,
	names: []string,
}

FILL_TOKENS := [?]Token_List {
	{"Brand", {"primary", "secondary", "accent"}},
	{"Surfaces", {"background", "card", "popover", "muted"}},
	{"Feedback", {"destructive"}},
}

STROKE_TOKENS := [?]Token_List {
	{"Lines", {"border", "input", "ring"}},
	{"Brand", {"primary", "secondary", "accent"}},
	{"Feedback", {"destructive"}},
}

TEXT_TOKENS := [?]Token_List {
	{"Text", {"foreground", "muted-foreground", "card-foreground", "popover-foreground"}},
	{
		"On colour",
		{
			"primary-foreground",
			"secondary-foreground",
			"accent-foreground",
			"destructive-foreground",
		},
	},
	{"Brand", {"primary", "destructive"}},
}

token_lists :: proc(prop: string) -> []Token_List {
	switch prop {
	case "background":
		return FILL_TOKENS[:]
	case "border-color":
		return STROKE_TOKENS[:]
	}
	return TEXT_TOKENS[:]
}

node_has_stroke :: proc(id: string) -> bool {
	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil do return false

	#partial switch layer in node_of(frame, id) {
	case ^design.Box:
		_, ok := layer.stroke.?
		return ok
	case ^design.Rect:
		_, ok := layer.stroke.?
		return ok
	case ^design.Image:
		_, ok := layer.stroke.?
		return ok
	}
	return false
}

set_token :: proc(id, prop, name: string) {
	value := tprintf("var(--%s)", name)
	if prop == "border-color" && !node_has_stroke(id) {
		border := tprintf("1px solid %s", value)
		set_css(id, "border", border)
		return
	}

	set_css(id, prop, value)
}

picker_theme_list :: proc() {
	ui := dui_host.ui
	vars := app_theme()
	if vars == nil do return

	frame := find_design(app.designs, frame_of_node(picker.id))
	dark := frame != nil && frame.doc.dark
	current := current_token(picker.id, picker.prop)
	_, has_value := current_color(picker.id, picker.prop)

	if dui.column(ui, {width = dui.grow()}) {
		if picker.prop != "color" && has_value {
			if token_row("None", {}, false, true, 0) {
				cleared_prop := "border"
				if picker.prop == "background" do cleared_prop = "background"
				set_css(picker.id, cleared_prop, "")
				color_picker_close()
			}
		}

		for list, list_idx in token_lists(picker.prop) {
			shown := false
			for name in list.names {
				if name in vars.vars {
					shown = true
				}
			}
			if !shown do continue

			menu_heading(list.name)
			for name, name_idx in list.names {
				color, ok := design.theme_color(vars, name, dark)
				if !ok do continue

				swatch := Color{color.r, color.g, color.b, color.a}
				row_key := u64(list_idx * 32 + name_idx + 1)
				if token_row(name, swatch, name == current, false, row_key) {
					set_token(picker.id, picker.prop, name)
					color_picker_close()
				}
			}
		}
	}

	dk_rule()
	if edit_theme_row() {
		color_picker_close()
		theme_panel.tab = .Theme
	}
}

edit_theme_row :: proc() -> bool {
	ui := dui_host.ui
	row_id := dui.make_id(ui, #location())
	result := dui.interact(ui, row_id)

	row_fill: Color
	if result.hovered do row_fill = theme.FILL_STRONG

	row := dui.Box {
		dir       = .Row,
		width     = dui.grow(),
		height    = dui.fixed(32),
		padding   = dui.pad(8, 0),
		gap       = 10,
		align     = .Center,
		radius    = 6,
		fill      = row_fill,
		clickable = true,
		cursor    = .Pointer,
		role      = .Menu_Item,
		label     = "Edit theme",
	}
	dui.enter_node(ui, row_id, row)
	dk_icon(.Pencil, theme.MUTED, 16)
	dk_label("Edit theme", {width = dui.grow()})
	dui.leave(ui)

	return result.clicked
}

token_row :: proc(name: string, color: Color, selected, none: bool, key: u64) -> bool {
	ui := dui_host.ui
	row_id := dui.make_id(ui, #location(), key)
	result := dui.interact(ui, row_id)

	row := dui.Box {
		dir       = .Row,
		width     = dui.grow(),
		height    = dui.fixed(30),
		padding   = dui.pad(8, 0),
		gap       = 10,
		align     = .Center,
		radius    = 6,
		clickable = true,
		cursor    = .Pointer,
		role      = .Menu_Item,
		label     = name,
	}
	if selected {
		row.fill = theme.ACCENT_SOFT
	} else if result.hovered {
		row.fill = theme.FILL_STRONG
	}

	dui.enter_node(ui, row_id, row)
	if none {
		dk_icon(.Square_Dashed, theme.MUTED, 14)
		dk_label(name, {variant = .Compact, tone = .Muted, width = dui.grow()})
	} else {
		token_swatch(color)
		dk_label(name, {variant = .Compact, width = dui.grow()})
		dk_label(color_text(color), {family = MONO_FONT, variant = .Label, tone = .Muted})
	}
	dui.leave(ui)

	return result.clicked
}

current_color :: proc(id, prop: string) -> (Color, bool) {
	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil do return {}, false

	node := node_of(frame, id)
	if node == nil do return {}, false

	switch prop {
	case "color":
		if text, ok := node.(^design.Text); ok {
			text_color := text.typography.color
			return {text_color.r, text_color.g, text_color.b, text_color.a}, true
		}
	case "background":
		if box, ok := node.(^design.Box); ok {
			if solid, is_solid := box.fill.(design.Solid); is_solid {
				fill_color := solid.color
				return {fill_color.r, fill_color.g, fill_color.b, fill_color.a}, true
			}
		}
	case "border-color":
		if box, ok := node.(^design.Box); ok {
			if stroke, has := box.stroke.?; has {
				stroke_color := stroke.color
				return {stroke_color.r, stroke_color.g, stroke_color.b, stroke_color.a}, true
			}
		}
	}

	return {0, 0, 0, 255}, false
}

platform_clipboard :: proc() -> string {
	return clipboard_get(tick_alloc())
}

color_text :: proc(color: Color) -> string {
	if color.a == 255 {
		return tprintf("#%s", hex_text(color))
	}

	return tprintf("#%s %s", hex_text(color), alpha_text(color.a))
}

luminance :: proc(color: Color) -> f32 {
	return (0.2126 * f32(color.r) + 0.7152 * f32(color.g) + 0.0722 * f32(color.b)) / 255
}

readable_on :: proc(fill, backdrop, first, second: Color) -> Color {
	alpha := f32(fill.a) / 255
	seen := luminance(fill) * alpha + luminance(backdrop) * (1 - alpha)

	first_contrast := abs(luminance(first) - seen)
	second_contrast := abs(luminance(second) - seen)
	if first_contrast >= second_contrast do return first

	return second
}

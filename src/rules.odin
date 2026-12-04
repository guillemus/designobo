package designobo

import "app:db"
import "app:look"
import "app:theme"
import "core:strings"
import "core:unicode/utf8"
import "libs:dui"

// The Rules tab: what agents follow in this project and on this page, edited in a modal.

Rules_Scope :: enum u8 {
	Project,
	Page,
}

Rules :: struct {
	project, page: i64,
	version:       i64,
	text:          [Rules_Scope]string,
	text_mem:      [Rules_Scope]Swap,
	about:         [Rules_Scope]string,
	about_mem:     [Rules_Scope]Swap,
	editing:       bool,
	tab:           Rules_Scope,
	opened:        u64,
}

rules: Rules

@(private = "file")
RULES_EDITOR_W :: 720

@(private = "file")
RULES_PREVIEW_LINES :: 3

@(private = "file")
RULES_HOVER :: 0.12

@(private = "file")
RULES_HINT := [Rules_Scope]string {
	.Project = "Where components live, how screens are named…",
	.Page    = "How this page is laid out, where new frames go…",
}

@(private = "file")
RULES_HELP := [Rules_Scope]string {
	.Project = "Rules the agent follows in this project.",
	.Page    = "Rules the agent follows on this page.",
}

@(private = "file")
ABOUT_HINT := [Rules_Scope]string {
	.Project = "What goes in this project, in one line",
	.Page    = "What goes on this page, in one line",
}

@(private = "file")
RULES_TITLE := [Rules_Scope]string {
	.Project = "Project",
	.Page    = "This page",
}

// Reads the rules again when the project or page changes, or something outside wrote to the db.
@(private = "file")
rules_load :: proc() {
	if rules.project == app.project.id &&
	   rules.page == app.page &&
	   rules.version == app.db_version {
		return
	}

	rules.project = app.project.id
	rules.page = app.page
	rules.version = app.db_version
	rules.text[.Project] = db.project_rules(app.project.id, swap(&rules.text_mem[.Project]))
	rules.text[.Page] = db.page_rules(app.page, swap(&rules.text_mem[.Page]))
	rules.about[.Project] = db.project_description(
		app.project.id,
		swap(&rules.about_mem[.Project]),
	)
	rules.about[.Page] = db.page_description(app.page, swap(&rules.about_mem[.Page]))
}

rules_list :: proc() {
	ui := dui_host.ui
	rules_load()

	if dui.scroll(ui, {width = dui.grow(), height = dui.grow()}, keys = .None) {
		list := dui.Box {
			dir = .Column,
			width = dui.grow(),
			padding = {left = 8, right = 8, top = 12, bottom = 12},
			gap = 16,
		}
		if dui.column(ui, list) {
			page_name := ""
			for page in app.pages {
				if page.id == app.page do page_name = page.name
			}
			rules_field(.Project, app.project.name)
			rules_field(.Page, page_name)
		}
	}
}

@(private = "file")
rules_field :: proc(scope: Rules_Scope, name: string) {
	ui := dui_host.ui
	id := dui.make_id(ui, #location(), u64(scope))
	result := dui.interact(ui, id)
	if dk_press(result) do rules_open(scope)

	field := dui.Box {
		dir       = .Column,
		width     = dui.grow(),
		gap       = 8,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = tprintf("Edit %s rules", strings.to_lower(RULES_TITLE[scope], tick_alloc())),
	}
	dui.enter_node(ui, id, field)

	head := dui.Box {
		width   = dui.grow(),
		height  = dui.fixed(20),
		padding = dui.pad(4, 0),
		gap     = 6,
		align   = .Center,
	}
	if dui.row(ui, head) {
		icon := look.Icon.Folder
		if scope == .Page do icon = .File
		dk_icon(icon, theme.MUTED, 14)
		_ = dk_label(RULES_TITLE[scope], {variant = .Label, weight = .Semibold, tone = .Secondary})
		_ = dk_label(name, {variant = .Label, tone = .Muted, width = dui.grow()})
	}

	box := dui.Box {
		dir = .Column,
		width = dui.grow(),
		padding = dui.pad(10, 8),
		radius = theme.RADIUS_MD,
		fill = theme.SURFACE_RAISED,
		transition = {duration = RULES_HOVER, properties = {.Colors}},
	}
	if result.hovered do box.fill = theme.SURFACE_PRESSED
	if dui.column(ui, box) {
		text := strings.trim_space(rules.text[scope])
		if text == "" {
			_ = dk_text(RULES_HINT[scope], {variant = .Compact, tone = .Muted, width = dui.grow()})
		} else {
			shown := 0
			for line in strings.split_lines_iterator(&text) {
				if shown == RULES_PREVIEW_LINES do break
				_ = dk_label(line, {variant = .Compact, width = dui.grow(), key = shown})
				shown += 1
			}
		}
	}

	dui.leave(ui)
}

rules_open :: proc(scope: Rules_Scope) {
	rules_load()
	rules.editing = true
	rules.tab = scope
	rules.opened = clock.ticks
}

// No buttons: what's typed is saved as it changes, and a click outside or Escape closes it.
rules_editor :: proc() {
	if !rules.editing do return
	if app.screen != .Editor {
		rules.editing = false
		return
	}

	ui := dui_host.ui
	open := true
	style := new_clone(ui.styles.dialog, tick_alloc())
	style.panel.padding = {}
	content := dui.make_id(ui, #location())

	if dui.dialog(ui, &open, {no_close = true, width = RULES_EDITOR_W, style = style}) {
		body := dui.Box {
			dir = .Column,
			width = dui.grow(),
			padding = {left = 14, right = 24, top = 20, bottom = 24},
		}
		dui.enter_node(ui, content, body)

		if dui.row(ui, {width = dui.grow(), height = dui.fixed(28), gap = 2, align = .Center}) {
			for scope in Rules_Scope {
				rules_tab(scope)
			}
		}

		if dui.column(ui, {width = dui.grow(), padding = {left = 10}}) {
			scope := rules.tab
			dui.gap(ui, 16)
			about, about_done := dk_field(
				rules.about[scope],
				{
					name = tprintf("about-%v", scope),
					label = tprintf("%s description", RULES_TITLE[scope]),
					placeholder = ABOUT_HINT[scope],
					look = about_field_look(),
				},
			)
			if about_done do about_save(scope, about)

			dui.gap(ui, 20)
			_ = dk_text(RULES_HELP[scope], {size = 13, tone = .Secondary, width = dui.grow()})

			dui.gap(ui, 12)
			typed, done := dk_field(
				rules.text[scope],
				{
					name = tprintf("rules-%v", scope),
					multiline = true,
					rows = 14,
					max_rows = 14,
					label = tprintf("%s rules", RULES_TITLE[scope]),
					placeholder = RULES_HINT[scope],
					autofocus = true,
					look = rules_field_look(),
				},
			)
			if done && strings.trim_space(typed) != rules.text[scope] {
				rules_save(scope, typed)
			}
		}

		dui.leave(ui)
	}

	if !open || panel_pressed_outside(content, rules.opened) {
		rules.editing = false
	}
}

@(private = "file")
rules_field_look :: proc() -> ^dui.Field_Style {
	style := new_clone(dui_host.ui.styles.field, tick_alloc())
	style.padding = {
		left   = 14,
		right  = 14,
		top    = 12,
		bottom = 12,
	}
	style.gap = 8
	style.text = dui_text_style({size = 14})
	style.text.font = dui_family_font("", .Regular)
	style.fill = theme.CANVAS
	style.border = theme.LINE
	style.border_width = 1
	style.focus_border = theme.ACCENT
	return style
}

@(private = "file")
about_field_look :: proc() -> ^dui.Field_Style {
	style := rules_field_look()
	style.height = 40
	style.padding.top = 0
	style.padding.bottom = 0
	return style
}

@(private = "file")
rules_tab :: proc(scope: Rules_Scope) {
	ui := dui_host.ui
	id := dui.make_id(ui, #location(), u64(scope))
	result := dui.interact(ui, id)
	if dk_press(result) do rules.tab = scope

	active := rules.tab == scope
	box := dui.Box {
		height    = dui.fixed(ROW_H),
		padding   = dui.pad(10, 0),
		align     = .Center,
		justify   = .Center,
		radius    = theme.RADIUS_MD,
		clickable = true,
		cursor    = .Pointer,
		role      = .Tab,
		label     = RULES_TITLE[scope],
	}
	tone := look.Tone.Muted
	if active {
		box.fill = theme.SELECTED
		tone = .Ink
	} else if result.hovered {
		tone = .Secondary
	}
	dui.enter_node(ui, id, box)
	_ = dk_label(RULES_TITLE[scope], {variant = .Compact, weight = .Semibold, tone = tone})
	dui.leave(ui)
}

@(private = "file")
rules_save :: proc(scope: Rules_Scope, typed: string) {
	text := strings.trim_space(typed)
	switch scope {
	case .Project:
		db.set_project_rules(rules.project, text)
	case .Page:
		db.set_page_rules(rules.page, text)
	}
	db.project_touch(rules.project)
	rules.text[scope] = swap_clone(&rules.text_mem[scope], text)
}

// One line, cut at DESCRIPTION_MAX like the CLI refuses past it.
@(private = "file")
about_save :: proc(scope: Rules_Scope, typed: string) {
	text := strings.join(strings.fields(typed, tick_alloc()), " ", tick_alloc())
	if len(text) > DESCRIPTION_MAX {
		end := DESCRIPTION_MAX
		for end > 0 && !utf8.rune_start(text[end]) do end -= 1
		text = text[:end]
	}
	if text == rules.about[scope] do return

	switch scope {
	case .Project:
		db.set_project_description(rules.project, text)
	case .Page:
		db.set_page_description(rules.page, text)
	}
	db.project_touch(rules.project)
	rules.about[scope] = swap_clone(&rules.about_mem[scope], text)
}

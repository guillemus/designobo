package designobo

import "app:arena"
import "app:db"
import "app:look"
import "app:platform"
import "app:theme"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "libs:dui"

// ⌘K, from anywhere: one box to jump to any project or page of the database by typing a few letters
// of it, and to run the main commands. Results come in a section per kind. Frames aren't here:
// there are thousands, mostly named by agents, and they bury the rest. ⌘F is the same box for the
// open page's frames alone; the one picked is selected and zoomed to.

Palette_Scope :: enum {
	Everywhere, // ⌘K
	Frames, // ⌘F
}

Palette_Kind :: enum {
	Project,
	Page,
	Frame,
	Action,
}

Palette_Action :: enum {
	None,
	New_Project,
	Dashboard,
	Search_Frames,
	Onboarding,
	Settings,
	Shortcuts,
	About,
}

Palette_Item :: struct {
	kind:    Palette_Kind,
	label:   string,
	detail:  string, // also searched: a page's project, a lone page's name, a frame's section, a command's other names
	command: Command, // whose shortcut an action shows
	project: i64,
	page:    i64,
	frame:   i64,
	pages:   int, // in its project
	opened:  bool, // a page the user has opened
	action:  Palette_Action,
	score:   int,
}

Palette :: struct {
	open:       bool,
	scope:      Palette_Scope,
	opened_at:  f64,
	arena:      virtual.Arena,
	items:      [dynamic]Palette_Item, // everything there is, in the arena
	shown:      [dynamic]int, // what matches, a section after another, the best first in each
	selected:   int,
	last_query: string,
	mouse:      [2]f32,
	query:      strings.Builder,
	reveal:     bool,
}

palette_state: Palette

PALETTE_MAX :: 60

@(private = "file")
PALETTE_RECENT_PAGES :: 4

@(private = "file")
PALETTE_RECENT_PROJECTS :: 3

@(private = "file")
PALETTE_FADE_S :: 0.12

@(private = "file")
PALETTE_ROW_H :: f32(40)

@(private = "file")
PALETTE_HEADING_H :: f32(32)

palette_open :: proc(scope := Palette_Scope.Everywhere) {
	if palette_state.open && palette_state.scope == scope {
		return
	}

	// Going from one scope to the other doesn't fade in again.
	opened_at := clock.time
	if palette_state.open do opened_at = palette_state.opened_at

	arena.reset(&palette_state.arena)
	query := palette_state.query
	strings.builder_reset(&query)
	palette_state = {
		open      = true,
		scope     = scope,
		opened_at = opened_at,
		arena     = palette_state.arena,
		mouse     = platform.state.mouse,
		query     = query,
	}

	allocator := virtual.arena_allocator(&palette_state.arena)
	palette_state.items = make([dynamic]Palette_Item, allocator)
	palette_state.shown = make([dynamic]int, allocator)

	end_text_edit()
	switch scope {
	case .Everywhere:
		palette_load(allocator)
	case .Frames:
		palette_load_frames()
	}
	palette_filter("")
}

palette_close :: proc() {
	palette_state.last_query = ""
	palette_state.open = false
}

@(private = "file")
palette_load :: proc(allocator := context.allocator) {
	found_pages, _ := db.page_find(allocator)

	for project in db.project_list(allocator = allocator) or_else nil {
		project_item := Palette_Item {
			kind    = .Project,
			label   = project.name,
			project = project.id,
		}
		if project.name == "" do project_item.label = "Untitled project"

		for found_page in found_pages {
			if found_page.project != project.id do continue

			project_item.pages = found_page.pages
			if found_page.pages == 1 do project_item.detail = found_page.name
			break
		}

		append(&palette_state.items, project_item)
	}

	for found_page in found_pages {
		page_item := Palette_Item {
			kind    = .Page,
			label   = found_page.name,
			detail  = found_page.project_name,
			project = found_page.project,
			page    = found_page.page,
			pages   = found_page.pages,
			opened  = found_page.opened,
		}
		append(&palette_state.items, page_item)
	}

	actions := [?]Palette_Item {
		{label = "New project", action = .New_Project},
		{
			label = "All projects",
			detail = "dashboard",
			command = .All_Projects,
			action = .Dashboard,
		},
		{
			label = "Search frames",
			detail = "find",
			command = .Search_Frames,
			action = .Search_Frames,
		},
		{label = "Settings", detail = "license", command = .Settings, action = .Settings},
		{
			label = "Keyboard shortcuts",
			detail = "hotkeys keybindings",
			command = .Shortcuts,
			action = .Shortcuts,
		},
		{label = "Welcome and setup", action = .Onboarding},
		{label = "About Designobo", action = .About},
	}
	for action in actions {
		editor_only := action.action == .Dashboard || action.action == .Search_Frames
		if editor_only && app.screen != .Editor {
			continue
		}

		action_item := action
		action_item.kind = .Action
		append(&palette_state.items, action_item)
	}
}

// The open page's frames, the last changed first. Notes and sections aren't frames to look for, but
// a section's name finds the frames in it.
@(private = "file")
palette_load_frames :: proc() {
	frames := slice.clone(app.frames[:], tick_alloc())
	slice.stable_sort_by(frames, proc(a, b: ^Design) -> bool {
		return a.rev > b.rev
	})

	allocator := virtual.arena_allocator(&palette_state.arena)
	for frame in frames {
		if !is_design(frame) do continue

		frame_item := Palette_Item {
			kind    = .Frame,
			label   = strings.clone(frame.name, allocator),
			project = app.project.id,
			page    = app.page,
			frame   = frame.id,
		}
		parent := find_design(app.designs, frame.parent)
		if parent != nil && is_section(parent) {
			frame_item.detail = strings.clone(parent.name, allocator)
		}

		append(&palette_state.items, frame_item)
	}
}

// How well query matches: every word of it in the label, or else in where it is, the label's
// letters in order at worst. -1 for no match.
@(private = "file")
palette_score :: proc(item: Palette_Item, query: string) -> int {
	label := strings.to_lower(item.label, tick_alloc())
	detail := strings.to_lower(item.detail, tick_alloc())
	total := 0

	for word in strings.fields(query, tick_alloc()) {
		word_score := -1
		if label_at := strings.index(label, word); label_at >= 0 {
			word_score = 1000 - min(label_at, 100)

			if label_at == 0 {
				word_score += 500
			} else {
				before := label[label_at - 1]
				if before == ' ' || before == '-' {
					word_score += 300
				}
			}

			if len(word) == len(label) {
				word_score += 400
			}
		} else if strings.contains(detail, word) {
			word_score = 400
		} else if letters_score := subsequence(label, word); letters_score >= 0 {
			word_score = letters_score
		}

		if word_score < 0 do return -1

		total += word_score
	}

	return total
}

// Points for word's letters found in order in text, more when they run together or start words.
@(private = "file")
subsequence :: proc(text, word: string) -> int {
	score := 0
	search_from := 0
	previous_found := -2

	for i in 0 ..< len(word) {
		found := -1
		for j in search_from ..< len(text) {
			if text[j] == word[i] {
				found = j
				break
			}
		}

		if found < 0 do return -1

		score += 10
		if found == previous_found + 1 {
			score += 15
		}
		if found == 0 || text[found - 1] == ' ' {
			score += 20
		}

		previous_found = found
		search_from = found + 1
	}

	return score
}

@(private = "file")
palette_filter :: proc(query: string) {
	clear(&palette_state.shown)
	palette_state.selected = 0
	palette_state.reveal = true
	lower_query := strings.to_lower(strings.trim_space(query), tick_alloc())

	if lower_query == "" {
		switch palette_state.scope {
		case .Everywhere:
			palette_show_recent()
		case .Frames:
			for i in 0 ..< min(len(palette_state.items), PALETTE_MAX) {
				append(&palette_state.shown, i)
			}
		}
		return
	}

	for &item, i in palette_state.items {
		// A project's only page is the project itself.
		if item.kind == .Page && item.pages < 2 {
			continue
		}

		item.score = palette_score(item, lower_query)
		if item.score < 0 do continue

		// Projects first among equals, then what's in the open project.
		if item.kind == .Project {
			item.score += 50
		}
		if app.screen == .Editor && item.project == app.project.id {
			item.score += 30
		}

		append(&palette_state.shown, i)
	}

	by_score :: proc(a, b: int) -> bool {
		return palette_state.items[a].score > palette_state.items[b].score
	}

	// Stable, so the database's own order (last opened, edited or changed first) breaks ties.
	slice.stable_sort_by(palette_state.shown[:], by_score)

	if len(palette_state.shown) > PALETTE_MAX {
		resize(&palette_state.shown, PALETTE_MAX)
	}

	// The section with the best match goes first, so Enter opens that match.
	matches := slice.clone(palette_state.shown[:], tick_alloc())
	clear(&palette_state.shown)
	placed: bit_set[Palette_Kind]
	for best_match in matches {
		kind := palette_state.items[best_match].kind
		if kind in placed do continue

		placed += {kind}
		for item_index in matches {
			if palette_state.items[item_index].kind == kind {
				append(&palette_state.shown, item_index)
			}
		}
	}
}

// Nothing typed: the pages and projects the user would go back to, and the commands.
@(private = "file")
palette_show_recent :: proc() {
	in_editor := app.screen == .Editor

	page_count := 0
	for item, i in palette_state.items {
		is_open_page := in_editor && item.page == app.page
		if item.kind != .Page || !item.opened || is_open_page {
			continue
		}

		append(&palette_state.shown, i)
		page_count += 1
		if page_count == PALETTE_RECENT_PAGES do break
	}

	project_count := 0
	for item, i in palette_state.items {
		is_open_project := in_editor && item.project == app.project.id
		if item.kind != .Project || is_open_project {
			continue
		}

		append(&palette_state.shown, i)
		project_count += 1
		if project_count == PALETTE_RECENT_PROJECTS do break
	}

	for item, i in palette_state.items {
		if item.kind == .Action {
			append(&palette_state.shown, i)
		}
	}
}

// Whether a row is the first of its section, under the section's heading. Frames alone need none.
@(private = "file")
palette_starts_section :: proc(row: int) -> bool {
	if palette_state.scope == .Frames do return false
	if row == 0 do return true

	item := palette_state.items[palette_state.shown[row]]
	item_above := palette_state.items[palette_state.shown[row - 1]]
	return item.kind != item_above.kind
}

@(private = "file")
palette_heading :: proc(kind: Palette_Kind, row: int) {
	ui := dui_host.ui

	title: string
	switch kind {
	case .Project:
		title = "Projects"
	case .Page:
		title = "Pages"
		if palette_state.last_query == "" do title = "Recent pages"
	case .Frame:
		title = "Frames"
	case .Action:
		title = "Commands"
	}

	heading_id := dui.make_id(ui, #location(), u64(row))
	heading_box := dui.Box {
		width = dui.grow(),
		height = dui.fixed(PALETTE_HEADING_H),
		padding = {left = 10, bottom = 6},
		justify = .End,
	}
	dui.enter_node(ui, heading_id, heading_box)
	dk_label(title, {variant = .Label, weight = .Semibold, tone = .Muted})
	dui.leave(ui)

	// The first row brings its heading into view with it.
	if row == 0 && palette_state.selected == 0 && palette_state.reveal {
		ui.reveal = heading_id
		palette_state.reveal = false
	}
}

@(private = "file")
palette_go :: proc(item: Palette_Item) {
	palette_close()

	switch item.kind {
	case .Action:
		switch item.action {
		case .New_Project:
			new_project()
		case .Dashboard:
			open_dashboard()
		case .Search_Frames:
			palette_open(.Frames)
		case .Onboarding:
			open_onboarding()
		case .Settings:
			open_settings(.License)
		case .Shortcuts:
			open_settings(.Shortcuts)
		case .About:
			open_settings(.About)
		case .None:
		}

	case .Project:
		is_open_project := app.screen == .Editor && app.project.id == item.project
		if !is_open_project do open_project(item.project)

	case .Page:
		if app.screen == .Editor && app.project.id == item.project {
			if app.page != item.page {
				open_page(item.page)
			}
		} else {
			open_project(item.project, item.page)
		}

	case .Frame:
		// It may have been deleted from outside since the list was made.
		if find_design(app.designs, item.frame) == nil do return

		nav_leave()
		select_only(frame_key(item.frame))
		jump_to_frames(item.frame)
	}
}

// The scope whose shortcut was pressed. The dashboard has no frames to search, so no ⌘F.
@(private = "file")
palette_shortcut :: proc(pressed: proc(command: Command) -> bool) -> (Palette_Scope, bool) {
	if pressed(.Search) do return .Everywhere, true
	if app.screen == .Editor && pressed(.Search_Frames) do return .Frames, true

	return .Everywhere, false
}

// Where ⌘F looks: the open page's name, before the field.
@(private = "file")
palette_page_chip :: proc() {
	page_name := ""
	for page in app.pages {
		if page.id == app.page do page_name = page.name
	}

	chip := dui.Box {
		height  = dui.fixed(26),
		padding = dui.pad(9, 0),
		radius  = theme.RADIUS_MD,
		fill    = theme.SELECTED,
		align   = .Center,
	}
	if dui.row(dui_host.ui, chip) {
		dk_label(page_name, {weight = .Medium, width = dui.fit(0, 240)})
	}
}

palette :: proc() {
	ui := dui_host.ui
	if !palette_state.open {
		focus_free := ui.focus == 0 || ui.focus == canvas.id
		can_open :=
			focus_free && dialog_state.kind == .None && !rules.editing && app.screen != .Welcome
		if !can_open do return

		scope, scope_pressed := palette_shortcut(take_shortcut)
		if !scope_pressed do return

		// Built this tick too, so its field has focus by the next one.
		palette_open(scope)
		_ = shortcut_pressed(.Search)
		_ = shortcut_pressed(.Search_Frames)
	}

	// Keys before the field, which takes every plain key typed into it.
	if dui.key_pressed(ui, .Escape) {
		palette_close()
		return
	}

	// Its own shortcut closes it, the other one goes to the other scope.
	scope, scope_pressed := palette_shortcut(shortcut_pressed)
	if scope_pressed && scope == palette_state.scope {
		palette_close()
		return
	}
	if scope_pressed do palette_open(scope)

	shown_count := len(palette_state.shown)
	if dui.key_pressed(ui, .Down) && shown_count > 0 {
		palette_state.selected = (palette_state.selected + 1) % shown_count
		palette_state.reveal = true
	}
	if dui.key_pressed(ui, .Up) && shown_count > 0 {
		palette_state.selected = (palette_state.selected + shown_count - 1) % shown_count
		palette_state.reveal = true
	}

	if dui.key_pressed(ui, .Enter) && shown_count > 0 {
		selected_item_index := palette_state.shown[palette_state.selected]
		palette_go(palette_state.items[selected_item_index])
		return
	}

	appear := f32(min((clock.time - palette_state.opened_at) / PALETTE_FADE_S, 1))
	if appear < 1 do clock.busy = true

	layer_id := dui.make_id(ui, #location())
	clicked_outside := ui.pointer.pressed[.Left] && ui.hot == layer_id
	if clicked_outside && clock.time > palette_state.opened_at {
		palette_close()
		return
	}

	palette_w := min(f32(640), platform.state.w - 48)
	list_h := f32(max(shown_count, 1)) * PALETTE_ROW_H + 12
	for row in 0 ..< shown_count {
		if palette_starts_section(row) do list_h += PALETTE_HEADING_H
	}
	list_h = min(list_h, platform.state.h * 0.75)

	chosen_row := -1

	backdrop := dui.Layer_Options {
		anchor = {mode = .Fill},
		modal = true,
		autofocus = true,
		box = {
			fill = look.shade(theme.BLACK, u8(110 * appear)),
			align = .Center,
			padding = {top = platform.state.h * 0.14 - (1 - appear) * 8},
		},
	}
	dui.layer_begin(ui, layer_id, backdrop)
	defer dui.layer_end(ui)

	panel := dui.Box {
		width = dui.fixed(palette_w),
		fill = theme.SURFACE_RAISED,
		border = theme.LINE,
		border_width = 1,
		radius = 12,
		shadow = {color = look.shade(theme.BLACK, 130), offset = {0, 24}, blur = 64},
		clip = true,
	}
	hairline := 1 / look.pixel_ratio()
	if dui.column(ui, panel) {
		header := dui.Box {
			width = dui.grow(),
			height = dui.fixed(56 + hairline),
			padding = {left = 18, right = 16, bottom = hairline},
			border = theme.LINE,
			border_sides = {bottom = hairline},
			gap = 6,
			align = .Center,
			text = {
				font = dui_font(.Regular),
				size = theme.TYPE_EMPHASIS.size,
				line_height = theme.TYPE_EMPHASIS.line_height,
			},
		}
		if dui.row(ui, header) {
			dk_icon(.Search)
			placeholder := "Search projects and pages"
			if palette_state.scope == .Frames {
				placeholder = "Search frames"
				palette_page_chip()
			}

			field_options := dui.Field {
				label       = "Palette",
				placeholder = placeholder,
				width       = dui.grow(),
				style       = dk_field_style(36, 10, bare = true),
				autofocus   = true,
			}
			_ = dui.field(ui, &palette_state.query, field_options)
		}

		typed := strings.to_string(palette_state.query)
		if typed != palette_state.last_query {
			palette_state.last_query = strings.clone(
				typed,
				virtual.arena_allocator(&palette_state.arena),
			)
			palette_filter(typed)
			shown_count = len(palette_state.shown)
		}

		moved := platform.state.mouse != palette_state.mouse
		palette_state.mouse = platform.state.mouse

		list := dui.Box {
			width   = dui.grow(),
			height  = dui.fixed(list_h - 1),
			padding = dui.all(6),
		}
		if dui.scroll(ui, list) {
			if shown_count == 0 {
				if dui.column(
					ui,
					{height = dui.fixed(40), padding = {left = 14}, justify = .Center},
				) {
					nothing := "Nothing matches."
					if palette_state.last_query == "" do nothing = "No frames on this page."
					dk_text(nothing, {tone = .Muted})
				}
			}

			for item_index, row in palette_state.shown {
				item := palette_state.items[item_index]
				is_selected := row == palette_state.selected
				if palette_starts_section(row) do palette_heading(item.kind, row)

				row_id := dui.make_id(ui, #location(), u64(row))
				result := dui.interact(ui, row_id)
				if result.clicked do chosen_row = row
				if result.hovered && moved {
					palette_state.selected = row
					is_selected = true
				}
				if is_selected && palette_state.reveal {
					ui.reveal = row_id
					palette_state.reveal = false
				}

				row_box := dui.Box {
					dir = .Row,
					width = dui.grow(),
					height = dui.fixed(PALETTE_ROW_H),
					padding = {left = 10, right = 12},
					gap = 12,
					align = .Center,
					radius = 8,
					clickable = true,
					cursor = .Pointer,
					role = .Option,
					label = item.label,
				}
				if is_selected {
					row_box.fill = theme.ACCENT_SOFT
				}
				dui.enter_node(ui, row_id, row_box)

				icon := look.Icon.Chevron_Right
				if item.kind == .Project do icon = .Grid
				if item.kind == .Page do icon = .Folder
				if item.kind == .Frame do icon = .Frame

				icon_color := theme.MUTED
				label_tone := look.Tone.Secondary
				if is_selected {
					icon_color = theme.INK
					label_tone = .Ink
				}

				dk_icon(icon, icon_color)
				if item.kind == .Page {
					if dui.row(ui, {gap = 7, align = .Center}) {
						dk_label(
							item.detail,
							{tone = .Muted, width = dui.fit(0, palette_w * 0.45)},
						)
						_ = dk_text("/", {tone = .Muted, nowrap = true})
						dk_label(item.label, {weight = .Medium, tone = label_tone})
					}
				} else {
					dk_label(item.label, {weight = .Medium, tone = label_tone})
				}

				// A lone page's name only matters when it's what matched.
				searching := palette_state.last_query != ""
				shows_detail := item.kind == .Frame || (item.kind == .Project && searching)
				if shows_detail && item.detail != "" {
					dk_label(
						item.detail,
						{variant = .Label, tone = .Muted, width = dui.fit(0, palette_w * 0.45)},
					)
				}

				dui.spacer(ui)
				if item.kind == .Project {
					page_count := tprintf("%d pages", item.pages)
					if item.pages == 1 do page_count = "1 page"
					_ = dk_text(page_count, {variant = .Label, tone = .Muted, nowrap = true})
				}
				if keys := shortcut_text(item.command); keys != "" {
					dk_kbd(keys)
				}
				dui.leave(ui)
			}
		}
	}

	if chosen_row >= 0 {
		chosen_item_index := palette_state.shown[chosen_row]
		palette_go(palette_state.items[chosen_item_index])
	}
}

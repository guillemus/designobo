package designobo

import "arena"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "db"
import "platform"
import "theme"
import "ui"
import sdl "vendor:sdl3"

// ⌘K, from anywhere: one box to jump to any project, page or frame of the database by typing a
// few letters of it, and to run the main commands. Frames open on their page, selected and zoomed
// to.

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
	Focus,
	Fit,
	Onboarding,
	Settings,
	License,
	About,
}

Palette_Item :: struct {
	kind:    Palette_Kind,
	label:   string,
	detail:  string, // where it is: "Fidelity loop · Main"
	keys:    string, // an action's shortcut
	project: i64,
	page:    i64,
	frame:   i64,
	action:  Palette_Action,
	edited:  i64,
	score:   int,
}

Palette :: struct {
	open:       bool,
	opened_at:  f64,
	arena:      virtual.Arena,
	items:      [dynamic]Palette_Item, // everything there is, in the arena
	shown:      [dynamic]int, // what matches, best first
	selected:   int,
	last_query: string,
	mouse:      [2]f32,
}

palette_state: Palette

PALETTE_FIELD :: "palette-field"
PALETTE_MAX :: 60
PALETTE_LIST :: "palette-list"

@(private = "file")
PALETTE_RECENT_FRAMES :: 8

@(private = "file")
PALETTE_RECENT_PROJECTS :: 6

@(private = "file")
PALETTE_FADE_S :: 0.12

palette_open :: proc() {
	if palette_state.open {
		return
	}

	ui.close_menu()
	arena.reset(&palette_state.arena)
	palette_state = {
		open      = true,
		opened_at = ui.time,
		arena     = palette_state.arena,
		mouse     = platform.state.mouse,
	}

	allocator := virtual.arena_allocator(&palette_state.arena)
	palette_state.items = make([dynamic]Palette_Item, allocator)
	palette_state.shown = make([dynamic]int, allocator)

	end_text_edit()
	palette_load(allocator)
	ui.focus_field(PALETTE_FIELD, "")
	palette_filter("")
}

palette_close :: proc() {
	if ui.focused(PALETTE_FIELD) {
		ui.blur()
	}

	palette_state.last_query = ""
	palette_state.open = false
}

@(private = "file")
palette_load :: proc(allocator := context.allocator) {
	actions := [?]struct {
		label, keys: string,
		action:      Palette_Action,
		editor:      bool,
	} {
		{"New project", "⌘N", .New_Project, false},
		{"All projects", "⌘W", .Dashboard, true},
		{"Fit all frames", "⇧1", .Fit, true},
		{"Focus: hide the panels", "F", .Focus, true},
		{"Welcome and setup", "", .Onboarding, false},
		{"Settings", "⌘,", .Settings, false},
		{"License", "", .License, false},
		{"About Designobo", "", .About, false},
	}

	for action in actions {
		if action.editor && app.screen != .Editor {
			continue
		}

		action_item := Palette_Item {
			kind   = .Action,
			label  = action.label,
			keys   = action.keys,
			action = action.action,
		}
		append(&palette_state.items, action_item)
	}

	for project in db.list_projects(allocator = allocator) {
		label := project.name
		if label == "" {
			label = "Untitled project"
		}

		project_item := Palette_Item {
			kind    = .Project,
			label   = label,
			detail  = "Project",
			project = project.id,
			edited  = project.updated_at,
		}
		append(&palette_state.items, project_item)
	}

	for found_page in db.find_pages(allocator) {
		// A project's only page is the project itself.
		if found_page.pages < 2 {
			continue
		}

		page_item := Palette_Item {
			kind    = .Page,
			label   = found_page.name,
			detail  = found_page.project_name,
			page    = found_page.page,
			project = found_page.project,
			edited  = found_page.edited,
		}
		append(&palette_state.items, page_item)
	}

	for found_frame in db.find_frames(allocator) {
		detail := found_frame.project_name
		if found_frame.pages > 1 {
			detail = strings.concatenate({found_frame.project_name, " · ", found_frame.page_name}, allocator)
		}

		frame_item := Palette_Item {
			kind    = .Frame,
			label   = found_frame.name,
			detail  = detail,
			frame   = found_frame.frame,
			page    = found_frame.page,
			project = found_frame.project,
			edited  = found_frame.edited,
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
			} else if label[label_at - 1] == ' ' || label[label_at - 1] == '-' {
				word_score += 300
			}

			if len(word) == len(label) {
				word_score += 400
			}
		} else if strings.contains(detail, word) {
			word_score = 400
		} else if letters_score := subsequence(label, word); letters_score >= 0 {
			word_score = letters_score
		}

		if word_score < 0 {
			return -1
		}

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

		if found < 0 {
			return -1
		}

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
	ui.scroll_reset(ui.id(PALETTE_LIST))
	lower_query := strings.to_lower(strings.trim_space(query), tick_alloc())

	if lower_query == "" {
		// Nothing typed: what's at hand. This project's frames, the recent projects, the commands.
		shown_count := 0
		for item, i in palette_state.items {
			is_open_page_frame := item.kind == .Frame && app.screen == .Editor && item.page == app.page
			if !is_open_page_frame {
				continue
			}

			append(&palette_state.shown, i)
			shown_count += 1
			if shown_count == PALETTE_RECENT_FRAMES {
				break
			}
		}

		shown_count = 0
		for item, i in palette_state.items {
			is_open_project := app.screen == .Editor && item.project == app.project.id
			if item.kind != .Project || is_open_project {
				continue
			}

			append(&palette_state.shown, i)
			shown_count += 1
			if shown_count == PALETTE_RECENT_PROJECTS {
				break
			}
		}

		for item, i in palette_state.items {
			if item.kind == .Action {
				append(&palette_state.shown, i)
			}
		}

		return
	}

	for &item, i in palette_state.items {
		item.score = palette_score(item, lower_query)
		if item.score < 0 {
			continue
		}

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

	// Stable, so the database's own order (recent projects first) breaks ties.
	slice.stable_sort_by(palette_state.shown[:], by_score)

	if len(palette_state.shown) > PALETTE_MAX {
		resize(&palette_state.shown, PALETTE_MAX)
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
		case .Fit:
			fit_view()
		case .Focus:
			set_focus(!app.focus)
		case .Onboarding:
			open_onboarding()
		case .Settings, .License:
			open_settings(.License)
		case .About:
			open_settings(.About)
		case .None:
		}

	case .Project:
		is_open_project := app.screen == .Editor && app.project.id == item.project
		if !is_open_project {
			open_project(item.project)
		}

	case .Page:
		if app.screen == .Editor && app.project.id == item.project {
			if app.page != item.page {
				open_page(item.page)
			}
		} else {
			open_project(item.project, item.page)
		}

	case .Frame:
		nav_leave()

		if app.screen == .Editor && app.project.id == item.project {
			if app.page != item.page {
				open_page(item.page)
			}
		} else {
			open_project(item.project, item.page)
		}

		select_only(frame_key(item.frame))
		// Jumping to a 32px icon shouldn't fill the screen with it.
		zoom_to_selection(max_zoom = 2)
	}
}

palette :: proc() {
	if !palette_state.open {
		can_open := ui.focus == 0 && dialog_state.kind == .None && app.screen != .Welcome
		if can_open && ui.key(sdl.K_K, {.Cmd}) {
			palette_open()
		}

		return
	}

	// Keys before the field, which takes every plain key typed into it.
	if ui.key(sdl.K_ESCAPE) || ui.key(sdl.K_K, {.Cmd}) {
		palette_close()
		return
	}

	shown_count := len(palette_state.shown)
	if ui.key(sdl.K_DOWN) && shown_count > 0 {
		palette_state.selected = (palette_state.selected + 1) % shown_count
	}
	if ui.key(sdl.K_UP) && shown_count > 0 {
		palette_state.selected = (palette_state.selected + shown_count - 1) % shown_count
	}

	if ui.key(sdl.K_RETURN) && shown_count > 0 {
		selected_item_index := palette_state.shown[palette_state.selected]
		palette_go(palette_state.items[selected_item_index])
		return
	}

	clicked_outside := platform.state.pressed && !ui.is_hovered(ui.id("palette"))
	if clicked_outside && ui.time > palette_state.opened_at {
		palette_close()
		return
	}

	appear := f32(min((ui.time - palette_state.opened_at) / PALETTE_FADE_S, 1))
	if appear < 1 {
		ui.busy = true
	}

	ui.box(
		{
			float = {to = .Window, z = 300},
			width = ui.fixed(platform.state.w),
			height = ui.fixed(platform.state.h),
			fill = ui.shade(theme.BLACK, u8(110 * appear)),
			block = true,
		},
	)

	palette_w := min(f32(640), platform.state.w - 48)
	ROW_H :: f32(40)
	list_h := min(f32(max(shown_count, 1)) * ROW_H + 12, platform.state.h * 0.6)
	chosen_row := -1

	if ui.open(
		{
			name = "palette",
			float = {
				to = .Window,
				on = .Top,
				self = .Top,
				offset = {0, platform.state.h * 0.14 - (1 - appear) * 8},
				z = 301,
			},
			width = ui.fixed(palette_w),
			fill = theme.SURFACE_RAISED,
			line = theme.LINE,
			radius = 12,
			shadow = {{0, 24}, 64, ui.shade(theme.BLACK, 130)},
		},
	) {
		if ui.open(
			{
				dir = .Row,
				width = ui.grow(),
				height = ui.fixed(56),
				padding = {left = 18, right = 16},
				gap = 6,
				align = .Center,
				line = theme.LINE,
				edges = {.Bottom},
			},
		) {
			ui.icon(.Search)
			ui.field(
				"",
				{
					name = PALETTE_FIELD,
					style = .Bare,
					variant = .Emphasis,
					placeholder = "Search projects, pages and frames",
					keep_on_blur = true,
					label = "Palette",
					height = ui.fixed(36),
				},
			)
		}

		if !ui.focused(PALETTE_FIELD) {
			ui.focus_field(PALETTE_FIELD, palette_state.last_query)
		}

		typed := ui.field_text()
		if typed != palette_state.last_query {
			palette_state.last_query = strings.clone(typed, virtual.arena_allocator(&palette_state.arena))
			palette_filter(typed)
			shown_count = len(palette_state.shown)
		}

		// Keep the selection in view when the keys move it.
		top_y := f32(palette_state.selected) * ROW_H + 6
		ui.scroll_to(ui.id(PALETTE_LIST), top_y - 6, top_y + ROW_H + 6)

		moved := platform.state.mouse != palette_state.mouse
		palette_state.mouse = platform.state.mouse

		if ui.open(
			{
				name = PALETTE_LIST,
				width = ui.grow(),
				height = ui.fixed(list_h - 1),
				scroll = true,
				padding = ui.all(6),
			},
		) {
			if shown_count == 0 {
				if ui.open({height = ui.fixed(40), padding = {left = 14}, justify = .Center}) {
					ui.text("Nothing matches.", {tone = .Muted})
				}
			}

			for item_index, row in palette_state.shown {
				item := palette_state.items[item_index]
				if ui.open(
					{
						dir = .Row,
						width = ui.grow(),
						height = ui.fixed(ROW_H),
						padding = {left = 10, right = 12},
						gap = 12,
						align = .Center,
						radius = 8,
						key = row,
						role = "result",
						label = item.label,
					},
				) {
					if ui.clicked() {
						chosen_row = row
					}
					if ui.hovered() && moved {
						palette_state.selected = row
					}

					is_selected := row == palette_state.selected
					if is_selected {
						ui.fill(theme.ACCENT_SOFT)
					}

					icon := ui.Icon.Frame
					switch item.kind {
					case .Project:
						icon = .Grid
					case .Page:
						icon = .Folder
					case .Frame:
					case .Action:
						icon = .Chevron_Right
					}

					icon_color := theme.MUTED
					label_tone := ui.Tone.Secondary
					if is_selected {
						icon_color = theme.INK
						label_tone = .Ink
					}

					ui.icon(icon, icon_color)
					ui.label(item.label, {weight = .Medium, tone = label_tone})
					if item.detail != "" {
						ui.label(item.detail, {variant = .Label, tone = .Muted, width = ui.fit(0, palette_w * 0.45)})
					}

					ui.spacer()
					if item.keys != "" {
						ui.kbd(item.keys)
					}
				}
			}
		}

		if ui.open(
			{
				dir = .Row,
				width = ui.grow(),
				height = ui.fixed(36),
				padding = {x = 18},
				align = .Center,
				line = theme.LINE,
				edges = {.Top},
			},
		) {
			ui.label(
				"↑↓ to move   ↵ to open   esc to close",
				{variant = .Label, tone = .Muted, width = ui.grow()},
			)

			if shown_count > 0 {
				ui.label(tprintf("%d", shown_count), {variant = .Label, tone = .Faint})
			}
		}
	}

	if chosen_row >= 0 {
		chosen_item_index := palette_state.shown[chosen_row]
		palette_go(palette_state.items[chosen_item_index])
	}
}

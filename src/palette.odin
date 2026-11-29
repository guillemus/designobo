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
	query:      strings.Builder,
	reveal:     bool,
}

palette_state: Palette

PALETTE_MAX :: 60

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

	arena.reset(&palette_state.arena)
	query := palette_state.query
	strings.builder_reset(&query)
	palette_state = {
		open      = true,
		opened_at = clock.time,
		arena     = palette_state.arena,
		mouse     = platform.state.mouse,
		query     = query,
	}

	allocator := virtual.arena_allocator(&palette_state.arena)
	palette_state.items = make([dynamic]Palette_Item, allocator)
	palette_state.shown = make([dynamic]int, allocator)

	end_text_edit()
	palette_load(allocator)
	palette_filter("")
}

palette_close :: proc() {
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
		{"All projects", "", .Dashboard, true},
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
			detail = strings.concatenate(
				{found_frame.project_name, " · ", found_frame.page_name},
				allocator,
			)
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
	palette_state.reveal = true
	lower_query := strings.to_lower(strings.trim_space(query), tick_alloc())

	if lower_query == "" {
		// Nothing typed: what's at hand. This project's frames, the recent projects, the commands.
		shown_count := 0
		for item, i in palette_state.items {
			is_open_page_frame :=
				item.kind == .Frame && app.screen == .Editor && item.page == app.page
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
	ctx := dui_host.ctx
	if !palette_state.open {
		focus_free := ctx.focus == 0 || ctx.focus == canvas.id
		can_open := focus_free && dialog_state.kind == .None && app.screen != .Welcome
		if !can_open || !take_key(.K, {.Cmd}) {
			return
		}
		// Built this tick too, so its field has focus by the next one.
		palette_open()
		_ = dui.key_pressed(ctx, .K, {.Cmd})
	}

	// Keys before the field, which takes every plain key typed into it.
	if dui.key_pressed(ctx, .Escape) || dui.key_pressed(ctx, .K, {.Cmd}) {
		palette_close()
		return
	}

	shown_count := len(palette_state.shown)
	if dui.key_pressed(ctx, .Down) && shown_count > 0 {
		palette_state.selected = (palette_state.selected + 1) % shown_count
		palette_state.reveal = true
	}
	if dui.key_pressed(ctx, .Up) && shown_count > 0 {
		palette_state.selected = (palette_state.selected + shown_count - 1) % shown_count
		palette_state.reveal = true
	}

	if dui.key_pressed(ctx, .Enter) && shown_count > 0 {
		selected_item_index := palette_state.shown[palette_state.selected]
		palette_go(palette_state.items[selected_item_index])
		return
	}

	appear := f32(min((clock.time - palette_state.opened_at) / PALETTE_FADE_S, 1))
	if appear < 1 {
		clock.busy = true
	}

	layer_id := dui.make_id(ctx, #location())
	clicked_outside := ctx.pointer.pressed[.Left] && ctx.hot == layer_id
	if clicked_outside && clock.time > palette_state.opened_at {
		palette_close()
		return
	}

	palette_w := min(f32(640), platform.state.w - 48)
	ROW_H :: f32(40)
	list_h := min(f32(max(shown_count, 1)) * ROW_H + 12, platform.state.h * 0.6)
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
	dui.layer_begin(ctx, layer_id, backdrop)
	defer dui.layer_end(ctx)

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
	if dui.column(ctx, panel) {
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
		if dui.row(ctx, header) {
			dk_icon(.Search)
			field_options := dui.Field {
				label       = "Palette",
				placeholder = "Search projects, pages and frames",
				width       = dui.grow(),
				style       = dk_field_style(36, 10, bare = true),
				autofocus   = true,
			}
			_ = dui.field(ctx, &palette_state.query, field_options)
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
		if dui.scroll(ctx, list) {
			if shown_count == 0 {
				if dui.column(
					ctx,
					{height = dui.fixed(40), padding = {left = 14}, justify = .Center},
				) {
					dk_text("Nothing matches.", {tone = .Muted})
				}
			}

			for item_index, row in palette_state.shown {
				item := palette_state.items[item_index]
				is_selected := row == palette_state.selected

				row_id := dui.make_id(ctx, #location(), u64(row))
				result := dui.interact(ctx, row_id)
				if result.clicked {
					chosen_row = row
				}
				if result.hovered && moved {
					palette_state.selected = row
					is_selected = true
				}
				if is_selected && palette_state.reveal {
					ctx.reveal = row_id
					palette_state.reveal = false
				}

				row_box := dui.Box {
					dir = .Row,
					width = dui.grow(),
					height = dui.fixed(ROW_H),
					padding = {left = 10, right = 12},
					gap = 12,
					align = .Center,
					radius = 8,
					clickable = true,
					role = .Option,
					label = item.label,
				}
				if is_selected {
					row_box.fill = theme.ACCENT_SOFT
				}
				dui.enter_node(ctx, row_id, row_box)

				icon := look.Icon.Frame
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
				label_tone := look.Tone.Secondary
				if is_selected {
					icon_color = theme.INK
					label_tone = .Ink
				}

				dk_icon(icon, icon_color)
				dk_label(item.label, {weight = .Medium, tone = label_tone})
				if item.detail != "" {
					dk_label(
						item.detail,
						{variant = .Label, tone = .Muted, width = dui.fit(0, palette_w * 0.45)},
					)
				}

				dui.spacer(ctx)
				if item.keys != "" {
					dk_kbd(item.keys)
				}
				dui.leave(ctx)
			}
		}

		footer := dui.Box {
			width = dui.grow(),
			height = dui.fixed(36 + hairline),
			padding = {left = 18, right = 18, top = hairline},
			align = .Center,
			border = theme.LINE,
			border_sides = {top = hairline},
		}
		if dui.row(ctx, footer) {
			dk_label(
				"↑↓ to move   ↵ to open   esc to close",
				{variant = .Label, tone = .Muted, width = dui.grow()},
			)
			if shown_count > 0 {
				dk_label(tprintf("%d", shown_count), {variant = .Label, tone = .Faint})
			}
		}
	}

	if chosen_row >= 0 {
		chosen_item_index := palette_state.shown[chosen_row]
		palette_go(palette_state.items[chosen_item_index])
	}
}

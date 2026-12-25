package designobo

import "app:arena"
import "app:db"
import "app:look"
import "app:platform"
import "app:render"
import "app:theme"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "libs:dui"

// ⌘K, from anywhere: one box to jump to any project or page of the database by typing a few letters
// of it, and to run the main commands. Results come in a section per kind. Frames aren't here:
// there are thousands, mostly named by agents, and they bury the rest. Notes come up once something
// is typed, by their name or their words, a few of them after the rest. ⌘F is the same box for the
// open page's frames alone; the one picked is selected and zoomed to.
// Writing a note, it picks what a link in it goes to, any frame of the database.

Palette_Scope :: enum {
	Everywhere, // ⌘K
	Frames, // ⌘F
	Link, // what a note links to
}

Palette_Kind :: enum {
	Project,
	Page,
	Frame,
	Note,
	Action,
	// Only when picking what a note links to.
	Address,
	New_Note,
	Unlink,
}

// Link_Pick is the part of the edited note the picker makes a link of.
Link_Pick :: struct {
	from, to: int,
	keeps:    bool, // links the text there; else what's picked is put in its place
	linked:   bool, // it's a link already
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
	text:    string, // a note's words, lowercase
	found:   string, // the ones that matched, when nothing else did
	score:   int,
}

Palette :: struct {
	open:           bool,
	scope:          Palette_Scope,
	opened_at:      f64,
	arena:          virtual.Arena,
	items:          [dynamic]Palette_Item, // everything there is, in the arena
	shown:          [dynamic]int, // what matches, a section after another, the best first in each
	selected:       int,
	last_query:     string,
	mouse:          [2]f32,
	query:          strings.Builder,
	reveal:         bool,
	link:           Link_Pick,
	notes_read:     bool,
	notes_retry_at: f64,
	item_count:     int, // of items, without the ones made for the query
}

palette_state: Palette

PALETTE_MAX :: 60

@(private = "file")
PALETTE_RECENT_PAGES :: 4

@(private = "file")
PALETTE_RECENT_PROJECTS :: 3

// Frames of the open page, when picking a link.
@(private = "file")
PALETTE_RECENT_FRAMES :: 8

// Notes found, so they don't bury projects and pages.
@(private = "file")
PALETTE_NOTES_MAX :: 8

@(private = "file")
PALETTE_FADE_S :: 0.12

@(private = "file")
PALETTE_ROW_H :: f32(40)

@(private = "file")
PALETTE_HEADING_H :: f32(32)

// palette_open_link opens it to pick what a part of the edited note links to.
palette_open_link :: proc(pick: Link_Pick) {
	palette_open(.Link)
	palette_state.link = pick
	palette_filter("")
}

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

	if scope != .Link do end_text_edit()
	err: db.Error
	switch scope {
	case .Everywhere:
		err = palette_load(allocator)
	case .Frames:
		palette_load_frames()
	case .Link:
		err = palette_load_linkable(allocator)
	}
	if !db_saved(err, "Can't load search results") {
		palette_close()
		return
	}
	palette_state.item_count = len(palette_state.items)
	palette_filter("")
}

palette_close :: proc() {
	palette_state.last_query = ""
	palette_state.open = false

	// Back to writing.
	if palette_state.scope == .Link && canvas.id != 0 {
		dui.focus(dui_host.ui, canvas.id, prevent_scroll = true)
	}
}

@(private = "file")
palette_load :: proc(allocator := context.allocator) -> db.Error {
	found_pages := db.page_find(allocator) or_return
	projects := db.project_list(allocator = allocator) or_return

	for project in projects {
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
		{label = "All projects", detail = "dashboard", action = .Dashboard},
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
	return nil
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

// What a note can link to: every frame and note but itself.
@(private = "file")
palette_load_linkable :: proc(allocator := context.allocator) -> db.Error {
	linking_frame := frame_of_node(string(render.state.text_edit.id[:]))
	frames := db.frame_find(allocator) or_return
	for found_frame in frames {
		if found_frame.frame != linking_frame {
			append(&palette_state.items, palette_frame_item(found_frame, .Frame, allocator))
		}
	}
	return nil
}

@(private = "file")
palette_frame_item :: proc(
	found_frame: db.Frame_Find,
	kind: Palette_Kind,
	allocator := context.allocator,
) -> Palette_Item {
	item := Palette_Item {
		kind    = kind,
		label   = found_frame.name,
		detail  = found_frame.project_name,
		project = found_frame.project,
		page    = found_frame.page,
		frame   = found_frame.frame,
	}
	if found_frame.pages > 1 {
		item.detail = strings.concatenate(
			{found_frame.project_name, " · ", found_frame.page_name},
			allocator,
		)
	}

	return item
}

// How well query matches: every word of it in the label, or else in where it is, the label's
// letters in order at worst. -1 for no match.
@(private = "file")
palette_score :: proc(item: ^Palette_Item, query: string) -> int {
	item.found = ""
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
		} else {
			word_score = subsequence(label, word)
			if text_at := strings.index(item.text, word); text_at >= 0 && word_score < TEXT_SCORE {
				word_score = TEXT_SCORE
				if item.found == "" do item.found = found_words(item.text, text_at, len(word))
			}
		}

		if word_score < 0 do return -1

		total += word_score
	}

	return total
}

// A word in a note's text counts for less than one in a name.
@(private = "file")
TEXT_SCORE :: 200

// note_score puts a note under the projects, pages and commands with the words in their name or
// place, but over those that only have the letters.
@(private = "file")
note_score :: proc(score: int) -> int {
	return 200 + score / 10
}

@(private = "file")
FOUND_BEFORE :: 24

@(private = "file")
FOUND_AFTER :: 40

// found_words is the text around a match, to show why it's there.
@(private = "file")
found_words :: proc(text: string, at, length: int) -> string {
	from := max(at - FOUND_BEFORE, 0)
	if from > 0 {
		space := strings.index_byte(text[from:at], ' ')
		from = at if space < 0 else from + space + 1
	}

	to := min(at + length + FOUND_AFTER, len(text))
	for to < len(text) && text[to] & 0xC0 == 0x80 {
		to += 1
	}

	before := ""
	after := ""
	if from > 0 do before = "…"
	if to < len(text) do after = "…"

	return strings.concatenate(
		{before, text[from:to], after},
		virtual.arena_allocator(&palette_state.arena),
	)
}

// palette_read_notes gives the notes their words, the first time something is looked for. In ⌘K it
// also adds them.
@(private = "file")
palette_read_notes :: proc() {
	if palette_state.notes_read || palette_state.scope == .Frames {
		return
	}

	if clock.time < palette_state.notes_retry_at do return
	if !db_saved(palette_load_notes(), "Can't search notes") {
		palette_state.notes_retry_at = clock.time + 1
	}
}

@(private = "file")
palette_load_notes :: proc() -> db.Error {
	texts := db.note_list_text(tick_alloc()) or_return
	allocator := virtual.arena_allocator(&palette_state.arena)
	if palette_state.scope == .Everywhere {
		frames := db.frame_find(allocator) or_return
		for found_frame in frames {
			if found_frame.kind == "note" {
				append(&palette_state.items, palette_frame_item(found_frame, .Note, allocator))
			}
		}
		palette_state.item_count = len(palette_state.items)
	}

	palette_state.notes_read = true

	for &item in palette_state.items {
		if item.frame != 0 do item.text = strings.clone(texts[item.frame], allocator)
	}
	return nil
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
	resize(&palette_state.items, palette_state.item_count)
	lower_query := strings.to_lower(strings.trim_space(query), tick_alloc())
	if lower_query != "" do palette_read_notes()

	if lower_query == "" {
		switch palette_state.scope {
		case .Everywhere:
			palette_show_recent()
		case .Frames:
			for i in 0 ..< min(len(palette_state.items), PALETTE_MAX) {
				append(&palette_state.shown, i)
			}
		case .Link:
			palette_show_page_frames()
			palette_link_items("")
		}
		return
	}

	for &item, i in palette_state.items {
		// A project's only page is the project itself.
		if item.kind == .Page && item.pages < 2 {
			continue
		}

		item.score = palette_score(&item, lower_query)
		if item.score < 0 do continue

		// Projects first among equals, then what's in the open project.
		if item.kind == .Project {
			item.score += 50
		}
		if app.screen == .Editor && item.project == app.project.id {
			item.score += 30
		}
		if item.kind == .Note do item.score = note_score(item.score)

		append(&palette_state.shown, i)
	}

	by_score :: proc(a, b: int) -> bool {
		return palette_state.items[a].score > palette_state.items[b].score
	}

	// Stable, so the database's own order (last opened, edited or changed first) breaks ties.
	slice.stable_sort_by(palette_state.shown[:], by_score)

	note_count := 0
	for i := 0; i < len(palette_state.shown); {
		if palette_state.items[palette_state.shown[i]].kind == .Note {
			note_count += 1
			if note_count > PALETTE_NOTES_MAX {
				ordered_remove(&palette_state.shown, i)
				continue
			}
		}
		i += 1
	}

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

	palette_link_items(strings.trim_space(query))
}

// Nothing typed yet for a link: the first frames of the open page.
@(private = "file")
palette_show_page_frames :: proc() {
	for item, i in palette_state.items {
		if item.page != app.page do continue

		append(&palette_state.shown, i)
		if len(palette_state.shown) == PALETTE_RECENT_FRAMES do break
	}
}

// palette_link_items adds what else can be picked for a link: the address typed, first, a new note
// called like the query, last, and taking the link away.
@(private = "file")
palette_link_items :: proc(query: string) {
	if palette_state.scope != .Link do return

	allocator := virtual.arena_allocator(&palette_state.arena)
	if address, is_address := link_target_of(query); is_address {
		address_item := Palette_Item {
			kind   = .Address,
			label  = strings.clone(address, allocator),
			detail = "Link to this address",
		}
		append(&palette_state.items, address_item)
		inject_at(&palette_state.shown, 0, len(palette_state.items) - 1)
	} else if query != "" {
		note_item := Palette_Item {
			kind   = .New_Note,
			label  = strings.clone(query, allocator),
			detail = "New note",
		}
		append(&palette_state.items, note_item)
		append(&palette_state.shown, len(palette_state.items) - 1)
	}

	if palette_state.link.linked && query == "" {
		append(&palette_state.items, Palette_Item{kind = .Unlink, label = "Remove link"})
		inject_at(&palette_state.shown, 0, len(palette_state.items) - 1)
	}
}

// palette_link makes the link picked.
@(private = "file")
palette_link :: proc(item: Palette_Item) {
	pick := palette_state.link
	palette_close()

	#partial switch item.kind {
	case .Frame:
		link_put(pick, item.label, frame_link(item.project, item.page, item.frame))
	case .Address:
		link := item.label
		label := link
		if frame := link_frame(link); frame != 0 {
			stored, err := db.frame_stored(frame, tick_alloc())
			if err == nil do label = stored.name
		}
		link_put(pick, label, link)
	case .New_Note:
		link := note_new_beside(item.label)
		if link != "" do link_put(pick, item.label, link)
	case .Unlink:
		link_put(pick, "", "")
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
	if palette_state.scope != .Everywhere do return false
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
	case .Note:
		title = "Notes"
	case .Action:
		title = "Commands"
	case .Address, .New_Note, .Unlink:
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
	if palette_state.scope == .Link {
		palette_link(item)
		return
	}

	palette_close()

	switch item.kind {
	case .Address, .New_Note, .Unlink:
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

	case .Note:
		nav_leave()
		if app.screen == .Editor && app.project.id == item.project {
			if app.page != item.page do open_page(item.page)
		} else {
			open_project(item.project, item.page)
		}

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
	if appear < 1 do clock.animating = true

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
			placeholder := "Search projects, pages and notes"
			if palette_state.scope == .Frames {
				placeholder = "Search frames"
				palette_page_chip()
			}
			if palette_state.scope == .Link {
				placeholder = "Link to a frame, a new note or an address"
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
				if item.kind == .Note do icon = .Text
				if item.kind == .Address do icon = .Link
				if item.kind == .New_Note do icon = .Plus
				if item.kind == .Unlink do icon = .Close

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
				shows_detail := item.kind != .Action && item.kind != .Page
				if item.kind == .Project && !searching do shows_detail = false

				detail := item.detail
				if item.found != "" do detail = item.found
				if shows_detail && detail != "" {
					dk_label(
						detail,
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

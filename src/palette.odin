package designobo

import ar "arena"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "db"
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
	Comments,
	Fit,
	Onboarding,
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
	open:      bool,
	opened_at: f64,
	arena:     virtual.Arena,
	items:     [dynamic]Palette_Item, // everything there is, in the arena
	shown:     [dynamic]int, // what matches, best first
	sel:       int,
	last_q:    string,
	mouse:     [2]f32,
}

pal: Palette

PALETTE_FIELD :: "palette-field"
PALETTE_MAX :: 60
PALETTE_LIST :: "palette-list"

palette_open :: proc() {
	if pal.open do return
	ui.close_menu()
	ar.reset(&pal.arena)
	pal = {
		open      = true,
		opened_at = ui.t,
		arena     = pal.arena,
		mouse     = plat.mouse,
	}

	a := virtual.arena_allocator(&pal.arena)
	pal.items = make([dynamic]Palette_Item, a)
	pal.shown = make([dynamic]int, a)

	end_text_edit()
	palette_load(a)
	ui.focus_field(PALETTE_FIELD, "")
	palette_filter("")
}

palette_close :: proc() {
	if ui.focused(PALETTE_FIELD) do ui.blur()
	pal.last_q = ""
	pal.open = false
}

@(private = "file")
palette_load :: proc(a := context.allocator) {
	acts := [?]struct {
		label, keys: string,
		act:         Palette_Action,
		editor:      bool,
	} {
		{"New project", "⌘N", .New_Project, false},
		{"All projects", "⌘W", .Dashboard, true},
		{"Fit all frames", "⇧1", .Fit, true},
		{"Focus: hide the panels", "F", .Focus, true},
		{"Comments", "", .Comments, true},
		{"Welcome and setup", "", .Onboarding, false},
	}

	for x in acts {
		if x.editor && app.screen != .Editor do continue
		append(&pal.items, Palette_Item{kind = .Action, label = x.label, keys = x.keys, action = x.act})
	}

	for p in db.list_projects(allocator = a) {
		append(
			&pal.items,
			Palette_Item {
				kind = .Project,
				label = p.name != "" ? p.name : "Untitled project",
				detail = "Project",
				project = p.id,
				edited = p.updated_at,
			},
		)
	}

	for pg in db.find_pages(a) {
		// A project's only page is the project itself.
		if pg.pages < 2 do continue
		append(
			&pal.items,
			Palette_Item {
				kind = .Page,
				label = pg.name,
				detail = pg.project_name,
				page = pg.page,
				project = pg.project,
				edited = pg.edited,
			},
		)
	}

	for f in db.find_frames(a) {
		detail := f.pages > 1 ? strings.concatenate({f.project_name, " · ", f.page_name}, a) : f.project_name
		append(
			&pal.items,
			Palette_Item {
				kind = .Frame,
				label = f.name,
				detail = detail,
				frame = f.frame,
				page = f.page,
				project = f.project,
				edited = f.edited,
			},
		)
	}
}

// How well q matches: every word of it in the label, or else in where it is, the label's
// letters in order at worst. -1 for no match.
@(private = "file")
palette_score :: proc(it: Palette_Item, q: string) -> int {
	label := strings.to_lower(it.label, frame_alloc())
	detail := strings.to_lower(it.detail, frame_alloc())
	total := 0

	for word in strings.fields(q, frame_alloc()) {
		best := -1
		if i := strings.index(label, word); i >= 0 {
			best = 1000 - min(i, 100)
			if i == 0 do best += 500
			else if label[i - 1] == ' ' || label[i - 1] == '-' do best += 300
			if len(word) == len(label) do best += 400
		} else if strings.contains(detail, word) {
			best = 400
		} else if n := subsequence(label, word); n >= 0 {
			best = n
		}

		if best < 0 do return -1
		total += best
	}

	return total
}

// Points for word's letters found in order in s, more when they run together or start words.
@(private = "file")
subsequence :: proc(s, word: string) -> int {
	score, at := 0, 0
	prev := -2

	for i in 0 ..< len(word) {
		found := -1
		for j in at ..< len(s) {
			if s[j] == word[i] {
				found = j
				break
			}
		}

		if found < 0 do return -1
		score += 10
		if found == prev + 1 do score += 15
		if found == 0 || s[found - 1] == ' ' do score += 20
		prev = found
		at = found + 1
	}

	return score
}

@(private = "file")
palette_filter :: proc(q: string) {
	clear(&pal.shown)
	pal.sel = 0
	ui.scroll_reset(ui.id(PALETTE_LIST))
	q := strings.to_lower(strings.trim_space(q), frame_alloc())

	if q == "" {
		// Nothing typed: what's at hand. This project's frames, the recent projects, the commands.
		n := 0
		for it, i in pal.items do if it.kind == .Frame && app.screen == .Editor && it.page == app.page {
			append(&pal.shown, i)
			n += 1
			if n == 8 do break
		}

		n = 0
		for it, i in pal.items do if it.kind == .Project && !(app.screen == .Editor && it.project == app.project.id) {
			append(&pal.shown, i)
			n += 1
			if n == 6 do break
		}

		for it, i in pal.items do if it.kind == .Action do append(&pal.shown, i)

		return
	}

	for &it, i in pal.items {
		it.score = palette_score(it, q)
		if it.score < 0 do continue

		// Projects first among equals, then what's in the open project.
		if it.kind == .Project do it.score += 50
		if app.screen == .Editor && it.project == app.project.id do it.score += 30
		append(&pal.shown, i)
	}
	// Stable, so the database's own order (recent projects first) breaks ties.
	slice.stable_sort_by(pal.shown[:], proc(a, b: int) -> bool {return pal.items[a].score > pal.items[b].score})

	if len(pal.shown) > PALETTE_MAX do resize(&pal.shown, PALETTE_MAX)
}

@(private = "file")
palette_go :: proc(it: Palette_Item) {
	palette_close()

	switch it.kind {
	case .Action:
		switch it.action {
		case .New_Project:
			new_project()
		case .Dashboard:
			open_dashboard()
		case .Fit:
			fit_view()
		case .Focus:
			set_focus(!app.focus)
		case .Comments:
			app.comments_open = true
		case .Onboarding:
			open_onboarding()
		case .None:
		}

	case .Project:
		if !(app.screen == .Editor && app.project.id == it.project) do open_project(it.project)

	case .Page:
		if app.screen == .Editor && app.project.id == it.project {
			if app.page != it.page do open_page(it.page)
		} else {
			open_project(it.project, it.page)
		}

	case .Frame:
		nav_leave()
		if app.screen == .Editor && app.project.id == it.project {
			if app.page != it.page do open_page(it.page)
		} else {
			open_project(it.project, it.page)
		}
		select_only(frame_key(it.frame))
		// Jumping to a 32px icon shouldn't fill the screen with it.
		zoom_to_selection(max_zoom = 2)
	}
}

palette :: proc() {
	if !pal.open {
		if ui.focus == 0 && dlg.kind == .None && app.screen != .Welcome && ui.key(sdl.K_K, {.Cmd}) do palette_open()
		return
	}

	// Keys before the field, which takes every plain key typed into it.
	if ui.key(sdl.K_ESCAPE) || ui.key(sdl.K_K, {.Cmd}) {
		palette_close()
		return
	}

	n := len(pal.shown)
	if ui.key(sdl.K_DOWN) && n > 0 do pal.sel = (pal.sel + 1) % n
	if ui.key(sdl.K_UP) && n > 0 do pal.sel = (pal.sel + n - 1) % n

	if ui.key(sdl.K_RETURN) && n > 0 {
		palette_go(pal.items[pal.shown[pal.sel]])
		return
	}

	if plat.pressed && !ui.is_hovered(ui.id("palette")) && ui.t > pal.opened_at {
		palette_close()
		return
	}

	e := f32(min((ui.t - pal.opened_at) / 0.12, 1))
	if e < 1 do ui.busy = true
	ui.box(
		{
			float = {to = .Window, z = 300},
			width = ui.fixed(plat.w),
			height = ui.fixed(plat.h),
			fill = ui.shade(theme.BLACK, u8(110 * e)),
			block = true,
		},
	)

	W := min(f32(640), plat.w - 48)
	ROW :: f32(40)
	list_h := min(f32(max(n, 1)) * ROW + 12, plat.h * 0.6)
	go := -1

	if ui.open(
		{
			name = "palette",
			float = {to = .Window, on = .Top, self = .Top, offset = {0, plat.h * 0.14 - (1 - e) * 8}, z = 301},
			width = ui.fixed(W),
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

		if !ui.focused(PALETTE_FIELD) do ui.focus_field(PALETTE_FIELD, pal.last_q)
		typed := ui.field_text()
		if typed != pal.last_q {
			pal.last_q = strings.clone(typed, virtual.arena_allocator(&pal.arena))
			palette_filter(typed)
			n = len(pal.shown)
		}

		// Keep the selection in view when the keys move it.
		top_y := f32(pal.sel) * ROW + 6
		ui.scroll_to(ui.id(PALETTE_LIST), top_y - 6, top_y + ROW + 6)

		moved := plat.mouse != pal.mouse
		pal.mouse = plat.mouse

		if ui.open(
			{
				name = PALETTE_LIST,
				width = ui.grow(),
				height = ui.fixed(list_h - 1),
				scroll = true,
				padding = ui.all(6),
			},
		) {
			if n == 0 {
				if ui.open({height = ui.fixed(40), padding = {left = 14}, justify = .Center}) {
					ui.text("Nothing matches.", {tone = .Muted})
				}
			}
			for idx, i in pal.shown {
				it := pal.items[idx]
				if ui.open(
					{
						dir = .Row,
						width = ui.grow(),
						height = ui.fixed(ROW),
						padding = {left = 10, right = 12},
						gap = 12,
						align = .Center,
						radius = 8,
						key = i,
						role = "result",
						label = it.label,
					},
				) {
					if ui.clicked() do go = i
					if ui.hovered() && moved do pal.sel = i
					on := i == pal.sel
					if on do ui.fill(theme.ACCENT_SOFT)

					ic := ui.Icon.Frame
					switch it.kind {
					case .Project:
						ic = .Grid
					case .Page:
						ic = .Folder
					case .Frame:
					case .Action:
						ic = .Chevron_Right
					}
					ui.icon(ic, on ? theme.INK : theme.MUTED)
					ui.label(it.label, {weight = .Medium, tone = on ? .Ink : .Secondary})
					if it.detail != "" do ui.label(it.detail, {variant = .Label, tone = .Muted, width = ui.fit(0, W * 0.45)})
					ui.spacer()
					if it.keys != "" do ui.kbd(it.keys)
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
			if n > 0 do ui.label(tprintf("%d", n), {variant = .Label, tone = .Faint})
		}
	}

	if go >= 0 do palette_go(pal.items[pal.shown[go]])
}

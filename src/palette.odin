package designobo

import "core:mem/virtual"
import "core:strings"
import sdl "vendor:sdl3"

// ⌘K, from anywhere: one box to jump to any project, page or frame of the library by typing a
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
	scroll:    Scroll,
	last_q:    string,
	mouse:     [2]f32,
}

pal: Palette

PALETTE_FIELD :: "palette-field"
PALETTE_MAX :: 60

palette_open :: proc() {
	if pal.open do return
	ui.menu = 0
	renew(&pal.arena)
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
	field_focus(id_of(PALETTE_FIELD), "")
	palette_filter("")
}

palette_close :: proc() {
	if ui.focus == id_of(PALETTE_FIELD) do ui.focus = 0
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
	}

	for x in acts {
		if x.editor && app.screen != .Editor do continue
		append(&pal.items, Palette_Item{kind = .Action, label = x.label, keys = x.keys, action = x.act})
	}

	s := db_prepare(`SELECT id, name, updated_at FROM projects ORDER BY updated_at DESC`)
	for sqlite3_step(s) == SQLITE_ROW {
		name := col_text(s, 1, a)
		if name == "" do name = "Untitled project"
		append(
			&pal.items,
			Palette_Item {
				kind = .Project,
				label = name,
				detail = "Project",
				project = col_int(s, 0),
				edited = col_int(s, 2),
			},
		)
	}
	sqlite3_finalize(s)

	s = db_prepare(
		`SELECT g.id, g.name, p.id, coalesce(nullif(p.name, ''), 'Untitled project'), p.updated_at,
		(SELECT count(*) FROM pages h WHERE h.project = p.id)
		FROM pages g JOIN projects p ON p.id = g.project ORDER BY p.updated_at DESC, g.position, g.id`,
	)
	for sqlite3_step(s) == SQLITE_ROW {
		// A project's only page is the project itself.
		if col_int(s, 5) < 2 do continue
		append(
			&pal.items,
			Palette_Item {
				kind = .Page,
				label = col_text(s, 1, a),
				detail = col_text(s, 3, a),
				page = col_int(s, 0),
				project = col_int(s, 2),
				edited = col_int(s, 4),
			},
		)
	}
	sqlite3_finalize(s)

	s = db_prepare(
		`SELECT f.id, f.name, g.id, g.name, p.id, coalesce(nullif(p.name, ''), 'Untitled project'), p.updated_at,
		(SELECT count(*) FROM pages h WHERE h.project = p.id)
		FROM frames f JOIN pages g ON g.id = f.page JOIN projects p ON p.id = g.project
		ORDER BY p.updated_at DESC, g.position, f.position, f.id`,
	)
	for sqlite3_step(s) == SQLITE_ROW {
		project := col_text(s, 5, a)
		detail := col_int(s, 7) > 1 ? strings.concatenate({project, " · ", col_text(s, 3, a)}, a) : project
		append(
			&pal.items,
			Palette_Item {
				kind = .Frame,
				label = col_text(s, 1, a),
				detail = detail,
				frame = col_int(s, 0),
				page = col_int(s, 2),
				project = col_int(s, 4),
				edited = col_int(s, 6),
			},
		)
	}

	sqlite3_finalize(s)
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
	pal.scroll.y, pal.scroll.to = 0, 0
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
	// Insertion sort, stable for the library's own order (recent projects first).

	for i in 1 ..< len(pal.shown) {
		v := pal.shown[i]
		j := i
		for j > 0 && pal.items[pal.shown[j - 1]].score < pal.items[v].score {
			pal.shown[j] = pal.shown[j - 1]
			j -= 1
		}
		pal.shown[j] = v
	}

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
		if ui.focus == 0 && dlg.kind == .None && key(sdl.K_K, {.Cmd}) do palette_open()
		return
	}

	fid := id_of(PALETTE_FIELD)
	// Keys before the field, which takes every plain key typed into it.
	if key(sdl.K_ESCAPE) || key(sdl.K_K, {.Cmd}) {
		palette_close()
		return
	}

	n := len(pal.shown)
	if key(sdl.K_DOWN) && n > 0 do pal.sel = (pal.sel + 1) % n
	if key(sdl.K_UP) && n > 0 do pal.sel = (pal.sel + n - 1) % n

	if key(sdl.K_RETURN) && n > 0 {
		palette_go(pal.items[pal.shown[pal.sel]])
		return
	}

	full := Rect{0, 0, plat.w, plat.h}
	// Pushed first: it covers what's under the palette, not the palette itself.
	block(full)
	e := f32(min((ui.t - pal.opened_at) / 0.12, 1))
	if e < 1 do ui.busy = true
	rect(full, rgb(0x000000, u8(110 * e)))

	W := min(f32(640), plat.w - 48)
	ROW :: f32(40)
	list_h := min(f32(max(n, 1)) * ROW + 12, plat.h * 0.6)
	a := Rect{(plat.w - W) / 2, plat.h * 0.14 - (1 - e) * 8, W, 56 + list_h + 36}
	shadow(a, 12, {0, 24}, 64, rgb(0x000000, 130))
	rrect(a, 12, RAISED)
	stroke(a, 12, 1, LINE)

	icon_in(.Search, {a.x + 18, a.y, 16, 56}, MUTED)

	field(
		fid,
		{a.x + 40, a.y + 10, a.w - 56, 36},
		"",
		BODY + 2,
		placeholder = "Search projects, pages and frames",
		blur_commits = false,
		frame = false,
		label = "Palette",
	)

	if ui.focus != fid do field_focus(fid, pal.last_q)
	typed := string(ui.field[:])
	if typed != pal.last_q {
		pal.last_q = strings.clone(typed, virtual.arena_allocator(&pal.arena))
		palette_filter(typed)
		n = len(pal.shown)
	}

	hline(a.x + 1, a.x + a.w - 1, a.y + 56, LINE)

	list := Rect{a.x, a.y + 57, a.w, list_h - 1}
	if n == 0 {
		mid_text(a.x + 20, list.y + 26, "Nothing matches.", BODY, MUTED)
	}

	// Keep the selection in view when the keys move it.
	top_y := f32(pal.sel) * ROW + 6
	scroll_to(&pal.scroll, list.h, top_y - 6, top_y + ROW + 6)

	moved := plat.mouse != pal.mouse
	pal.mouse = plat.mouse

	y0 := scroll_begin(&pal.scroll, list)
	y := y0 + 6
	go := -1

	for idx, i in pal.shown {
		it := pal.items[idx]
		row := Rect{a.x + 6, y, a.w - 12, ROW}
		y += ROW

		if row.y + row.h < list.y || row.y > list.y + list.h do continue

		rid := id_of("palette-row", i)
		if clicked(rid, row, "result", it.label) do go = i
		if is_hot(rid) && moved do pal.sel = i
		on := i == pal.sel
		if on do rrect(row, 8, ACCENT_SOFT)

		ic := Icon.Frame
		c := MUTED

		switch it.kind {
		case .Project:
			ic = .Grid
		case .Page:
			ic = .Folder
		case .Frame:
		case .Action:
			ic = .Chevron_Right
		}

		if on do c = TEXT
		icon_in(ic, {row.x + 10, row.y, 16, row.h}, c)

		right := row.x + row.w - 12
		if it.keys != "" {
			kw := measure(it.keys, SMALL) + 12
			kb := Rect{right - kw, row.y + 10, kw, 20}
			rrect(kb, 4, FILL_STRONG)
			mid_text(kb.x + 6, kb.y + 10, it.keys, SMALL, TEXT2)
			right = kb.x - 8
		}

		lw := measure(it.label, BODY, .Medium)
		dw := it.detail == "" ? 0 : min(measure(it.detail, SMALL), row.w * 0.45)
		label := fit(it.label, BODY, right - (row.x + 38) - dw - 16, .Medium)
		mid_text(row.x + 38, row.y + ROW / 2, label, BODY, on ? TEXT : TEXT2, .Medium)

		if dw > 0 {
			x := row.x + 38 + min(lw, right - (row.x + 38) - dw - 16) + 12
			mid_text(x, row.y + ROW / 2, fit(it.detail, SMALL, right - x), SMALL, MUTED)
		}
	}

	scroll_end(&pal.scroll, list, y - y0 + 6)

	foot := Rect{a.x, a.y + a.h - 36, a.w, 36}
	hline(a.x + 1, a.x + a.w - 1, foot.y, LINE)
	mid_text(a.x + 18, foot.y + 18, "↑↓ to move   ↵ to open   esc to close", SMALL, MUTED)
	if n > 0 do mid_text(a.x + a.w - 18 - measure(tprintf("%d", n), SMALL), foot.y + 18, tprintf("%d", n), SMALL, FAINT)

	if plat.pressed && !contains(a, plat.mouse) && ui.t > pal.opened_at do palette_close()
	else if go >= 0 do palette_go(pal.items[pal.shown[go]])
}

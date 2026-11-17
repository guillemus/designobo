package designobo

import "core:strings"
import sdl "vendor:sdl3"

// The web app's modal dialogs for renaming and deleting a project, drawn over everything.

Dialog_Kind :: enum {
	None,
	Rename,
	Delete,
}

Dialog :: struct {
	kind:    Dialog_Kind,
	project: i64,
	name:    string, // owned
}

dlg: Dialog

DIALOG_FIELD :: "dialog-field"

open_dialog :: proc(kind: Dialog_Kind, project: i64, name: string) {
	delete(dlg.name)
	dlg = {kind, project, strings.clone(name)}
	if kind == .Rename do field_focus(id_of(DIALOG_FIELD), name)
}

close_dialog :: proc() {
	if ui.focus == id_of(DIALOG_FIELD) do ui.focus = 0
	delete(dlg.name)
	dlg = {}
}

dialog :: proc() {
	if dlg.kind == .None do return
	full := Rect{0, 0, plat.w, plat.h}
	rect(full, rgb(0x000000, 140))
	// Covers what's beneath before its own controls, which are then above it.
	block(full)
	W :: f32(430)
	BTN_H :: f32(36)
	msg := ""
	body: f32 = 16 + 28 + 40
	if dlg.kind == .Delete {
		msg = fit_lines(
			tprintf("Are you sure you want to delete “%s”? This action cannot be undone.", dlg.name),
			BODY,
			W - 48,
			3,
		)
		body = 8 + 24 * f32(strings.count(msg, "\n") + 1)
	}
	h := 24 + 24 + body + 24 + BTN_H + 24
	a := Rect{(plat.w - W) / 2, (plat.h - h) / 2, W, h}
	shadow(a, 8, {0, 12}, 40, rgb(0x000000, 90))
	rrect(a, 8, RAISED)
	stroke(a, 8, 1, LINE)
	x := a.x + 24
	y := a.y + 24
	cancel, ok: bool
	title := dlg.kind == .Rename ? "Rename project" : "Delete project?"
	mid_text(x, y + 12, title, BODY, TEXT, .Semibold)
	y += 24
	if dlg.kind == .Rename {
		y += 16
		mid_text(x, y + 10, "Project name", BODY, TEXT2, .Medium)
		y += 28
		fid := id_of(DIALOG_FIELD)
		f := Rect{x, y, W - 48, 40}
		rrect(f, 6, PANEL)
		stroke(f, 6, 1, ui.focus == fid ? ACCENT : LINE)
		if name, done := field(fid, f, dlg.name, blur_commits = false, pad = 12, frame = false, label = "Name"); done {
			delete(dlg.name)
			dlg.name = strings.clone(name)
			ok = true
		}
		y += 40
	} else {
		y += 8
		for line in strings.split_lines(msg, frame_alloc()) {
			mid_text(x, y + 12, line, BODY, MUTED)
			y += 24
		}
	}
	y += 24
	action := dlg.kind == .Rename ? "Save name" : "Delete project"
	aw := measure(action, BODY, .Semibold) + 32
	ab := Rect{a.x + W - 24 - aw, y, aw, BTN_H}
	cw := measure("Cancel", BODY, .Semibold) + 32
	cb := Rect{ab.x - 8 - cw, y, cw, BTN_H}
	if button(id_of("dialog-cancel"), cb, "Cancel") do cancel = true
	if dlg.kind == .Delete {
		aid := id_of("dialog-ok")
		if clicked(aid, ab, "button", action) do ok = true
		rrect(ab, 6, is_hot(aid) ? rgb(0xf0313a) : rgb(0xe7000b))
		mid_text(ab.x + 16, ab.y + BTN_H / 2, action, BODY, WHITE, .Semibold)
		if is_hot(aid) do set_cursor(.Pointer)
		if key(sdl.K_RETURN) do ok = true
	} else if button(id_of("dialog-ok"), ab, action, .Primary) {
		ok = true
		if ui.focus == id_of(DIALOG_FIELD) {
			delete(dlg.name)
			dlg.name = strings.clone(string(ui.field[:]))
		}
	}
	if key(sdl.K_ESCAPE) || (plat.pressed && !contains(a, plat.mouse)) do cancel = true
	if ok do dialog_confirm()
	else if cancel do close_dialog()
}

@(private = "file")
dialog_confirm :: proc() {
	id := dlg.project
	switch dlg.kind {
	case .None:
	case .Rename:
		name := strings.trim_space(dlg.name)
		if name != "" {
			db_exec(`UPDATE projects SET name = ? WHERE id = ?`, name, id)
			if app.screen == .Editor && app.project.id == id {
				delete(app.project.name)
				app.project.name = strings.clone(name)
			}
		}
		close_dialog()
		if app.screen == .Dashboard do open_dashboard()
	case .Delete:
		close_dialog()
		delete_project(id)
		toast("Project deleted")
		open_dashboard()
	}
}

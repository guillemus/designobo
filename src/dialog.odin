package designobo

import "core:strings"
import "db"
import "ui"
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
	name:    string,
}

dlg: Dialog
dlg_mem: Swap

DIALOG_FIELD :: "dialog-field"

open_dialog :: proc(kind: Dialog_Kind, project: i64, name: string) {
	dlg = {kind, project, swap_clone(&dlg_mem, name)}
	if kind == .Rename do ui.focus_field(DIALOG_FIELD, name)
}

close_dialog :: proc() {
	if ui.focused(DIALOG_FIELD) do ui.blur()
	dlg = {}
}

dialog :: proc() {
	if dlg.kind == .None do return

	cancel, ok: bool
	if plat.pressed && !ui.modal_hovered() do cancel = true

	if ui.modal(430) {
		if ui.open({height = ui.fixed(24), justify = .Center}) {
			ui.label(dlg.kind == .Rename ? "Rename project" : "Delete project?", {weight = .Semibold})
		}

		if dlg.kind == .Rename {
			ui.gap(16)
			if ui.open({height = ui.fixed(20), justify = .Center}) {
				ui.label("Project name", {weight = .Medium, tone = .Secondary})
			}
			ui.gap(8)
			if name, done := ui.field(
				dlg.name,
				{
					name = DIALOG_FIELD,
					style = .Boxed,
					pad = 12,
					keep_on_blur = true,
					label = "Name",
					height = ui.fixed(40),
				},
			); done {
				dlg.name = swap_clone(&dlg_mem, name)
				ok = true
			}
		} else {
			ui.gap(8)
			ui.text(
				tprintf("Are you sure you want to delete “%s”? This action cannot be undone.", dlg.name),
				{tone = .Muted, lines = 3, width = ui.grow()},
			)
		}

		ui.gap(24)
		if ui.open({dir = .Row, width = ui.grow(), gap = 8, justify = .End}) {
			if ui.button("Cancel", pad = 16) do cancel = true
			if dlg.kind == .Delete {
				if ui.button("Delete project", .Danger, pad = 16) do ok = true
				if ui.key(sdl.K_RETURN) do ok = true
			} else if ui.button("Save name", .Primary, pad = 16) {
				ok = true
				if ui.focused(DIALOG_FIELD) do dlg.name = swap_clone(&dlg_mem, ui.field_text())
			}
		}
	}

	if ui.key(sdl.K_ESCAPE) do cancel = true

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
			db.rename_project(id, name)
			if app.screen == .Editor && app.project.id == id {
				app.project.name = swap_clone(&app.project_name, name)
			}
		}

		close_dialog()
		if app.screen == .Dashboard do open_dashboard()

	case .Delete:
		close_dialog()
		db.delete_project(id)
		toast("Project deleted")
		open_dashboard()
	}
}

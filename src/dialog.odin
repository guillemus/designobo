package designobo

import "core:strings"
import "db"
import "platform"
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

dialog_state: Dialog
dialog_mem: Swap

DIALOG_FIELD :: "dialog-field"

@(private = "file")
DIALOG_WIDTH :: 430

open_dialog :: proc(kind: Dialog_Kind, project: i64, name: string) {
	dialog_state = {kind, project, swap_clone(&dialog_mem, name)}
	if kind == .Rename {
		ui.focus_field(DIALOG_FIELD, name)
	}
}

close_dialog :: proc() {
	if ui.focused(DIALOG_FIELD) {
		ui.blur()
	}

	dialog_state = {}
}

dialog :: proc() {
	if dialog_state.kind == .None {
		return
	}

	cancel: bool
	confirm: bool
	if platform.state.pressed && !ui.modal_hovered() {
		cancel = true
	}

	if ui.modal(DIALOG_WIDTH) {
		if ui.open({height = ui.fixed(24), justify = .Center}) {
			title := "Delete project?"
			if dialog_state.kind == .Rename {
				title = "Rename project"
			}
			ui.label(title, {weight = .Semibold})
		}

		if dialog_state.kind == .Rename {
			ui.gap(16)
			if ui.open({height = ui.fixed(20), justify = .Center}) {
				ui.label("Project name", {weight = .Medium, tone = .Secondary})
			}

			ui.gap(8)
			field_options := ui.Field {
				name         = DIALOG_FIELD,
				style        = .Boxed,
				pad          = 12,
				keep_on_blur = true,
				label        = "Name",
				height       = ui.fixed(40),
			}
			typed_name, done := ui.field(dialog_state.name, field_options)
			if done {
				dialog_state.name = swap_clone(&dialog_mem, typed_name)
				confirm = true
			}
		} else {
			ui.gap(8)
			message := tprintf(
				"Are you sure you want to delete “%s”? This action cannot be undone.",
				dialog_state.name,
			)
			ui.text(message, {tone = .Muted, lines = 3, width = ui.grow()})
		}

		ui.gap(24)
		if ui.open({dir = .Row, width = ui.grow(), gap = 8, justify = .End}) {
			if ui.button("Cancel", pad = 16) {
				cancel = true
			}

			if dialog_state.kind == .Delete {
				if ui.button("Delete project", .Danger, pad = 16) {
					confirm = true
				}
				if ui.key(sdl.K_RETURN) {
					confirm = true
				}
			} else if ui.button("Save name", .Primary, pad = 16) {
				confirm = true
				if ui.focused(DIALOG_FIELD) {
					dialog_state.name = swap_clone(&dialog_mem, ui.field_text())
				}
			}
		}
	}

	if ui.key(sdl.K_ESCAPE) {
		cancel = true
	}

	if confirm {
		dialog_confirm()
	} else if cancel {
		close_dialog()
	}
}

@(private = "file")
dialog_confirm :: proc() {
	project_id := dialog_state.project

	switch dialog_state.kind {
	case .None:
	case .Rename:
		name := strings.trim_space(dialog_state.name)
		if name != "" {
			db.rename_project(project_id, name)
			if app.screen == .Editor && app.project.id == project_id {
				app.project.name = swap_clone(&app.project_name, name)
			}
		}

		close_dialog()
		if app.screen == .Dashboard {
			open_dashboard()
		}

	case .Delete:
		close_dialog()
		db.delete_project(project_id)
		toast("Project deleted")
		open_dashboard()
	}
}

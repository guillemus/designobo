package designobo

import "app:db"
import "core:strings"
import "libs:dui"

// The web app's modal dialogs for renaming and deleting a project or a theme, drawn over everything.

Dialog_Kind :: enum {
	None,
	Rename,
	Delete,
	Rename_Theme,
	Delete_Theme,
	Delete_Page,
	Move_Frames,
	Leave_Theme,
}

Dialog :: struct {
	kind:  Dialog_Kind,
	id:    i64,
	name:  string,
	uses:  int,
	field: strings.Builder,
}

dialog_state: Dialog
dialog_mem: Swap

DIALOG_WIDTH :: 430

open_dialog :: proc(kind: Dialog_Kind, id: i64, name: string, uses := 0) {
	field := dialog_state.field
	dialog_state = {kind, id, swap_clone(&dialog_mem, name), uses, field}
	strings.builder_reset(&dialog_state.field)
	strings.write_string(&dialog_state.field, name)
}

close_dialog :: proc() {
	field := dialog_state.field
	dialog_state = {}
	dialog_state.field = field
}

dialog :: proc() {
	if dialog_state.kind == .None do return
	if dialog_state.kind == .Leave_Theme {
		theme_leave_dialog()
		return
	}

	ui := dui_host.ui
	open := true
	cancel: bool
	confirm: bool

	renaming := dialog_state.kind == .Rename || dialog_state.kind == .Rename_Theme
	deleting := !renaming
	noun := "project"
	if dialog_state.kind == .Rename_Theme || dialog_state.kind == .Delete_Theme {
		noun = "theme"
	}
	if dialog_state.kind == .Delete_Page do noun = "page"

	title := tprintf("Delete %s?", noun)
	if renaming do title = tprintf("Rename %s", noun)
	moving := dialog_state.kind == .Move_Frames
	if moving {
		deleting = false
		title = "Move here?"
	}

	// Enter presses the focused button: Cancel, unless the dialog only moves things.
	if dui.dialog(ui, &open, {no_close = true, width = DIALOG_WIDTH, alert = moving}) {
		if dui.row(ui, {height = dui.fixed(24), align = .Center}) {
			dk_label(title, {weight = .Semibold})
		}

		if renaming {
			dui.gap(ui, 16)
			if dui.row(ui, {height = dui.fixed(20), align = .Center}) {
				field_title := "Project name"
				if noun == "theme" do field_title = "Theme name"
				dk_label(field_title, {weight = .Medium, tone = .Secondary})
			}

			dui.gap(ui, 8)
			field_options := dui.Field {
				label = "Name",
				width = dui.grow(),
				style = dk_field_style(40, 12),
			}
			if dui.field(ui, &dialog_state.field, field_options).submitted {
				confirm = true
			}
		} else {
			dui.gap(ui, 8)
			message := tprintf(
				"Are you sure you want to delete “%s”? This action cannot be undone.",
				dialog_state.name,
			)
			if dialog_state.kind == .Delete_Theme && dialog_state.uses > 0 {
				used_in := "1 project"
				if dialog_state.uses > 1 {
					used_in = tprintf("%d projects", dialog_state.uses)
				}
				message = tprintf(
					"“%s” is used in %s. Deleting it leaves them with no theme. This action cannot be undone.",
					dialog_state.name,
					used_in,
				)
			}
			if dialog_state.kind == .Delete_Page {
				message = page_delete_message(
					dialog_state.id,
					dialog_state.name,
					dialog_state.uses,
				)
			}
			if moving {
				message = move_frames_message(
					dialog_state.id,
					dialog_state.name,
					dialog_state.uses,
				)
			}
			dk_text(message, {tone = .Muted, width = dui.grow()})
		}

		dui.gap(ui, 24)
		if dui.row(ui, {width = dui.grow(), gap = 8, justify = .End}) {
			if dk_button("Cancel", pad = 16) do cancel = true

			if deleting {
				if dk_button(tprintf("Delete %s", noun), .Danger, pad = 16) {
					confirm = true
				}
			} else if moving {
				if dk_button("Move", .Primary, pad = 16) do confirm = true
			} else if dk_button("Save name", .Primary, pad = 16) {
				confirm = true
			}
		}
	}

	if !open {
		cancel = true
	}
	if renaming {
		dialog_state.name = swap_clone(&dialog_mem, strings.to_string(dialog_state.field))
	}

	if confirm {
		dialog_confirm()
	} else if cancel {
		close_dialog()
	}
}

@(private = "file")
dialog_confirm :: proc() {
	project_id := dialog_state.id

	switch dialog_state.kind {
	case .None, .Leave_Theme:
	case .Rename:
		name := strings.trim_space(dialog_state.name)
		if name != "" &&
		   db_saved(db.project_rename(project_id, name), "Can't rename the project") {
			if app.screen == .Editor && app.project.id == project_id {
				app.project.name = swap_clone(&app.project_name, name)
			}
		}

		close_dialog()
		if app.screen == .Dashboard do open_dashboard()

	case .Delete:
		close_dialog()
		if !db_saved(db.project_delete(project_id), "Can't delete the project") do return
		toast("Project deleted")
		open_dashboard()

	case .Rename_Theme:
		name := strings.trim_space(dialog_state.name)
		if name == "" {
			close_dialog()
			return
		}
		other, err := db.theme_named(name, tick_alloc())
		if err == nil && other.id != dialog_state.id {
			toast(tprintf("There's already a theme called %s", other.name))
			return
		}

		if !db_saved(db.theme_rename(dialog_state.id, name), "Can't rename the theme") do return
		close_dialog()
		open_dashboard()

	case .Delete_Page:
		page_id := dialog_state.id
		close_dialog()
		delete_page(page_id)

	case .Move_Frames:
		close_dialog()
		paste_clip()

	case .Delete_Theme:
		theme_id := dialog_state.id
		close_dialog()
		if !db_saved(delete_theme(theme_id), "Can't delete the theme") do return
		toast("Theme deleted")
		open_dashboard()
	}
}

@(private = "file")
delete_theme :: proc(id: i64) -> (err: db.Error) {
	db.begin() or_return
	defer if err != nil do db.rollback()

	db.theme_delete(id) or_return
	return db.commit()
}

// page_delete_message says what deleting a page takes with it: its frames, and the instances of
// them on other pages, which are detached into plain layers.
page_delete_message :: proc(page_id: i64, name: string, users: int) -> string {
	frames := 0
	if app.designs != nil {
		for frame in app.designs.frames {
			if frame.page == page_id do frames += 1
		}
	}

	message := tprintf("Delete “%s”", name)
	switch frames {
	case 0:
		message = tprintf("%s? It has no frames.", message)
	case 1:
		message = tprintf("%s and its frame?", message)
	case:
		message = tprintf("%s and its %d frames?", message, frames)
	}

	if users == 1 {
		message = tprintf(
			"%s A frame on another page places them, so it gets their layers instead.",
			message,
		)
	} else if users > 1 {
		message = tprintf(
			"%s %d frames on other pages place them, so they get their layers instead.",
			message,
			users,
		)
	}

	return tprintf("%s This action cannot be undone.", message)
}

// move_frames_message says what moving cut frames out of project from does there: the frames
// that place them get their layers instead.
move_frames_message :: proc(from: i64, names: string, users: int) -> string {
	project_name := "the project they come from"
	for project in db.project_list() or_else nil {
		if project.id == from do project_name = tprintf("“%s”", project.name)
	}

	switch users {
	case 0:
		return tprintf(
			"“%s” moves out of %s. This action cannot be undone.",
			names,
			project_name,
		)
	case 1:
		return tprintf(
			"“%s” moves out of %s, and the frame there that places it gets its layers instead. This action cannot be undone.",
			names,
			project_name,
		)
	}

	return tprintf(
		"“%s” moves out of %s, and the %d frames there that place it get its layers instead. This action cannot be undone.",
		names,
		project_name,
		users,
	)
}

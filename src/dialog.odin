package designobo

import "../vendor/doui"
import "core:strings"
import "db"

// The web app's modal dialogs for renaming and deleting a project or a theme, drawn over everything.

Dialog_Kind :: enum {
	None,
	Rename,
	Delete,
	Rename_Theme,
	Delete_Theme,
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

@(private = "file")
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
	if dialog_state.kind == .None {
		return
	}

	ctx := &doui_host.ctx
	open := true
	cancel: bool
	confirm: bool

	renaming := dialog_state.kind == .Rename || dialog_state.kind == .Rename_Theme
	deleting := !renaming
	noun := "project"
	if dialog_state.kind == .Rename_Theme || dialog_state.kind == .Delete_Theme {
		noun = "theme"
	}

	title := tprintf("Delete %s?", noun)
	if renaming {
		title = tprintf("Rename %s", noun)
	}

	if doui.dialog(ctx, &open, {no_close = true, width = DIALOG_WIDTH}) {
		if doui.row(ctx, {height = doui.fixed(24), align = .Center}) {
			dk_label(title, {weight = .Semibold})
		}

		if renaming {
			doui.gap(ctx, 16)
			if doui.row(ctx, {height = doui.fixed(20), align = .Center}) {
				field_title := "Project name"
				if noun == "theme" {
					field_title = "Theme name"
				}
				dk_label(field_title, {weight = .Medium, tone = .Secondary})
			}

			doui.gap(ctx, 8)
			field_options := doui.Field {
				label = "Name",
				width = doui.grow(),
				style = dk_field_style(40, 12),
			}
			if doui.field(ctx, &dialog_state.field, field_options).submitted {
				confirm = true
			}
		} else {
			doui.gap(ctx, 8)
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
			dk_text(message, {tone = .Muted, width = doui.grow()})
		}

		doui.gap(ctx, 24)
		if doui.row(ctx, {width = doui.grow(), gap = 8, justify = .End}) {
			if dk_button("Cancel", pad = 16) {
				cancel = true
			}

			if deleting {
				if dk_button(tprintf("Delete %s", noun), .Danger, pad = 16) {
					confirm = true
				}
				if doui.key_pressed(ctx, .Enter) {
					confirm = true
				}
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

	case .Rename_Theme:
		name := strings.trim_space(dialog_state.name)
		if name == "" {
			close_dialog()
			return
		}
		other, taken := db.theme_named(name, tick_alloc())
		if taken && other.id != dialog_state.id {
			toast(tprintf("There's already a theme called %s", other.name))
			return
		}

		db.rename_theme(dialog_state.id, name)
		close_dialog()
		open_dashboard()

	case .Delete_Theme:
		theme_id := dialog_state.id
		close_dialog()
		db.begin()
		db.delete_theme(theme_id)
		db.commit()
		toast("Theme deleted")
		open_dashboard()
	}
}

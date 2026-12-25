package designobo

import "app:arena"
import "app:db"
import "app:design"
import "app:render"
import "base:runtime"
import "core:math"
import "core:mem/virtual"
import "core:strings"
import "libs:dui"

// A theme's changes that aren't saved yet, kept until Save writes them or Discard drops them, even
// while another project is open. The canvas draws the saved theme with them on top.

Theme_Edit :: struct {
	light, dark: Maybe(string),
}

theme_overlay :: proc(saved: design.Theme_Var, edit: Theme_Edit) -> design.Theme_Var {
	return {edit.light.? or_else saved.light, edit.dark.? or_else saved.dark}
}

Theme_Draft :: struct {
	arena:             virtual.Arena,
	changes:           map[string]Theme_Edit,
	guidelines_base:   string,
	guidelines:        string,
	guidelines_edited: bool,
	rev:               i64,
	saved_rev:         i64, // the saved theme's when rev was given
}

// By the theme's id.
theme_drafts: map[i64]^Theme_Draft

// A draft's rev is negative, so nothing drawn with it is taken for the saved theme's.
theme_draft_revs: i64

// Frames of the open page still drawn with the theme as it was, the longest waiting first.
theme_stale: [dynamic]i64

theme_drafted :: proc(designs: ^Designs) -> bool {
	return designs.library.theme != nil && designs.theme_rev < 0
}

@(private = "file")
theme_draft_get :: proc() -> ^Theme_Draft {
	if app_theme() == nil do return nil

	return theme_drafts[app.designs.theme_id]
}

@(private = "file")
theme_draft_make :: proc(theme_id: i64) -> ^Theme_Draft {
	if draft, found := theme_drafts[theme_id]; found {
		return draft
	}

	if theme_drafts == nil {
		theme_drafts = make(map[i64]^Theme_Draft, runtime.heap_allocator())
	}

	draft := new(Theme_Draft, runtime.heap_allocator())
	draft.changes = make(map[string]Theme_Edit, virtual.arena_allocator(&draft.arena))
	theme_drafts[theme_id] = draft

	return draft
}

// theme_draft_apply gives designs its saved theme with the draft's changes on top.
theme_draft_apply :: proc(designs: ^Designs) {
	designs.library.theme = &designs.theme
	designs.theme_rev = designs.theme_saved_rev

	draft := theme_drafts[designs.theme_id]
	if draft == nil || len(draft.changes) == 0 do return

	if designs.theme_edited.vars == nil {
		designs.theme_edited.vars = make(map[string]design.Theme_Var, designs.allocator)
	}
	designs.theme_edited.name = designs.theme.name
	clear(&designs.theme_edited.vars)
	for name, value in designs.theme.vars {
		designs.theme_edited.vars[name] = value
	}
	for name, edit in draft.changes {
		designs.theme_edited.vars[name] = theme_overlay(designs.theme.vars[name], edit)
	}

	if draft.rev == 0 || draft.saved_rev != designs.theme_saved_rev {
		theme_draft_revs -= 1
		draft.rev = theme_draft_revs
		draft.saved_rev = designs.theme_saved_rev
	}

	designs.library.theme = &designs.theme_edited
	designs.theme_rev = draft.rev
}

theme_draft_set :: proc(name, value: string) {
	vars := app_theme()
	if vars == nil do return

	designs := app.designs
	next := vars.vars[name]

	_, is_color := design.theme_color(vars, name, theme_panel.dark)
	has_dark_value := next.dark != "" || is_color || !is_mode_free(name)
	dark := theme_panel.dark && has_dark_value

	saved, was_saved := designs.theme.vars[name]
	saved_value := saved.light
	if dark do saved_value = saved.dark

	draft := theme_draft_make(designs.theme_id)
	draft_allocator := virtual.arena_allocator(&draft.arena)
	next_edit := draft.changes[name]
	mode := &next_edit.light
	if dark do mode = &next_edit.dark
	if was_saved && same_theme_value(saved_value, value) {
		mode^ = nil
	} else {
		mode^ = strings.clone(value, draft_allocator)
	}

	if next_edit.light == nil && next_edit.dark == nil {
		delete_key(&draft.changes, name)
	} else if name in draft.changes {
		draft.changes[name] = next_edit
	} else {
		name_copy := strings.clone(name, draft_allocator)
		draft.changes[name_copy] = next_edit
	}

	draft.rev = 0
	theme_draft_apply(designs)
	theme_stale_mark()
}

// same_theme_value says whether two values are the same color or length, however they're written.
@(private = "file")
same_theme_value :: proc(a, b: string) -> bool {
	if a == b do return true

	a_color, a_is_color := design.parse_color(a)
	b_color, b_is_color := design.parse_color(b)
	if a_is_color && b_is_color do return a_color == b_color

	lengths := design.Lengths {
		font_size = EDITOR_FONT_SIZE,
	}
	a_px, a_is_length := design.lengths_px(lengths, a)
	b_px, b_is_length := design.lengths_px(lengths, b)
	return a_is_length && b_is_length && math.abs(a_px - b_px) < 0.001
}

theme_guidelines :: proc() -> string {
	draft := theme_draft_get()
	if draft != nil && draft.guidelines_edited do return draft.guidelines

	return app.designs.theme_guidelines
}

theme_guidelines_set :: proc(text: string) {
	draft := theme_draft_make(app.designs.theme_id)
	allocator := virtual.arena_allocator(&draft.arena)
	if !draft.guidelines_edited {
		draft.guidelines_base = strings.clone(app.designs.theme_guidelines, allocator)
	}
	draft.guidelines = strings.clone(text, allocator)
	draft.guidelines_edited =
		guideline_lines(text) != guideline_lines(app.designs.theme_guidelines)
}

// theme_value_changed says whether the value the panel shows for name isn't the saved one.
theme_value_changed :: proc(name: string) -> bool {
	draft := theme_draft_get()
	if draft == nil || name not_in draft.changes do return false

	saved, was_saved := design.theme_value(&app.designs.theme, name, theme_panel.dark)
	value, _ := design.theme_value(app_theme(), name, theme_panel.dark)
	return !was_saved || value != saved
}

theme_shadows_changed :: proc() -> bool {
	for level in SHADOW_LEVELS {
		if theme_value_changed(level[0]) do return true
	}

	return theme_value_changed("shadow-color")
}

// theme_change_count counts the shadows as one value: they're set together.
theme_change_count :: proc() -> int {
	draft := theme_draft_get()
	if draft == nil do return 0

	count := 0
	shadows_changed := false
	for name in draft.changes {
		if other_group(name) == "Shadows" {
			shadows_changed = true
		} else {
			count += 1
		}
	}
	if shadows_changed do count += 1
	if draft.guidelines_edited do count += 1

	return count
}

theme_draft_save :: proc() -> bool {
	draft := theme_draft_get()
	if draft == nil do return true
	ok, err := theme_draft_save_tx(draft)
	if !db_saved(err, "Can't save theme") || !ok do return false

	theme_draft_drop()
	return true
}

@(private = "file")
theme_draft_save_tx :: proc(draft: ^Theme_Draft) -> (ok: bool, err: db.Error) {
	db.begin() or_return
	defer if !ok || err != nil do db.rollback()

	theme_id := app.designs.theme_id
	saved := theme_write_changes(
		theme_id,
		draft.changes,
		draft.guidelines_edited,
		draft.guidelines_base,
		guideline_lines(draft.guidelines),
	) or_return
	if !saved do return false, nil
	db.project_touch(app.project.id) or_return
	return true, db.commit()
}

// Both editors call this inside BEGIN IMMEDIATE. Only replace modes the user edited.
theme_write_changes :: proc(
	id: i64,
	changes: map[string]Theme_Edit,
	edit_guidelines: bool,
	base, guidelines: string,
) -> (
	ok: bool,
	err: db.Error,
) {
	row := db.theme_get(id, tick_alloc()) or_return
	if edit_guidelines && row.guidelines != base {
		toast("Guidelines changed elsewhere. Copy your edits before reloading the theme.")
		return false, nil
	}
	if len(changes) > 0 {
		vars := db.theme_vars(id, tick_alloc()) or_return
		current := make(map[string]design.Theme_Var, tick_alloc())
		for value in vars {
			current[value.name] = {value.light, value.dark}
		}
		for name, edit in changes {
			value := theme_overlay(current[name], edit)
			db.theme_set_var(id, {name, value.light, value.dark}) or_return
		}
	}
	if edit_guidelines do db.theme_set_guidelines(id, guidelines) or_return
	return true, nil
}

// theme_draft_drop goes back to the theme in the database.
theme_draft_drop :: proc() {
	color_picker_close()
	theme_editor.pop = .None
	theme_panel.guidelines_revision += 1
	dui.blur(dui_host.ui)

	theme_id := app.designs.theme_id
	draft := theme_drafts[theme_id]
	delete_key(&theme_drafts, theme_id)

	load_theme(app.designs)
	theme_stale_mark()

	if draft != nil {
		arena.destroy(&draft.arena)
		free(draft, runtime.heap_allocator())
	}
}

theme_stale_mark :: proc() {
	if theme_stale == nil {
		theme_stale = make([dynamic]i64, runtime.heap_allocator())
	}

	waiting := make(map[i64]bool, allocator = tick_alloc())
	for id in theme_stale {
		waiting[id] = true
	}
	for frame in app.frames {
		if !waiting[frame.id] do append(&theme_stale, frame.id)
	}
}

// theme_stale_draw draws the frames waiting for the theme, the ones in view first, while the app's
// frame has room. The rest wait for the next ones.
theme_stale_draw :: proc() {
	for len(theme_stale) > 0 {
		if !dui.sched_room(render.sched, render.unit_full, FULL_DRAW_WEIGHT) {
			clock.busy = true
			return
		}

		next_idx := 0
		for id, i in theme_stale {
			slot := render.frame_slot(frame_key(id))
			if slot >= 0 && frame_on_canvas(slot) {
				next_idx = i
				break
			}
		}

		frame := find_design(app.designs, theme_stale[next_idx])
		ordered_remove(&theme_stale, next_idx)
		if frame == nil || frame.page != app.page do continue

		dui.sched_unit_begin(render.sched, render.unit_full)
		theme_stale_draw_frame(frame)
		dui.sched_unit_end(render.sched, FULL_DRAW_WEIGHT)
	}
}

@(private = "file")
theme_stale_draw_frame :: proc(frame: ^Design) {
	key := strings.clone(frame_key(frame.id), tick_alloc())
	slot := render.frame_slot(key)
	if slot < 0 || render.frame_is_stub(slot) {
		draw_in_full(key, true)
		return
	}

	lazy := render.state.frames[slot].lazy
	draw_frame(frame)
	render.frame_set_lazy(render.frame_slot(key), lazy)
}

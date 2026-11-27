package designobo

import "app:db"
import "app:platform"
import "app:render"
import "base:runtime"
import "core:strings"
import sdl "libs:dui/libs/sdl3"

// Back and forward between places, like a browser: the mouse's side buttons, or ⌘[ and ⌘].
// A place is the dashboard, or a page of a project with its camera and selection. Jumps add
// places (opening a project, a page, the dashboard, a palette result); panning and selecting
// don't. In memory only.

Place :: struct {
	project:   i64, // 0 for the dashboard
	page:      i64,
	camera:    [3]f64,
	selection: string, // selected node ids, one per line
}

Nav :: struct {
	back, forward: [dynamic]Place,
	inside:        int, // nested opens, and going back or forward, record nothing
	ready:         bool, // something has been shown
	mem:           Swap,
}

nav: Nav

NAV_MAX :: 50

NAV_ARENA_LIMIT :: 64 << 10

here :: proc() -> Place {
	if app.screen == .Dashboard {
		return {}
	}

	camera := render.state.camera
	place := Place {
		project   = app.project.id,
		page      = app.page,
		camera    = {camera.x, camera.y, camera.zoom},
		selection = strings.join(app.selection[:], "\n", nav_alloc()),
	}

	return place
}

// Places drop out one by one, so once the arena is big the live ones move to a fresh one.
nav_alloc :: proc() -> runtime.Allocator {
	current_arena := &nav.mem.arenas[nav.mem.current]
	if current_arena.total_used > NAV_ARENA_LIMIT {
		fresh_alloc := swap(&nav.mem)
		for &place in nav.back {
			place.selection = strings.clone(place.selection, fresh_alloc)
		}
		for &place in nav.forward {
			place.selection = strings.clone(place.selection, fresh_alloc)
		}
	}

	return swap_alloc(&nav.mem)
}

same_place :: proc(a, b: Place) -> bool {
	same_page := a.project == b.project && a.page == b.page
	same_view := a.camera == b.camera && a.selection == b.selection
	return same_page && same_view
}

// Called before any jump: remembers where we were, and drops the way forward.
nav_leave :: proc() {
	if !nav.ready || nav.inside > 0 || app.bare {
		return
	}

	place := here()
	back_count := len(nav.back)
	if back_count == 0 || !same_place(nav.back[back_count - 1], place) {
		append(&nav.back, place)
		if len(nav.back) > NAV_MAX {
			ordered_remove(&nav.back, 0)
		}
	}

	clear(&nav.forward)
}

// Steps back (direction < 0) or forward, skipping places deleted since.
nav_go :: proc(direction: int) {
	from_places := &nav.back
	to_places := &nav.forward
	if direction > 0 {
		from_places = &nav.forward
		to_places = &nav.back
	}

	for len(from_places) > 0 {
		place := pop(from_places)
		if !place_exists(place) {
			continue
		}

		append(to_places, here())
		nav.inside += 1
		defer nav.inside -= 1

		if place.project == 0 {
			open_dashboard()
			return
		}

		if app.screen == .Editor && app.project.id == place.project {
			if app.page != place.page {
				open_page(place.page)
			}
		} else {
			open_project(place.project, place.page)
		}

		render.camera_set_view(place.camera.x, place.camera.y, place.camera.z)

		selected_ids := strings.split(place.selection, "\n", tick_alloc())
		if place.selection == "" {
			selected_ids = nil
		}
		select_only(..selected_ids)
		prune_selection()

		return
	}
}

place_exists :: proc(place: Place) -> bool {
	if place.project == 0 {
		return true
	}

	project, ok := db.page_project(place.page)
	return ok && project == place.project
}

nav_keys :: proc() {
	overlay_open := dialog_state.kind != .None || palette_state.open || theme_editor.open
	if overlay_open || app.bare || app.screen == .Welcome {
		return
	}

	if platform.state.nav_button != 0 {
		nav_go(platform.state.nav_button)
		return
	}

	if render.state.text_edit.active {
		return
	}

	if take_key(sdl.K_LEFTBRACKET, {.Cmd}) {
		nav_go(-1)
	}
	if take_key(sdl.K_RIGHTBRACKET, {.Cmd}) {
		nav_go(1)
	}
}

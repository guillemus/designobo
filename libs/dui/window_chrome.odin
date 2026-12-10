package dui

// Marks rect as an area that moves the window when dragged, for apps that draw their own title
// bar. Call it every frame. Buttons, fields, drag sources and open layers inside it still take
// the pointer; a double click there zooms or minimizes the window as the system setting says.
window_drag_area :: proc(ui: ^UI, rect: Rect) {
	if rect.w <= 0 || rect.h <= 0 do return

	append(&ui.shell.drag_areas, rect)
}

// Whether a press at point, in window coordinates, moves the window, from the last finished
// frame's drag areas and hits.
window_drag_at :: proc(ui: ^UI, point: Vec2) -> bool {
	inside := false
	for rect in ui.shell.drag_areas {
		if rect_contains(rect, point) {
			inside = true
			break
		}
	}
	if !inside do return false

	for layer in ui.open_layers {
		if node, ok := prev_get(ui, layer.id); ok && rect_contains(node.rect, point) {
			return false
		}
	}

	TAKES_POINTER :: Node_Flags{.Clickable, .Text_Input, .Layer, .Modal, .Drags}
	for hit in ui.prev_hits {
		if hit.flags & TAKES_POINTER == {} do continue

		if local, ok := hit_local(ui, hit, point); ok && rect_contains(hit.rect, local) {
			return false
		}
	}
	return true
}

// The space the window's title bar takes when the app draws its own (Window.custom_titlebar):
// leading is where content can start beside the traffic lights, height the title bar's height.
// Both are 0 otherwise and in full screen.
titlebar_inset :: proc(ui: ^UI) -> (leading: f32, height: f32) {
	return ui.shell.titlebar.x, ui.shell.titlebar.y
}

// True once after the user asked to quit (Cmd-Q, the Quit menu item, the Dock, logout). Calling it
// opts the app in: quitting then waits for quit, so the app can ask to save first, or ignore the
// request to cancel. Apps that never call it quit right away.
quit_requested :: proc(ui: ^UI) -> bool {
	ui.shell.quit_watch = true
	if ui.shell.quit_requested {
		ui.shell.quit_requested = false
		return true
	}
	return false
}

// Quits the app without asking again, as after the user confirmed quit_requested.
quit :: proc(ui: ^UI) {
	ui.shell.quit_now = true
	if ui.host.wake != nil {
		ui.host.wake(ui.host.user)
	}
}

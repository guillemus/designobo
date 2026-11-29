package dui

import "core:strings"

// What the OS hands the app outside its window's input: files and URLs to open (Finder, the
// Dock, `open`, URL schemes) and files dropped on the window.
@(private)
Shell :: struct {
	incoming:        [dynamic]Shell_Item,
	pending:         [dynamic]Shell_Item,
	opened:          [dynamic]string,
	urls:            [dynamic]string,
	dropped:         [dynamic]string,
	drop_at:         Vec2,
	doc:             Doc_State,
	shown_path:      string,
	shown_edited:    bool,
	close_requested: bool,
	close_now:       bool,
	quit_watch:      bool,
	quit_requested:  bool,
	quit_now:        bool,
	drag_areas:      [dynamic]Rect,
	titlebar:        Vec2,
	panel_open:      bool,
	panel_done:      bool,
	panel_closed:    bool,
	panel_pending:   [dynamic]string,
	panel_paths:     [dynamic]string,
	panel_error:     string,
	drag_out:        Drag_Out,
	drop:            Drop_State,
}

@(private)
Shell_Item :: struct {
	kind: Shell_Kind,
	text: string,
	at:   Vec2,
}

@(private)
Shell_Kind :: enum u8 {
	Open,
	Url,
	Drop,
}

// Files the OS asked the app to open this frame: Finder double-clicks, Dock drops, `open`.
opened_files :: proc(ui: ^Context) -> []string {
	return ui.shell.opened[:]
}

// URLs of the app's schemes the OS asked it to open this frame.
opened_urls :: proc(ui: ^Context) -> []string {
	return ui.shell.urls[:]
}

// Files dropped on the window this frame, and where they landed.
dropped_files :: proc(ui: ^Context) -> (paths: []string, at: Vec2) {
	ui.shell.drop.files_read = true
	return ui.shell.dropped[:], ui.shell.drop_at
}

// Files dropped on the window at pos, as one drop, for hosts without SDL's drop events.
input_drop_files :: proc(ui: ^Context, paths: []string, pos: Vec2) {
	for path in paths do shell_receive(ui, path, true, pos)
	shell_complete(ui)
}

// Files the OS asked the app to open (the Finder, the Dock), for hosts without SDL's events.
input_open_files :: proc(ui: ^Context, paths: []string) {
	for path in paths do shell_receive(ui, path, false, {})
	shell_complete(ui)
}

// A URL has a scheme before "://"; anything else the OS hands over is a path.
@(private)
is_url :: proc(text: string) -> bool {
	scheme, _, rest := strings.partition(text, "://")
	if scheme == "" do return false

	if rest == "" && !strings.has_suffix(text, "://") {
		return false
	}

	for char, char_idx in scheme {
		switch char {
		case 'a' ..= 'z', 'A' ..= 'Z':
		case '0' ..= '9', '+', '-', '.':
			if char_idx == 0 {
				return false
			}
		case:
			return false
		}
	}
	return true
}

// The host calls this for each file, URL or drop the OS delivered, then shell_complete once the
// batch is over; `window` is false for app-level requests.
@(private)
shell_receive :: proc(ui: ^Context, text: string, window: bool, at: Vec2) {
	item := Shell_Item {
		text = strings.clone(text, ui.allocator),
		at   = at,
	}

	switch {
	case window:
		item.kind = .Drop
	case is_url(text) && !strings.has_prefix(text, "file://"):
		item.kind = .Url
	}

	append(&ui.shell.pending, item)
}

@(private)
shell_complete :: proc(ui: ^Context) {
	append(&ui.shell.incoming, ..ui.shell.pending[:])
	clear(&ui.shell.pending)
	ui.dirty = true
}

@(private)
shell_frame_begin :: proc(ui: ^Context) {
	shell := &ui.shell
	clear(&shell.opened)
	clear(&shell.urls)
	clear(&shell.dropped)
	clip_watch_frame(ui)
	shell.doc.used = false
	for item in shell.incoming {
		text := tclone(ui, item.text)
		delete(item.text, ui.allocator)
		switch item.kind {
		case .Open:
			append(&shell.opened, text)
		case .Url:
			append(&shell.urls, text)
		case .Drop:
			append(&shell.dropped, text)
			shell.drop_at = item.at
		}
	}
	clear(&shell.incoming)

	clear(&shell.panel_paths)
	shell.panel_closed = shell.panel_done
	shell.panel_done = false
	for path in shell.panel_pending {
		append(&shell.panel_paths, tclone(ui, path))
		delete(path, ui.allocator)
	}
	clear(&shell.panel_pending)

	delivered_count := len(shell.opened) + len(shell.urls) + len(shell.dropped)
	if delivered_count > 0 || shell.panel_closed {
		ui.dirty = true
	}
}

@(private)
shell_destroy :: proc(ui: ^Context) {
	shell := &ui.shell
	for item in shell.incoming {
		delete(item.text, ui.allocator)
	}
	for item in shell.pending {
		delete(item.text, ui.allocator)
	}
	delete(shell.incoming)
	delete(shell.pending)
	delete(shell.shown_path)
	shell_doc_destroy(ui)
	for path in shell.panel_pending {
		delete(path, ui.allocator)
	}
	delete(shell.panel_pending)
	delete(shell.panel_paths)
	delete(shell.panel_error, ui.allocator)
	delete(shell.opened)
	delete(shell.urls)
	delete(shell.dropped)
	delete(shell.drag_areas)
	drag_out_destroy(ui)
}

@(private)
has_modal_layer :: proc(ui: ^Context) -> bool {
	for layer in ui.open_layers {
		if layer.modal do return true
	}
	return false
}

@(private)
shell_frame_end :: proc(ui: ^Context) {
	drop_frame_end(ui)
}

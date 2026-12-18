package dui

import "core:strings"

File_Panel_Kind :: enum u8 {
	Open,
	Save,
	Folder,
}

File_Panel :: struct {
	kind:     File_Panel_Kind,
	// File extensions the panel accepts, like {"txt", "md"}; any file when empty.
	filters:  []string,
	multiple: bool,
	// The folder to start in; for Save, a path whose name is the default file name. When empty
	// the panel starts where the user last was.
	location: string,
	title:    string,
	accept:   string,
}

// Shows the native open or save panel, as a sheet on the window on macOS. The window keeps
// running; the choice comes back through file_panel_result. False while a panel is already open.
show_file_panel :: proc(ui: ^UI, panel: File_Panel) -> bool {
	if ui.shell.panel_open || ui.host.file_panel == nil {
		return false
	}
	ui.shell.panel_open = true
	ui.host.file_panel(ui.host.user, panel)
	return true
}

// True in the frame the panel closes, with the chosen paths; none when the user cancelled.
file_panel_result :: proc(ui: ^UI) -> (paths: []string, closed: bool) {
	return ui.shell.panel_paths[:], ui.shell.panel_closed
}

// Why the panel that closed this frame failed, as the OS put it, such as the app not being
// allowed to open files; empty when it worked or the user cancelled.
file_panel_error :: proc(ui: ^UI) -> string {
	error_text: string
	if ui.shell.panel_closed {
		error_text = ui.shell.panel_error
	}
	return error_text
}

// The host calls this when the panel closes: no paths when the user cancelled.
input_file_panel :: proc(ui: ^UI, paths: []string, error := "") {
	shell := &ui.shell
	delete(shell.panel_error, ui.allocator)
	shell.panel_error = strings.clone(error, ui.allocator)
	for path in shell.panel_pending {
		delete(path, ui.allocator)
	}
	clear(&shell.panel_pending)
	for path in paths {
		append(&shell.panel_pending, strings.clone(path, ui.allocator))
	}
	shell.panel_open = false
	shell.panel_done = true
	ui.dirty = true
}

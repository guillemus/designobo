package dui

import "core:strings"

@(private)
Doc_State :: struct {
	path:   string,
	edited: bool,
	used:   bool,
}

// The window's document, called every frame with the file it shows ("" while untitled) and
// whether it has unsaved changes. The window shows the edited dot in its close button and the
// file as its proxy icon, and closing an edited document only sets close_requested. Reading and
// writing the file is the app's job.
document :: proc(ui: ^Context, path: string, edited: bool) {
	doc := &ui.shell.doc
	doc.used = true
	doc.edited = edited
	if path != doc.path {
		delete(doc.path)
		doc.path = strings.clone(path)
	}
}

// True once after the user asked to close the window while its document had unsaved changes;
// ask to save, then call close_window or keep the window open.
close_requested :: proc(ui: ^Context) -> bool {
	if ui.shell.close_requested {
		ui.shell.close_requested = false
		return true
	}
	return false
}

// Closes the window as its close button would, without asking about unsaved changes.
close_window :: proc(ui: ^Context) {
	ui.shell.close_now = true
	if ui.host.wake != nil {
		ui.host.wake(ui.host.user)
	}
}

@(private)
shell_doc_destroy :: proc(ui: ^Context) {
	delete(ui.shell.doc.path)
}

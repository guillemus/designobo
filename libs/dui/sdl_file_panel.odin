#+build !js
#+private
package dui

import "base:runtime"
import "core:c"
import "core:strings"
import sdl "libs/sdl3"

// The wake event's code when it carries a closed file panel's paths in data1.
PANEL_CLOSED_CODE :: 1

Panel_Closed :: struct {
	paths: []string,
	error: string,
}

// Set by tests: the OS refuses the app file access, as for a sandboxed app without it.
file_panel_denied: bool

file_panel_show :: proc(user: rawptr, panel: File_Panel) {
	host := (^Sdl_Host)(user)
	props := sdl.CreateProperties()
	defer sdl.DestroyProperties(props)

	cstr :: proc(text: string) -> cstring {
		return strings.clone_to_cstring(text, context.temp_allocator)
	}

	_ = sdl.SetPointerProperty(props, sdl.PROP_FILE_DIALOG_WINDOW_POINTER, host.window)
	_ = sdl.SetBooleanProperty(props, sdl.PROP_FILE_DIALOG_MANY_BOOLEAN, panel.multiple)
	location := panel.location
	when DUI_TEST {
		if location == "" do location = script_panel_folder(&host.script)
	}

	if location != "" do _ = sdl.SetStringProperty(props, sdl.PROP_FILE_DIALOG_LOCATION_STRING, cstr(location))
	if panel.title != "" do _ = sdl.SetStringProperty(props, sdl.PROP_FILE_DIALOG_TITLE_STRING, cstr(panel.title))
	if panel.accept != "" do _ = sdl.SetStringProperty(props, sdl.PROP_FILE_DIALOG_ACCEPT_STRING, cstr(panel.accept))

	filter: sdl.DialogFileFilter
	if len(panel.filters) > 0 {
		pattern := cstr(strings.join(panel.filters, ";", context.temp_allocator))
		filter = {pattern, pattern}
		_ = sdl.SetPointerProperty(props, sdl.PROP_FILE_DIALOG_FILTERS_POINTER, &filter)
		_ = sdl.SetNumberProperty(props, sdl.PROP_FILE_DIALOG_NFILTERS_NUMBER, 1)
	}
	when DUI_TEST {
		if file_panel_denied {
			_ = sdl.SetError("the app is not allowed to open files")
			file_panel_done(nil, nil, -1)
			return
		}
		if windowless {
			_ = sdl.SetError("a windowless run shows no file panels")
			file_panel_done(nil, nil, -1)
			return
		}
	}
	kind: sdl.FileDialogType
	switch panel.kind {
	case .Open:
		kind = .OPENFILE
	case .Save:
		kind = .SAVEFILE
	case .Folder:
		kind = .OPENFOLDER
	}
	sdl.ShowFileDialogWithProperties(kind, file_panel_done, nil, props)
}

// SDL may call this off the main thread, so it posts the paths to the event loop.
file_panel_done :: proc "c" (user: rawptr, files: [^]cstring, filter: c.int) {
	context = runtime.default_context()
	paths := make([dynamic]string)
	file_idx := 0
	for files != nil && files[file_idx] != nil {
		append(&paths, strings.clone_from_cstring(files[file_idx]))
		file_idx += 1
	}
	closed := new(Panel_Closed)
	closed.paths = paths[:]
	// SDL passes no list when the panel failed, and an empty one when the user cancelled.
	if files == nil {
		closed.error = strings.clone_from_cstring(sdl.GetError())
	}
	event: sdl.Event
	event.type = sdl.EventType(shell_wake_event)
	event.user.code = PANEL_CLOSED_CODE
	event.user.data1 = closed
	if !sdl.PushEvent(&event) {
		panel_closed_free(closed)
	}
}

panel_closed_free :: proc(closed: ^Panel_Closed) {
	context = runtime.default_context()
	for path in closed.paths {
		delete(path)
	}
	delete(closed.paths)
	delete(closed.error)
	free(closed)
}
@(private)
shell_wake_event: u32

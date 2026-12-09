#+build darwin
#+private
package dui

import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import sdl "libs/sdl3"

@(private = "file")
send :: intrinsics.objc_send

// NSDragOperation bits.
DROP_COPY :: 1
DROP_LINK :: 2
DROP_GENERIC :: 4
DROP_MOVE :: 16

@(private = "file")
Drag_Method :: #type proc "c" (self: NS.id, cmd: NS.SEL, info: ^NS.Object) -> NS.UInteger

// SDL's window answers OS drags for its drop events; dui wraps that to say which drags the
// window takes, so the OS shows the right cursor.
@(private = "file")
drop_os: struct {
	installed: bool,
	windows:   [dynamic]^Window,
	entered:   Drag_Method,
	updated:   Drag_Method,
	exited:    proc "c" (self: NS.id, cmd: NS.SEL, info: ^NS.Object),
}

@(private = "file")
window_of :: proc(nswindow: NS.id) -> ^Window {
	for win in drop_os.windows {
		props := sdl.GetWindowProperties(win.window)
		handle := NS.id(sdl.GetPointerProperty(props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
		if handle == nswindow do return win
	}
	return nil
}

@(private = "file")
kind_of :: proc(info: ^NS.Object) -> Drop_Kind {
	pasteboard := send(^NS.Object, info, "draggingPasteboard")
	types := send(^NS.Object, pasteboard, "types")
	kind := Drop_Kind.Unknown
	for type_idx in 0 ..< int(send(NS.UInteger, types, "count")) {
		switch send(^NS.String, types, "objectAtIndex:", NS.UInteger(type_idx))->odinString() {
		case "public.file-url", "NSFilenamesPboardType":
			return .Files
		case "public.utf8-plain-text", "NSStringPboardType":
			kind = .Text
		}
	}
	return kind
}

// The window's answer for the drag: what the target under it does, within what the source allows.
@(private = "file")
drop_answer :: proc(win: ^Window, info: ^NS.Object) -> NS.UInteger {
	mask := send(NS.UInteger, info, "draggingSourceOperationMask")
	switch win.ui.shell.drop.operation {
	case .None:
		return 0
	case .Copy:
		if mask & DROP_COPY != 0 do return DROP_COPY

		return mask & DROP_GENERIC
	case .Move:
		if mask & DROP_MOVE != 0 do return DROP_MOVE

		return mask & DROP_GENERIC
	}
	return 0
}

@(private = "file")
on_entered :: proc "c" (self: NS.id, cmd: NS.SEL, info: ^NS.Object) -> NS.UInteger {
	context = runtime.default_context()
	_ = drop_os.entered(self, cmd, info)
	win := window_of(self)
	if win == nil do return 0

	win.ui.shell.drop.kind = kind_of(info)
	window_wake(win)
	return drop_answer(win, info)
}

@(private = "file")
on_updated :: proc "c" (self: NS.id, cmd: NS.SEL, info: ^NS.Object) -> NS.UInteger {
	context = runtime.default_context()
	_ = drop_os.updated(self, cmd, info)
	win := window_of(self)
	if win == nil do return 0

	return drop_answer(win, info)
}

@(private = "file")
on_exited :: proc "c" (self: NS.id, cmd: NS.SEL, info: ^NS.Object) {
	context = runtime.default_context()
	drop_os.exited(self, cmd, info)
	if win := window_of(self); win != nil {
		win.ui.shell.drop.kind = .Unknown
	}
}

drop_sync :: proc(win: ^Window) {
	for known in drop_os.windows {
		if known == win do return
	}
	append(&drop_os.windows, win)
	if drop_os.installed do return

	window_props := sdl.GetWindowProperties(win.window)
	nswindow := (^NS.Object)(
		sdl.GetPointerProperty(window_props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil),
	)
	if nswindow == nil do return

	class := objc.object_getClass(nswindow)
	entered := objc.class_getInstanceMethod(class, objc.sel_registerName("draggingEntered:"))
	updated := objc.class_getInstanceMethod(class, objc.sel_registerName("draggingUpdated:"))
	exited := objc.class_getInstanceMethod(class, objc.sel_registerName("draggingExited:"))
	if entered == nil || updated == nil || exited == nil {
		return
	}

	drop_os.installed = true
	entered_impl := objc.IMP(rawptr(on_entered))
	updated_impl := objc.IMP(rawptr(on_updated))
	exited_impl := objc.IMP(rawptr(on_exited))
	drop_os.entered = Drag_Method(objc.method_setImplementation(entered, entered_impl))
	drop_os.updated = Drag_Method(objc.method_setImplementation(updated, updated_impl))
	drop_os.exited = auto_cast objc.method_setImplementation(exited, exited_impl)
}

drop_forget :: proc(win: ^Window) {
	for known, known_idx in drop_os.windows {
		if known == win {
			unordered_remove(&drop_os.windows, known_idx)
			return
		}
	}
}

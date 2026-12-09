#+build darwin
#+private
package dui

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import "core:sys/posix"
import "core:thread"
import "core:time"

@(private = "file")
send :: intrinsics.objc_send

foreign import panel_ax "system:ApplicationServices.framework"

@(private = "file", default_calling_convention = "c")
foreign panel_ax {
	AXIsProcessTrusted :: proc() -> bool ---
	AXUIElementCreateApplication :: proc(pid: posix.pid_t) -> ^NS.Object ---
	AXUIElementCopyAttributeValue :: proc(element: ^NS.Object, attribute: ^NS.String, value: ^^NS.Object) -> i32 ---
	AXUIElementSetAttributeValue :: proc(element: ^NS.Object, attribute: ^NS.String, value: ^NS.Object) -> i32 ---
	AXUIElementIsAttributeSettable :: proc(element: ^NS.Object, attribute: ^NS.String, settable: ^b8) -> i32 ---
	AXUIElementPerformAction :: proc(element: ^NS.Object, action: ^NS.String) -> i32 ---
}

// The open panel runs in another process; the harness picks a file in it as a user would, by
// selecting it in the panel's file list and pressing Open, through accessibility. That runs on
// another thread, as the main thread answers the panel's part. It only walks the sheet: the
// AccessKit tree of the app's window must not be read off the main thread.
@(private = "file")
pick: struct {
	name:  string,
	state: i32,
	error: string,
}

@(private = "file")
PICK_PENDING :: 1
@(private = "file")
PICK_DONE :: 2

@(private = "file")
nsstr :: proc(text: string) -> ^NS.String {
	return NS.String.alloc()->initWithOdinString(text)->autorelease()
}

@(private = "file")
attr :: proc(element: ^NS.Object, name: string) -> ^NS.Object {
	value: ^NS.Object
	if AXUIElementCopyAttributeValue(element, nsstr(name), &value) != 0 {
		return nil
	}

	return value->autorelease()
}

@(private = "file")
attr_text :: proc(element: ^NS.Object, name: string) -> string {
	value := attr(element, name)
	if value == nil || !send(bool, value, "isKindOfClass:", NS.String.class()) {
		return ""
	}

	return (^NS.String)(value)->odinString()
}

@(private = "file")
settable :: proc(element: ^NS.Object, name: string) -> bool {
	is_settable: b8
	return(
		AXUIElementIsAttributeSettable(element, nsstr(name), &is_settable) == 0 &&
		bool(is_settable) \
	)
}

// The elements from root down to the first one named name, by identifier, title or value.
@(private = "file")
find_path :: proc(root: ^NS.Object, name: string, path: ^[dynamic]^NS.Object, depth := 0) -> bool {
	if depth > 18 do return false

	append(path, root)
	if attr_text(root, "AXIdentifier") == name ||
	   attr_text(root, "AXTitle") == name ||
	   attr_text(root, "AXValue") == name {
		return true
	}

	if children := attr(root, "AXChildren"); children != nil {
		for i in 0 ..< int(send(NS.UInteger, children, "count")) {
			child := send(^NS.Object, children, "objectAtIndex:", NS.UInteger(i))
			if find_path(child, name, path, depth + 1) do return true
		}
	}

	pop(path)
	return false
}

@(private = "file")
find_named :: proc(root: ^NS.Object, identifier: string, depth := 0) -> ^NS.Object {
	if depth > 18 do return nil

	if attr_text(root, "AXIdentifier") == identifier do return root

	if children := attr(root, "AXChildren"); children != nil {
		for i in 0 ..< int(send(NS.UInteger, children, "count")) {
			child := send(^NS.Object, children, "objectAtIndex:", NS.UInteger(i))
			if found := find_named(child, identifier, depth + 1); found != nil {
				return found
			}
		}
	}

	return nil
}

// Selects the file in whichever view the panel shows: the nearest list or outline above it
// takes the item (icon, row or cell) that holds it.
@(private = "file")
select_file :: proc(root: ^NS.Object, name: string) -> bool {
	path := make([dynamic]^NS.Object, context.temp_allocator)
	if !find_path(root, name, &path) do return false

	for path_idx := len(path) - 2; path_idx >= 0; path_idx -= 1 {
		container := path[path_idx]
		for selection in ([2]string{"AXSelectedRows", "AXSelectedChildren"}) {
			if !settable(container, selection) do continue

			for item in path[path_idx + 1:] {
				switch attr_text(item, "AXRole") {
				case "AXRow", "AXGroup", "AXCell":
					items := [1]NS.id{item}
					list := NS.Array.arrayWithObjects(raw_data(items[:]), 1)
					return AXUIElementSetAttributeValue(container, nsstr(selection), list) == 0
				}
			}
		}
	}

	return false
}

@(private = "file")
pick_run :: proc() {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	app := AXUIElementCreateApplication(posix.getpid())
	defer app->release()

	error := ""
	defer {
		pick.error = error
		sync.atomic_store(&pick.state, PICK_DONE)
	}
	if !AXIsProcessTrusted() {
		error = "this process is not trusted for accessibility, so it cannot drive the panel"
		return
	}

	deadline := time.tick_now()
	sheet := attr(app, "AXFocusedWindow")
	for sheet == nil || attr_text(sheet, "AXRole") != "AXSheet" {
		if time.tick_since(deadline) > 3 * time.Second {
			error = "the open panel never took focus"
			return
		}
		time.sleep(100 * time.Millisecond)
		sheet = attr(app, "AXFocusedWindow")
	}

	for !select_file(sheet, pick.name) {
		if time.tick_since(deadline) > 3 * time.Second {
			error = "the panel's file list never showed the file"
			return
		}
		time.sleep(100 * time.Millisecond)
	}

	ok_button := find_named(sheet, "OKButton")
	for ok_button == nil || !send(bool, attr(ok_button, "AXEnabled"), "boolValue") {
		if time.tick_since(deadline) > 4 * time.Second {
			error = "selecting the file did not enable Open"
			return
		}
		time.sleep(50 * time.Millisecond)
		ok_button = find_named(sheet, "OKButton")
	}

	if AXUIElementPerformAction(ok_button, nsstr("AXPress")) != 0 {
		error = "pressing Open failed"
	}
}

// Starts picking name in the shown open panel; true while the pick is still running.
panel_pick_file :: proc(name: string) -> (running: bool, error: string) {
	switch sync.atomic_load(&pick.state) {
	case 0:
		delete(pick.name)
		pick.name = strings.clone(name)
		sync.atomic_store(&pick.state, PICK_PENDING)
		thread.create_and_start(pick_run, self_cleanup = true)
		return true, ""
	case PICK_PENDING:
		return true, ""
	}

	sync.atomic_store(&pick.state, 0)
	return false, pick.error
}

script_permission :: proc(host: ^Sdl_Host, arg: string) {
	step := fmt.tprintf("permission:%s", arg)
	name, _, state := strings.partition(arg, "=")
	if state != "deny" && state != "allow" {
		report(host, false, step, "want name=deny or name=allow")
		return
	}

	switch name {
	case "files":
		file_panel_denied = state == "deny"
	case:
		report(host, false, step, fmt.tprintf("dui has no %s permission", name))
	}
}

panel_reset :: proc() {
	pick = {}
}

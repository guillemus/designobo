#+build darwin
#+private
package dui

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import "core:thread"
import sdl "libs/sdl3"

foreign import ax_lib "system:ApplicationServices.framework"
foreign import cf_lib "system:CoreFoundation.framework"
foreign import system_lib "system:System.framework"
foreign import objc_lib "system:objc"

@(private = "file")
selector :: proc(name: string) -> objc.SEL {
	return objc.sel_registerName(strings.clone_to_cstring(name, context.temp_allocator))
}

// Typed objc_msgSend for selectors only known at run time.
@(private = "file")
msg :: proc($T: typeid) -> T {
	return transmute(T)rawptr(objc_msgSend)
}

// The same signature as the runtime's own, which it doesn't export.
@(private = "file")
foreign objc_lib {
	objc_msgSend :: proc "c" (self: ^intrinsics.objc_object, op: ^intrinsics.objc_selector, #c_vararg args: ..any) ---
}

@(private = "file")
Ax_Callback :: #type proc "c" (
	observer, element: rawptr,
	name: ^NS.String,
	info: ^NS.Dictionary,
	refcon: rawptr,
)

@(private = "file", default_calling_convention = "c")
foreign ax_lib {
	AXIsProcessTrusted :: proc() -> bool ---
	AXUIElementCreateApplication :: proc(pid: i32) -> rawptr ---
	AXObserverCreateWithInfoCallback :: proc(pid: i32, callback: Ax_Callback, out: ^rawptr) -> i32 ---
	AXObserverAddNotification :: proc(observer, element: rawptr, name: ^NS.String, refcon: rawptr) -> i32 ---
	AXObserverGetRunLoopSource :: proc(observer: rawptr) -> rawptr ---
	AXUIElementCopyAttributeValue :: proc(element: rawptr, attribute: ^NS.String, value: ^rawptr) -> i32 ---
	AXUIElementSetAttributeValue :: proc(element: rawptr, attribute: ^NS.String, value: rawptr) -> i32 ---
}

@(private = "file", default_calling_convention = "c")
foreign cf_lib {
	CFRunLoopGetMain :: proc() -> rawptr ---
	CFRunLoopAddSource :: proc(loop, source, mode: rawptr) ---
	CFRelease :: proc(value: rawptr) ---
	kCFRunLoopDefaultMode: rawptr
}

@(private = "file", default_calling_convention = "c")
foreign system_lib {
	getpid :: proc() -> i32 ---
}

@(private = "file")
Note :: struct {
	name:   string,
	id:     Id,
	label:  string,
	detail: string,
}

@(private = "file")
Watch :: struct {
	host:     ^Sdl_Host,
	observer: rawptr,
	app:      rawptr,
	names:    [dynamic]string,
	notes:    [dynamic]Note,
}

@(private = "file")
watch: Watch

// kAXErrorNotificationAlreadyRegistered
@(private = "file")
AX_ERROR_ALREADY_REGISTERED :: -25209

@(private = "file")
Range :: struct {
	location, length: NS.UInteger,
}

@(private = "file")
nsstr :: proc(text: string) -> ^NS.String {
	return NS.String.alloc()->initWithOdinString(text)->autorelease()
}

@(private = "file")
responds :: proc(object: ^NS.Object, name: string) -> bool {
	return intrinsics.objc_send(bool, object, "respondsToSelector:", selector(name))
}

@(private = "file")
allowed :: proc(object: ^NS.Object, name: string) -> bool {
	if !responds(object, name) do return false
	if !responds(object, "isAccessibilitySelectorAllowed:") do return true

	return intrinsics.objc_send(bool, object, "isAccessibilitySelectorAllowed:", selector(name))
}

@(private = "file")
send_id :: proc(object: ^NS.Object, name: string) -> ^NS.Object {
	if object == nil || !responds(object, name) do return nil

	return intrinsics.objc_send(^NS.Object, object, "performSelector:", selector(name))
}

@(private = "file")
is_kind :: proc(object: ^NS.Object, class_name: cstring) -> bool {
	return intrinsics.objc_send(bool, object, "isKindOfClass:", objc.objc_lookUpClass(class_name))
}

@(private = "file")
ns_window :: proc(host: ^Sdl_Host) -> ^NS.Object {
	window_props := sdl.GetWindowProperties(host.window)
	return (^NS.Object)(
		sdl.GetPointerProperty(window_props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil),
	)
}

@(private = "file")
ns_app :: proc() -> ^NS.Object {
	send := msg(proc "c" (_: objc.Class, _: objc.SEL) -> ^NS.Object)
	return send(objc.objc_lookUpClass("NSApplication"), selector("sharedApplication"))
}

// Asking the content view for its children is what VoiceOver does first; it activates the AccessKit adapter.
ax_attach :: proc(host: ^Sdl_Host) -> string {
	window := ns_window(host)
	if window == nil do return "no native window"

	view := intrinsics.objc_send(^NS.Object, window, "contentView")
	if send_id(view, "accessibilityChildren") == nil {
		return "the content view exposes no accessibility children"
	}

	a11y_extend()
	a11y_window_focus(&host.win, host.ui.window_focused)
	return ""
}

@(private = "file")
dui_id :: proc(identifier: string) -> (Id, bool) {
	if !strings.has_prefix(identifier, "dui-") do return 0, false

	value, ok := strconv.parse_u64_of_base(identifier[4:], 16)
	return Id(value), ok
}

@(private = "file")
on_note :: proc "c" (
	observer, element: rawptr,
	name: ^NS.String,
	info: ^NS.Dictionary,
	refcon: rawptr,
) {
	context = runtime_context
	host := watch.host
	note := Note {
		name = strings.clone(name->odinString()),
	}

	identifier: rawptr
	if AXUIElementCopyAttributeValue(element, nsstr("AXIdentifier"), &identifier) == 0 &&
	   identifier != nil {
		note.id, _ = dui_id((^NS.String)(identifier)->odinString())
		CFRelease(identifier)
	}

	for node in host.out.a11y {
		if node.id == note.id && note.id != 0 {
			note.label = strings.clone(node.label)
			break
		}
	}

	note.detail = strings.clone(note_detail(info))
	append(&watch.notes, note)
}

@(private = "file")
runtime_context: runtime.Context

@(private = "file")
info_number :: proc(info: ^NS.Dictionary, key: string) -> int {
	value := (^NS.Object)(info->objectForKey(nsstr(key)))
	if value == nil do return -1

	return int(intrinsics.objc_send(NS.Integer, value, "integerValue"))
}

@(private = "file")
note_detail :: proc(info: ^NS.Dictionary) -> string {
	if info == nil do return ""

	announcement := (^NS.Object)(info->objectForKey(nsstr("AXAnnouncementKey")))
	if announcement != nil do return value_text(announcement)

	change := info_number(info, "AXTextStateChangeType")
	if change < 0 do return ""

	parts := make([dynamic]string, context.temp_allocator)
	direction := info_number(info, "AXTextSelectionDirection")
	switch {
	case direction == 5:
		append(&parts, "discontiguous")
	case change == 2:
		append(&parts, "move")
	case change == 3:
		append(&parts, "extend")
	case change == 1:
		append(&parts, "edit")
	case:
		append(&parts, "unknown")
	}

	granularities := []string {
		"unknown",
		"character",
		"word",
		"line",
		"sentence",
		"paragraph",
		"page",
		"document",
		"all",
	}
	granularity := info_number(info, "AXTextSelectionGranularity")
	granularity_name := "unknown"
	if granularity >= 0 && granularity < len(granularities) {
		granularity_name = granularities[granularity]
	}
	append(&parts, granularity_name)

	directions := []string{"unknown", "beginning", "end", "previous", "next", "discontiguous"}
	if direction >= 0 && direction < len(directions) {
		append(&parts, directions[direction])
	}

	return strings.join(parts[:], "/", context.temp_allocator)
}

ax_watch :: proc(host: ^Sdl_Host, name: string) -> string {
	if watch.observer == nil {
		if !AXIsProcessTrusted() {
			return(
				"this process is not trusted for accessibility, so it cannot observe notifications" \
			)
		}

		runtime_context = context
		watch.host = host
		watch.app = AXUIElementCreateApplication(getpid())
		if err := AXObserverCreateWithInfoCallback(getpid(), on_note, &watch.observer); err != 0 {
			return fmt.tprintf("AXObserverCreate failed with %d", err)
		}

		CFRunLoopAddSource(
			CFRunLoopGetMain(),
			AXObserverGetRunLoopSource(watch.observer),
			kCFRunLoopDefaultMode,
		)
	}

	add_err := AXObserverAddNotification(watch.observer, watch.app, nsstr(name), nil)
	if add_err != 0 && add_err != AX_ERROR_ALREADY_REGISTERED {
		return fmt.tprintf("AXObserverAddNotification failed with %d", add_err)
	}

	append(&watch.names, strings.clone(name))
	return ""
}

ax_watching :: proc(name: string) -> bool {
	for watched in watch.names {
		if watched == name do return true
	}

	return false
}

@(private = "file")
note_matches :: proc(note: Note, detail: string) -> bool {
	if detail == "" do return true

	return(
		strings.has_prefix(note.detail, detail) ||
		strings.contains(note.detail, detail) ||
		note.label == detail \
	)
}

// Counts the notifications since the last count of the same name, and keeps them.
ax_peek :: proc(name, detail: string) -> int {
	count := 0
	for note in watch.notes {
		if note.name == name && note_matches(note, detail) do count += 1
	}
	return count
}

// Counts the notifications since the last count of the same name, then forgets them.
ax_take :: proc(name, detail: string) -> int {
	count := 0
	for note_idx := 0; note_idx < len(watch.notes); {
		note := watch.notes[note_idx]
		if note.name != name {
			note_idx += 1
			continue
		}

		if note_matches(note, detail) do count += 1
		ordered_remove(&watch.notes, note_idx)
	}

	return count
}

ax_targets :: proc(name: string) -> []Id {
	ids := make([dynamic]Id, context.temp_allocator)
	for note in watch.notes {
		if note.name == name do append(&ids, note.id)
	}

	return ids[:]
}

@(private = "file")
find_element :: proc(root: ^NS.Object, identifier: string, depth := 0) -> ^NS.Object {
	if root == nil || depth > 64 do return nil

	root_identifier := send_id(root, "accessibilityIdentifier")
	if root_identifier != nil && is_kind(root_identifier, "NSString") {
		if (^NS.String)(root_identifier)->odinString() == identifier do return root
	}

	children := (^NS.Array)(send_id(root, "accessibilityChildren"))
	if children == nil do return nil

	for child_idx in 0 ..< children->count() {
		if found := find_element(children->objectAs(child_idx, ^NS.Object), identifier, depth + 1);
		   found != nil {
			return found
		}
	}

	return nil
}

@(private = "file")
NO_ELEMENT :: "no native accessibility element for the node"

@(private = "file")
node_element :: proc(host: ^Sdl_Host, node: A11y_Node) -> (^NS.Object, string) {
	if err := ax_attach(host); err != "" do return nil, err

	element := find_element(ns_window(host), fmt.tprintf("dui-%x", u64(node.id)))
	if element == nil do return nil, NO_ELEMENT

	return element, ""
}

@(private = "file")
element_label :: proc(element: ^NS.Object) -> string {
	for name in ([]string{"accessibilityTitle", "accessibilityLabel", "accessibilityValue"}) {
		value := send_id(element, name)
		if value != nil && is_kind(value, "NSString") {
			text := (^NS.String)(value)->odinString()
			if text != "" do return text
		}
	}

	role := send_id(element, "accessibilityRole")
	if role == nil do return "element"

	return value_text(role)
}

@(private = "file")
// AXValue of a checkbox or switch is a number to ATs, so numeric keeps 0/1 instead of false/true.
value_text :: proc(value: ^NS.Object, numeric := false) -> string {
	if value == nil do return "none"
	if is_kind(value, "NSString") do return (^NS.String)(value)->odinString()

	if is_kind(value, "NSAttributedString") {
		return intrinsics.objc_send(^NS.String, value, "string")->odinString()
	}

	if is_kind(value, "NSNumber") {
		kind := string(intrinsics.objc_send(cstring, value, "objCType"))
		if !numeric && (kind == "c" || kind == "B") {
			if intrinsics.objc_send(bool, value, "boolValue") do return "true"

			return "false"
		}
		return intrinsics.objc_send(^NS.String, value, "stringValue")->odinString()
	}

	if is_kind(value, "NSValue") {
		kind := string(intrinsics.objc_send(cstring, value, "objCType"))
		if strings.contains(kind, "_NSRange") {
			text_range := intrinsics.objc_send(Range, value, "rangeValue")
			return fmt.tprintf("%d,%d", text_range.location, text_range.length)
		}
		if strings.contains(kind, "Rect") {
			rect := intrinsics.objc_send(NS.Rect, value, "rectValue")
			return fmt.tprintf(
				"%g,%g,%g,%g",
				rect.origin.x,
				rect.origin.y,
				rect.size.width,
				rect.size.height,
			)
		}
	}

	if is_kind(value, "NSArray") {
		items := (^NS.Array)(value)
		texts := make([dynamic]string, context.temp_allocator)
		for item_idx in 0 ..< items->count() {
			append(&texts, value_text(items->objectAs(item_idx, ^NS.Object)))
		}
		return strings.join(texts[:], ", ", context.temp_allocator)
	}

	if responds(value, "accessibilityRole") do return element_label(value)

	return intrinsics.objc_send(^NS.String, value, "description")->odinString()
}

@(private = "file")
BOOL_ATTRS :: []string {
	"Enabled",
	"Main",
	"Minimized",
	"Focused",
	"Selected",
	"Expanded",
	"Required",
	"ElementBusy",
	"Modal",
	"Hidden",
	"Disclosed",
	"Edited",
	"Frontmost",
	"Protected",
}

@(private = "file")
INT_ATTRS :: []string {
	"NumberOfCharacters",
	"InsertionPointLineNumber",
	"Index",
	"RowCount",
	"ColumnCount",
	"DisclosureLevel",
}

@(private = "file")
RANGE_ATTRS :: []string{"SelectedTextRange", "VisibleCharacterRange", "SharedCharacterRange"}

// Reads an AX attribute the way an AT sees it: by its NSAccessibility method, else the legacy attribute.
@(private = "file")
element_attr :: proc(element: ^NS.Object, name: string) -> []string {
	values := make([dynamic]string, context.temp_allocator)
	key := strings.trim_prefix(name, "AX")

	if key == "Ancestors" {
		for parent := send_id(element, "accessibilityParent");
		    parent != nil;
		    parent = send_id(parent, "accessibilityParent") {
			append(&values, element_label(parent))
		}
		return values[:]
	}

	for bool_key in BOOL_ATTRS {
		selector_name := fmt.tprintf("isAccessibility%s", key)
		if bool_key == key && responds(element, selector_name) {
			send := msg(proc "c" (_: ^NS.Object, _: objc.SEL) -> bool)
			bool_text := "false"
			if send(element, selector(selector_name)) do bool_text = "true"
			append(&values, bool_text)
			return values[:]
		}
	}

	selector_name := fmt.tprintf("accessibility%s", key)
	if key == "SortDirection" {
		if !allowed(element, selector_name) do return values[:]

		send := msg(proc "c" (_: ^NS.Object, _: objc.SEL) -> NS.Integer)
		names := [?]string {
			"AXUnknownSortDirection",
			"AXAscendingSortDirection",
			"AXDescendingSortDirection",
		}
		direction := send(element, selector(selector_name))

		direction_name := "AXUnknownSortDirection"
		if 0 <= direction && direction < len(names) {
			direction_name = names[direction]
		}
		append(&values, direction_name)
		return values[:]
	}

	if key == "Orientation" && responds(element, selector_name) {
		send := msg(proc "c" (_: ^NS.Object, _: objc.SEL) -> NS.Integer)
		orientations := [3]string {
			"AXUnknownOrientation",
			"AXVerticalOrientation",
			"AXHorizontalOrientation",
		}
		orientation := send(element, selector(selector_name))

		orientation_name := "AXUnknownOrientation"
		if orientation >= 0 && orientation < 3 {
			orientation_name = orientations[orientation]
		}
		append(&values, orientation_name)
		return values[:]
	}

	for int_key in INT_ATTRS {
		if int_key == key && responds(element, selector_name) {
			send := msg(proc "c" (_: ^NS.Object, _: objc.SEL) -> NS.Integer)
			append(&values, fmt.tprint(send(element, selector(selector_name))))
			return values[:]
		}
	}

	for range_key in RANGE_ATTRS {
		if range_key == key && responds(element, selector_name) {
			send := msg(proc "c" (_: ^NS.Object, _: objc.SEL) -> Range)
			text_range := send(element, selector(selector_name))
			append(&values, fmt.tprintf("%d,%d", text_range.location, text_range.length))
			return values[:]
		}
	}

	value: ^NS.Object
	if responds(element, selector_name) {
		value = send_id(element, selector_name)
	} else if responds(element, "accessibilityAttributeValue:") {
		value = intrinsics.objc_send(
			^NS.Object,
			element,
			"accessibilityAttributeValue:",
			nsstr(name),
		)
	}
	if value == nil do return values[:]

	if is_kind(value, "NSArray") {
		items := (^NS.Array)(value)
		for item_idx in 0 ..< items->count() {
			append(&values, value_text(items->objectAs(item_idx, ^NS.Object)))
		}
		return values[:]
	}

	append(&values, value_text(value, key == "Value"))
	return values[:]
}

ax_values :: proc(host: ^Sdl_Host, target, name: string) -> ([]string, string) {
	element: ^NS.Object
	switch target {
	case "app":
		element = ns_app()
	case "window":
		element = ns_window(host)
	case:
		node, found := find_label(host.out.a11y, strings.trim_prefix(target, "@"))
		if !found do return nil, "not found"

		err: string
		element, err = node_element(host, node)
		if err == NO_ELEMENT do return nil, ""
		if err != "" do return nil, err
	}
	if element == nil do return nil, "no native element"

	return element_attr(element, name), ""
}

@(private = "file")
ACTIONS :: [][2]string {
	{"accessibilityPerformPress", "Press"},
	{"accessibilityPerformIncrement", "Increment"},
	{"accessibilityPerformDecrement", "Decrement"},
	{"accessibilityPerformShowMenu", "ShowMenu"},
	{"accessibilityPerformConfirm", "Confirm"},
	{"accessibilityPerformCancel", "Cancel"},
	{"accessibilityPerformPick", "Pick"},
	{"accessibilityPerformRaise", "Raise"},
	{"accessibilityPerformDelete", "Delete"},
	{"setAccessibilityValue:", "SetValue"},
	{"setAccessibilityExpanded:", "Expand"},
	{"setAccessibilityFocused:", "Focus"},
}

@(private = "file")
parse_args :: proc(text: string) -> (a, b: int) {
	parts := strings.split(text, ",", context.temp_allocator)

	a, _ = strconv.parse_int(strings.trim_space(parts[0]))
	if len(parts) > 1 {
		b, _ = strconv.parse_int(strings.trim_space(parts[1]))
	}

	return a, b
}

// Native queries for attributes dui's own tree lacks: the action list and parameterised text queries.
ax_query :: proc(
	host: ^Sdl_Host,
	node: A11y_Node,
	name: string,
) -> (
	got: string,
	ok: bool,
	err: string,
) {
	open_idx := strings.index_byte(name, '(')
	query := name
	if open_idx >= 0 do query = name[:open_idx]

	switch query {
	case "Actions",
	     "LineForIndex",
	     "RangeForLine",
	     "StringForRange",
	     "BoundsForRange",
	     "ComposedRange":
	case:
		return "", false, ""
	}

	element: ^NS.Object
	element, err = node_element(host, node)
	if err != "" do return got, ok, err

	if query == "Actions" {
		names := make([dynamic]string, context.temp_allocator)
		for action in ACTIONS {
			if allowed(element, action[0]) do append(&names, action[1])
		}

		custom_actions := (^NS.Array)(send_id(element, "accessibilityCustomActions"))
		if custom_actions != nil {
			for i in 0 ..< custom_actions->count() {
				action := custom_actions->objectAs(i, ^NS.Object)
				append(&names, value_text(send_id(action, "name")))
			}
		}

		return strings.join(names[:], ", ", context.temp_allocator), true, ""
	}

	close_idx := strings.last_index_byte(name, ')')
	if open_idx < 0 || close_idx < open_idx do return "", false, ""

	first_arg, second_arg := parse_args(name[open_idx + 1:close_idx])
	field := name[close_idx + 1:]

	method := query
	switch query {
	case "BoundsForRange":
		method = "FrameForRange"
	case "ComposedRange":
		method = "RangeForIndex"
	}

	method_selector := selector(fmt.tprintf("accessibility%s:", method))
	if !intrinsics.objc_send(bool, element, "respondsToSelector:", method_selector) {
		return "", false, ""
	}

	switch query {
	case "LineForIndex":
		send := msg(proc "c" (_: ^NS.Object, _: objc.SEL, _: NS.Integer) -> NS.Integer)
		got = fmt.tprint(send(element, method_selector, NS.Integer(first_arg)))
	case "RangeForLine", "ComposedRange":
		send := msg(proc "c" (_: ^NS.Object, _: objc.SEL, _: NS.Integer) -> Range)
		text_range := send(element, method_selector, NS.Integer(first_arg))
		got = fmt.tprintf("%d,%d", text_range.location, text_range.length)
	case "StringForRange":
		send := msg(proc "c" (_: ^NS.Object, _: objc.SEL, _: Range) -> ^NS.String)
		text := send(
			element,
			method_selector,
			Range{NS.UInteger(first_arg), NS.UInteger(second_arg)},
		)
		got = "none"
		if text != nil do got = text->odinString()
	case "BoundsForRange":
		send := msg(proc "c" (_: ^NS.Object, _: objc.SEL, _: Range) -> NS.Rect)
		bounds := send(
			element,
			method_selector,
			Range{NS.UInteger(first_arg), NS.UInteger(second_arg)},
		)
		switch field {
		case ".x":
			got = fmt.tprint(bounds.origin.x)
		case ".y":
			got = fmt.tprint(bounds.origin.y)
		case ".w":
			got = fmt.tprint(bounds.size.width)
		case ".h":
			got = fmt.tprint(bounds.size.height)
		case:
			got = fmt.tprintf(
				"%g,%g,%g,%g",
				bounds.origin.x,
				bounds.origin.y,
				bounds.size.width,
				bounds.size.height,
			)
		}
	}

	return got, true, ""
}

// macOS won't let a background app activate itself, but accessibility can bring it to the front,
// as an assistive app would. The request goes through the app's own run loop, so it is sent from
// another thread, which then makes key, on the main thread, the window and hides the other.
ax_make_frontmost :: proc(key, hide: ^NS.Object) {
	@(static) windows: [2]^NS.Object
	windows = {key, hide}
	thread.run(proc() {
		app := AXUIElementCreateApplication(getpid())
		defer CFRelease(app)

		AXUIElementSetAttributeValue(
			app,
			NS.String.alloc()->initWithOdinString("AXFrontmost")->autorelease(),
			NS.Number.numberWithBool(true),
		)

		intrinsics.objc_send(
			nil,
			windows[0],
			"performSelectorOnMainThread:withObject:waitUntilDone:",
			selector("makeKeyAndOrderFront:"),
			rawptr(nil),
			NS.BOOL(false),
		)

		if windows[1] != nil {
			intrinsics.objc_send(
				nil,
				windows[1],
				"performSelectorOnMainThread:withObject:waitUntilDone:",
				selector("orderOut:"),
				rawptr(nil),
				NS.BOOL(false),
			)
		}
	})
}

// An AX observer outlives the run that made it, and calls back into its host.
ax_watched :: proc() -> bool {
	return watch.observer != nil
}

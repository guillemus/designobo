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
import sdl "libs/sdl3"

// AccessKit's macOS adapter keeps some properties in its tree but never shows them to ATs.
// These methods, added to its element class, read them from dui's own tree instead.

@(private = "file")
Ext :: struct {
	ctx:      runtime.Context,
	class:    objc.Class,
	wins:     [dynamic]^Window,
	value:    rawptr,
	names:    rawptr,
	allowed:  rawptr,
	title:    rawptr,
	linked:   rawptr,
	value_of: rawptr,
	frame:    rawptr,
	visible:  rawptr,
	styled:   rawptr,
	custom:   rawptr,
}

@(private = "file")
ext: Ext

@(private = "file")
EXTRA :: []string {
	"AXDescribedBy",
	"AXErrorMessage",
	"AXElementBusy",
	"AXARIACurrent",
	"AXAutocompleteValue",
	"AXValueIncrement",
	"AXHeadingLevel",
	"AXActiveDescendant",
	"AXMultiSelectable",
}

@(private = "file")
sel :: proc(name: string) -> objc.SEL {
	return objc.sel_registerName(strings.clone_to_cstring(name, context.temp_allocator))
}

@(private = "file")
get :: proc(object: ^NS.Object, name: string) -> ^NS.Object {
	if object == nil || !intrinsics.objc_send(bool, object, "respondsToSelector:", sel(name)) {
		return nil
	}
	return intrinsics.objc_send(^NS.Object, object, "performSelector:", sel(name))
}

@(private = "file")
kind :: proc(object: ^NS.Object, class_name: cstring) -> bool {
	return intrinsics.objc_send(bool, object, "isKindOfClass:", objc.objc_lookUpClass(class_name))
}

@(private = "file")
nsstring :: proc(text: string) -> ^NS.Object {
	return (^NS.Object)(NS.String.alloc()->initWithOdinString(text)->autorelease())
}

@(private = "file")
lookup :: proc(element: ^NS.Object) -> (win: ^Window, node: A11y_Node, ok: bool) {
	identifier := get(element, "accessibilityIdentifier")
	if identifier == nil || !kind(identifier, "NSString") {
		return nil, {}, false
	}

	text := (^NS.String)(identifier)->odinString()
	if !strings.has_prefix(text, "dui-") do return nil, {}, false

	value := strconv.parse_u64_of_base(text[4:], 16) or_return
	for candidate in ext.wins {
		if candidate.out == nil do continue

		for found in candidate.out.a11y {
			if found.id == Id(value) do return candidate, found, true
		}
	}
	return nil, {}, false
}

@(private = "file")
search :: proc(root: ^NS.Object, identifier: string, depth := 0) -> ^NS.Object {
	if root == nil || depth > 64 {
		return nil
	}

	identifier_object := get(root, "accessibilityIdentifier")
	if identifier_object != nil && kind(identifier_object, "NSString") {
		if (^NS.String)(identifier_object)->odinString() == identifier {
			return root
		}
	}

	children := (^NS.Array)(get(root, "accessibilityChildren"))
	if children == nil do return nil

	for child_idx in 0 ..< children->count() {
		child := children->objectAs(child_idx, ^NS.Object)
		if found := search(child, identifier, depth + 1); found != nil {
			return found
		}
	}
	return nil
}

@(private = "file")
element_for :: proc(from: ^NS.Object, id: Id) -> ^NS.Object {
	if id == 0 do return nil

	top := from
	for _ in 0 ..< 128 {
		if kind(top, "NSWindow") do break

		parent := get(top, "accessibilityParent")
		if parent == nil do break

		top = parent
	}
	element_identifier := fmt.tprintf("dui-%x", u64(id))
	return search(top, element_identifier)
}

@(private = "file")
array_of :: proc(items: []^NS.Object) -> ^NS.Object {
	array := NS.Array.arrayWithObjects_count((^NS.id)(raw_data(items)), NS.UInteger(len(items)))
	return (^NS.Object)(array)
}

@(private = "file")
elements_for :: proc(from: ^NS.Object, ids: []Id) -> ^NS.Object {
	found := make([dynamic]^NS.Object, context.temp_allocator)
	for id in ids {
		if element := element_for(from, id); element != nil {
			append(&found, element)
		}
	}
	if len(found) == 0 do return nil

	return array_of(found[:])
}

@(private = "file")
CURRENT_NAMES := [Current]string {
	.None     = "",
	.Page     = "page",
	.Step     = "step",
	.Location = "location",
	.Date     = "date",
	.Time     = "time",
	.True     = "true",
}

@(private = "file")
AUTOCOMPLETE_NAMES := [Autocomplete]string {
	.None   = "",
	.List   = "list",
	.Inline = "inline",
	.Both   = "both",
}

@(private = "file")
has_extra :: proc(node: A11y_Node, name: string) -> bool {
	switch name {
	case "AXDescribedBy":
		return len(node.described_by) > 0
	case "AXErrorMessage":
		return node.error != 0
	case "AXElementBusy":
		return .Busy in node.states
	case "AXARIACurrent":
		return node.current != .None
	case "AXAutocompleteValue":
		return node.autocomplete != .None
	case "AXValueIncrement":
		return node.role == .Slider && node.step > 0
	case "AXHeadingLevel":
		return node.role == .Heading && node.place.level > 0
	case "AXActiveDescendant":
		return node.active != 0
	case "AXMultiSelectable":
		return .Multiselectable in node.states
	}
	return false
}

@(private = "file")
extra_value :: proc(element: ^NS.Object, node: A11y_Node, name: string) -> ^NS.Object {
	if !has_extra(node, name) do return nil

	switch name {
	case "AXDescribedBy":
		return elements_for(element, node.described_by)
	case "AXErrorMessage":
		return element_for(element, node.error)
	case "AXElementBusy", "AXMultiSelectable":
		return (^NS.Object)(NS.Number.numberWithBool(true))
	case "AXARIACurrent":
		return nsstring(CURRENT_NAMES[node.current])
	case "AXAutocompleteValue":
		return nsstring(AUTOCOMPLETE_NAMES[node.autocomplete])
	case "AXValueIncrement":
		return (^NS.Object)(NS.Number.numberWithDouble(node.step))
	case "AXHeadingLevel":
		return (^NS.Object)(NS.Number.numberWithOdinInt(int(node.place.level)))
	case "AXActiveDescendant":
		return element_for(element, node.active)
	}
	return nil
}

@(private = "file")
attribute_value :: proc "c" (self: ^NS.Object, cmd: objc.SEL, name: ^NS.String) -> ^NS.Object {
	context = ext.ctx
	_, node, ok := lookup(self)
	if ok && name != nil {
		key := name->odinString()
		for extra in EXTRA {
			if extra == key {
				return extra_value(self, node, key)
			}
		}
	}
	if ext.value == nil do return nil

	original := cast(proc "c" (
		self: ^NS.Object,
		cmd: objc.SEL,
		name: ^NS.String,
	) -> ^NS.Object)ext.value
	return original(self, cmd, name)
}

@(private = "file")
attribute_names :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object {
	context = ext.ctx
	if ext.names == nil do return nil

	original := cast(proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object)ext.names
	names := original(self, cmd)
	_, node, ok := lookup(self)
	if !ok || names == nil {
		return names
	}

	added := make([dynamic]^NS.Object, context.temp_allocator)
	for extra in EXTRA {
		if has_extra(node, extra) {
			append(&added, nsstring(extra))
		}
	}
	if len(added) == 0 do return names

	extra_array := array_of(added[:])
	combined := (^NS.Array)(names)->arrayByAddingObjectsFromArray((^NS.Array)(extra_array))
	return (^NS.Object)(combined)
}

@(private = "file")
title_element :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object {
	context = ext.ctx
	_, node, ok := lookup(self)
	if ok && node.labelled_by != 0 {
		if element := element_for(self, node.labelled_by); element != nil {
			return element
		}
	}
	if ext.title == nil do return nil

	original := cast(proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object)ext.title
	return original(self, cmd)
}

@(private = "file")
linked_elements :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object {
	context = ext.ctx
	_, node, ok := lookup(self)
	if ok && node.controls != 0 {
		if found := elements_for(self, {node.controls}); found != nil {
			return found
		}
	}
	if ext.linked == nil do return nil

	original := cast(proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object)ext.linked
	return original(self, cmd)
}

@(private = "file")
value_description :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object {
	context = ext.ctx
	_, node, ok := lookup(self)
	if ok && node.value_text != "" {
		return nsstring(node.value_text)
	}
	if ext.value_of == nil do return nil

	original := cast(proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object)ext.value_of
	return original(self, cmd)
}

@(private = "file")
TEXT_ROLES :: bit_set[Role]{.Text_Field, .Text_Area, .Password_Field}

@(private = "file")
utf16_len :: proc(text: string) -> int {
	count := 0
	for r in text {
		if r >= 0x10000 {
			count += 2
		} else {
			count += 1
		}
	}
	return count
}

// A collapsed range is the caret: a thin box at the edge of the character beside it.
@(private = "file")
frame_for_range :: proc "c" (self: ^NS.Object, cmd: objc.SEL, range: NS.Range) -> NS.Rect {
	context = ext.ctx
	if ext.frame == nil do return {}

	original := cast(proc "c" (
		self: ^NS.Object,
		cmd: objc.SEL,
		range: NS.Range,
	) -> NS.Rect)ext.frame
	_, node, ok := lookup(self)
	if !ok || range.length > 0 || node.role not_in TEXT_ROLES {
		return original(self, cmd, range)
	}

	total := NS.UInteger(utf16_len(node.value))
	if total == 0 {
		box := intrinsics.objc_send(NS.Rect, self, "accessibilityFrame")
		box.size.width = 1
		return box
	}
	at_end := range.location >= total
	caret_location := range.location
	if at_end {
		caret_location = total - 1
	}
	box := original(self, cmd, {caret_location, 1})
	if at_end {
		box.origin.x += box.size.width
	}
	box.size.width = 1
	return box
}

// The characters on the lines inside the field's box.
@(private = "file")
visible_range :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> NS.Range {
	context = ext.ctx
	_, node, ok := lookup(self)
	if !ok || node.role not_in TEXT_ROLES {
		if ext.visible == nil do return {}

		original := cast(proc "c" (self: ^NS.Object, cmd: objc.SEL) -> NS.Range)ext.visible
		return original(self, cmd)
	}
	if len(node.lines) == 0 {
		return {0, NS.UInteger(utf16_len(node.value))}
	}

	first := -1
	last := -1
	for line in node.lines {
		if line.rect.y + line.rect.h <= node.rect.y || line.rect.y >= node.rect.y + node.rect.h {
			continue
		}

		if first < 0 {
			first = int(line.start)
		}
		last = int(line.end)
	}
	if first < 0 do return {}

	start := NS.UInteger(utf16_len(node.value[:first]))
	length := NS.UInteger(utf16_len(node.value[first:last]))
	return {start, length}
}

// Rich text as an attributed string: each run carries its font name, with the weight in it, and size.
@(private = "file")
styled_string :: proc "c" (self: ^NS.Object, cmd: objc.SEL, range: NS.Range) -> ^NS.Object {
	context = ext.ctx
	_, node, ok := lookup(self)
	if !ok || len(node.runs) == 0 {
		if ext.styled == nil do return nil

		original := cast(proc "c" (
			self: ^NS.Object,
			cmd: objc.SEL,
			range: NS.Range,
		) -> ^NS.Object)ext.styled
		return original(self, cmd, range)
	}
	attributed_class := (^NS.Object)(objc.objc_lookUpClass("NSMutableAttributedString"))
	text := intrinsics.objc_send(^NS.Object, attributed_class, "alloc")
	text = intrinsics.objc_send(^NS.Object, text, "initWithString:", nsstring(node.label))
	text = intrinsics.objc_send(^NS.Object, text, "autorelease")
	for run in node.runs {
		if int(run.end) > len(node.label) do continue

		weight := run.style.weight
		if weight == .Inherit {
			weight = Weight.Regular
		}
		italic_suffix := ""
		if run.style.italic {
			italic_suffix = "Italic"
		}
		name := fmt.tprintf("System-%v%s", weight, italic_suffix)
		keys := []^NS.Object {
			nsstring("AXFontName"),
			nsstring("AXFontFamily"),
			nsstring("AXFontSize"),
		}
		values := []^NS.Object {
			nsstring(name),
			nsstring("System"),
			(^NS.Object)(NS.Number.numberWithDouble(f64(run.style.size))),
		}
		font := NS.Dictionary.dictionaryWithObjects_forKeys_count(
			(^NS.id)(raw_data(values)),
			(^^NS.Copying)(raw_data(keys)),
			NS.UInteger(len(keys)),
		)
		start := NS.UInteger(utf16_len(node.label[:run.start]))
		length := NS.UInteger(utf16_len(node.label[run.start:run.end]))
		intrinsics.objc_send(
			nil,
			text,
			"addAttribute:value:range:",
			nsstring("AXFont"),
			(^NS.Object)(font),
			NS.Range{start, length},
		)
	}
	total := NS.UInteger(utf16_len(node.label))
	location := min(range.location, total)
	substring_length := min(range.length, total - location)
	return intrinsics.objc_send(
		^NS.Object,
		text,
		"attributedSubstringFromRange:",
		NS.Range{location, substring_length},
	)
}

@(private = "file")
MAX_CUSTOM_ACTIONS :: 16

// A node's named actions; each one calls back duiCustomAction<i> on the element itself.
@(private = "file")
custom_actions :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object {
	context = ext.ctx
	_, node, ok := lookup(self)
	if !ok || len(node.actions) == 0 {
		if ext.custom == nil do return nil

		original := cast(proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object)ext.custom
		return original(self, cmd)
	}
	class := (^NS.Object)(objc.objc_lookUpClass("NSAccessibilityCustomAction"))
	items := make([dynamic]^NS.Object, context.temp_allocator)
	action_count := min(len(node.actions), MAX_CUSTOM_ACTIONS)
	for name, action_idx in node.actions[:action_count] {
		action := intrinsics.objc_send(^NS.Object, class, "alloc")
		action_sel := sel(fmt.tprintf("duiCustomAction%d", action_idx))
		action = intrinsics.objc_send(
			^NS.Object,
			action,
			"initWithName:target:selector:",
			nsstring(name),
			self,
			action_sel,
		)
		append(&items, intrinsics.objc_send(^NS.Object, action, "autorelease"))
	}
	return array_of(items[:])
}

@(private = "file")
perform_custom :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> bool {
	context = ext.ctx
	win, node, ok := lookup(self)
	if !ok do return false

	sel_name := string(objc.sel_getName(cmd))
	action_name := strings.trim_prefix(sel_name, "duiCustomAction")
	action_idx, parsed := strconv.parse_int(action_name)
	if !parsed || action_idx < 0 || action_idx >= len(node.actions) {
		return false
	}
	input_a11y(win.ui, node.id, .Custom, node.actions[action_idx])
	window_wake(win)
	return true
}

foreign import appkit "system:AppKit.framework"

@(default_calling_convention = "c")
foreign appkit {
	NSAccessibilityPostNotificationWithUserInfo :: proc(element: ^NS.Object, name: ^NS.Object, info: ^NS.Object) ---
}

// AccessKit posts selection changes bare; this posts one carrying the change type, granularity and direction.
a11y_post_selection :: proc(win: ^Window, note: Selection_Note) {
	props := sdl.GetWindowProperties(win.window)
	window := sdl.GetPointerProperty(props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil)
	if window == nil do return

	element_identifier := fmt.tprintf("dui-%x", u64(note.id))
	element := search((^NS.Object)(window), element_identifier)
	if element == nil do return

	keys := []^NS.Object {
		nsstring("AXTextStateChangeType"),
		nsstring("AXTextSelectionGranularity"),
		nsstring("AXTextSelectionDirection"),
	}
	values := []^NS.Object {
		(^NS.Object)(NS.Number.numberWithInt(i32(note.change))),
		(^NS.Object)(NS.Number.numberWithInt(i32(note.granularity))),
		(^NS.Object)(NS.Number.numberWithInt(i32(note.direction))),
	}
	info := NS.Dictionary.dictionaryWithObjects_forKeys_count(
		(^NS.id)(raw_data(values)),
		(^^NS.Copying)(raw_data(keys)),
		NS.UInteger(len(keys)),
	)
	NSAccessibilityPostNotificationWithUserInfo(
		element,
		nsstring("AXSelectedTextChanged"),
		(^NS.Object)(info),
	)
}

@(private = "file")
can_show_menu :: proc(node: A11y_Node) -> bool {
	return node.states & {.Has_Popup, .Has_Menu} != {} && .Disabled not_in node.states
}

@(private = "file")
can_expand :: proc(node: A11y_Node) -> bool {
	return node.states & {.Expanded, .Collapsed} != {} && .Disabled not_in node.states
}

@(private = "file")
selector_allowed :: proc "c" (self: ^NS.Object, cmd: objc.SEL, selector: objc.SEL) -> bool {
	context = ext.ctx
	// AppKit asks this for each notification AccessKit posts: only these selectors need the node.
	switch string(objc.sel_getName(selector)) {
	case "accessibilityPerformShowMenu":
		if _, node, ok := lookup(self); ok do return can_show_menu(node)
	case "setAccessibilityExpanded:":
		if _, node, ok := lookup(self); ok do return can_expand(node)
	case "accessibilityTitleUIElement":
		if _, node, ok := lookup(self); ok && node.labelled_by != 0 do return true
	case "accessibilityLinkedUIElements":
		if _, node, ok := lookup(self); ok && node.controls != 0 do return true
	case "accessibilityValueDescription":
		if _, node, ok := lookup(self); ok && node.value_text != "" do return true
	case "accessibilityAttributedStringForRange:":
		if _, node, ok := lookup(self); ok && len(node.runs) > 0 do return true
	case "accessibilityCustomActions":
		if _, node, ok := lookup(self); ok && len(node.actions) > 0 do return true
	}
	if ext.allowed == nil do return true

	original := cast(proc "c" (
		self: ^NS.Object,
		cmd: objc.SEL,
		selector: objc.SEL,
	) -> bool)ext.allowed
	return original(self, cmd, selector)
}

@(private = "file")
perform_show_menu :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> bool {
	context = ext.ctx
	win, node, ok := lookup(self)
	if !ok || !can_show_menu(node) {
		return false
	}
	input_a11y(win.ui, node.id, .Show_Menu)
	window_wake(win)
	return true
}

@(private = "file")
set_expanded :: proc "c" (self: ^NS.Object, cmd: objc.SEL, expanded: bool) {
	context = ext.ctx
	win, node, ok := lookup(self)
	if !ok || !can_expand(node) do return

	action: A11y_Action = .Collapse
	if expanded {
		action = .Expand
	}
	input_a11y(win.ui, node.id, action)
	window_wake(win)
}

@(private = "file")
install :: proc(name: string, impl: rawptr, types: cstring) -> rawptr {
	selector := sel(name)
	original: rawptr
	if objc.class_respondsToSelector(ext.class, selector) {
		original = rawptr(objc.class_getMethodImplementation(ext.class, selector))
	}
	objc.class_replaceMethod(ext.class, selector, cast(objc.IMP)impl, types)
	return original
}

a11y_extend_watch :: proc(win: ^Window) {
	for known in ext.wins {
		if known == win do return
	}
	if ext.wins == nil {
		ext.wins = make([dynamic]^Window, runtime.heap_allocator())
	}
	append(&ext.wins, win)
	ext.ctx = context
}

a11y_extend_forget :: proc(win: ^Window) {
	for known, known_idx in ext.wins {
		if known == win {
			unordered_remove(&ext.wins, known_idx)
			return
		}
	}
}

// The class exists only once AccessKit has made its first element, so the view's entry points
// (a11y_table_attrs_hook) and each tree update retry this until it does.
a11y_extend :: proc() -> bool {
	if ext.class != nil do return true

	class := objc.objc_lookUpClass("AccessKitNode")
	if class == nil do return false

	ext.class = class
	ext.value = install("accessibilityAttributeValue:", rawptr(attribute_value), "@@:@")
	ext.names = install("accessibilityAttributeNames", rawptr(attribute_names), "@@:")
	ext.allowed = install("isAccessibilitySelectorAllowed:", rawptr(selector_allowed), "B@::")
	ext.title = install("accessibilityTitleUIElement", rawptr(title_element), "@@:")
	ext.linked = install("accessibilityLinkedUIElements", rawptr(linked_elements), "@@:")
	ext.value_of = install("accessibilityValueDescription", rawptr(value_description), "@@:")
	ext.frame = install(
		"accessibilityFrameForRange:",
		rawptr(frame_for_range),
		"{CGRect={CGPoint=dd}{CGSize=dd}}@:{_NSRange=QQ}",
	)
	ext.visible = install(
		"accessibilityVisibleCharacterRange",
		rawptr(visible_range),
		"{_NSRange=QQ}@:",
	)
	ext.styled = install(
		"accessibilityAttributedStringForRange:",
		rawptr(styled_string),
		"@@:{_NSRange=QQ}",
	)
	ext.custom = install("accessibilityCustomActions", rawptr(custom_actions), "@@:")
	for action_idx in 0 ..< MAX_CUSTOM_ACTIONS {
		action_name := fmt.tprintf("duiCustomAction%d", action_idx)
		install(action_name, rawptr(perform_custom), "B@:")
	}
	install("accessibilityPerformShowMenu", rawptr(perform_show_menu), "B@:")
	install("setAccessibilityExpanded:", rawptr(set_expanded), "v@:B")
	return true
}

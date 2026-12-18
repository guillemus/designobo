#+build darwin
#+private
package dui

import "base:intrinsics"
import "base:runtime"
import "core:strconv"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"

// AccessKit's macOS nodes don't answer AXRowCount, AXColumnCount or AXSortDirection, so dui adds those
// methods to its node class and answers them from the places of the last tree it built.
@(private = "file")
Table_Attrs :: struct {
	installed: bool,
	ctx:       runtime.Context,
	places:    map[Id]A11y_Place,
	allowed:   proc "c" (self: ^NS.Object, cmd, sel: objc.SEL) -> bool,
	children:  proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object,
	focused:   proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object,
	hit:       proc "c" (self: ^NS.Object, cmd: objc.SEL, point: NS.Point) -> ^NS.Object,
}

@(private = "file")
table_attrs: Table_Attrs

a11y_table_place :: proc(id: Id, role: Role, place: A11y_Place) {
	#partial switch role {
	case .Table, .Grid, .Tree_Grid, .Column_Header, .Row_Header:
		if table_attrs.places == nil {
			table_attrs.places = make(map[Id]A11y_Place, 16, runtime.default_allocator())
		}
		table_attrs.places[id] = place
	}
}

// AccessKit declares its node class on the first AT query, so the view's entry points install the
// methods, these and a11y_extend's, right after they return.
a11y_table_attrs_hook :: proc(window: rawptr) {
	if table_attrs.children != nil do return

	view := intrinsics.objc_send(^NS.Object, (^NS.Object)(window), "contentView")
	if view == nil do return

	class := objc.object_getClass(view)
	table_attrs.ctx = context

	hook :: proc(class: objc.Class, name: cstring, imp: rawptr, types: cstring) -> rawptr {
		sel := objc.sel_registerName(name)
		method := objc.class_getInstanceMethod(class, sel)
		if method == nil do return nil

		original := rawptr(objc.method_getImplementation(method))
		objc.class_replaceMethod(class, sel, objc.IMP(imp), types)
		return original
	}

	table_attrs.children = auto_cast hook(
		class,
		"accessibilityChildren",
		rawptr(view_children),
		"@@:",
	)
	table_attrs.focused = auto_cast hook(
		class,
		"accessibilityFocusedUIElement",
		rawptr(view_focused),
		"@@:",
	)
	table_attrs.hit = auto_cast hook(
		class,
		"accessibilityHitTest:",
		rawptr(view_hit),
		"@@:{CGPoint=dd}",
	)
}

@(private = "file")
view_children :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object {
	result := table_attrs.children(self, cmd)
	context = table_attrs.ctx
	a11y_table_attrs_install()
	a11y_extend()
	return result
}

@(private = "file")
view_focused :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> ^NS.Object {
	result := table_attrs.focused(self, cmd)
	context = table_attrs.ctx
	a11y_table_attrs_install()
	a11y_extend()
	return result
}

@(private = "file")
view_hit :: proc "c" (self: ^NS.Object, cmd: objc.SEL, point: NS.Point) -> ^NS.Object {
	result := table_attrs.hit(self, cmd, point)
	context = table_attrs.ctx
	a11y_table_attrs_install()
	a11y_extend()
	return result
}

a11y_table_attrs_install :: proc() {
	if table_attrs.installed do return

	class := objc.objc_lookUpClass("AccessKitNode")
	if class == nil do return

	table_attrs.installed = true

	row_count_sel := objc.sel_registerName("accessibilityRowCount")
	column_count_sel := objc.sel_registerName("accessibilityColumnCount")
	sort_direction_sel := objc.sel_registerName("accessibilitySortDirection")
	objc.class_addMethod(class, row_count_sel, objc.IMP(rawptr(row_count)), "q@:")
	objc.class_addMethod(class, column_count_sel, objc.IMP(rawptr(column_count)), "q@:")
	objc.class_addMethod(class, sort_direction_sel, objc.IMP(rawptr(sort_direction)), "q@:")

	allowed_sel := objc.sel_registerName("isAccessibilitySelectorAllowed:")
	if method := objc.class_getInstanceMethod(class, allowed_sel); method != nil {
		table_attrs.allowed = auto_cast objc.method_getImplementation(method)
		objc.method_setImplementation(method, objc.IMP(rawptr(selector_allowed)))
	}
}

@(private = "file")
place_of :: proc "c" (self: ^NS.Object) -> (A11y_Place, bool) {
	context = table_attrs.ctx
	identifier := intrinsics.objc_send(^NS.String, self, "accessibilityIdentifier")
	if identifier == nil do return {}, false

	text := identifier->odinString()
	if !strings.has_prefix(text, "dui-") do return {}, false

	value, ok := strconv.parse_u64_of_base(text[4:], 16)
	if !ok do return {}, false

	return table_attrs.places[Id(value)]
}

@(private = "file")
row_count :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> NS.Integer {
	place, _ := place_of(self)
	return NS.Integer(place.rows)
}

@(private = "file")
column_count :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> NS.Integer {
	place, _ := place_of(self)
	return NS.Integer(place.cols)
}

@(private = "file")
sort_direction :: proc "c" (self: ^NS.Object, cmd: objc.SEL) -> NS.Integer {
	place, _ := place_of(self)
	switch place.sort {
	case .Ascending:
		return 1
	case .Descending:
		return 2
	case .None:
	}
	return 0
}

@(private = "file")
selector_allowed :: proc "c" (self: ^NS.Object, cmd, sel: objc.SEL) -> bool {
	context = table_attrs.ctx
	name := string(objc.sel_getName(sel))
	switch name {
	case "accessibilityRowCount", "accessibilityColumnCount":
		place, ok := place_of(self)
		return ok && place.rows > 0
	case "accessibilitySortDirection":
		place, ok := place_of(self)
		return ok && place.sort != .None
	}
	return table_attrs.allowed(self, cmd, sel)
}

table_attrs_reset :: proc() {
	clear(&table_attrs.places)
}

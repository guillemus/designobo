package designobo

import "base:intrinsics"
import "core:net"
import "core:strings"

@(objc_class = "NSObject")
NS_Object :: struct {
	using _: intrinsics.objc_object,
}

@(objc_class = "NSString")
NS_String :: struct {
	using _: NS_Object,
}

@(objc_class = "NSPasteboard")
NS_Pasteboard :: struct {
	using _: NS_Object,
}

@(objc_class = "NSAutoreleasePool")
NS_Autorelease_Pool :: struct {
	using _: NS_Object,
}

ns_string :: proc(s: string) -> ^NS_Object {
	return intrinsics.objc_send(
		^NS_Object,
		NS_String,
		"stringWithUTF8String:",
		strings.clone_to_cstring(s, context.temp_allocator),
	)
}

clipboard_files :: proc() -> [dynamic]string {
	out := make([dynamic]string, frame_alloc())

	pool := intrinsics.objc_send(^NS_Object, NS_Autorelease_Pool, "new")
	defer intrinsics.objc_send(nil, pool, "drain")
	pb := intrinsics.objc_send(^NS_Object, NS_Pasteboard, "generalPasteboard")

	if pb == nil do return out
	items := intrinsics.objc_send(^NS_Object, pb, "pasteboardItems")
	if items == nil do return out

	kind := ns_string("public.file-url")
	n := intrinsics.objc_send(uint, items, "count")

	for i in 0 ..< n {
		item := intrinsics.objc_send(^NS_Object, items, "objectAtIndex:", i)
		s := intrinsics.objc_send(^NS_Object, item, "stringForType:", kind)
		if s == nil do continue

		url := string(intrinsics.objc_send(cstring, s, "UTF8String"))
		if !strings.has_prefix(url, "file://") do continue
		path, ok := net.percent_decode(strings.trim_prefix(url, "file://"), frame_alloc())
		path = strings.trim_suffix(path, "/")
		if ok do append(&out, path)
	}
	return out
}

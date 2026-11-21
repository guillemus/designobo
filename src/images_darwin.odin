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

ns_string :: proc(text: string) -> ^NS_Object {
	return intrinsics.objc_send(
		^NS_Object,
		NS_String,
		"stringWithUTF8String:",
		strings.clone_to_cstring(text, context.temp_allocator),
	)
}

clipboard_files :: proc() -> [dynamic]string {
	file_paths := make([dynamic]string, tick_alloc())

	pool := intrinsics.objc_send(^NS_Object, NS_Autorelease_Pool, "new")
	defer intrinsics.objc_send(nil, pool, "drain")
	pasteboard := intrinsics.objc_send(^NS_Object, NS_Pasteboard, "generalPasteboard")

	if pasteboard == nil {
		return file_paths
	}

	items := intrinsics.objc_send(^NS_Object, pasteboard, "pasteboardItems")
	if items == nil {
		return file_paths
	}

	file_url_type := ns_string("public.file-url")
	item_count := intrinsics.objc_send(uint, items, "count")

	for i in 0 ..< item_count {
		item := intrinsics.objc_send(^NS_Object, items, "objectAtIndex:", i)
		item_string := intrinsics.objc_send(^NS_Object, item, "stringForType:", file_url_type)
		if item_string == nil {
			continue
		}

		url := string(intrinsics.objc_send(cstring, item_string, "UTF8String"))
		if !strings.has_prefix(url, "file://") {
			continue
		}

		encoded_path := strings.trim_prefix(url, "file://")
		decoded_path := net.percent_decode(encoded_path, tick_alloc()) or_continue
		path := strings.trim_suffix(decoded_path, "/")
		append(&file_paths, path)
	}

	return file_paths
}

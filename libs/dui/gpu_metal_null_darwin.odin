#+build darwin
#+private
package dui

import "base:runtime"
import "core:c/libc"
import "core:fmt"
import "core:strings"
import objc "core:sys/darwin/ObjectiveC"

// A Metal device that draws nothing (script_start's null_gpu): scripted runs that never look at
// pixels run the whole renderer on it, up to the calls to Metal, without using the GPU. Each object
// it makes takes any message and does nothing; buffers have real memory, for the renderer writes
// into it, and command buffers are done as soon as they're committed. Reading a texture back gives
// zeros, so an app must refuse the script steps that show or save pixels.

@(private = "file")
null_class: objc.Class

@(private = "file")
null_buffer_class: objc.Class

// What follows a null buffer's object in memory.
@(private = "file")
Null_Buffer :: struct {
	memory: rawptr,
	size:   uint,
}

metal_device_open :: proc() -> ^Mtl_Device {
	when DUI_TEST {
		if script_args.null_gpu {
			null_classes_register()
			return (^Mtl_Device)(objc.class_createInstance(null_class, 0))
		}
	}
	return MTLCreateSystemDefaultDevice()
}

@(private = "file")
null_classes_register :: proc() {
	if null_class != nil do return

	object_class := objc.objc_lookUpClass("NSObject")
	class := objc.objc_allocateClassPair(object_class, "DuiNullMetal", 0)
	null_method(class, "hasUnifiedMemory", rawptr(null_yes))
	null_method(class, "status", rawptr(null_completed))
	null_method(class, "GPUStartTime", rawptr(null_seconds))
	null_method(class, "GPUEndTime", rawptr(null_seconds))
	null_method(class, "newBufferWithLength:options:", rawptr(null_buffer_new))
	objc.objc_registerClassPair(class)

	// Every other message, as it first comes: new ones make an object, the rest answer with the
	// receiver.
	meta_class := objc.object_getClass(objc.id(class))
	null_method(meta_class, "resolveInstanceMethod:", rawptr(null_resolve))

	buffer_class := objc.objc_allocateClassPair(class, "DuiNullMetalBuffer", 0)
	null_method(buffer_class, "contents", rawptr(null_buffer_contents))
	null_method(buffer_class, "length", rawptr(null_buffer_length))
	null_method(buffer_class, "dealloc", rawptr(null_buffer_dealloc))
	objc.objc_registerClassPair(buffer_class)

	null_buffer_class = buffer_class
	null_class = class
}

@(private = "file")
null_method :: proc "contextless" (class: objc.Class, name: cstring, implementation: rawptr) {
	objc.class_addMethod(class, objc.sel_registerName(name), objc.IMP(implementation), "@@:")
}

@(private = "file")
null_resolve :: proc "c" (class: objc.Class, _: objc.SEL, selector: objc.SEL) -> bool {
	context = runtime.default_context()
	implementation := rawptr(null_self)
	name := string(objc.sel_getName(selector))
	// Its memory would be missing, and the renderer writes into it.
	if strings.has_prefix(name, "newBuffer") {
		fmt.panicf("the null GPU doesn't know how to make a buffer with %s", name)
	}
	if strings.has_prefix(name, "new") {
		implementation = rawptr(null_new)
	}
	objc.class_addMethod(class, selector, objc.IMP(implementation), "@@:")
	return true
}

@(private = "file")
null_self :: proc "c" (self: objc.id, _: objc.SEL) -> objc.id {
	return self
}

@(private = "file")
null_new :: proc "c" (_: objc.id, _: objc.SEL) -> objc.id {
	return objc.class_createInstance(null_class, 0)
}

@(private = "file")
null_yes :: proc "c" (_: objc.id, _: objc.SEL) -> bool {
	return true
}

@(private = "file")
null_completed :: proc "c" (_: objc.id, _: objc.SEL) -> uint {
	return 4
}

@(private = "file")
null_seconds :: proc "c" (_: objc.id, _: objc.SEL) -> f64 {
	return 0
}

@(private = "file")
null_buffer_new :: proc "c" (_: objc.id, _: objc.SEL, size, _: uint) -> objc.id {
	context = runtime.default_context()
	memory := libc.calloc(1, max(size, 1))
	object := objc.class_createInstance(null_buffer_class, size_of(Null_Buffer))
	if memory == nil || object == nil do fmt.panicf("no memory for a null buffer of %d bytes", size)

	buffer := (^Null_Buffer)(objc.object_getIndexedIvars(object))
	buffer.memory = memory
	buffer.size = size
	return object
}

@(private = "file")
null_buffer_contents :: proc "c" (self: objc.id, _: objc.SEL) -> rawptr {
	return (^Null_Buffer)(objc.object_getIndexedIvars(self)).memory
}

@(private = "file")
null_buffer_length :: proc "c" (self: objc.id, _: objc.SEL) -> uint {
	return (^Null_Buffer)(objc.object_getIndexedIvars(self)).size
}

@(private = "file")
null_buffer_dealloc :: proc "c" (self: objc.id, _: objc.SEL) {
	libc.free((^Null_Buffer)(objc.object_getIndexedIvars(self)).memory)
	objc.object_dispose(self)
}

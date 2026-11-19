package prof

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/darwin"
import "core:sys/posix"

VIDEO_ENCODER :: "h264_videotoolbox"

foreign import system "system:System"
foreign import metal "system:Metal.framework"
foreign import iokit "system:IOKit.framework"
foreign import corefoundation "system:CoreFoundation.framework"

@(private = "file")
foreign system {
	pthread_setname_np :: proc(name: cstring) -> i32 ---
	mach_task_self_: u32
	task_threads :: proc(task: u32, list: ^[^]u32, count: ^u32) -> i32 ---
	thread_info :: proc(th: u32, flavor: u32, info: rawptr, count: ^u32) -> i32 ---
	mach_port_deallocate :: proc(task: u32, name: u32) -> i32 ---
	vm_deallocate :: proc(task: u32, addr: uintptr, size: uintptr) -> i32 ---
}

@(objc_class = "NSObject")
@(private = "file")
Mtl_Device :: struct {
	using _: intrinsics.objc_object,
}

@(private = "file")
foreign metal {
	MTLCreateSystemDefaultDevice :: proc() -> ^Mtl_Device ---
}

@(private = "file")
foreign iokit {
	IOServiceMatching :: proc(name: cstring) -> rawptr ---
	IOServiceGetMatchingService :: proc(port: u32, matching: rawptr) -> u32 ---
	IORegistryEntryCreateCFProperty :: proc(entry: u32, key: rawptr, allocator: rawptr, options: u32) -> rawptr ---
}

@(private = "file")
foreign corefoundation {
	CFStringCreateWithCString :: proc(alloc: rawptr, s: cstring, encoding: u32) -> rawptr ---
	CFDictionaryGetValue :: proc(d: rawptr, key: rawptr) -> rawptr ---
	CFRelease :: proc(o: rawptr) ---
	CFNumberGetValue :: proc(num: rawptr, type: c.long, value: rawptr) -> b8 ---
}

set_thread_name :: proc(name: string) {
	pthread_setname_np(strings.clone_to_cstring(name, runtime.heap_allocator()))
}

footprint :: proc() -> u64 {
	info: darwin.rusage_info_v0
	if darwin.proc_pid_rusage(posix.getpid(), .V0, &info) != 0 do return 0
	return info.ri_phys_footprint
}

gpu_allocated :: proc() -> int {
	dev := MTLCreateSystemDefaultDevice()
	if dev == nil do return 0
	defer intrinsics.objc_send(nil, dev, "release")
	return int(intrinsics.objc_send(uint, dev, "currentAllocatedSize"))
}

Gpu_Stats :: struct {
	service: u32,
	perf:    rawptr,
	keys:    [4]rawptr,
}

gpu_stats_open :: proc() -> Gpu_Stats {
	g: Gpu_Stats
	UTF8 :: 0x08000100
	g.service = IOServiceGetMatchingService(0, IOServiceMatching("IOAccelerator"))
	g.perf = CFStringCreateWithCString(nil, "PerformanceStatistics", UTF8)
	g.keys = {
		CFStringCreateWithCString(nil, "Device Utilization %", UTF8),
		CFStringCreateWithCString(nil, "Renderer Utilization %", UTF8),
		CFStringCreateWithCString(nil, "Tiler Utilization %", UTF8),
		CFStringCreateWithCString(nil, "In use system memory", UTF8),
	}
	return g
}

gpu_stats_read :: proc(g: ^Gpu_Stats) -> (out: Gpu_Sample) {
	if g.service == 0 do return
	d := IORegistryEntryCreateCFProperty(g.service, g.perf, nil, 0)
	if d == nil do return
	defer CFRelease(d)
	SINT64 :: 4
	for k, i in g.keys {
		v: i64
		n := CFDictionaryGetValue(d, k)
		if n == nil || !CFNumberGetValue(n, SINT64, &v) do continue
		if i < 3 do out.util[i] = i32(v)
		else do out.mem = u64(v)
	}
	return
}

@(private = "file")
Thread_Identifier_Info :: struct {
	thread_id:      u64,
	thread_handle:  u64,
	dispatch_qaddr: u64,
}

@(private = "file")
Thread_Extended_Info :: struct {
	user_time:   u64,
	system_time: u64,
	cpu_usage:   i32,
	policy:      i32,
	run_state:   i32,
	flags:       i32,
	sleep_time:  i32,
	curpri:      i32,
	priority:    i32,
	maxpriority: i32,
	name:        [64]u8,
}

threads :: proc(out: []Thread_Cpu, names: ^map[u64]string) -> int {
	list: [^]u32
	count: u32
	task := mach_task_self_
	if task_threads(task, &list, &count) != 0 do return 0
	n := 0
	for i in 0 ..< int(count) {
		th := list[i]
		defer mach_port_deallocate(task, th)
		if n >= len(out) do continue
		id: Thread_Identifier_Info
		k := u32(size_of(id) / 4)
		if thread_info(th, 4, &id, &k) != 0 do continue
		ext: Thread_Extended_Info
		k = u32(size_of(ext) / 4)
		if thread_info(th, 5, &ext, &k) != 0 do continue
		out[n] = {id.thread_id, ext.user_time + ext.system_time}
		n += 1
		if id.thread_id not_in names {
			names[id.thread_id] = strings.clone(string(cstring(raw_data(ext.name[:]))))
		}
	}
	vm_deallocate(task, uintptr(list), uintptr(count) * size_of(u32))
	return n
}

cpu_sampler_start :: proc(out_path: string) -> (os.Process, bool) {
	p, err := os.process_start(
		{command = {"/usr/bin/sample", fmt.tprint(posix.getpid()), "3600", "1", "-mayDie", "-file", out_path}},
	)
	return p, err == nil
}

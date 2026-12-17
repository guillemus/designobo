package prof

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/darwin"
import CF "core:sys/darwin/CoreFoundation"
import "core:sys/posix"

VIDEO_ENCODER :: "h264_videotoolbox"

MAX_THREADS :: 48

Thread_Cpu :: struct {
	id:     u64,
	cpu_ns: u64,
}

Gpu_Sample :: struct {
	utilization: [3]i32,
	mem:         u64,
}

foreign import system "system:System"
foreign import metal "system:Metal.framework"
foreign import iokit "system:IOKit.framework"
foreign import corefoundation "system:CoreFoundation.framework"

@(private = "file")
foreign system {
	pthread_setname_np :: proc(name: cstring) -> i32 ---
	clock_gettime_nsec_np :: proc(clock: i32) -> u64 ---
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
	IORegistryEntryGetChildIterator :: proc(entry: u32, plane: cstring, iterator: ^u32) -> i32 ---
	IOObjectConformsTo :: proc(object: u32, class_name: cstring) -> b32 ---
	IOIteratorNext :: proc(iterator: u32) -> u32 ---
	IOObjectRelease :: proc(object: u32) -> i32 ---
	IORegistryEntryCreateCFProperty :: proc(entry: u32, key: rawptr, allocator: rawptr, options: u32) -> rawptr ---
}

@(private = "file")
foreign corefoundation {
	CFDictionaryGetValue :: proc(d: rawptr, key: rawptr) -> rawptr ---
	CFRelease :: proc(o: rawptr) ---
	CFNumberGetValue :: proc(num: rawptr, type: c.long, value: rawptr) -> b8 ---
}

// The CPU time the calling thread has had: unlike wall time, other processes don't add to it.
thread_cpu_ns :: proc() -> u64 {
	CLOCK_THREAD_CPUTIME_ID :: 16
	return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
}

set_thread_name :: proc(name: string) {
	pthread_setname_np(strings.clone_to_cstring(name, runtime.heap_allocator()))
}

footprint :: proc() -> u64 {
	info: darwin.rusage_info_v0
	pid := posix.getpid()
	if darwin.proc_pid_rusage(pid, .V0, &info) != 0 {
		return 0
	}

	return info.ri_phys_footprint
}

gpu_allocated :: proc() -> int {
	device := MTLCreateSystemDefaultDevice()
	if device == nil do return 0

	defer intrinsics.objc_send(nil, device, "release")

	allocated := intrinsics.objc_send(uint, device, "currentAllocatedSize")
	return int(allocated)
}

Gpu_Stats :: struct {
	service:     u32,
	perf_key:    rawptr,
	keys:        [4]rawptr,
	usage_key:   rawptr,
	time_key:    rawptr,
	creator_key: rawptr,
}

@(private = "file")
UTF8 :: 0x08000100

@(private = "file")
SINT64 :: 4

gpu_stats_open :: proc() -> Gpu_Stats {
	stats: Gpu_Stats

	matching := IOServiceMatching("IOAccelerator")
	stats.service = IOServiceGetMatchingService(0, matching)
	stats.perf_key = cf_string("PerformanceStatistics", UTF8)
	stats.keys = {
		cf_string("Device Utilization %", UTF8),
		cf_string("Renderer Utilization %", UTF8),
		cf_string("Tiler Utilization %", UTF8),
		cf_string("In use system memory", UTF8),
	}
	stats.usage_key = cf_string("AppUsage", UTF8)
	stats.time_key = cf_string("accumulatedGPUTime", UTF8)
	stats.creator_key = cf_string("IOUserClientCreator", UTF8)

	return stats
}

Gpu_Client :: struct {
	pid:    i32,
	gpu_ns: u64,
}

// The GPU time each process has used so far, from the Apple GPU driver's per-client counters
// (what Activity Monitor's GPU column reads). Only processes that used the GPU are listed;
// none on a Mac without an Apple GPU.
gpu_clients :: proc(stats: ^Gpu_Stats, out: []Gpu_Client, names: ^map[i32]string) -> int {
	iterator: u32
	if stats.service == 0 do return 0
	if IORegistryEntryGetChildIterator(stats.service, "IOService", &iterator) != 0 do return 0
	defer IOObjectRelease(iterator)

	found := 0
	for client := IOIteratorNext(iterator); client != 0; client = IOIteratorNext(iterator) {
		defer IOObjectRelease(client)
		if !IOObjectConformsTo(client, "AGXDeviceUserClient") do continue

		usage := IORegistryEntryCreateCFProperty(client, stats.usage_key, nil, 0)
		if usage == nil do continue
		defer CFRelease(usage)

		gpu_ns: u64
		for i in 0 ..< CF.ArrayGetCount(CF.ArrayRef(usage)) {
			value: i64
			number := CFDictionaryGetValue(
				CF.ArrayGetValueAtIndex(CF.ArrayRef(usage), i),
				stats.time_key,
			)
			if number != nil && CFNumberGetValue(number, SINT64, &value) {
				gpu_ns += u64(value)
			}
		}
		if gpu_ns == 0 do continue

		creator := IORegistryEntryCreateCFProperty(client, stats.creator_key, nil, 0)
		if creator == nil do continue
		defer CFRelease(creator)

		// "pid 596, WindowServer"
		buffer: [128]u8
		text_ok := CF.StringGetCString(
			CF.StringRef(creator),
			cstring(raw_data(buffer[:])),
			len(buffer),
			CF.StringEncoding(UTF8),
		)
		if !text_ok do continue
		text := string(cstring(raw_data(buffer[:])))
		text = strings.trim_prefix(text, "pid ")
		comma := strings.index_byte(text, ',')
		if comma < 0 do continue
		pid, pid_ok := strconv.parse_int(text[:comma])
		if !pid_ok do continue

		merged := false
		for &seen in out[:found] {
			if seen.pid == i32(pid) {
				seen.gpu_ns += gpu_ns
				merged = true
			}
		}
		if merged do continue
		if found == len(out) do continue

		out[found] = {i32(pid), gpu_ns}
		found += 1
		if i32(pid) not_in names {
			names[i32(pid)] = strings.clone(strings.trim_space(text[comma + 1:]))
		}
	}

	return found
}

gpu_stats_read :: proc(stats: ^Gpu_Stats) -> Gpu_Sample {
	sample: Gpu_Sample
	if stats.service == 0 do return sample

	perf_stats := IORegistryEntryCreateCFProperty(stats.service, stats.perf_key, nil, 0)
	if perf_stats == nil do return sample

	defer CFRelease(perf_stats)

	for key, i in stats.keys {
		value: i64
		number := CFDictionaryGetValue(perf_stats, key)
		if number == nil || !CFNumberGetValue(number, SINT64, &value) {
			continue
		}

		if i < len(sample.utilization) {
			sample.utilization[i] = i32(value)
		} else {
			sample.mem = u64(value)
		}
	}

	return sample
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
	THREAD_IDENTIFIER_INFO :: 4
	THREAD_EXTENDED_INFO :: 5

	thread_list: [^]u32
	count: u32
	task := mach_task_self_
	if task_threads(task, &thread_list, &count) != 0 {
		return 0
	}

	found := 0
	for i in 0 ..< int(count) {
		thread := thread_list[i]
		defer mach_port_deallocate(task, thread)

		if found >= len(out) do continue

		identifier_info: Thread_Identifier_Info
		info_count := u32(size_of(identifier_info) / size_of(u32))
		if thread_info(thread, THREAD_IDENTIFIER_INFO, &identifier_info, &info_count) != 0 {
			continue
		}

		extended_info: Thread_Extended_Info
		info_count = u32(size_of(extended_info) / size_of(u32))
		if thread_info(thread, THREAD_EXTENDED_INFO, &extended_info, &info_count) != 0 {
			continue
		}

		thread_cpu := Thread_Cpu {
			id     = identifier_info.thread_id,
			cpu_ns = extended_info.user_time + extended_info.system_time,
		}
		out[found] = thread_cpu
		found += 1

		if identifier_info.thread_id not_in names {
			thread_name := cstring(raw_data(extended_info.name[:]))
			names[identifier_info.thread_id] = strings.clone(string(thread_name))
		}
	}

	vm_deallocate(task, uintptr(thread_list), uintptr(count) * size_of(u32))

	return found
}

cpu_sampler_start :: proc(out_path: string) -> (os.Process, bool) {
	SAMPLE_SECONDS :: "3600"
	SAMPLE_INTERVAL_MS :: "1"

	pid := fmt.tprint(posix.getpid())
	command := []string {
		"/usr/bin/sample",
		pid,
		SAMPLE_SECONDS,
		SAMPLE_INTERVAL_MS,
		"-mayDie",
		"-file",
		out_path,
	}
	process, err := os.process_start({command = command})

	return process, err == nil
}

@(private = "file")
cf_string :: proc(s: cstring, encoding: u32) -> rawptr {
	return rawptr(CF.StringCreateWithCString(nil, s, CF.StringEncoding(encoding)))
}

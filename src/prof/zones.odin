package prof

import sdl "../../vendor/doui/vendor/sdl3"
import "base:intrinsics"
import "base:runtime"
import "core:sync"

Zone_Event :: struct {
	name:     string,
	start:    u64,
	duration: u64,
}

Zone_Track :: struct {
	mutex:     sync.Mutex,
	thread_id: u64,
	name:      string,
	events:    [dynamic]Zone_Event,
}

Zones :: struct {
	thread_id: u64,
	name:      string,
	events:    []Zone_Event,
}

@(private = "file")
state: struct {
	enabled: bool,
	mu:      sync.Mutex,
	tracks:  [dynamic]^Zone_Track,
}

@(thread_local, private = "file")
my_track: ^Zone_Track

@(thread_local, private = "file")
my_name: string

thread_label :: proc(name: string) {
	my_name = name
	set_thread_name(name)
}

on :: #force_inline proc "contextless" () -> bool {
	return intrinsics.atomic_load_explicit(&state.enabled, .Relaxed)
}

@(thread_local, private = "file")
zone_stack: [64]u64

@(thread_local, private = "file")
zone_depth: int

@(deferred_in = zone_end)
zone :: proc(name: string) {
	if zone_depth < len(zone_stack) {
		start_ns: u64 = 0
		if on() {
			start_ns = u64(sdl.GetTicksNS())
		}
		zone_stack[zone_depth] = start_ns
	}

	zone_depth += 1
}

zone_end :: proc(name: string) {
	zone_depth -= 1
	if zone_depth < 0 || zone_depth >= len(zone_stack) {
		return
	}

	if start_ns := zone_stack[zone_depth]; start_ns != 0 {
		end_ns := u64(sdl.GetTicksNS())
		zone_add(name, start_ns, end_ns)
	}
}

zone_add :: proc(name: string, start_ns, end_ns: u64) {
	if !on() {
		return
	}

	track := my_track
	if track == nil {
		heap := runtime.heap_allocator()
		track = new(Zone_Track, heap)
		track.thread_id = thread_id()
		track.name = my_name
		track.events = make([dynamic]Zone_Event, 0, 4096, heap)

		sync.mutex_lock(&state.mu)
		append(&state.tracks, track)
		sync.mutex_unlock(&state.mu)

		my_track = track
	}

	event := Zone_Event {
		name     = name,
		start    = start_ns,
		duration = end_ns - start_ns,
	}
	sync.mutex_lock(&track.mutex)
	append(&track.events, event)
	sync.mutex_unlock(&track.mutex)
}

thread_id :: proc() -> u64 {
	return u64(sync.current_thread_id())
}

start :: proc() {
	sync.mutex_lock(&state.mu)
	if state.tracks.allocator.procedure == nil {
		state.tracks.allocator = runtime.heap_allocator()
	}

	for track in state.tracks {
		sync.mutex_lock(&track.mutex)
		clear(&track.events)
		sync.mutex_unlock(&track.mutex)
	}
	sync.mutex_unlock(&state.mu)

	intrinsics.atomic_store(&state.enabled, true)
}

stop :: proc() {
	intrinsics.atomic_store(&state.enabled, false)
}

take :: proc(allocator := context.allocator) -> []Zones {
	sync.mutex_lock(&state.mu)
	defer sync.mutex_unlock(&state.mu)

	taken := make([]Zones, len(state.tracks), allocator)
	for track, i in state.tracks {
		sync.mutex_lock(&track.mutex)

		events := make([]Zone_Event, len(track.events), allocator)
		copy(events, track.events[:])
		taken[i] = Zones {
			thread_id = track.thread_id,
			name      = track.name,
			events    = events,
		}
		clear(&track.events)

		sync.mutex_unlock(&track.mutex)
	}

	return taken
}

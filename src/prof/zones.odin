package prof

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import sdl "vendor:sdl3"

Zone_Event :: struct {
	name:  string,
	start: u64,
	dur:   u64,
}

Zone_Track :: struct {
	mu:     sync.Mutex,
	tid:    u64,
	name:   string,
	events: [dynamic]Zone_Event,
}

Zones :: struct {
	tid:    u64,
	name:   string,
	events: []Zone_Event,
}

@(private = "file")
state: struct {
	on:     bool,
	mu:     sync.Mutex,
	tracks: [dynamic]^Zone_Track,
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
	return intrinsics.atomic_load_explicit(&state.on, .Relaxed)
}

@(thread_local, private = "file")
zstack: [64]u64

@(thread_local, private = "file")
zdepth: int

@(deferred_in = zone_end)
zone :: proc(name: string) {
	if zdepth < len(zstack) do zstack[zdepth] = on() ? u64(sdl.GetTicksNS()) : 0
	zdepth += 1
}

zone_end :: proc(name: string) {
	zdepth -= 1
	if zdepth < 0 || zdepth >= len(zstack) do return
	if t0 := zstack[zdepth]; t0 != 0 do zone_add(name, t0, u64(sdl.GetTicksNS()))
}

zone_add :: proc(name: string, t0, t1: u64) {
	if !on() do return
	t := my_track
	if t == nil {
		heap := runtime.heap_allocator()
		t = new(Zone_Track, heap)
		t.tid = thread_id()
		t.name = my_name
		t.events = make([dynamic]Zone_Event, 0, 4096, heap)
		sync.mutex_lock(&state.mu)
		append(&state.tracks, t)
		sync.mutex_unlock(&state.mu)
		my_track = t
	}
	sync.mutex_lock(&t.mu)
	append(&t.events, Zone_Event{name, t0, t1 - t0})
	sync.mutex_unlock(&t.mu)
}

thread_id :: proc() -> u64 {
	return u64(sync.current_thread_id())
}

start :: proc() {
	sync.mutex_lock(&state.mu)
	if state.tracks.allocator.procedure == nil do state.tracks.allocator = runtime.heap_allocator()
	for t in state.tracks {
		sync.mutex_lock(&t.mu)
		clear(&t.events)
		sync.mutex_unlock(&t.mu)
	}
	sync.mutex_unlock(&state.mu)
	intrinsics.atomic_store(&state.on, true)
}

stop :: proc() {
	intrinsics.atomic_store(&state.on, false)
}

take :: proc(allocator := context.allocator) -> []Zones {
	sync.mutex_lock(&state.mu)
	defer sync.mutex_unlock(&state.mu)
	out := make([]Zones, len(state.tracks), allocator)
	for t, i in state.tracks {
		sync.mutex_lock(&t.mu)
		out[i] = {t.tid, t.name, make([]Zone_Event, len(t.events), allocator)}
		copy(out[i].events, t.events[:])
		clear(&t.events)
		sync.mutex_unlock(&t.mu)
	}
	return out
}

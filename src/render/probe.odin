package renderer

import "base:runtime"

Probe_Kind :: enum u8 {
	None,
	Sharp,
	Soft,
	Flat,
	Live,
	Dot,
}

Probe_Note :: struct {
	uid:  u64,
	slot: i32,
	kind: Probe_Kind,
	rect: Rect,
}

Probe :: struct {
	on:      bool,
	kind:    Probe_Kind,
	notes:   [dynamic]Probe_Note,
	builds:  u64,
	wait_us: u64,
}

probe: Probe

probe_start :: proc() {
	probe.on = true
	probe.notes = make([dynamic]Probe_Note, 0, 8192, runtime.heap_allocator())
}

probe_note :: proc(frame: ^Frame, slot: int, rect: Rect, kind: Probe_Kind) {
	note := Probe_Note {
		uid  = frame.uid,
		slot = i32(slot),
		kind = kind,
		rect = rect,
	}
	append(&probe.notes, note)
}

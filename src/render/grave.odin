package renderer

import "../prof"
import ar "../arena"
import "base:runtime"
import "core:mem/virtual"
import "core:sync"
import "core:thread"

@(private = "file")
Grave :: struct {
	mu:      sync.Mutex,
	cond:    sync.Cond,
	list:    [dynamic]^virtual.Arena,
	ids:     [dynamic]map[string]Node_Ref,
	calls:   [dynamic]Grave_Call,
	started: bool,
}

Grave_Call :: struct {
	fn:   proc(data: rawptr),
	data: rawptr,
}

@(private = "file")
grave: Grave

bury :: proc(a: ^virtual.Arena) {
	if a == nil do return
	grave_start()
	sync.mutex_lock(&grave.mu)
	append(&grave.list, a)
	sync.mutex_unlock(&grave.mu)
	sync.cond_signal(&grave.cond)
}

bury_all :: proc(arenas: []^virtual.Arena) {
	if len(arenas) == 0 do return
	grave_start()
	sync.mutex_lock(&grave.mu)
	append(&grave.list, ..arenas)
	sync.mutex_unlock(&grave.mu)
	sync.cond_signal(&grave.cond)
}

bury_call :: proc(fn: proc(data: rawptr), data: rawptr) {
	grave_start()
	sync.mutex_lock(&grave.mu)
	append(&grave.calls, Grave_Call{fn, data})
	sync.mutex_unlock(&grave.mu)
	sync.cond_signal(&grave.cond)
}

bury_ids :: proc(m: map[string]Node_Ref) {
	if len(m) == 0 {
		m := m
		delete(m)
		return
	}
	grave_start()
	sync.mutex_lock(&grave.mu)
	append(&grave.ids, m)
	sync.mutex_unlock(&grave.mu)
	sync.cond_signal(&grave.cond)
}

@(private = "file")
grave_start :: proc() {
	if grave.started do return
	grave.started = true
	grave.list = make([dynamic]^virtual.Arena, runtime.heap_allocator())
	grave.ids = make([dynamic]map[string]Node_Ref, runtime.heap_allocator())
	grave.calls = make([dynamic]Grave_Call, runtime.heap_allocator())
	thread.create_and_start(grave_worker)
}

@(private = "file")
grave_worker :: proc() {
	prof.thread_label("free")
	batch := make([dynamic]^virtual.Arena, runtime.heap_allocator())
	maps := make([dynamic]map[string]Node_Ref, runtime.heap_allocator())
	calls := make([dynamic]Grave_Call, runtime.heap_allocator())
	for {
		sync.mutex_lock(&grave.mu)
		for len(grave.list) == 0 && len(grave.ids) == 0 && len(grave.calls) == 0 do sync.cond_wait(&grave.cond, &grave.mu)
		batch, grave.list = grave.list, batch
		maps, grave.ids = grave.ids, maps
		calls, grave.calls = grave.calls, calls
		sync.mutex_unlock(&grave.mu)
		for c in calls do c.fn(c.data)
		clear(&calls)
		for a in batch do ar.destroy(a)
		for &m in maps {
			for k in m do delete(k, runtime.heap_allocator())
			delete(m)
		}
		clear(&batch)
		clear(&maps)
	}
}

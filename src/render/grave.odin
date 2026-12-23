package renderer

import "app:applog"
import "app:arena"
import "app:prof"
import "base:runtime"
import "core:mem/virtual"
import "core:sync"
import "core:thread"

@(private = "file")
Grave :: struct {
	mutex: sync.Mutex,
	cond:  sync.Cond,
	list:  [dynamic]^virtual.Arena,
	ids:   [dynamic]map[string]Node_Ref,
	calls: [dynamic]Grave_Call,
	// Any thread may be the first to bury something.
	start: sync.Once,
}

Grave_Call :: struct {
	callback: proc(data: rawptr),
	data:     rawptr,
}

@(private = "file")
grave: Grave

bury :: proc(dead_arena: ^virtual.Arena) {
	if dead_arena == nil do return

	grave_start()
	sync.mutex_lock(&grave.mutex)
	append(&grave.list, dead_arena)
	sync.mutex_unlock(&grave.mutex)
	sync.cond_signal(&grave.cond)
}

bury_all :: proc(arenas: []^virtual.Arena) {
	if len(arenas) == 0 do return

	grave_start()
	sync.mutex_lock(&grave.mutex)
	append(&grave.list, ..arenas)
	sync.mutex_unlock(&grave.mutex)
	sync.cond_signal(&grave.cond)
}

bury_call :: proc(callback: proc(data: rawptr), data: rawptr) {
	grave_start()
	sync.mutex_lock(&grave.mutex)
	append(&grave.calls, Grave_Call{callback, data})
	sync.mutex_unlock(&grave.mutex)
	sync.cond_signal(&grave.cond)
}

bury_ids :: proc(ids: map[string]Node_Ref) {
	if len(ids) == 0 {
		ids := ids
		delete(ids)
		return
	}

	grave_start()
	sync.mutex_lock(&grave.mutex)
	append(&grave.ids, ids)
	sync.mutex_unlock(&grave.mutex)
	sync.cond_signal(&grave.cond)
}

@(private = "file")
grave_start :: proc() {
	sync.once_do(&grave.start, grave_open)
}

@(private = "file")
grave_open :: proc() {
	grave.list = make([dynamic]^virtual.Arena, runtime.heap_allocator())
	grave.ids = make([dynamic]map[string]Node_Ref, runtime.heap_allocator())
	grave.calls = make([dynamic]Grave_Call, runtime.heap_allocator())
	thread.create_and_start(grave_worker, applog.thread_context())
}

@(private = "file")
grave_worker :: proc() {
	prof.thread_label("free")
	arenas := make([dynamic]^virtual.Arena, runtime.heap_allocator())
	id_maps := make([dynamic]map[string]Node_Ref, runtime.heap_allocator())
	calls := make([dynamic]Grave_Call, runtime.heap_allocator())
	for {
		sync.mutex_lock(&grave.mutex)
		for len(grave.list) == 0 && len(grave.ids) == 0 && len(grave.calls) == 0 {
			sync.cond_wait(&grave.cond, &grave.mutex)
		}
		arenas, grave.list = grave.list, arenas
		id_maps, grave.ids = grave.ids, id_maps
		calls, grave.calls = grave.calls, calls
		sync.mutex_unlock(&grave.mutex)

		for call in calls {
			call.callback(call.data)
		}
		clear(&calls)

		for dead_arena in arenas {
			arena.destroy(dead_arena)
		}

		for &ids in id_maps {
			for key in ids {
				delete(key, runtime.heap_allocator())
			}
			delete(ids)
		}

		clear(&arenas)
		clear(&id_maps)
	}
}

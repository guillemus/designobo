#+build !js
package doui

import "core:mem"
import "core:mem/virtual"

Arena :: virtual.Arena

arena_init :: proc(arena: ^Arena) {
	_ = virtual.arena_init_growing(arena)
}

arena_allocator :: proc(arena: ^Arena) -> mem.Allocator {
	return virtual.arena_allocator(arena)
}

arena_free_all :: proc(arena: ^Arena) {
	virtual.arena_free_all(arena)
}

arena_destroy :: proc(arena: ^Arena) {
	virtual.arena_destroy(arena)
}

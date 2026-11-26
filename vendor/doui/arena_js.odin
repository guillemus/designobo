#+build js
package doui

import "core:mem"

Arena :: mem.Dynamic_Arena

arena_init :: proc(arena: ^Arena) {
	mem.dynamic_arena_init(arena, block_size = 1 << 20, out_band_size = 64 << 10)
}

arena_allocator :: proc(arena: ^Arena) -> mem.Allocator {
	return mem.dynamic_arena_allocator(arena)
}

arena_free_all :: proc(arena: ^Arena) {
	mem.dynamic_arena_free_all(arena)
}

arena_destroy :: proc(arena: ^Arena) {
	mem.dynamic_arena_destroy(arena)
}

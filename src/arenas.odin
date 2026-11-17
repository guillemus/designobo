package designobo

import "base:runtime"
import "core:mem/virtual"
import "core:strings"

renew :: proc(a: ^virtual.Arena) -> runtime.Allocator {
	virtual.arena_free_all(a)
	return virtual.arena_allocator(a)
}

// Two arenas taking turns, so the value before stays readable while its replacement copies from it.
Swap :: struct {
	arenas: [2]virtual.Arena,
	cur:    int,
}

swap :: proc(s: ^Swap) -> runtime.Allocator {
	s.cur = 1 - s.cur
	return renew(&s.arenas[s.cur])
}

swap_alloc :: proc(s: ^Swap) -> runtime.Allocator {
	return virtual.arena_allocator(&s.arenas[s.cur])
}

swap_clone :: proc(s: ^Swap, str: string) -> string {
	return strings.clone(str, swap(s))
}

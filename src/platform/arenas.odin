package platform

import "app:arena"
import "base:runtime"
import "core:mem/virtual"
import "core:strings"

// Two arenas taking turns, so the value before stays readable while its replacement copies from it.
Swap :: struct {
	arenas:  [2]virtual.Arena,
	current: int,
}

swap :: proc(pair: ^Swap) -> runtime.Allocator {
	pair.current = 1 - pair.current
	return arena.reset(&pair.arenas[pair.current])
}

swap_alloc :: proc(pair: ^Swap) -> runtime.Allocator {
	return virtual.arena_allocator(&pair.arenas[pair.current])
}

swap_clone :: proc(pair: ^Swap, str: string) -> string {
	return strings.clone(str, swap(pair))
}

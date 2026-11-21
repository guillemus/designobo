package arena

import "base:runtime"
import "core:mem/virtual"

// Debug builds never reuse an arena's memory: they make it unreadable instead, so a pointer kept
// past a reset crashes where it's used rather than reading zeros or someone else's data.

// Drops everything arena holds; returns its allocator for what replaces it.
reset :: proc(arena: ^virtual.Arena) -> runtime.Allocator {
	when ODIN_DEBUG {
		retire(arena^)
		arena^ = {}
	} else {
		virtual.arena_free_all(arena)
	}

	return virtual.arena_allocator(arena)
}

// For an arena that holds its own struct (arena_growing_bootstrap_new): arena is never touched again.
destroy :: proc(arena: ^virtual.Arena) {
	// Destroying it in place would write to the block it lives in after freeing it.
	held := arena^

	when ODIN_DEBUG {
		retire(held)
	} else {
		virtual.arena_destroy(&held)
	}
}

// Leaves the blocks' address space reserved, so nothing else gets mapped there, but gives their
// pages back and makes any access fault.
@(private)
retire :: proc(arena: virtual.Arena) {
	block := arena.curr_block
	for block != nil {
		prev_block := block.prev

		// The block's header starts its mapping, and goes with it.
		start := uintptr(block)
		header_size := uint(uintptr(block.base) - start)
		virtual.decommit(rawptr(start), header_size + block.reserved)

		block = prev_block
	}
}

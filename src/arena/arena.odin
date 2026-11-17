package arena

import "base:runtime"
import "core:mem/virtual"

// Debug builds never reuse an arena's memory: they make it unreadable instead, so a pointer kept
// past a reset crashes where it's used rather than reading zeros or someone else's data.

// Drops everything a holds; returns its allocator for what replaces it.
reset :: proc(a: ^virtual.Arena) -> runtime.Allocator {
	when ODIN_DEBUG {
		retire(a^)
		a^ = {}
	} else {
		virtual.arena_free_all(a)
	}

	return virtual.arena_allocator(a)
}

// For an arena that holds its own struct (arena_growing_bootstrap_new): a is never touched again.
destroy :: proc(a: ^virtual.Arena) {
	// Destroying it in place would write to the block it lives in after freeing it.
	held := a^

	when ODIN_DEBUG {
		retire(held)
	} else {
		virtual.arena_destroy(&held)
	}
}

// Leaves the blocks' address space reserved, so nothing else gets mapped there, but gives their
// pages back and makes any access fault.
@(private)
retire :: proc(a: virtual.Arena) {
	b := a.curr_block
	for b != nil {
		prev := b.prev
		// The block's header starts its mapping, and goes with it.
		start := uintptr(b)
		virtual.decommit(rawptr(start), uint(uintptr(b.base) - start) + b.reserved)
		b = prev
	}
}

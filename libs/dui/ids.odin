package dui

import "base:intrinsics"
import "base:runtime"

mix :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	p := u128(a ~ 0xa0761d6478bd642f) * u128(b ~ 0xe7037ed1a0b428db)
	return u64(p) ~ u64(p >> 64)
}

hash_string :: proc "contextless" (text: string) -> u64 {
	n := len(text)
	if n == 0 do return 0xcbf29ce484222325
	ptr := raw_data(text)
	h: u64 = 0x9e3779b97f4a7c15 ~ u64(n)
	if n <= 8 {
		v: u64
		if n >= 4 {
			lo := intrinsics.unaligned_load((^u32)(ptr))
			hi := intrinsics.unaligned_load((^u32)(uintptr(ptr) + uintptr(n - 4)))
			v = u64(lo) | (u64(hi) << 32)
		} else {
			v = (u64(ptr[0]) << 16) | (u64(ptr[n >> 1]) << 8) | u64(ptr[n - 1])
		}
		return mix(h, v)
	}
	i := 0
	for ; i + 8 <= n; i += 8 {
		w := intrinsics.unaligned_load((^u64)(uintptr(ptr) + uintptr(i)))
		h = mix(h, w)
	}
	if i < n {
		w := intrinsics.unaligned_load((^u64)(uintptr(ptr) + uintptr(n - 8)))
		h = mix(h ~ 0x517cc1b727220a95, w)
	}
	return h
}

// Address space layout randomisation moves the whole binary, so file paths taken relative to a
// global of its own give ids that stay the same across launches, for restoring saved state.
@(private)
id_base: u8

loc_hash :: #force_inline proc "contextless" (loc: runtime.Source_Code_Location) -> u64 {
	file_hash := u64(uintptr(raw_data(loc.file_path)) - uintptr(&id_base))
	lc := (u64(loc.line) << 20) | u64(loc.column)
	return mix(file_hash, lc)
}

current_scope :: #force_inline proc(ui: ^UI) -> Id {
	if len(ui.scopes) == 0 do return 0

	return ui.scopes[len(ui.scopes) - 1]
}

make_id :: #force_inline proc(ui: ^UI, loc: runtime.Source_Code_Location, key: u64 = 0) -> Id #no_bounds_check {
	scope := u64(ui.scopes[len(ui.scopes) - 1]) if len(ui.scopes) > 0 else 0
	file_hash := u64(uintptr(raw_data(loc.file_path)) - uintptr(&id_base))
	lc := (u64(loc.line) << 20) | u64(loc.column)
	hash := mix(
		scope ~ (file_hash * 0x9e3779b97f4a7c15),
		(lc ~ 0x517cc1b727220a95) + key * 0x94d049bb133111eb,
	)

	seen_count := seen_bump(ui, Id(hash))
	if seen_count > 0 {
		// Salted, or the third repeat would take the first one's sub_id(id, 2), its label's.
		hash = mix(hash ~ 0x5ee4_7e9e_a7ed_1d5a, u64(seen_count))
	}

	if hash == 0 do hash = 1

	return Id(hash)
}

Seen_Slot :: struct {
	id:    Id,
	frame: u32,
	count: u32,
}

Seen_Mark :: struct {
	id:    Id,
	count: u32,
}

// How many times id was made before in this build, to tell repeats apart. While the ids come in
// the order they did last build, the count is last build's at the same place, as everything
// before it was the same too; only after that is the table asked.
@(private)
seen_bump :: #force_inline proc(ui: ^UI, id: Id) -> (before: u32) #no_bounds_check {
	at := len(ui.seen_order)
	if ui.seen_follows && at < len(ui.seen_last) && ui.seen_last[at].id == id {
		before = ui.seen_last[at].count
		when DUI_ASSERTS {
			invariant(seen_table_bump(ui, id) == before, "dui: an id's count differs from its count last build")
		}
	} else {
		before = seen_bump_slow(ui, id)
	}
	array_push(&ui.seen_order, Seen_Mark{id, before})
	return before
}

@(private)
seen_bump_slow :: #force_no_inline proc(ui: ^UI, id: Id) -> u32 {
	if ui.seen_follows {
		ui.seen_follows = false
		// With asserts on, the table has had every id.
		when !DUI_ASSERTS {
			for mark in ui.seen_order {
				_ = seen_table_bump(ui, mark.id)
			}
		}
	}
	return seen_table_bump(ui, id)
}

// The ids made this build: open addressing on the id itself, which is a hash already. Slots of
// other builds count as empty, so a new build clears nothing.
@(private)
seen_table_bump :: #force_inline proc(ui: ^UI, id: Id) -> (before: u32) #no_bounds_check {
	if (ui.seen_used + 1) * 10 > len(ui.seen) * 7 do seen_grow(ui)
	invariant(len(ui.seen) > 0 && len(ui.seen) & (len(ui.seen) - 1) == 0, "dui: seen table length is not a power of two")
	invariant(ui.seen_used < len(ui.seen), "dui: seen table is full")

	mask := len(ui.seen) - 1
	at := int(u64(id)) & mask
	for {
		slot := &ui.seen[at]
		if slot.frame != ui.seen_frame {
			slot^ = {id, ui.seen_frame, 1}
			ui.seen_used += 1
			return 0
		}
		if slot.id == id {
			before = slot.count
			slot.count += 1
			return before
		}
		at = (at + 1) & mask
	}
}

@(private)
seen_grow :: proc(ui: ^UI) {
	old := ui.seen
	ui.seen = make([]Seen_Slot, max(1024, 2 * len(old)), ui.allocator)
	ui.seen_used = 0
	mask := len(ui.seen) - 1
	for slot in old {
		if slot.frame != ui.seen_frame do continue

		at := int(u64(slot.id)) & mask
		for ui.seen[at].frame == ui.seen_frame {
			at = (at + 1) & mask
		}
		ui.seen[at] = slot
		ui.seen_used += 1
	}
	delete(old, ui.allocator)
}

@(private)
seen_reset :: proc(ui: ^UI) {
	ui.seen_frame += 1
	ui.seen_used = 0
	ui.seen_order, ui.seen_last = ui.seen_last, ui.seen_order
	clear(&ui.seen_order)
	ui.seen_follows = true
	if cap(ui.seen_order) > 4096 && cap(ui.seen_order) > 4 * max(len(ui.seen_last), 1024) {
		shrunk := make([dynamic]Seen_Mark, 0, max(len(ui.seen_last), 1024), ui.allocator)
		delete(ui.seen_order)
		ui.seen_order = shrunk
	}
	if ui.seen_frame == 0 {
		for &slot in ui.seen do slot = {}
		ui.seen_frame = 1
	}
}

sub_id :: #force_inline proc(id: Id, tag: u64) -> Id {
	return Id(mix(u64(id), tag))
}

id :: proc(ui: ^UI, name: string) -> Id {
	parent_scope := current_scope(ui)
	name_hash := hash_string(name)
	return Id(mix(u64(parent_scope), name_hash))
}

@(private)
scope_push :: proc(ui: ^UI, key: u64) {
	new_scope_id := Id(mix(u64(current_scope(ui)), key))
	array_push(&ui.scopes, new_scope_id)
}

@(private)
scope_end_int :: proc(ui: ^UI, key: int) {
	pop(&ui.scopes)
}

@(private)
scope_end_string :: proc(ui: ^UI, key: string) {
	pop(&ui.scopes)
}

@(private)
scope_end_id :: proc(ui: ^UI, key: Id) {
	pop(&ui.scopes)
}

@(deferred_in = scope_end_int)
scope_int :: proc(ui: ^UI, key: int) {
	scope_push(ui, u64(key) + 0x51)
}

@(deferred_in = scope_end_string)
scope_string :: proc(ui: ^UI, key: string) {
	scope_push(ui, hash_string(key))
}

@(deferred_in = scope_end_id)
scope_id :: proc(ui: ^UI, key: Id) {
	scope_push(ui, u64(key))
}

scope :: proc {
	scope_int,
	scope_string,
	scope_id,
}

push_scope :: proc(ui: ^UI, key: u64) {
	scope_push(ui, key)
}

pop_scope :: proc(ui: ^UI) {
	pop(&ui.scopes)
}

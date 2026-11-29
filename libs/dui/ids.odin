package dui

import "base:runtime"

mix :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	x := a ~ (b + 0x9e3779b97f4a7c15 + (a << 6) + (a >> 2))
	x ~= x >> 33
	x *= 0xff51afd7ed558ccd
	x ~= x >> 33
	x *= 0xc4ceb9fe1a85ec53
	x ~= x >> 33
	return x
}

hash_string :: proc "contextless" (text: string) -> u64 {
	hash: u64 = 0xcbf29ce484222325
	for i in 0 ..< len(text) {
		hash ~= u64(text[i])
		hash *= 0x100000001b3
	}
	return hash
}

// Address space layout randomisation moves the whole binary, so file paths taken relative to a
// global of its own give ids that stay the same across launches, for restoring saved state.
@(private)
id_base: u8

loc_hash :: #force_inline proc "contextless" (loc: runtime.Source_Code_Location) -> u64 {
	file_addr := uintptr(raw_data(loc.file_path))
	file_hash := u64(file_addr - uintptr(&id_base))
	line_hash := mix(file_hash, u64(loc.line))
	return mix(line_hash, u64(loc.column))
}

current_scope :: proc(ui: ^Context) -> Id {
	if len(ui.scopes) == 0 do return 0

	return ui.scopes[len(ui.scopes) - 1]
}

make_id :: proc(ui: ^Context, loc: runtime.Source_Code_Location, key: u64 = 0) -> Id {
	scope_hash := mix(u64(current_scope(ui)), loc_hash(loc))
	hash := mix(scope_hash, key)

	seen_count := ui.seen[Id(hash)]
	ui.seen[Id(hash)] = seen_count + 1
	if seen_count > 0 {
		hash = mix(hash, u64(seen_count))
	}

	if hash == 0 do hash = 1

	return Id(hash)
}

sub_id :: proc(id: Id, tag: u64) -> Id {
	return Id(mix(u64(id), tag))
}

id :: proc(ui: ^Context, name: string) -> Id {
	parent_scope := current_scope(ui)
	name_hash := hash_string(name)
	return Id(mix(u64(parent_scope), name_hash))
}

@(private)
scope_push :: proc(ui: ^Context, key: u64) {
	new_scope_id := Id(mix(u64(current_scope(ui)), key))
	append(&ui.scopes, new_scope_id)
}

@(private)
scope_end_int :: proc(ui: ^Context, key: int) {
	pop(&ui.scopes)
}

@(private)
scope_end_string :: proc(ui: ^Context, key: string) {
	pop(&ui.scopes)
}

@(private)
scope_end_id :: proc(ui: ^Context, key: Id) {
	pop(&ui.scopes)
}

@(deferred_in = scope_end_int)
scope_int :: proc(ui: ^Context, key: int) {
	scope_push(ui, u64(key) + 0x51)
}

@(deferred_in = scope_end_string)
scope_string :: proc(ui: ^Context, key: string) {
	scope_push(ui, hash_string(key))
}

@(deferred_in = scope_end_id)
scope_id :: proc(ui: ^Context, key: Id) {
	scope_push(ui, u64(key))
}

scope :: proc {
	scope_int,
	scope_string,
	scope_id,
}

push_scope :: proc(ui: ^Context, key: u64) {
	scope_push(ui, key)
}

pop_scope :: proc(ui: ^Context) {
	pop(&ui.scopes)
}

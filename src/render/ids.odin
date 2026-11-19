package renderer

import "base:runtime"
import "core:hash"

ID_SHARDS :: 64

Id_Index :: struct {
	shards: [ID_SHARDS]map[string]Node_Ref,
}

ids_make :: proc(allocator: runtime.Allocator) -> (ix: Id_Index) {
	for &m in ix.shards do m = make(map[string]Node_Ref, 16, allocator)
	return
}

@(private = "file")
ids_shard :: #force_inline proc(ix: ^Id_Index, id: string) -> ^map[string]Node_Ref {
	return &ix.shards[hash.fnv32a(transmute([]u8)id) & (ID_SHARDS - 1)]
}

node_ref :: proc(id: string) -> (Node_Ref, bool) {
	return ids_shard(&st.node_ids, id)^[id]
}

node_ref_ptr :: proc(id: string) -> (^Node_Ref, bool) {
	return &ids_shard(&st.node_ids, id)^[id]
}

ids_len :: proc(ix: ^Id_Index) -> (n: int) {
	for m in ix.shards do n += len(m)
	return
}

ids_cap :: proc(ix: ^Id_Index) -> (n: int) {
	for m in ix.shards do n += cap(m)
	return
}

ids_entry :: proc(ix: ^Id_Index, id: string) -> (key: ^string, ref: ^Node_Ref, inserted: bool) {
	m := ids_shard(ix, id)
	if len(m) + 1 > cap(m) do reserve(m, max(16, 2 * cap(m)))
	key, ref, inserted, _ = map_entry(m, id)
	return
}

ids_delete :: proc(ix: ^Id_Index, id: string) -> string {
	k, _ := delete_key(ids_shard(ix, id), id)
	return k
}

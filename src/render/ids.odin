package renderer

import "base:runtime"
import "core:hash"

ID_SHARDS :: 64

Id_Index :: struct {
	shards: [ID_SHARDS]map[string]Node_Ref,
}

ids_make :: proc(allocator: runtime.Allocator) -> Id_Index {
	index: Id_Index
	for &shard in index.shards {
		shard = make(map[string]Node_Ref, 16, allocator)
	}

	return index
}

@(private = "file")
ids_shard :: #force_inline proc(index: ^Id_Index, id: string) -> ^map[string]Node_Ref {
	id_hash := hash.fnv32a(transmute([]u8)id)
	shard_idx := id_hash & (ID_SHARDS - 1)
	return &index.shards[shard_idx]
}

node_ref :: proc(id: string) -> (Node_Ref, bool) {
	main_only()

	shard := ids_shard(&state.node_ids, id)
	return shard^[id]
}

node_ref_ptr :: proc(id: string) -> (^Node_Ref, bool) {
	main_only()

	shard := ids_shard(&state.node_ids, id)
	return &shard^[id]
}

ids_len :: proc(index: ^Id_Index) -> int {
	count := 0
	for shard in index.shards {
		count += len(shard)
	}

	return count
}

ids_cap :: proc(index: ^Id_Index) -> int {
	capacity := 0
	for shard in index.shards {
		capacity += cap(shard)
	}

	return capacity
}

ids_entry :: proc(index: ^Id_Index, id: string) -> (key: ^string, ref: ^Node_Ref, inserted: bool) {
	shard := ids_shard(index, id)
	if len(shard) + 1 > cap(shard) {
		reserve(shard, max(16, 2 * cap(shard)))
	}

	key, ref, inserted, _ = map_entry(shard, id)
	return key, ref, inserted
}

ids_delete :: proc(index: ^Id_Index, id: string) -> string {
	shard := ids_shard(index, id)
	deleted_key, _ := delete_key(shard, id)
	return deleted_key
}

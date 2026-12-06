package db

import "libs:dsql"

// An arrow is its whole row.
Arrow :: Arrow_Row

arrow_list :: proc(page: i64, allocator := context.allocator) -> ([dynamic]Arrow, Error) {
	query :: `
		SELECT id, page, from_frame, from_side, to_frame, to_node, to_side, label, color, dashed, heads
		FROM arrows
		WHERE page = ?
		ORDER BY id`

	arrows := make([dynamic]Arrow, allocator)
	err := dsql.select(conn, &arrows, query, page)
	return arrows, err
}

arrow_get :: proc(id: i64, allocator := context.allocator) -> (Arrow, Error) {
	query :: `
		SELECT id, page, from_frame, from_side, to_frame, to_node, to_side, label, color, dashed, heads
		FROM arrows
		WHERE id = ?`

	arrow: Arrow
	err := dsql.get(conn, &arrow, query, id, allocator = allocator)
	return arrow, err
}

arrow_insert :: proc(arrow: Arrow) -> (i64, Error) {
	query :: `
		INSERT INTO arrows (page, from_frame, from_side, to_frame, to_node, to_side, label, color, dashed, heads)
		VALUES (:page, :from_frame, :from_side, :to_frame, :to_node, :to_side, :label, :color, :dashed, :heads)
		RETURNING id`

	id: i64
	err := dsql.named_get(conn, &id, query, arrow)
	return id, err
}

// arrow_put writes arrow with its id, as it was before a change undone.
arrow_put :: proc(arrow: Arrow) -> Error {
	query :: `
		INSERT OR REPLACE INTO arrows (id, page, from_frame, from_side, to_frame, to_node, to_side, label, color, dashed, heads)
		VALUES (:id, :page, :from_frame, :from_side, :to_frame, :to_node, :to_side, :label, :color, :dashed, :heads)`

	return dsql.named_exec(conn, query, arrow)
}

arrow_update :: proc(arrow: Arrow) -> Error {
	query :: `
		UPDATE arrows
		SET from_frame = :from_frame, from_side = :from_side, to_frame = :to_frame,
			to_node = :to_node, to_side = :to_side, label = :label, color = :color,
			dashed = :dashed, heads = :heads
		WHERE id = :id`

	return dsql.named_exec(conn, query, arrow)
}

// arrow_delete deletes arrow id: No_Rows when there's none.
arrow_delete :: proc(id: i64) -> Error {
	query :: `
		DELETE FROM arrows
		WHERE id = ?
		RETURNING id`

	deleted_id: i64
	return dsql.get(conn, &deleted_id, query, id)
}

arrow_delete_by_frame :: proc(frame: i64) -> Error {
	query :: `
		DELETE FROM arrows
		WHERE from_frame = ? OR to_frame = ?`

	return dsql.exec(conn, query, frame, frame)
}

arrow_move_by_frame :: proc(frame, page: i64) -> Error {
	query :: `
		UPDATE arrows
		SET page = ?
		WHERE from_frame = ? OR to_frame = ?`

	return dsql.exec(conn, query, page, frame, frame)
}

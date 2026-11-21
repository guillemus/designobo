package db

Arrow :: struct {
	id, page:             i64,
	from_frame, to_frame: i64,
	from_node, to_node:   string,
	from_side, to_side:   string,
	label, color, heads:  string,
	dashed:               bool,
}

list_arrows :: proc(page: i64, allocator := context.allocator) -> [dynamic]Arrow {
	query :: `
		SELECT id, page, from_frame, from_node, from_side, to_frame, to_node, to_side, label, color, dashed, heads
		FROM arrows
		WHERE page = ?
		ORDER BY id`

	arrows := make([dynamic]Arrow, allocator)
	stmt := prepare(query, page)
	defer sqlite3_finalize(stmt)

	for sqlite3_step(stmt) == SQLITE_ROW {
		arrow := Arrow {
			id         = col_int(stmt, 0),
			page       = col_int(stmt, 1),
			from_frame = col_int(stmt, 2),
			from_node  = col_text(stmt, 3, allocator),
			from_side  = col_text(stmt, 4, allocator),
			to_frame   = col_int(stmt, 5),
			to_node    = col_text(stmt, 6, allocator),
			to_side    = col_text(stmt, 7, allocator),
			label      = col_text(stmt, 8, allocator),
			color      = col_text(stmt, 9, allocator),
			dashed     = col_int(stmt, 10) != 0,
			heads      = col_text(stmt, 11, allocator),
		}
		append(&arrows, arrow)
	}

	return arrows
}

get_arrow :: proc(id: i64, allocator := context.allocator) -> (Arrow, bool) {
	query :: `
		SELECT page
		FROM arrows
		WHERE id = ?`

	page, ok := one_int(query, id)
	if !ok {
		return {}, false
	}

	for arrow in list_arrows(page, allocator) {
		if arrow.id == id {
			return arrow, true
		}
	}

	return {}, false
}

insert_arrow :: proc(arrow: Arrow) -> i64 {
	query :: `
		INSERT INTO arrows (page, from_frame, from_node, from_side, to_frame, to_node, to_side, label, color, dashed, heads)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`

	return insert(
		query,
		arrow.page,
		arrow.from_frame,
		arrow.from_node,
		arrow.from_side,
		arrow.to_frame,
		arrow.to_node,
		arrow.to_side,
		arrow.label,
		arrow.color,
		arrow.dashed,
		arrow.heads,
	)
}

update_arrow :: proc(arrow: Arrow) {
	query :: `
		UPDATE arrows
		SET from_frame = ?, from_node = ?, from_side = ?, to_frame = ?, to_node = ?, to_side = ?,
			label = ?, color = ?, dashed = ?, heads = ?
		WHERE id = ?`

	exec(
		query,
		arrow.from_frame,
		arrow.from_node,
		arrow.from_side,
		arrow.to_frame,
		arrow.to_node,
		arrow.to_side,
		arrow.label,
		arrow.color,
		arrow.dashed,
		arrow.heads,
		arrow.id,
	)
}

delete_arrow :: proc(id: i64) -> bool {
	query :: `
		DELETE FROM arrows
		WHERE id = ?`

	exec(query, id)
	return changes() > 0
}

delete_frame_arrows :: proc(frame: i64) {
	query :: `
		DELETE FROM arrows
		WHERE from_frame = ? OR to_frame = ?`

	exec(query, frame, frame)
}

move_frame_arrows :: proc(frame, page: i64) {
	query :: `
		UPDATE arrows
		SET page = ?
		WHERE from_frame = ? OR to_frame = ?`

	exec(query, page, frame, frame)
}

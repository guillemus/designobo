package db

Arrow :: struct {
	id, page:             i64,
	from_frame, to_frame: i64,
	to_node:              string,
	from_side, to_side:   string,
	label, color, heads:  string,
	dashed:               bool,
}

arrow_list :: proc(
	page: i64,
	allocator := context.allocator,
) -> (
	arrows: [dynamic]Arrow,
	err: Error,
) {
	query :: `
		SELECT id, page, from_frame, from_side, to_frame, to_node, to_side, label, color, dashed, heads
		FROM arrows
		WHERE page = ?
		ORDER BY id`

	arrows = make([dynamic]Arrow, allocator)
	stmt := prepare(query, page) or_return
	defer sqlite3_finalize(stmt)

	for row(stmt, &err) {
		arrow := Arrow {
			id         = col_int(stmt, 0),
			page       = col_int(stmt, 1),
			from_frame = col_int(stmt, 2),
			from_side  = col_text(stmt, 3, allocator),
			to_frame   = col_int(stmt, 4),
			to_node    = col_text(stmt, 5, allocator),
			to_side    = col_text(stmt, 6, allocator),
			label      = col_text(stmt, 7, allocator),
			color      = col_text(stmt, 8, allocator),
			dashed     = col_int(stmt, 9) != 0,
			heads      = col_text(stmt, 10, allocator),
		}
		append(&arrows, arrow)
	}

	return
}

arrow_get :: proc(id: i64, allocator := context.allocator) -> (arrow: Arrow, err: Error) {
	query :: `
		SELECT page
		FROM arrows
		WHERE id = ?`

	page := one_int(query, id) or_return
	arrows := arrow_list(page, allocator) or_return
	for listed in arrows {
		if listed.id == id do return listed, nil
	}

	return {}, fail(.No_Rows, "no row", query, #location())
}

arrow_insert :: proc(arrow: Arrow) -> (id: i64, err: Error) {
	query :: `
		INSERT INTO arrows (page, from_frame, from_side, to_frame, to_node, to_side, label, color, dashed, heads)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`

	return insert(
		query,
		arrow.page,
		arrow.from_frame,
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

// arrow_put writes arrow with its id, as it was before a change undone.
arrow_put :: proc(arrow: Arrow) -> Error {
	query :: `
		INSERT OR REPLACE INTO arrows (id, page, from_frame, from_side, to_frame, to_node, to_side, label, color, dashed, heads)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`

	return exec(
		query,
		arrow.id,
		arrow.page,
		arrow.from_frame,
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

arrow_update :: proc(arrow: Arrow) -> Error {
	query :: `
		UPDATE arrows
		SET from_frame = ?, from_side = ?, to_frame = ?, to_node = ?, to_side = ?,
			label = ?, color = ?, dashed = ?, heads = ?
		WHERE id = ?`

	return exec(
		query,
		arrow.from_frame,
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

// arrow_delete deletes arrow id: No_Rows when there's none.
arrow_delete :: proc(id: i64) -> Error {
	query :: `
		DELETE FROM arrows
		WHERE id = ?
		RETURNING id`

	stmt := prepare(query, id) or_return
	defer sqlite3_finalize(stmt)

	return first_row(stmt)
}

arrow_delete_by_frame :: proc(frame: i64) -> Error {
	query :: `
		DELETE FROM arrows
		WHERE from_frame = ? OR to_frame = ?`

	return exec(query, frame, frame)
}

arrow_move_by_frame :: proc(frame, page: i64) -> Error {
	query :: `
		UPDATE arrows
		SET page = ?
		WHERE from_frame = ? OR to_frame = ?`

	return exec(query, page, frame, frame)
}

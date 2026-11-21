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

	out := make([dynamic]Arrow, allocator)
	s := prepare(query, page)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW {
		append(
			&out,
			Arrow {
				id = col_int(s, 0),
				page = col_int(s, 1),
				from_frame = col_int(s, 2),
				from_node = col_text(s, 3, allocator),
				from_side = col_text(s, 4, allocator),
				to_frame = col_int(s, 5),
				to_node = col_text(s, 6, allocator),
				to_side = col_text(s, 7, allocator),
				label = col_text(s, 8, allocator),
				color = col_text(s, 9, allocator),
				dashed = col_int(s, 10) != 0,
				heads = col_text(s, 11, allocator),
			},
		)
	}

	return out
}

get_arrow :: proc(id: i64, allocator := context.allocator) -> (Arrow, bool) {
	query :: `
		SELECT page
		FROM arrows
		WHERE id = ?`

	page, ok := one_int(query, id)
	if !ok do return {}, false
	for a in list_arrows(page, allocator) do if a.id == id do return a, true
	return {}, false
}

insert_arrow :: proc(a: Arrow) -> i64 {
	query :: `
		INSERT INTO arrows (page, from_frame, from_node, from_side, to_frame, to_node, to_side, label, color, dashed, heads)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`

	return insert(
		query,
		a.page,
		a.from_frame,
		a.from_node,
		a.from_side,
		a.to_frame,
		a.to_node,
		a.to_side,
		a.label,
		a.color,
		a.dashed,
		a.heads,
	)
}

update_arrow :: proc(a: Arrow) {
	query :: `
		UPDATE arrows
		SET from_frame = ?, from_node = ?, from_side = ?, to_frame = ?, to_node = ?, to_side = ?,
			label = ?, color = ?, dashed = ?, heads = ?
		WHERE id = ?`

	exec(
		query,
		a.from_frame,
		a.from_node,
		a.from_side,
		a.to_frame,
		a.to_node,
		a.to_side,
		a.label,
		a.color,
		a.dashed,
		a.heads,
		a.id,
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

package designobo

import "core:mem/virtual"
import "core:strings"
import r "render"

// Comments are how you talk to the agent about a design: the comment tool pins one to a point of
// a frame, the panel lists them, and an agent reads and resolves them from the same library.

Draft :: struct {
	active: bool,
	frame:  i64,
	node:   string, // owned
	x, y:   f64, // from the frame's top left
}

COMPOSER_ID :: "comment-composer"

comments_reload :: proc() {
	virtual.arena_destroy(&app.comments_arena)
	_ = virtual.arena_init_growing(&app.comments_arena)
	app.comments = list_comments(app.project.id, virtual.arena_allocator(&app.comments_arena))
}

comment_cancel :: proc() {
	if !app.draft.active do return
	delete(app.draft.node)
	app.draft = {}
	if ui.focus == id_of(COMPOSER_ID) do ui.focus = 0
}

// A click with the comment tool: starts a comment on the frame under the pointer.
comment_press :: proc(m: [2]f32) {
	comment_cancel()
	_, _, id := r.pick(f64(m.x), f64(m.y), "", {.Deep})
	fid := frame_of_node(id)
	i := frame_index(fid)
	if i < 0 {
		toast("Click a frame to comment on it")
		return
	}
	w := world_at(m)
	f := app.frames[i]
	node := strings.index_byte(id, '@') >= 0 || is_root(id) ? "" : id
	app.draft = Draft{true, fid, strings.clone(node), w.x - f.x, w.y - f.y}
	field_focus(id_of(COMPOSER_ID), "")
}

screen_of :: proc(wx, wy: f64) -> [2]f32 {
	z := r.st.cam.zoom
	return {f32((wx - r.st.cam.x) * z), f32((wy - r.st.cam.y) * z)}
}

// Open comments' pins on this page's frames, and the composer of a new one.
comment_pins :: proc() {
	open := 0
	for cm in app.comments do if cm.resolved_at == 0 do open += 1
	n := open
	for cm in app.comments {
		if cm.resolved_at != 0 do continue
		defer n -= 1
		i := frame_index(cm.frame)
		if cm.page != app.page || i < 0 do continue
		f := app.frames[i]
		p := screen_of(f.x + cm.x, f.y + cm.y)
		pin := Rect{p.x, p.y - 26, 26, 26}
		pid := id_of("pin", int(cm.id))
		if clicked(pid, pin, "pin", tprintf("comment %d", cm.id)) {
			app.comments_open = true
			app.comments_tab = 0
			app.comment_sel = cm.id
		}
		draw_pin(pin, cm.author == "you" ? ACCENT : AGENT, tprintf("%d", n), is_hot(pid) || app.comment_sel == cm.id)
		if is_hot(pid) do set_cursor(.Pointer)
		tooltip(pid, pin, fit(cm.body, SMALL, 360))
		block(pin)
	}
	if app.draft.active do composer()
}

// A speech-bubble pin whose bottom-left corner touches the point.
draw_pin :: proc(a: Rect, c: Color, label: string, hot: bool) {
	shadow(a, BODY, {0, 3}, 8, rgb(0x000000, 90))
	rrect(inset(a, -2), BODY, WHITE)
	rect({a.x - 2, a.y + a.h / 2, a.w / 2, a.h / 2 + 2}, WHITE)
	rrect(a, BODY, c)
	rect({a.x, a.y + a.h / 2, a.w / 2, a.h / 2}, c)
	if hot do stroke(inset(a, -2), BODY, 1, WHITE)
	mid_text(a.x + (a.w - measure(label, SMALL, .Semibold)) / 2, a.y + a.h / 2, label, SMALL, WHITE, .Semibold)
}

composer :: proc() {
	i := frame_index(app.draft.frame)
	if i < 0 {
		comment_cancel()
		return
	}
	f := app.frames[i]
	p := screen_of(f.x + app.draft.x, f.y + app.draft.y)
	draw_pin({p.x, p.y - 26, 26, 26}, ACCENT, "+", true)
	box := Rect{p.x + 34, p.y - 44, 320, 46}
	box.x = min(box.x, plat.w - right_w() - box.w - 12)
	box.y = clamp(box.y, 8, plat.h - 120)
	shadow(box, SMALL, {0, 12}, 32, rgb(0x000000, 77))
	rrect(box, SMALL, RAISED)
	stroke(box, SMALL, 1, LINE)
	block(box)
	fid := id_of(COMPOSER_ID)
	body, done := field(
		fid,
		{box.x + 8, box.y + 8, box.w - 56, 30},
		"",
		BODY,
		placeholder = "Comment for the agent…",
		blur_commits = false,
	)
	text := done ? body : string(ui.field[:])
	ready := strings.trim_space(text) != ""
	send := Rect{box.x + box.w - 42, box.y + 7, 32, 32}
	sid := id_of("comment-send")
	sent := clicked(sid, send, "button", "Send") && ready
	rrect(send, 16, ready ? ACCENT : FILL_STRONG)
	icon_in(.Arrow_Up, send, ready ? WHITE : MUTED)
	if ready && is_hot(sid) do set_cursor(.Pointer)
	if (done || sent) && ready {
		add_comment(
			app.project.id,
			app.draft.frame,
			app.draft.node,
			app.draft.x,
			app.draft.y,
			strings.trim_space(text),
		)
		project_touch(app.project.id)
		comment_cancel()
		comments_reload()
		return
	}
	if ui.focus != fid && !is_hot(sid) do comment_cancel()
}

comments_panel :: proc() {
	p := Rect{plat.w - COMMENTS_W, 0, COMMENTS_W, plat.h}
	rect(p, PANEL)
	vline(p.x, 0, plat.h, LINE)
	block(p)
	x := p.x + 12
	mid_text(x, HEADER_H / 2, "Comments", BODY, TEXT, .Semibold)
	if icon_button(id_of("comments-close"), {p.x + p.w - 44, SMALL, 32, 32}, .Close, "Close") do app.comments_open = false
	hline(p.x, p.x + p.w, HEADER_H, LINE)

	open, resolved := 0, 0
	for cm in app.comments {
		if cm.resolved_at == 0 do open += 1
		else do resolved += 1
	}
	seg := Rect{x, HEADER_H + 12, p.w - 24, 32}
	rrect(seg, 7, BG)
	stroke(seg, 7, 1, LINE)
	for label, i in ([2]string{tprintf("Open  %d", open), tprintf("Resolved  %d", resolved)}) {
		half := (seg.w - 6) / 2
		b := Rect{seg.x + 3 + f32(i) * half, seg.y + 3, half, 26}
		bid := id_of("comments-tab", i)
		if clicked(bid, b, "tab", i == 0 ? "Open" : "Resolved") do app.comments_tab = i
		on := app.comments_tab == i
		if on do rrect(b, 5, RAISED)
		if is_hot(bid) do set_cursor(.Pointer)
		mid_text(b.x + (b.w - measure(label, SMALL)) / 2, b.y + 13, label, SMALL, on ? TEXT : TEXT2)
	}

	list := Rect{p.x, HEADER_H + 56, p.w, plat.h - HEADER_H - 56}
	want_resolved := app.comments_tab == 1
	if (want_resolved ? resolved : open) == 0 {
		msg :=
			want_resolved ? "No resolved comments yet." : "No open comments. Press the comment button and click a frame to leave one for the agent."
		y := list.y + 16
		for line in strings.split_lines(fit_lines(msg, BODY, p.w - 32, 4), frame_alloc()) {
			mid_text(x, y + 10, line, BODY, MUTED)
			y += 21
		}
		return
	}
	top := scroll_begin(&app.comments_scroll, list)
	y := top + 4
	n := open
	for cm in app.comments {
		is_open := cm.resolved_at == 0
		num := n
		if is_open do n -= 1
		if is_open == want_resolved do continue
		body := fit_lines(cm.body, BODY, p.w - 48, 12)
		lines := strings.count(body, "\n") + 1
		h := f32(64 + lines * 21) + (cm.resolution != "" ? 22 : 0)
		card := Rect{p.x + 8, y, p.w - 16, h}
		cid := id_of("comment", int(cm.id))
		hot := over(card)
		if clicked(cid, card, "comment", cm.body) do go_to_comment(cm)
		if app.comment_sel == cm.id do rrect(card, 8, ACCENT_SOFT)
		else if hot do rrect(card, 8, HOVER)

		who := cm.author == "you" ? "You" : cm.author
		dot := Rect{card.x + 10, card.y + 12, 20, 20}
		rrect(dot, SMALL, cm.author == "you" ? ACCENT : AGENT)
		initial := is_open ? tprintf("%d", num) : strings.to_upper(who[:1], frame_alloc())
		mid_text(
			dot.x + (dot.w - measure(initial, SMALL, .Semibold)) / 2,
			dot.y + 10,
			initial,
			SMALL,
			WHITE,
			.Semibold,
		)
		wx := mid_text(card.x + 38, card.y + 22, who, BODY, TEXT, .Semibold)
		mid_text(card.x + 38 + wx + 8, card.y + 22, ago(cm.created_at), SMALL, MUTED, .Regular)
		on_frame := cm.page == 0 ? "on a deleted frame" : tprintf("on %s", cm.frame_name)
		mid_text(card.x + 38, card.y + 42, fit(on_frame, SMALL, card.w - 50, .Regular), SMALL, MUTED, .Regular)
		ty := card.y + 64
		for line in strings.split_lines(body, frame_alloc()) {
			mid_text(card.x + 38, ty, line, BODY, TEXT2, .Regular)
			ty += 21
		}
		if cm.resolution != "" {
			mid_text(
				card.x + 38,
				ty + 2,
				fit(tprintf("Resolved: %s", cm.resolution), SMALL, card.w - 50, .Regular),
				SMALL,
				MUTED,
				.Regular,
			)
		}

		if hot {
			bx := card.x + card.w - 34
			if icon_button(id_of("comment-delete", int(cm.id)), {bx, card.y + 7, 28, 28}, .Trash, "Delete") {
				db_exec(`DELETE FROM comments WHERE id = ?`, cm.id)
				comments_reload()
				break
			}
			bx -= 30
			if is_open {
				if icon_button(id_of("comment-resolve", int(cm.id)), {bx, card.y + 7, 28, 28}, .Check, "Resolve") {
					db_exec(`UPDATE comments SET resolved_at = ? WHERE id = ?`, now_unix(), cm.id)
					comments_reload()
					break
				}
			} else if icon_button(id_of("comment-reopen", int(cm.id)), {bx, card.y + 7, 28, 28}, .Rotate, "Reopen") {
				db_exec(`UPDATE comments SET resolved_at = NULL, resolution = '' WHERE id = ?`, cm.id)
				comments_reload()
				break
			}
		}
		y += h + 6
	}
	scroll_end(&app.comments_scroll, list, y - top + 8)
}

// Shows a comment's frame: its page, the frame selected and in view.
go_to_comment :: proc(cm: Comment) {
	app.comment_sel = cm.id
	if cm.page == 0 {
		toast("Its frame was deleted")
		return
	}
	if cm.page != app.page do open_page(cm.page)
	select_only(frame_key(cm.frame))
	zoom_to_selection()
}

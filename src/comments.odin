package designobo

import ar "arena"
import "core:strings"
import "db"
import r "render"
import "theme"
import "ui"

// Comments are how you talk to the agent about a design: the comment tool pins one to a point of
// a frame, the panel lists them, and an agent reads and resolves them from the same database.

Draft :: struct {
	active: bool,
	frame:  i64,
	node:   string,
	x, y:   f64, // from the frame's top left
}

draft_mem: Swap

COMPOSER_ID :: "comment-composer"

comments_reload :: proc() {
	app.comments = db.list_comments(app.project.id, ar.reset(&app.comments_arena))
}

comment_cancel :: proc() {
	if !app.draft.active do return
	app.draft = {}
	if ui.focused(COMPOSER_ID) do ui.blur()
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
	app.draft = Draft{true, fid, swap_clone(&draft_mem, node), w.x - f.x, w.y - f.y}

	ui.focus_field(COMPOSER_ID, "")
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
		if ui.open(
			{
				float = {to = .Rect, rect = pin},
				width = ui.fixed(26),
				height = ui.fixed(26),
				key = int(cm.id),
				role = "pin",
				label = tprintf("comment %d", cm.id),
				block = true,
			},
		) {
			if ui.pressed() {
				app.comments_open = true
				app.comments_tab = 0
				app.comment_sel = cm.id
			}
			hot := ui.is_hot() || app.comment_sel == cm.id
			ui.bg(Pin{cm.author == "you" ? theme.ACCENT : theme.AGENT_CLAUDE, tprintf("%d", n), hot}, draw_pin)
			ui.tooltip(ui.fit_text(cm.body, 360, {variant = .Label}))
		}
	}

	if app.draft.active do composer()
}

Pin :: struct {
	color: Color,
	label: string,
	hot:   bool,
}

// A speech-bubble pin whose bottom-left corner touches the point.
draw_pin :: proc(a: Rect, p: ^Pin) {
	R :: f32(12)
	ui.paint_shadow(a, {{0, 3}, 8, ui.shade(theme.BLACK, 90)}, R)
	ui.paint_rect(ui.inset(a, -2), theme.WHITE, R + 2)
	ui.paint_rect({a.x - 2, a.y + a.h / 2, a.w / 2, a.h / 2 + 2}, theme.WHITE)
	ui.paint_rect(a, p.color, R)
	ui.paint_rect({a.x, a.y + a.h / 2, a.w / 2, a.h / 2}, p.color)
	if p.hot do ui.paint_stroke(ui.inset(a, -2), theme.WHITE, R + 2)
	t := ui.Text {
		variant = .Label,
		weight  = .Semibold,
		tone    = .On_Accent,
	}
	ui.paint_text(a.x + (a.w - ui.measure(p.label, t)) / 2, a.y + a.h / 2, p.label, t)
}

composer :: proc() {
	i := frame_index(app.draft.frame)
	if i < 0 {
		comment_cancel()
		return
	}

	f := app.frames[i]
	p := screen_of(f.x + app.draft.x, f.y + app.draft.y)
	ui.paint(
		{float = {to = .Rect, rect = {p.x, p.y - 26, 26, 26}}, width = ui.fixed(26), height = ui.fixed(26)},
		Pin{theme.ACCENT, "+", true},
		draw_pin,
	)

	box := Rect{p.x + 34, p.y - 44, 320, 46}
	box.x = min(box.x, plat.w - right_w() - box.w - 12)
	box.y = clamp(box.y, 8, plat.h - 120)

	text := ""
	done, sent, send_hot: bool
	if ui.open(
		{
			dir = .Row,
			float = {to = .Rect, rect = box},
			width = ui.fixed(box.w),
			height = ui.fixed(box.h),
			padding = {left = 8, right = 7},
			gap = 8,
			align = .Center,
			surface = .Popover,
			radius = 12,
		},
	) {
		body: string
		body, done = ui.field(
			"",
			{
				name = COMPOSER_ID,
				style = .Bare,
				placeholder = "Comment for the agent…",
				keep_on_blur = true,
				height = ui.fixed(30),
			},
		)
		text = done ? body : ui.field_text()
		ready := strings.trim_space(text) != ""
		if ui.open(
			{
				width = ui.fixed(32),
				height = ui.fixed(32),
				radius = 16,
				align = .Center,
				justify = .Center,
				role = "button",
				label = "Send",
			},
		) {
			sent = ui.clicked() && ready
			send_hot = ui.is_hot()
			if !ready do ui.set_cursor(.Default)
			ui.fill(ready ? theme.ACCENT : theme.FILL_STRONG)
			ui.icon(.Arrow_Up, ready ? theme.WHITE : theme.MUTED)
		}
	}

	if (done || sent) && strings.trim_space(text) != "" {
		db.add_comment(
			app.project.id,
			app.draft.frame,
			app.draft.node,
			app.draft.x,
			app.draft.y,
			strings.trim_space(text),
		)
		db.project_touch(app.project.id)
		comment_cancel()
		comments_reload()
		return
	}

	if !ui.focused(COMPOSER_ID) && !send_hot do comment_cancel()
}

comments_panel :: proc() {
	open, resolved := 0, 0
	for cm in app.comments {
		if cm.resolved_at == 0 do open += 1
		else do resolved += 1
	}
	want_resolved := app.comments_tab == 1

	if ui.open(
		{width = ui.fixed(COMMENTS_W), height = ui.grow(), fill = theme.CANVAS, line = theme.LINE, edges = {.Left}},
	) {
		if ui.open(
			{
				dir = .Row,
				width = ui.grow(),
				height = ui.fixed(HEADER_H + 1),
				padding = {left = 12, right = 12, bottom = 1},
				align = .Center,
				line = theme.LINE,
				edges = {.Bottom},
			},
		) {
			ui.label("Comments", {weight = .Semibold, width = ui.grow()})
			if ui.icon_button(.Close, "Close", press = true) do app.comments_open = false
		}

		if ui.open({width = ui.grow(), padding = {x = 12, top = 11, bottom = 12}}) {
			labels := [2]string{tprintf("Open  %d", open), tprintf("Resolved  %d", resolved)}
			names := [2]string{"Open", "Resolved"}
			app.comments_tab = ui.segmented(labels[:], app.comments_tab, names = names[:])
		}

		if (want_resolved ? resolved : open) == 0 {
			msg :=
				want_resolved ? "No resolved comments yet." : "No open comments. Press the comment button and click a frame to leave one for the agent."
			if ui.open({width = ui.grow(), padding = {x = 12, top = 4}}) {
				ui.text(msg, {tone = .Muted, lines = 4, width = ui.grow()})
			}
			return
		}

		if ui.open(
			{
				name = "comments",
				width = ui.grow(),
				height = ui.grow(),
				scroll = true,
				padding = {x = 8, top = 4, bottom = 8},
				gap = 6,
			},
		) {
			n := open
			for cm in app.comments {
				is_open := cm.resolved_at == 0
				num := n
				if is_open do n -= 1
				if is_open == want_resolved do continue
				if comment_card(cm, is_open, num) do break
			}
		}
	}
}

@(private = "file")
comment_card :: proc(cm: db.Comment, is_open: bool, num: int) -> (changed: bool) {
	who := cm.author == "you" ? "You" : cm.author
	if ui.open(
		{
			dir = .Row,
			width = ui.grow(),
			padding = {left = 10, right = 12, top = 12, bottom = 12},
			gap = 8,
			radius = 8,
			key = int(cm.id),
			role = "comment",
			label = cm.body,
		},
	) {
		if ui.pressed() do go_to_comment(cm)
		hot := ui.hovered()
		if app.comment_sel == cm.id do ui.fill(theme.ACCENT_SOFT)
		else if hot do ui.fill(theme.SURFACE_RAISED)

		initial := is_open ? tprintf("%d", num) : strings.to_upper(who[:1], frame_alloc())
		ui.avatar(initial, cm.author == "you" ? theme.ACCENT : theme.AGENT_CLAUDE)

		if ui.open({width = ui.grow()}) {
			if ui.open({dir = .Row, height = ui.fixed(20), gap = 8, align = .Center}) {
				ui.label(who, {weight = .Semibold})
				ui.label(ago(cm.created_at), {variant = .Label, tone = .Muted})
			}
			on_frame := cm.page == 0 ? "on a deleted frame" : tprintf("on %s", cm.frame_name)
			ui.label(on_frame, {variant = .Label, tone = .Muted, width = ui.grow()})
			ui.gap(4)
			ui.text(cm.body, {tone = .Secondary, lines = 12, width = ui.grow()})
			if cm.resolution != "" {
				ui.gap(4)
				ui.label(tprintf("Resolved: %s", cm.resolution), {variant = .Label, tone = .Muted, width = ui.grow()})
			}
		}

		if hot {
			if ui.open(
				{
					dir = .Row,
					float = {to = .Parent, on = .Top_Right, self = .Top_Right, offset = {-6, 7}, clip = true},
					gap = 2,
				},
			) {
				if is_open {
					if ui.icon_button(.Check, "Resolve", size = 28) {
						db.resolve_comment(cm.id)
						changed = true
					}
				} else if ui.icon_button(.Rotate, "Reopen", size = 28) {
					db.reopen_comment(cm.id)
					changed = true
				}
				if ui.icon_button(.Trash, "Delete", size = 28) {
					db.delete_comment(cm.id)
					changed = true
				}
			}
		}
	}
	if changed do comments_reload()
	return
}

// Shows a comment's frame: its page, the frame selected and in view.
go_to_comment :: proc(cm: db.Comment) {
	app.comment_sel = cm.id
	if cm.page == 0 {
		toast("Its frame was deleted")
		return
	}

	if cm.page != app.page do open_page(cm.page)
	select_only(frame_key(cm.frame))
	zoom_to_selection()
}

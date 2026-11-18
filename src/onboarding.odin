package designobo

import ar "arena"
import "core:mem/virtual"
import "core:strings"
import "db"
import m "motion"
import sdl "vendor:sdl3"

WELCOME_W :: f32(960)
WELCOME_H :: f32(600)
WELCOME_FADE_S :: f32(0.6)
SETUP_W :: f32(560)
SETUP_ROW_H :: f32(54)
SETUP_AGENT_H :: f32(42)
SETUP_AGENT_ROWS :: (len(SETUP_AGENTS) + 1) / 2
SETUP_SHARED_NAME :: "Agents that read ~/.agents/skills"
SETUP_SHARED_HINT :: "Codex, Cursor, OpenCode, Gemini CLI, GitHub Copilot and more"
EMPTY_W :: f32(460)
EMPTY_COPIED_S :: 1.6

Onboard_Step :: enum u8 {
	Animation,
	Setup,
}

Onboarding :: struct {
	step:     Onboard_Step,
	t:        f32,
	fade:     f32,
	back:     i64,
	report:   Setup_Report,
	picked:   [len(SETUP_AGENTS)]bool,
	arena:    virtual.Arena,
	copied_t: f64,
}

onboard: Onboarding

onboarding_due :: proc() -> bool {
	return !control_wanted() && !script_running() && !onboarding_seen()
}

onboarding_seen :: proc() -> bool {
	return db.pref_get("onboarded", frame_alloc()) != ""
}

open_onboarding :: proc(step := Onboard_Step.Animation) {
	back := app.screen == .Editor ? app.project.id : 0
	open_dashboard()
	onboard.step = step
	onboard.t = 0
	onboard.fade = 0
	onboard.back = back
	context.allocator = ar.reset(&onboard.arena)
	onboard.report = setup_check()
	for state, i in onboard.report.agents do onboard.picked[i] = state.linked
	app.screen = .Welcome
}

onboarding_finish :: proc() {
	pref_set("onboarded", "1")
	back := onboard.back
	open_dashboard()
	if back != 0 {
		open_project(back)
	} else if len(app.projects) == 0 {
		new_project()
	}
}

welcome_screen :: proc() {
	full := Rect{0, 0, plat.w, plat.h}
	scale := min(plat.w / WELCOME_W, plat.h / WELCOME_H)
	ox := (plat.w / scale - WELCOME_W) / 2
	oy := (plat.h / scale - WELCOME_H) / 2

	rect(full, BG)
	drag_area({0, 0, plat.w, 40})
	m.set_view(0, 0, scale, dpr(), plat.w / scale, plat.h / scale)
	m.push_offset(ox, oy)

	switch onboard.step {
	case .Animation:
		welcome_animation(scale, ox, oy)
	case .Setup:
		m.backdrop(WELCOME_W, WELCOME_H, 1.2)
		setup_panel()
	}

	if onboard.fade <= 0 do return
	onboard.fade += f32(ui.dt) / WELCOME_FADE_S
	if onboard.step == .Animation && onboard.fade >= 0.5 do onboard.step = .Setup
	if onboard.fade >= 1 {
		onboard.fade = 0
		return
	}
	cover := 1 - abs(2 * onboard.fade - 1)
	rect(full, shade(BG, u8(cover * 255)))
	ui.busy = true
}

welcome_animation :: proc(scale, ox, oy: f32) {
	t := onboard.t
	end := m.scenes[0].duration
	m.waiting = false
	m.welcome_c(t)
	if m.waiting {
		ui.busy = true
		return
	}
	if onboard.t < end {
		onboard.t = min(onboard.t + f32(ui.dt), end)
		ui.busy = true
	}
	if onboard.fade > 0 do return

	advance := key(sdl.K_RETURN) || key(sdl.K_SPACE) || key(sdl.K_ESCAPE)
	if t < m.button_at + 0.2 {
		if advance || plat.pressed do onboard.t = end
		return
	}

	b := m.button_box
	box := Rect{(b.x + ox) * scale, (b.y + oy) * scale, b.w * scale, b.h * scale}
	id := id_of("welcome-start")
	hit := clicked(id, box, "button", "Get started")
	if is_hot(id) do rrect(box, m.BUTTON_R * scale, shade(BLACK, 24))
	if hit || advance do onboard.fade = 0.001
}

setup_install :: proc() {
	context.allocator = ar.reset(&onboard.arena)
	onboard.report = setup_run(onboard.picked[:], true)
}

setup_changed :: proc() -> bool {
	for state, i in onboard.report.agents {
		if state.linked != onboard.picked[i] do return true
	}
	return false
}

setup_failed :: proc() -> bool {
	rep := &onboard.report
	if rep.link.err != "" || rep.skill.err != "" do return true
	for state in rep.agents {
		if state.err != "" do return true
	}
	return false
}

setup_panel :: proc() {
	rep := &onboard.report
	installed := rep.link.ok && rep.skill.ok
	done := installed && !setup_changed()
	failed := setup_failed()
	w := min(SETUP_W, plat.w - 48)
	x := (plat.w - w) / 2
	note := setup_note(rep^, done)
	lines := wrap_lines(note, SMALL, w)
	card_h := SETUP_ROW_H * 2 + 24 + SETUP_AGENT_H * f32(1 + SETUP_AGENT_ROWS) + 8
	height := 44 + 12 + 34 + 24 + 16 + card_h + 14 + f32(len(lines)) * 18 + 14 + 36
	y := max((plat.h - height) / 2, 16)

	m.set_view(0, 0, 1, dpr(), plat.w, plat.h)
	m.mark(plat.w / 2, y + 22, 44)
	y += 44 + 12

	title := "Set up Designobo"
	text((plat.w - measure(title, TITLE, .Heading)) / 2, y + 26, title, TITLE, TEXT, .Heading)
	y += 34
	sub := "Let your coding agent design here, through the command line."
	mid_text((plat.w - measure(sub, BODY)) / 2, y + 12, sub, BODY, MUTED)
	y += 24 + 16

	card := Rect{x, y, w, card_h}
	rrect(card, 10, PANEL)
	stroke(card, 10, 1, LINE)
	setup_row({x, y, w, SETUP_ROW_H}, "1", "Command line", "Adds designobo to ~/.local/bin", rep.link)
	hline(x + 1, x + w - 1, y + SETUP_ROW_H, LINE)
	y += SETUP_ROW_H
	setup_row({x, y, w, SETUP_ROW_H}, "2", "Agent skill", "Teaches your agent the designobo commands", rep.skill)
	y += SETUP_ROW_H

	mid_text(x + 18, y + 10, "Install for", SMALL, MUTED, .Medium)
	y += 24
	setup_shared({x + 8, y, w - 16, SETUP_AGENT_H})
	y += SETUP_AGENT_H
	cell := (w - 16) / 2
	for _, i in SETUP_AGENTS {
		column, row := f32(i % 2), f32(i / 2)
		setup_agent({x + 8 + column * cell, y + row * SETUP_AGENT_H, cell, SETUP_AGENT_H}, i)
	}
	y += SETUP_AGENT_H * SETUP_AGENT_ROWS + 8 + 14

	for line in lines {
		mid_text(x, y + 8, line, SMALL, TEXT2)
		y += 18
	}
	y += 14

	finish_label := back_to_work() ? "Done" : "Start designing"
	primary := done ? finish_label : failed ? "Try again" : installed ? "Update" : "Install"
	secondary := done ? "" : failed ? "Continue anyway" : "Skip for now"

	pw := measure(primary, BODY, .Semibold) + 36
	pb := Rect{x + w - pw, y, pw, 36}
	go := button(id_of("setup-primary"), pb, primary, .Inverse) || key(sdl.K_RETURN)
	skip := key(sdl.K_ESCAPE)
	if secondary != "" {
		sw := measure(secondary, BODY, .Semibold) + 28
		skip = button(id_of("setup-skip"), {pb.x - sw - 8, y, sw, 36}, secondary) || skip
	}

	if onboard.fade > 0 && onboard.fade < 0.75 do return
	if go {
		if done do onboarding_finish()
		else do setup_install()
	} else if skip {
		onboarding_finish()
	}
}

setup_checkbox :: proc(x, cy: f32, on, locked: bool) {
	box := Rect{x, cy - 8, 16, 16}
	if locked {
		rrect(box, 4, FILL_STRONG)
		icon_in(.Check, box, TEXT2, 12)
	} else if on {
		rrect(box, 4, ACCENT)
		icon_in(.Check, box, WHITE, 12)
	} else {
		stroke(box, 4, 1, LINE_STRONG)
	}
}

setup_shared :: proc(a: Rect) {
	cy := a.y + a.h / 2
	setup_checkbox(a.x + 10, cy, true, true)
	tx := a.x + 36
	mid_text(tx, cy - 8, SETUP_SHARED_NAME, BODY, TEXT)
	mid_text(tx, cy + 9, fit(SETUP_SHARED_HINT, SMALL, a.w - 46 - 92), SMALL, MUTED)
	tag := "Always included"
	mid_text(a.x + a.w - 10 - measure(tag, SMALL), cy, tag, SMALL, MUTED)
}

setup_agent :: proc(a: Rect, i: int) {
	agent := SETUP_AGENTS[i]
	state := onboard.report.agents[i]
	id := id_of("setup-agent", i)
	if clicked(id, a, "checkbox", agent.name) do onboard.picked[i] = !onboard.picked[i]
	if is_hot(id) {
		rrect(a, 6, FILL)
		set_cursor(.Pointer)
	}

	cy := a.y + a.h / 2
	setup_checkbox(a.x + 10, cy, onboard.picked[i], false)
	tx := a.x + 36
	max_w := a.x + a.w - 10 - tx
	name_w := mid_text(tx, cy - 8, agent.name, BODY, TEXT)
	if state.found do mid_text(tx + name_w + 8, cy - 8, "Detected", SMALL, MUTED)
	detail := state.err != "" ? state.err : tprintf("~/%s", agent.skills)
	mid_text(tx, cy + 9, fit(detail, SMALL, max_w), SMALL, state.err != "" ? DANGER : MUTED)
}

back_to_work :: proc() -> bool {
	return onboard.back != 0 || len(app.projects) > 0
}

setup_note :: proc(rep: Setup_Report, done: bool) -> string {
	if !rep.ran || !done do return ""
	chat := "Start a new agent chat so it picks up the skill."
	if rep.on_path do return chat
	return tprintf("%s Add ~/.local/bin to your PATH to run designobo in a terminal. Agents don't need it.", chat)
}

setup_row :: proc(a: Rect, number, title, idle: string, item: Setup_Item) {
	cy := a.y + a.h / 2
	dot := Rect{a.x + 18, cy - 13, 26, 26}
	tx := dot.x + dot.w + 14
	max_w := a.x + a.w - 18 - tx

	switch {
	case item.ok:
		rrect(dot, 13, SUCCESS)
		icon_in(.Check, dot, PANEL, 15)
	case item.err != "":
		stroke(dot, 13, 1.5, DANGER)
		mid_text(dot.x + (dot.w - measure("!", BODY, .Semibold)) / 2, cy, "!", BODY, DANGER, .Semibold)
	case:
		stroke(dot, 13, 1, LINE_STRONG)
		mid_text(dot.x + (dot.w - measure(number, SMALL)) / 2, cy, number, SMALL, MUTED)
	}

	detail := item.err != "" ? item.err : item.detail != "" ? item.detail : idle
	mid_text(tx, cy - 10, title, BODY, TEXT, .Semibold)
	mid_text(tx, cy + 10, fit(detail, SMALL, max_w), SMALL, item.err != "" ? DANGER : MUTED)
}

wrap_lines :: proc(s: string, size, max_w: f32) -> []string {
	lines := make([dynamic]string, frame_alloc())
	rest := strings.trim_space(s)
	for rest != "" {
		cut := len(rest)
		if measure(rest, size) > max_w {
			cut = 0
			for i in 0 ..< len(rest) {
				if rest[i] != ' ' do continue
				if measure(rest[:i], size) > max_w do break
				cut = i
			}
			if cut == 0 {
				cut = strings.index_byte(rest, ' ')
				if cut < 0 do cut = len(rest)
			}
		}
		append(&lines, rest[:cut])
		rest = strings.trim_left_space(rest[cut:])
	}
	return lines[:]
}

agent_prompt :: proc() -> string {
	context.allocator = frame_alloc()
	place := tprintf("project %d, page %d", app.project.id, app.page)
	exe := setup_exe()
	if setup_bundled(exe) && setup_skill_installed() {
		return tprintf(
			"Use the designobo skill to design in Designobo %s. If you don't have that skill, run \"%s help\" first. Design this: ",
			place,
			exe,
		)
	}
	return tprintf(
		"Run \"%s help\" to learn the Designobo command line, and use that command for everything. Then design in Designobo %s. Design this: ",
		exe,
		place,
	)
}

empty_canvas :: proc() {
	if len(app.frames) > 0 || app.tool != .Move do return
	c := canvas_rect()
	w := min(EMPTY_W, c.w - 32)
	if w < 300 do return

	context.allocator = frame_alloc()
	pad := f32(24)
	inner := w - pad * 2
	prompt := agent_prompt()
	sub := "Copy this into Claude Code, Codex or any agent that can run commands, then say what you want."
	sub_lines := wrap_lines(sub, BODY, inner)
	prompt_lines := wrap_lines(prompt, SMALL, inner - 24)
	box_h := f32(len(prompt_lines)) * 18 + 22
	h := pad * 2 + 26 + 8 + f32(len(sub_lines)) * 20 + 14 + box_h + 16 + 36
	if h > c.h - 32 do return

	a := Rect{c.x + (c.w - w) / 2, c.y + (c.h - h) / 2, w, h}
	shadow(a, 12, {0, 12}, 32, shade(BLACK, 70))
	rrect(a, 12, PANEL)
	stroke(a, 12, 1, LINE)

	x := a.x + pad
	y := a.y + pad
	mid_text(x, y + 13, "Start with your agent", 20, TEXT, .Heading)
	y += 26 + 8
	for line in sub_lines {
		mid_text(x, y + 10, line, BODY, MUTED)
		y += 20
	}
	y += 14

	box := Rect{x, y, inner, box_h}
	rrect(box, 8, BG)
	stroke(box, 8, 1, LINE)
	ly := y + 11
	for line in prompt_lines {
		mid_text(x + 12, ly + 9, fit(line, SMALL, inner - 24), SMALL, TEXT2)
		ly += 18
	}
	y += box_h + 16

	age := ui.t - onboard.copied_t
	copied := onboard.copied_t > 0 && age < EMPTY_COPIED_S
	if copied do wake_in(EMPTY_COPIED_S - age + 0.01)
	label := copied ? "Copied" : "Copy prompt"
	bw := max(measure("Copy prompt", BODY, .Semibold) + 52, 132)
	if button(id_of("empty-copy"), {x, y, bw, 36}, label, .Inverse, copied ? .Check : .Clipboard) {
		clipboard_set(prompt)
		onboard.copied_t = ui.t
	}

	if !setup_skill_installed() {
		sw := measure("Set up agents", BODY, .Semibold) + 28
		if button(id_of("empty-setup"), {x + bw + 8, y, sw, 36}, "Set up agents") do open_onboarding(.Setup)
	}
}

package designobo

import ar "arena"
import "core:mem/virtual"
import "db"
import m "motion"
import "theme"
import "ui"
import sdl "vendor:sdl3"

WELCOME_FADE_S :: f32(0.6)
SETUP_HOLD_S :: f32(0.5)
SETUP_RISE_S :: f32(1.3)
SETUP_TITLE :: "Set up "
SETUP_W :: f32(560)
SETUP_AGENT_H :: f32(46)
SETUP_AGENT_ROWS :: (len(SETUP_AGENTS) + 1) / 2
SETUP_SHARED_NAME :: "Codex, Cursor, OpenCode, Gemini CLI, GitHub Copilot and more"
EMPTY_W :: f32(460)
EMPTY_COPIED_S :: 1.6

Onboard_Step :: enum u8 {
	Animation,
	Setup,
}

Onboarding :: struct {
	step:     Onboard_Step,
	t:        f32,
	tap:      f32,
	hover:    f32,
	fade:     f32,
	rise:     f32,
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
	onboard.tap = -1
	onboard.hover = 0
	onboard.fade = 0
	onboard.rise = 0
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
	ui.paint_rect(full, theme.SURFACE)
	ui.box({float = {to = .Window}, width = ui.fixed(plat.w), height = ui.fixed(40), drag_window = true})
	m.set_view(0, 0, 1, ui.dpr(), plat.w, plat.h)

	switch onboard.step {
	case .Animation:
		welcome_animation()
	case .Setup:
		m.backdrop(plat.w, plat.h, 1.2)
		setup_panel()
		if onboard.rise > 0 {
			onboard.rise += f32(ui.dt)
			if onboard.rise >= SETUP_HOLD_S + SETUP_RISE_S do onboard.rise = 0
			ui.busy = true
		}
	}

	if onboard.fade <= 0 do return
	onboard.fade += f32(ui.dt) / WELCOME_FADE_S
	if onboard.step == .Animation && onboard.fade >= 0.5 do onboard.step = .Setup
	if onboard.fade >= 1 {
		onboard.fade = 0
		return
	}
	cover := 1 - abs(2 * onboard.fade - 1)
	ui.paint_rect(full, ui.shade(theme.SURFACE, u8(cover * 255)))
	ui.busy = true
}

welcome_animation :: proc() {
	clock := onboard.t
	tapped := onboard.tap >= 0
	since := tapped ? clock - onboard.tap : -1
	m.waiting = false
	m.welcome_tap(since, clock, onboard.hover)
	ui.busy = true
	if m.waiting do return
	onboard.t += f32(ui.dt)
	if onboard.fade > 0 do return

	if !tapped {
		over := m.welcome_orb_hit(plat.mouse.x, plat.mouse.y)
		step := f32(ui.dt) / m.HOVER_S
		onboard.hover = over ? min(onboard.hover + step, 1) : max(onboard.hover - step * 1.4, 0)
		if over do set_cursor(.Pointer)
		if plat.pressed || ui.key(sdl.K_RETURN) || ui.key(sdl.K_SPACE) {
			onboard.tap = clock
		} else if ui.key(sdl.K_ESCAPE) {
			onboard.fade = 0.001
		}
		return
	}

	skip := ui.key(sdl.K_RETURN) || ui.key(sdl.K_SPACE) || ui.key(sdl.K_ESCAPE) || (plat.pressed && since > 0.4)
	if since >= m.WELCOME_LENGTH - SETUP_HOLD_S {
		onboard.step = .Setup
		onboard.rise = 0.001
	} else if skip {
		onboard.fade = 0.001
	}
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
	card_h := SETUP_AGENT_H * f32(1 + SETUP_AGENT_ROWS) + 16
	height := 44 + 12 + 34 + 24 + 16 + card_h + 16 + 36
	y := max((plat.h - height) / 2, 16)

	rise := onboard.rise > 0 ? m.progress(onboard.rise, SETUP_HOLD_S, SETUP_RISE_S) : 1
	shown: [3]f32
	for &k, i in shown do k = m.ease(rise, 0.46 + 0.07 * f32(i), 0.4)
	m.set_view(0, 0, 1, ui.dpr(), plat.w, plat.h)
	if onboard.rise <= 0 do m.mark(plat.w / 2, y + 22, 44)

	finish_label := back_to_work() ? "Done" : "Start designing"
	primary := done ? finish_label : failed ? "Try again" : installed ? "Update" : "Install"
	secondary := done ? "" : failed ? "Continue anyway" : "Skip for now"
	go := ui.key(sdl.K_RETURN)
	skip := ui.key(sdl.K_ESCAPE)

	if ui.open({float = {to = .Rect, rect = {(plat.w - w) / 2, y + 56, w, 0}}, width = ui.fixed(w), align = .Center}) {
		ui.text(SETUP_TITLE + "Designobo", {variant = .Heading, weight = .Heading})
		if ui.open({height = ui.fixed(24), justify = .Center, offset = {0, setup_lift(shown[0])}}) {
			ui.text(
				rep.skill.ok ? "Designobo skill installed" : "Installs the Designobo skill for your agents",
				{tone = .Muted},
			)
		}
		ui.gap(16)
		if ui.open(
			{
				width = ui.grow(),
				padding = ui.all(8),
				radius = 10,
				fill = theme.CANVAS,
				line = theme.LINE,
				offset = {0, setup_lift(shown[1])},
			},
		) {
			setup_shared()
			if ui.open({dir = .Row, wrap = true, width = ui.grow()}) {
				for _, i in SETUP_AGENTS do setup_agent(i)
			}
		}
		ui.gap(16)
		if ui.open({dir = .Row, width = ui.grow(), gap = 8, align = .Center, offset = {0, setup_lift(shown[2])}}) {
			note, note_color := setup_note(rep^, installed)
			if ui.open({width = ui.grow(), padding = {right = 8}}) {
				if note != "" do ui.text(note, {variant = .Label, color = note_color, width = ui.grow()})
			}
			if secondary != "" do skip = ui.button(secondary) || skip
			go = ui.button(primary, .Inverse, pad = 18) || go
		}
	}

	if onboard.rise > 0 {
		setup_rise(rise, shown, {(plat.w - w) / 2 - 8, y + 56, w + 16, 0}, card_h)
		return
	}
	if onboard.fade > 0 && onboard.fade < 0.75 do return
	if go {
		finish := done
		if !done {
			setup_install()
			finish = onboard.report.link.ok && onboard.report.skill.ok && !setup_failed()
		}
		if finish do onboarding_finish()
	} else if skip {
		onboarding_finish()
	}
}

setup_lift :: proc(shown: f32) -> f32 {
	return 14 * (1 - shown)
}

setup_rise :: proc(k: f32, shown: [3]f32, area: Rect, card_h: f32) {
	heading := theme.TYPE_HEADING
	bands := [4]Rect {
		{area.x, area.y, area.w, heading.line},
		{area.x, area.y + heading.line + setup_lift(shown[0]), area.w, 24},
		{area.x, area.y + heading.line + 40 + setup_lift(shown[1]), area.w, card_h},
		{area.x, area.y + heading.line + 56 + card_h + setup_lift(shown[2]), area.w, 36},
	}
	for band, i in bands {
		m.push_clip(m.Rect(band))
		m.push_alpha(i == 0 ? 1 : 1 - shown[i - 1])
		m.backdrop(plat.w, plat.h, 1.2)
		m.pop_alpha()
		m.pop_clip()
	}

	from := m.welcome_lockup()
	m.set_view(0, 0, 1, ui.dpr(), plat.w, plat.h)
	style := ui.Text {
		variant = .Heading,
		weight  = .Heading,
	}
	title_x := plat.w / 2 - ui.measure(SETUP_TITLE + "Designobo", style) / 2
	word_to := [2]f32{title_x + ui.measure(SETUP_TITLE, style), area.y + heading.line / 2 + heading.size * 0.36}
	mark_to := [2]f32{plat.w / 2, area.y - 34}

	glide :: proc(from, to: [2]f32, u: f32) -> [2]f32 {
		return {
			m.lerp(from.x, to.x, m.bezier({0.55, 0, 0.2, 1}, u)),
			m.lerp(from.y, to.y, m.bezier({0.35, 0, 0.15, 1}, u)),
		}
	}

	u := m.progress(k, 0, 0.72)
	size := m.lerp(from.word_size, heading.size, m.bezier(m.EASE_IN_OUT, u))
	word := glide(from.word, word_to, m.progress(k, 0.04, 0.72))
	lead := m.ease(k, 0.36, 0.4)
	m.push_alpha(lead)
	m.text(
		word.x - m.measure(SETUP_TITLE, size, weight = m.HEADING_WEIGHT) - 10 * (1 - lead),
		word.y,
		SETUP_TITLE,
		size,
		theme.INK,
		weight = m.HEADING_WEIGHT,
	)
	m.pop_alpha()
	m.text(word.x, word.y, "Designobo", size, theme.INK, weight = m.HEADING_WEIGHT)

	p := glide(from.mark, mark_to, u)
	m.mark(p.x, p.y, m.lerp(from.mark_size, 44, m.bezier(m.EASE_IN_OUT, u)))
}

setup_shared :: proc() {
	if ui.open(
		{
			dir = .Row,
			width = ui.grow(),
			height = ui.fixed(SETUP_AGENT_H),
			padding = {left = 10, right = 10},
			gap = 10,
			align = .Center,
		},
	) {
		ui.check(true, locked = true)
		if ui.open({width = ui.grow()}) {
			ui.label(SETUP_SHARED_NAME, {width = ui.grow()})
			ui.label(tprintf("~/%s", SETUP_SKILLS_DIR), {variant = .Label, tone = .Muted, width = ui.grow()})
		}
	}
}

setup_agent :: proc(i: int) {
	agent := SETUP_AGENTS[i]
	state := onboard.report.agents[i]
	if ui.open(
		{
			dir = .Row,
			width = ui.percent(0.5),
			height = ui.fixed(SETUP_AGENT_H),
			padding = {left = 10, right = 10},
			gap = 10,
			align = .Center,
			radius = 6,
			key = i,
			role = "checkbox",
			label = agent.name,
		},
	) {
		if ui.clicked() && onboard.rise <= 0 do onboard.picked[i] = !onboard.picked[i]
		if ui.is_hot() do ui.fill(theme.FILL)
		ui.check(onboard.picked[i])
		if ui.open({width = ui.grow()}) {
			if ui.open({dir = .Row, gap = 8, align = .Center}) {
				ui.label(agent.name)
				if state.found do ui.label("Detected", {variant = .Label, tone = .Muted})
			}
			detail := state.err != "" ? state.err : tprintf("~/%s", agent.skills)
			ui.label(detail, {variant = .Label, tone = state.err != "" ? .Danger : .Muted, width = ui.grow()})
		}
	}
}

back_to_work :: proc() -> bool {
	return onboard.back != 0 || len(app.projects) > 0
}

setup_note :: proc(rep: Setup_Report, installed: bool) -> (string, Color) {
	if rep.link.err != "" do return rep.link.err, theme.DANGER
	if rep.skill.err != "" do return rep.skill.err, theme.DANGER
	if !installed do return "Also adds the designobo command to your terminal.", theme.MUTED
	return "", theme.MUTED
}

agent_prompt :: proc() -> string {
	place := tprintf("project %d, page %d", app.project.id, app.page)
	cmd := setup_command()
	if setup_bundled(setup_exe()) && setup_skill_installed() {
		return tprintf(
			"Use the designobo skill to design in Designobo %s. If you don't have that skill, run `%s help` first. Design this: ",
			place,
			cmd,
		)
	}
	return tprintf(
		"Run `%s help` to learn the Designobo command line, and use that command for everything. Then design in Designobo %s. Design this: ",
		cmd,
		place,
	)
}

empty_canvas :: proc() {
	if len(app.frames) > 0 || app.tool != .Move do return
	c := canvas_rect()
	w := min(EMPTY_W, c.w - 32)
	if w < 300 || c.h < 380 do return

	prompt := agent_prompt()
	if ui.open(
		{
			float = {to = .Parent, on = .Center, self = .Center},
			width = ui.fixed(w),
			padding = ui.all(24),
			surface = .Card,
			shadow = {{0, 12}, 32, ui.shade(theme.BLACK, 70)},
		},
	) {
		if ui.open({height = ui.fixed(26), justify = .Center}) {
			ui.text("Start with your agent", {variant = .Title, weight = .Heading, size = 20})
		}
		ui.gap(8)
		ui.text(
			"Copy this into Claude Code, Codex or any agent that can run commands, then say what you want.",
			{tone = .Muted, width = ui.grow()},
		)
		ui.gap(14)
		if ui.open(
			{width = ui.grow(), padding = {x = 12, y = 11}, radius = 8, fill = theme.SURFACE, line = theme.LINE},
		) {
			ui.text(prompt, {variant = .Label, tone = .Secondary, width = ui.grow()})
		}
		ui.gap(16)

		age := ui.t - onboard.copied_t
		copied := onboard.copied_t > 0 && age < EMPTY_COPIED_S
		if copied do wake_in(EMPTY_COPIED_S - age + 0.01)
		if ui.open({dir = .Row, width = ui.grow(), gap = 8, justify = .End}) {
			if !setup_skill_installed() {
				if ui.button("Set up agents") do open_onboarding(.Setup)
			}
			bw := max(ui.measure("Copy prompt", {weight = .Semibold}) + 52, 132)
			if ui.button(
				copied ? "Copied" : "Copy prompt",
				.Inverse,
				copied ? .Check : .Clipboard,
				width = ui.fixed(bw),
			) {
				clipboard_set(prompt)
				onboard.copied_t = ui.t
			}
		}
	}
}

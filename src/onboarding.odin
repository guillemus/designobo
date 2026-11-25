package designobo

import "arena"
import "core:mem/virtual"
import "db"
import "motion"
import "platform"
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
EMPTY_W :: f32(440)
EMPTY_COPIED_S :: 1.6
EMPTY_MIN_W :: 300
EMPTY_MIN_H :: 380
ONBOARD_TIMER_START :: f32(0.001)

Onboard_Step :: enum u8 {
	Animation,
	Setup,
}

Onboarding :: struct {
	step:            Onboard_Step,
	clock:           f32,
	tapped_at:       f32,
	hover:           f32,
	fade:            f32,
	rise:            f32,
	return_project:  i64,
	report:          Setup_Report,
	picked:          [len(SETUP_AGENTS)]bool,
	arena:           virtual.Arena,
	copied_shown_at: f64,
}

onboarding: Onboarding

onboarding_due :: proc() -> bool {
	return !control_wanted() && !script.running && !onboarding_seen()
}

onboarding_seen :: proc() -> bool {
	return db.pref_get("onboarded", tick_alloc()) != ""
}

open_onboarding :: proc(step := Onboard_Step.Animation) {
	return_project: i64 = 0
	if app.screen == .Editor {
		return_project = app.project.id
	}

	open_dashboard()

	onboarding.step = step
	onboarding.clock = 0
	onboarding.tapped_at = -1
	onboarding.hover = 0
	onboarding.fade = 0
	onboarding.rise = 0
	onboarding.return_project = return_project

	context.allocator = arena.reset(&onboarding.arena)
	onboarding.report = setup_check()
	for agent_state, i in onboarding.report.agents {
		onboarding.picked[i] = agent_state.linked
	}

	app.screen = .Welcome
}

onboarding_finish :: proc() {
	pref_set("onboarded", "1")
	return_project := onboarding.return_project
	open_dashboard()

	if return_project != 0 {
		open_project(return_project)
	} else if len(app.projects) == 0 {
		new_project()
	}
}

welcome_screen :: proc() {
	screen_rect := Rect{0, 0, platform.state.w, platform.state.h}
	ui.paint_rect(screen_rect, theme.SURFACE)
	ui.box({float = {to = .Window}, width = ui.fixed(platform.state.w), height = ui.fixed(40), drag_window = true})
	motion.set_view(0, 0, 1, ui.pixel_ratio(), platform.state.w, platform.state.h)

	switch onboarding.step {
	case .Animation:
		welcome_animation()
	case .Setup:
		motion.backdrop(platform.state.w, platform.state.h, 1.2)
		setup_panel()
		if onboarding.rise > 0 {
			onboarding.rise += f32(ui.dt)
			if onboarding.rise >= SETUP_HOLD_S + SETUP_RISE_S {
				onboarding.rise = 0
			}
			ui.busy = true
		}
	}

	if onboarding.fade <= 0 {
		return
	}

	onboarding.fade += f32(ui.dt) / WELCOME_FADE_S
	if onboarding.step == .Animation && onboarding.fade >= 0.5 {
		onboarding.step = .Setup
	}
	if onboarding.fade >= 1 {
		onboarding.fade = 0
		return
	}

	cover := 1 - abs(2 * onboarding.fade - 1)
	cover_color := ui.shade(theme.SURFACE, u8(cover * 255))
	ui.paint_rect(screen_rect, cover_color)
	ui.busy = true
}

welcome_animation :: proc() {
	clock := onboarding.clock
	tapped := onboarding.tapped_at >= 0
	since_tap: f32 = -1
	if tapped {
		since_tap = clock - onboarding.tapped_at
	}

	motion.waiting = false
	motion.welcome_tap(since_tap, clock, onboarding.hover)
	ui.busy = true
	if motion.waiting {
		return
	}

	onboarding.clock += f32(ui.dt)
	if onboarding.fade > 0 {
		return
	}

	if !tapped {
		mouse := platform.state.mouse
		over_orb := motion.welcome_orb_hit(mouse.x, mouse.y)
		hover_step := f32(ui.dt) / motion.HOVER_S
		if over_orb {
			onboarding.hover = min(onboarding.hover + hover_step, 1)
			platform.state.cursor_want = .Pointer
		} else {
			onboarding.hover = max(onboarding.hover - hover_step * 1.4, 0)
		}

		if platform.state.pressed || ui.key(sdl.K_RETURN) || ui.key(sdl.K_SPACE) {
			onboarding.tapped_at = clock
		} else if ui.key(sdl.K_ESCAPE) {
			onboarding.fade = ONBOARD_TIMER_START
		}
		return
	}

	skip :=
		ui.key(sdl.K_RETURN) ||
		ui.key(sdl.K_SPACE) ||
		ui.key(sdl.K_ESCAPE) ||
		(platform.state.pressed && since_tap > 0.4)
	if since_tap >= motion.WELCOME_LENGTH - SETUP_HOLD_S {
		onboarding.step = .Setup
		onboarding.rise = ONBOARD_TIMER_START
	} else if skip {
		onboarding.fade = ONBOARD_TIMER_START
	}
}

setup_install :: proc() {
	context.allocator = arena.reset(&onboarding.arena)
	onboarding.report = setup_run(onboarding.picked[:], true)
}

setup_changed :: proc() -> bool {
	for agent_state, i in onboarding.report.agents {
		if agent_state.linked != onboarding.picked[i] {
			return true
		}
	}
	return false
}

setup_failed :: proc() -> bool {
	report := &onboarding.report
	if report.link.err != "" || report.skill.err != "" {
		return true
	}

	for agent_state in report.agents {
		if agent_state.err != "" {
			return true
		}
	}
	return false
}

setup_panel :: proc() {
	report := &onboarding.report
	installed := report.link.ok && report.skill.ok
	done := installed && !setup_changed()
	failed := setup_failed()

	panel_w := min(SETUP_W, platform.state.w - 48)
	panel_x := (platform.state.w - panel_w) / 2
	card_h := SETUP_AGENT_H * f32(1 + SETUP_AGENT_ROWS) + 16
	panel_h := 44 + 12 + 34 + 24 + 16 + card_h + 16 + 36
	panel_y := max((platform.state.h - panel_h) / 2, 16)

	rise: f32 = 1
	if onboarding.rise > 0 {
		rise = motion.progress(onboarding.rise, SETUP_HOLD_S, SETUP_RISE_S)
	}

	shown: [3]f32
	for &row_shown, i in shown {
		row_shown = motion.ease(rise, 0.46 + 0.07 * f32(i), 0.4)
	}

	motion.set_view(0, 0, 1, ui.pixel_ratio(), platform.state.w, platform.state.h)
	if onboarding.rise <= 0 {
		motion.mark(platform.state.w / 2, panel_y + 22, 44)
	}

	finish_label := "Start designing"
	if back_to_work() {
		finish_label = "Done"
	}

	primary := "Install"
	if done {
		primary = finish_label
	} else if failed {
		primary = "Try again"
	} else if installed {
		primary = "Update"
	}

	secondary := "Skip for now"
	if done {
		secondary = ""
	} else if failed {
		secondary = "Continue anyway"
	}

	confirm := ui.key(sdl.K_RETURN)
	skip := ui.key(sdl.K_ESCAPE)

	if ui.open(
		{float = {to = .Rect, rect = {panel_x, panel_y + 56, panel_w, 0}}, width = ui.fixed(panel_w), align = .Center},
	) {
		ui.text(SETUP_TITLE + "Designobo", {variant = .Heading, weight = .Heading})
		if ui.open({height = ui.fixed(24), justify = .Center, offset = {0, setup_lift(shown[0])}}) {
			skill_text := "Installs the Designobo skill for your agents"
			if report.skill.ok {
				skill_text = "Designobo skill installed"
			}
			ui.text(skill_text, {tone = .Muted})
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
				for _, i in SETUP_AGENTS {
					setup_agent(i)
				}
			}
		}
		ui.gap(16)

		if ui.open({dir = .Row, width = ui.grow(), gap = 8, align = .Center, offset = {0, setup_lift(shown[2])}}) {
			note, note_color := setup_note(report^, installed)
			if ui.open({width = ui.grow(), padding = {right = 8}}) {
				if note != "" {
					ui.text(note, {variant = .Label, color = note_color, width = ui.grow()})
				}
			}
			if secondary != "" {
				skip = ui.button(secondary) || skip
			}
			confirm = ui.button(primary, .Inverse, pad = 18) || confirm
		}
	}

	if onboarding.rise > 0 {
		rise_area := Rect{panel_x - 8, panel_y + 56, panel_w + 16, 0}
		setup_rise(rise, shown, rise_area, card_h)
		return
	}

	if onboarding.fade > 0 && onboarding.fade < 0.75 {
		return
	}

	if confirm {
		finish := done
		if !done {
			setup_install()
			finish = onboarding.report.link.ok && onboarding.report.skill.ok && !setup_failed()
		}
		if finish {
			onboarding_finish()
		}
	} else if skip {
		onboarding_finish()
	}
}

setup_lift :: proc(shown: f32) -> f32 {
	return 14 * (1 - shown)
}

setup_rise :: proc(rise: f32, shown: [3]f32, area: Rect, card_h: f32) {
	heading := theme.TYPE_HEADING
	bands := [4]Rect {
		{area.x, area.y, area.w, heading.line_height},
		{area.x, area.y + heading.line_height + setup_lift(shown[0]), area.w, 24},
		{area.x, area.y + heading.line_height + 40 + setup_lift(shown[1]), area.w, card_h},
		{area.x, area.y + heading.line_height + 56 + card_h + setup_lift(shown[2]), area.w, 36},
	}
	for band, i in bands {
		band_alpha: f32 = 1
		if i > 0 {
			band_alpha = 1 - shown[i - 1]
		}

		motion.push_clip(motion.Rect(band))
		motion.push_alpha(band_alpha)
		motion.backdrop(platform.state.w, platform.state.h, 1.2)
		motion.pop_alpha()
		motion.pop_clip()
	}

	lockup := motion.welcome_lockup()
	motion.set_view(0, 0, 1, ui.pixel_ratio(), platform.state.w, platform.state.h)

	title_style := ui.Text {
		variant = .Heading,
		weight  = .Heading,
	}
	title_x := platform.state.w / 2 - ui.measure(SETUP_TITLE + "Designobo", title_style) / 2
	word_x := title_x + ui.measure(SETUP_TITLE, title_style)
	word_y := area.y + heading.line_height / 2 + heading.size * 0.36
	word_target := [2]f32{word_x, word_y}
	mark_target := [2]f32{platform.state.w / 2, area.y - 34}

	glide :: proc(from, to: [2]f32, t: f32) -> [2]f32 {
		x_t := motion.bezier({0.55, 0, 0.2, 1}, t)
		y_t := motion.bezier({0.35, 0, 0.15, 1}, t)
		return {motion.lerp(from.x, to.x, x_t), motion.lerp(from.y, to.y, y_t)}
	}

	move_t := motion.progress(rise, 0, 0.72)
	eased_t := motion.bezier(motion.EASE_IN_OUT, move_t)
	word_size := motion.lerp(lockup.word_size, heading.size, eased_t)
	word_t := motion.progress(rise, 0.04, 0.72)
	word_at := glide(lockup.word, word_target, word_t)

	lead_alpha := motion.ease(rise, 0.36, 0.4)
	motion.push_alpha(lead_alpha)
	title_w := motion.measure(SETUP_TITLE, word_size, weight = motion.HEADING_WEIGHT)
	lead_x := word_at.x - title_w - 10 * (1 - lead_alpha)
	motion.text(lead_x, word_at.y, SETUP_TITLE, word_size, theme.INK, weight = motion.HEADING_WEIGHT)
	motion.pop_alpha()
	motion.text(word_at.x, word_at.y, "Designobo", word_size, theme.INK, weight = motion.HEADING_WEIGHT)

	mark_at := glide(lockup.mark, mark_target, move_t)
	mark_size := motion.lerp(lockup.mark_size, 44, eased_t)
	motion.mark(mark_at.x, mark_at.y, mark_size)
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
			skills_path := tprintf("~/%s", SETUP_SKILLS_DIR)
			ui.label(SETUP_SHARED_NAME, {width = ui.grow()})
			ui.label(skills_path, {variant = .Label, tone = .Muted, width = ui.grow()})
		}
	}
}

setup_agent :: proc(agent_index: int) {
	agent := SETUP_AGENTS[agent_index]
	agent_state := onboarding.report.agents[agent_index]
	if ui.open(
		{
			dir = .Row,
			width = ui.percent(0.5),
			height = ui.fixed(SETUP_AGENT_H),
			padding = {left = 10, right = 10},
			gap = 10,
			align = .Center,
			radius = 6,
			key = agent_index,
			role = "checkbox",
			label = agent.name,
		},
	) {
		if ui.clicked() && onboarding.rise <= 0 {
			onboarding.picked[agent_index] = !onboarding.picked[agent_index]
		}
		if ui.is_hot() {
			ui.fill(theme.FILL)
		}

		ui.check(onboarding.picked[agent_index])
		if ui.open({width = ui.grow()}) {
			if ui.open({dir = .Row, gap = 8, align = .Center}) {
				ui.label(agent.name)
				if agent_state.found {
					ui.label("Detected", {variant = .Label, tone = .Muted})
				}
			}

			detail := agent_state.err
			detail_tone := ui.Tone.Danger
			if agent_state.err == "" {
				detail = tprintf("~/%s", agent.skills)
				detail_tone = .Muted
			}
			ui.label(detail, {variant = .Label, tone = detail_tone, width = ui.grow()})
		}
	}
}

back_to_work :: proc() -> bool {
	return onboarding.return_project != 0 || len(app.projects) > 0
}

setup_note :: proc(report: Setup_Report, installed: bool) -> (string, Color) {
	if report.link.err != "" {
		return report.link.err, theme.DANGER
	}
	if report.skill.err != "" {
		return report.skill.err, theme.DANGER
	}
	if !installed {
		return "Also adds the designobo command to your terminal.", theme.MUTED
	}
	return "", theme.MUTED
}

agent_prompt :: proc() -> string {
	location := tprintf("project %d, page %d", app.project.id, app.page)
	command := setup_command()
	skill_ready := setup_bundled(setup_exe()) && setup_skill_installed()
	if skill_ready {
		return tprintf(
			"Use the designobo skill to design in Designobo %s. If you don't have that skill, run `%s help` first. Design this: ",
			location,
			command,
		)
	}

	return tprintf(
		"Run `%s help` to learn the Designobo command line, and use that command for everything. Then design in Designobo %s. Design this: ",
		command,
		location,
	)
}

empty_canvas :: proc() {
	if len(app.frames) > 0 || app.tool != .Move {
		return
	}

	canvas := canvas_rect()
	card_w := min(EMPTY_W, canvas.w - 32)
	if card_w < EMPTY_MIN_W || canvas.h < EMPTY_MIN_H {
		return
	}

	prompt := agent_prompt()
	if ui.open(
		{
			float = {to = .Rect, rect = canvas, on = .Center, self = .Center},
			width = ui.fixed(card_w),
			padding = ui.all(20),
			fill = theme.SURFACE,
			line = theme.LINE,
			line_w = hairline(),
			radius = theme.RADIUS_XL,
		},
	) {
		ui.text("Start with your agent", {variant = .Emphasis, weight = .Semibold, size = 18})
		ui.gap(6)
		ui.text(
			"Copy this into Claude Code, Codex or any agent that can run commands, then say what you want.",
			{variant = .Compact, tone = .Secondary, width = ui.grow()},
		)
		ui.gap(14)
		if ui.open(
			{width = ui.grow(), padding = {x = 12, y = 10}, radius = theme.RADIUS_MD, fill = theme.SURFACE_RAISED},
		) {
			ui.text(prompt, {variant = .Label, tone = .Secondary, width = ui.grow()})
		}
		ui.gap(16)

		age := ui.time - onboarding.copied_shown_at
		copied := onboarding.copied_shown_at > 0 && age < EMPTY_COPIED_S
		if copied {
			wake_in(EMPTY_COPIED_S - age + 0.01)
		}

		if ui.open({dir = .Row, width = ui.grow(), gap = 8, justify = .End}) {
			if !setup_skill_installed() {
				if empty_button("Set up agents", .None, theme.SURFACE_RAISED, theme.INK) {
					open_onboarding(.Setup)
				}
			}

			copy_text := "Copy prompt"
			copy_icon := ui.Icon.Clipboard
			if copied {
				copy_text = "Copied"
				copy_icon = .Check
			}
			if empty_button(copy_text, copy_icon, theme.INK, theme.CANVAS) {
				clipboard_set(prompt)
				onboarding.copied_shown_at = ui.time
			}
		}
	}
}

@(private = "file")
empty_button :: proc(text: string, icon: ui.Icon, background, foreground: Color) -> bool {
	hit := false
	if ui.open(
		{
			dir = .Row,
			height = ui.fixed(ROW_H),
			padding = {x = 12},
			gap = 6,
			align = .Center,
			radius = theme.RADIUS_MD,
			fill = background,
			role = "button",
			label = text,
		},
	) {
		hit = ui.clicked()
		ui.clickable()
		if ui.is_hot() {
			ui.fill(background == theme.INK ? theme.WHITE : theme.SURFACE_PRESSED)
		}
		if icon != .None {
			ui.icon(icon, foreground, 14)
		}
		ui.label(text, {variant = .Compact, weight = .Semibold, color = foreground})
	}
	return hit
}

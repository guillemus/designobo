package designobo

import "../vendor/doui"
import sdl "../vendor/doui/vendor/sdl3"
import "arena"
import "core:mem/virtual"
import "db"
import "look"
import "motion"
import "platform"
import "theme"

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
	look.paint_rect(screen_rect, theme.SURFACE)
	dk_drag_window({0, 0, platform.state.w, 40})
	motion.set_view(0, 0, 1, look.pixel_ratio(), platform.state.w, platform.state.h)

	switch onboarding.step {
	case .Animation:
		welcome_animation()
	case .Setup:
		motion.backdrop(platform.state.w, platform.state.h, 1.2)
		setup_panel()
		if onboarding.rise > 0 {
			onboarding.rise += f32(clock.dt)
			if onboarding.rise >= SETUP_HOLD_S + SETUP_RISE_S {
				onboarding.rise = 0
			}
			clock.busy = true
		}
	}

	if onboarding.fade <= 0 {
		return
	}

	onboarding.fade += f32(clock.dt) / WELCOME_FADE_S
	if onboarding.step == .Animation && onboarding.fade >= 0.5 {
		onboarding.step = .Setup
	}
	if onboarding.fade >= 1 {
		onboarding.fade = 0
		return
	}

	cover := 1 - abs(2 * onboarding.fade - 1)
	cover_box := doui.Box {
		position = .Absolute,
		width    = doui.fixed(screen_rect.w),
		height   = doui.fixed(screen_rect.h),
		fill     = look.shade(theme.SURFACE, u8(cover * 255)),
	}
	_ = doui.leaf(&doui_host.ctx, cover_box)
	clock.busy = true
}

welcome_animation :: proc() {
	elapsed := onboarding.clock
	tapped := onboarding.tapped_at >= 0
	since_tap: f32 = -1
	if tapped {
		since_tap = elapsed - onboarding.tapped_at
	}

	motion.waiting = false
	motion.welcome_tap(since_tap, elapsed, onboarding.hover)
	clock.busy = true
	if motion.waiting {
		return
	}

	onboarding.clock += f32(clock.dt)
	if onboarding.fade > 0 {
		return
	}

	if !tapped {
		mouse := platform.state.mouse
		over_orb := motion.welcome_orb_hit(mouse.x, mouse.y)
		hover_step := f32(clock.dt) / motion.HOVER_S
		if over_orb {
			onboarding.hover = min(onboarding.hover + hover_step, 1)
			platform.state.cursor_want = .Pointer
		} else {
			onboarding.hover = max(onboarding.hover - hover_step * 1.4, 0)
		}

		if platform.state.pressed || take_key(sdl.K_RETURN) || take_key(sdl.K_SPACE) {
			onboarding.tapped_at = elapsed
		} else if take_key(sdl.K_ESCAPE) {
			onboarding.fade = ONBOARD_TIMER_START
		}
		return
	}

	skip :=
		take_key(sdl.K_RETURN) ||
		take_key(sdl.K_SPACE) ||
		take_key(sdl.K_ESCAPE) ||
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

	motion.set_view(0, 0, 1, look.pixel_ratio(), platform.state.w, platform.state.h)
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

	ctx := &doui_host.ctx
	confirm := doui.key_pressed(ctx, .Enter)
	skip := doui.key_pressed(ctx, .Escape)

	panel := doui.Box {
		position = .Absolute,
		offset   = {panel_x, panel_y + 56},
		width    = doui.fixed(panel_w),
		align    = .Center,
	}
	if doui.column(ctx, panel) {
		_ = dk_text(SETUP_TITLE + "Designobo", {variant = .Heading, weight = .Heading})
		skill_box := doui.Box {
			height    = doui.fixed(24),
			justify   = .Center,
			translate = {0, setup_lift(shown[0])},
		}
		if doui.column(ctx, skill_box) {
			skill_text := "Installs the Designobo skill for your agents"
			if report.skill.ok {
				skill_text = "Designobo skill installed"
			}
			_ = dk_text(skill_text, {tone = .Muted})
		}
		doui.gap(&doui_host.ctx, 16, 0)

		card := doui.Box {
			width        = doui.grow(),
			padding      = doui.pad(8, 8),
			radius       = 10,
			fill         = theme.CANVAS,
			border       = theme.LINE,
			border_width = 1,
			translate    = {0, setup_lift(shown[1])},
		}
		if doui.column(ctx, card) {
			setup_shared()
			if doui.row(ctx, {width = doui.grow(), wrap = true}) {
				for _, i in SETUP_AGENTS {
					setup_agent(i)
				}
			}
		}
		doui.gap(&doui_host.ctx, 16, 0)

		actions := doui.Box {
			width     = doui.grow(),
			gap       = 8,
			align     = .Center,
			translate = {0, setup_lift(shown[2])},
		}
		if doui.row(ctx, actions) {
			note, note_color := setup_note(report^, installed)
			if doui.column(ctx, {width = doui.grow(), padding = {right = 8}}) {
				if note != "" {
					_ = dk_text(note, {variant = .Label, color = note_color, width = doui.grow()})
				}
			}
			if secondary != "" {
				skip = dk_button(secondary) || skip
			}
			confirm = dk_button(primary, .Inverse, pad = 18) || confirm
		}
	}

	if onboarding.rise > 0 {
		rise_draw := new(Setup_Rise, tick_alloc())
		rise_draw^ = {rise, shown, {panel_x - 8, panel_y + 56, panel_w + 16, 0}, card_h}
		dk_host(
			{position = .Absolute, width = doui.fixed(platform.state.w), height = doui.fixed(platform.state.h)},
			proc(_: Rect, data: rawptr) {
				rise := (^Setup_Rise)(data)
				setup_rise(rise.rise, rise.shown, rise.area, rise.card_h)
			},
			rise_draw,
		)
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

Setup_Rise :: struct {
	rise:   f32,
	shown:  [3]f32,
	area:   Rect,
	card_h: f32,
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
	motion.set_view(0, 0, 1, look.pixel_ratio(), platform.state.w, platform.state.h)

	title_style := look.Text {
		variant = .Heading,
		weight  = .Heading,
	}
	title_x := platform.state.w / 2 - look.measure(SETUP_TITLE + "Designobo", title_style) / 2
	word_x := title_x + look.measure(SETUP_TITLE, title_style)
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
	row := doui.Box {
		dir = .Row,
		width = doui.grow(),
		height = doui.fixed(SETUP_AGENT_H),
		padding = {left = 10, right = 10},
		gap = 10,
		align = .Center,
	}
	if doui.row(&doui_host.ctx, row) {
		shared := true
		_ = doui.checkbox(&doui_host.ctx, "", &shared, {indicator = true, disabled = true})
		if doui.column(&doui_host.ctx, {width = doui.grow()}) {
			skills_path := tprintf("~/%s", SETUP_SKILLS_DIR)
			_ = dk_label(SETUP_SHARED_NAME, {width = doui.grow()})
			_ = dk_label(skills_path, {variant = .Label, tone = .Muted, width = doui.grow()})
		}
	}
}

setup_agent :: proc(agent_index: int) {
	ctx := &doui_host.ctx
	agent := SETUP_AGENTS[agent_index]
	agent_state := onboarding.report.agents[agent_index]
	id := doui.make_id(ctx, #location(), u64(agent_index))
	result := doui.interact(ctx, id)
	if result.clicked && onboarding.rise <= 0 {
		onboarding.picked[agent_index] = !onboarding.picked[agent_index]
	}

	row := doui.Box {
		dir = .Row,
		width = doui.percent(50),
		height = doui.fixed(SETUP_AGENT_H),
		padding = {left = 10, right = 10},
		gap = 10,
		align = .Center,
		radius = 6,
		clickable = true,
		focusable = true,
		cursor = .Pointer,
		role = .Checkbox,
		label = agent.name,
		hover = {fill = theme.FILL},
	}
	row_idx := doui.enter_node(ctx, id, row)
	if onboarding.picked[agent_index] {
		ctx.nodes[row_idx].a11y.states += {.Checked}
	}

	_ = doui.checkbox(ctx, "", &onboarding.picked[agent_index], {indicator = true, key = u64(agent_index)})
	if doui.column(ctx, {width = doui.grow()}) {
		if doui.row(ctx, {gap = 8, align = .Center}) {
			_ = dk_label(agent.name)
			if agent_state.found {
				_ = dk_label("Detected", {variant = .Label, tone = .Muted})
			}
		}

		detail := agent_state.err
		detail_tone := look.Tone.Danger
		if agent_state.err == "" {
			detail = tprintf("~/%s", agent.skills)
			detail_tone = .Muted
		}
		_ = dk_label(detail, {variant = .Label, tone = detail_tone, width = doui.grow()})
	}
	doui.leave(ctx)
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

	empty_card(card_w, {canvas.x + canvas.w / 2, canvas.y + canvas.h / 2}, agent_prompt())
}

@(private = "file")
empty_card :: proc(card_w: f32, center: [2]f32, prompt: string) {
	ctx := &doui_host.ctx
	card := doui.Box {
		position      = .Absolute,
		offset        = center,
		pivot         = {0.5, 0.5},
		block_pointer = true,
		width         = doui.fixed(card_w),
		padding       = doui.all(20),
		fill          = theme.SURFACE,
		border        = theme.LINE,
		border_width  = hairline(),
		radius        = theme.RADIUS_XL,
	}
	doui.enter_node(ctx, doui.make_id(ctx, #location()), card)
	defer doui.leave(ctx)

	_ = dk_text("Start with your agent", {variant = .Emphasis, weight = .Semibold, size = 18})
	doui.gap(&doui_host.ctx, 6, 0)
	_ = dk_text(
		"Copy this into Claude Code, Codex or any agent that can run commands, then say what you want.",
		{variant = .Compact, tone = .Secondary, width = doui.grow()},
	)
	doui.gap(&doui_host.ctx, 14, 0)
	prompt_box := doui.Box {
		width   = doui.grow(),
		padding = doui.pad(12, 10),
		radius  = theme.RADIUS_MD,
		fill    = theme.SURFACE_RAISED,
	}
	if doui.column(ctx, prompt_box) {
		_ = dk_text(prompt, {variant = .Label, tone = .Secondary, width = doui.grow()})
	}
	doui.gap(&doui_host.ctx, 16, 0)

	age := clock.time - onboarding.copied_shown_at
	copied := onboarding.copied_shown_at > 0 && age < EMPTY_COPIED_S
	if copied {
		wake_in(EMPTY_COPIED_S - age + 0.01)
	}

	if doui.row(ctx, {width = doui.grow(), gap = 8, justify = .End}) {
		if !setup_skill_installed() {
			if empty_button("Set up agents", .None, theme.SURFACE_RAISED, theme.INK) {
				open_onboarding(.Setup)
			}
		}

		copy_text := "Copy prompt"
		copy_icon := look.Icon.Clipboard
		if copied {
			copy_text = "Copied"
			copy_icon = .Check
		}
		if empty_button(copy_text, copy_icon, theme.INK, theme.CANVAS) {
			clipboard_set(prompt)
			onboarding.copied_shown_at = clock.time
		}
	}
}

@(private = "file")
empty_button :: proc(text: string, icon: look.Icon, background, foreground: Color, loc := #caller_location) -> bool {
	ctx := &doui_host.ctx
	id := doui.make_id(ctx, loc)
	result := doui.interact(ctx, id)
	box := doui.Box {
		dir = .Row,
		height = doui.fixed(ROW_H),
		padding = doui.pad(12, 0),
		gap = 6,
		align = .Center,
		radius = theme.RADIUS_MD,
		fill = background,
		hover = {fill = background == theme.INK ? theme.WHITE : theme.SURFACE_PRESSED},
		clickable = true,
		role = .Button,
		label = text,
	}
	doui.enter_node(ctx, id, box)
	if icon != .None {
		dk_icon(icon, foreground, 14)
	}
	_ = dk_label(text, {variant = .Compact, weight = .Semibold, color = foreground})
	doui.leave(ctx)
	return result.clicked
}

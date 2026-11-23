package designobo

import "applog"
import "base:runtime"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "db"
import "platform"
import "theme"
import "ui"
import sdl "vendor:sdl3"

APP_VERSION :: #config(APP_VERSION, "0.1.0")

LICENSE_FIELD :: "license-key"
BANNER_SNOOZE_DAYS :: 7

PILL_FROM :: Color{0xf2, 0x7c, 0x5a, 255}
PILL_TO :: Color{0xe2, 0x55, 0x7f, 255}
BANNER_ICON_FILL :: Color{0xf2, 0x7c, 0x5a, 40}

@(private = "file")
SETTINGS_W :: 960

@(private = "file")
SETTINGS_H :: 640

@(private = "file")
SETTINGS_NAV_W :: 220

Settings_Section :: enum {
	License,
	About,
}

License_Job_Kind :: enum {
	Activate,
	Validate,
	Remove,
}

License_Job :: struct {
	kind:    License_Job_Kind,
	key:     string,
	license: License,
	result:  License_Result,
	done:    bool,
}

license_ui: struct {
	license:   License,
	mem:       Swap,
	job:       ^License_Job,
	error:     string,
	error_mem: Swap,
	key_text:  string,
	key_mem:   Swap,
	settings:  bool,
	section:   Settings_Section,
}

license_reload :: proc() {
	if app.bare {
		return
	}

	license_ui.license = license_load(swap(&license_ui.mem))
}

license_start :: proc() {
	if app.bare {
		return
	}

	license_reload()
	trial_days_left()
	if license_due(license_ui.license) {
		license_run(.Validate, license_ui.license)
	}
}

license_licensed :: proc() -> bool {
	return license_status(license_ui.license) == .Active
}

@(private = "file")
license_run :: proc(kind: License_Job_Kind, license: License, key := "") {
	if license_ui.job != nil {
		return
	}

	job := new(License_Job, runtime.heap_allocator())
	job.kind = kind
	job.key = strings.clone(key, runtime.heap_allocator())
	job.license = license_clone(license, runtime.heap_allocator())
	license_ui.job = job
	license_set_error("")

	thread.create_and_start_with_poly_data(
		job,
		license_work,
		init_context = applog.thread_context(),
		self_cleanup = true,
	)
}

@(private = "file")
license_work :: proc(job: ^License_Job) {
	context.allocator = runtime.heap_allocator()
	result: License_Result
	switch job.kind {
	case .Activate:
		activated: License
		activated, result = license_activate(job.key)
		if result == .Ok {
			if job.license.key != "" && job.license.activation != activated.activation {
				license_deactivate(job.license)
			}
			job.license = activated
		}
	case .Validate:
		result = license_validate(&job.license)
	case .Remove:
		result = license_deactivate(job.license)
	}

	job.result = result
	sync.atomic_store(&job.done, true)
	wake := sdl.Event {
		type = .USER,
	}
	_ = sdl.PushEvent(&wake)
}

license_tick :: proc() {
	job := license_ui.job
	if job == nil {
		return
	}

	if !sync.atomic_load(&job.done) {
		ui.wake_in(0.1)
		return
	}

	license_ui.job = nil
	switch job.kind {
	case .Activate:
		if job.result == .Ok {
			license_save(job.license)
			license_ui.key_text = ""
			toast("License activated")
		} else {
			license_set_error(license_result_text(job.result))
		}
	case .Validate:
		if job.result == .Ok || job.result == .Not_Found {
			license_save(job.license)
		}
	case .Remove:
		if job.result == .Ok {
			license_save({})
			toast("Removed the license from this Mac")
		} else {
			license_set_error(license_result_text(job.result))
		}
	}

	license_reload()
	free(job, runtime.heap_allocator())
}

@(private = "file")
license_set_error :: proc(text: string) {
	license_ui.error = swap_clone(&license_ui.error_mem, text)
}

license_clone :: proc(license: License, allocator: runtime.Allocator) -> License {
	out := license
	out.key = strings.clone(license.key, allocator)
	out.activation = strings.clone(license.activation, allocator)
	out.name = strings.clone(license.name, allocator)
	out.email = strings.clone(license.email, allocator)
	out.machine = strings.clone(license.machine, allocator)
	return out
}

open_settings :: proc(section := Settings_Section.License) {
	license_reload()
	license_ui.settings = true
	license_ui.section = section
	license_set_error("")
}

close_settings :: proc() {
	if ui.focused(LICENSE_FIELD) {
		ui.blur()
	}
	license_ui.settings = false
}

open_url :: proc(url: string) {
	_ = sdl.OpenURL(strings.clone_to_cstring(url, context.temp_allocator))
}

license_pill :: proc() {
	if license_licensed() {
		return
	}

	if ui.open(
		{
			dir = .Row,
			height = ui.fixed(36),
			padding = {x = 14},
			gap = 8,
			align = .Center,
			radius = 8,
			role = "button",
			label = "Get a work license",
			background = pill_background,
		},
	) {
		if ui.clicked() {
			open_settings(.License)
		}
		ui.icon(.Key, theme.WHITE, 14)
		ui.label("Get a work license", {weight = .Semibold, color = theme.WHITE})
	}
}

@(private = "file")
pill_background :: proc(area: Rect, data: rawptr) {
	ui.paint_gradient(area, PILL_FROM, PILL_TO, 8)
}

work_banner_due :: proc() -> bool {
	if app.bare || license_licensed() || trial_days_left() > 0 {
		return false
	}

	snoozed, _ := strconv.parse_i64(db.pref_get("license_snoozed", context.temp_allocator))
	return unix_now() - snoozed > BANNER_SNOOZE_DAYS * 86400
}

work_banner :: proc() {
	if !work_banner_due() {
		return
	}

	if ui.open(
		{
			dir = .Row,
			width = ui.grow(),
			height = ui.fixed(56),
			padding = {left = 16, right = 10},
			gap = 12,
			align = .Center,
			radius = 8,
			fill = theme.CANVAS,
			line = theme.LINE,
		},
	) {
		if ui.open(
			{
				width = ui.fixed(32),
				height = ui.fixed(32),
				radius = 6,
				fill = BANNER_ICON_FILL,
				align = .Center,
				justify = .Center,
			},
		) {
			ui.icon(.Briefcase, theme.BRAND, 16)
		}
		ui.label("Using Designobo at work?", {weight = .Semibold, role = "banner"})
		ui.label("A license is $89 a year. Personal use stays free.", {tone = .Muted, width = ui.grow()})
		if ui.button("Not now", .Ghost, height = 32) {
			pref_set("license_snoozed", tprintf("%d", unix_now()))
		}
		if ui.button("Buy license", .Inverse, height = 32) {
			open_url(BUY_URL)
		}
	}
}

settings :: proc() {
	if !license_ui.settings {
		return
	}

	close := false
	if platform.state.pressed && !ui.modal_hovered("settings") {
		close = true
	}

	if ui.modal(SETTINGS_W, name = "settings", padding = {}) {
		if ui.open({dir = .Row, width = ui.grow(), height = ui.fixed(SETTINGS_H)}) {
			settings_nav()
			if ui.open(
				{
					width = ui.grow(),
					height = ui.grow(),
					padding = {x = 32, top = 22, bottom = 32},
					gap = 0,
					scroll = true,
				},
			) {
				if ui.open({dir = .Row, width = ui.grow(), height = ui.fixed(32), align = .Center}) {
					title := "License"
					if license_ui.section == .About {
						title = "About"
					}
					ui.label(title, {weight = .Semibold, width = ui.grow()})
					if ui.icon_button(.Close, "Close") {
						close = true
					}
				}

				ui.gap(16)
				switch license_ui.section {
				case .License:
					if license_licensed() {
						close ||= license_active_pane()
					} else {
						license_personal_pane()
					}
				case .About:
					about_pane()
				}
			}
		}
	}

	if ui.key(sdl.K_ESCAPE) {
		close = true
	}

	if close {
		close_settings()
	}
}

@(private = "file")
settings_nav :: proc() {
	if ui.open(
		{
			width = ui.fixed(SETTINGS_NAV_W),
			height = ui.grow(),
			padding = {x = 12, top = 24},
			gap = 4,
			fill = theme.CANVAS,
			line = theme.LINE,
			edges = {.Right},
		},
	) {
		if ui.open({height = ui.fixed(24), padding = {left = 10}, justify = .Center}) {
			ui.label("Settings", {variant = .Label, tone = .Muted})
		}
		ui.gap(4)
		settings_nav_item(.License, .Key, "License")
		settings_nav_item(.About, .Info, "About")
	}
}

@(private = "file")
settings_nav_item :: proc(section: Settings_Section, icon: ui.Icon, text: string) {
	if ui.open(
		{
			dir = .Row,
			width = ui.grow(),
			height = ui.fixed(32),
			padding = {left = 10},
			gap = 10,
			align = .Center,
			radius = 6,
			role = "button",
			label = text,
			key = int(section),
		},
	) {
		if ui.clicked() {
			license_ui.section = section
		}

		on := license_ui.section == section
		if on {
			ui.fill(theme.SURFACE_RAISED)
		} else if ui.is_hot() {
			ui.fill(theme.SURFACE)
		}
		ui.icon(icon, theme.INK if on else theme.MUTED)
		ui.label(text, {weight = .Medium, tone = .Ink if on else .Secondary})
	}
}

@(private = "file")
license_personal_pane :: proc() {
	license := license_ui.license
	status := license_status(license)

	switch status {
	case .Offline:
		status_line(
			theme.WARNING,
			tprintf("Not checked for %d days · connect to the internet to check it", LICENSE_OFFLINE_DAYS),
		)
	case .Ended:
		status_line(theme.WARNING, "Your subscription isn't active")
	case .Personal, .Active:
	}

	heading := "Free for personal use"
	body := "Using Designobo at work or for clients needs a license. Nothing is locked either way."
	if status == .Ended {
		heading = "Renew to keep using it for work"
		body = "Your license ended. Designobo keeps working; renew in Manage subscription when you use it for work."
	}
	ui.text(heading, {variant = .Title, weight = .Heading})
	ui.gap(6)
	ui.text(body, {tone = .Muted, width = ui.grow()})
	if status == .Personal {
		days := trial_days_left()
		if days > 0 {
			ui.gap(4)
			ui.text(tprintf("%d days left in your free work trial.", days), {tone = .Muted, width = ui.grow()})
		}
	}

	ui.gap(24)
	if status == .Ended {
		if ui.open({dir = .Row, width = ui.grow(), gap = 12}) {
			if ui.button("Manage subscription") {
				open_url(MANAGE_URL)
			}
			if ui.button("Use a different key", .Ghost) {
				license_run(.Remove, license)
			}
		}
	} else {
		price_card()
	}

	if status == .Ended {
		return
	}

	ui.gap(28)
	ui.label("Have a license key?", {variant = .Label, weight = .Medium, tone = .Secondary})
	ui.gap(8)
	busy := license_ui.job != nil
	activate := false
	if ui.open({dir = .Row, width = ui.grow(), gap = 8}) {
		typed, done := ui.field(
			license_ui.key_text,
			{
				name = LICENSE_FIELD,
				style = .Boxed,
				pad = 12,
				placeholder = "DESIGNOBO-XXXXXXXX-XXXX-…",
				label = "License key",
				width = ui.grow(),
				height = ui.fixed(36),
			},
		)
		if done {
			license_ui.key_text = swap_clone(&license_ui.key_mem, typed)
			activate = !platform.state.pressed && !platform.state.right_pressed
		}

		button_text := "Activate"
		if busy {
			button_text = "Activating…"
		}
		if ui.button(button_text) && !busy {
			activate = true
		}
	}

	if activate && !busy {
		key := license_ui.key_text
		if ui.focused(LICENSE_FIELD) {
			key = ui.field_text()
		}
		key = strings.trim_space(key)
		if key == "" {
			license_set_error("Paste your license key first.")
		} else {
			license_ui.key_text = swap_clone(&license_ui.key_mem, key)
			license_run(.Activate, license, key)
		}
	}

	ui.gap(8)
	if license_ui.error != "" {
		ui.text(license_ui.error, {variant = .Label, tone = .Danger, width = ui.grow()})
	} else {
		ui.text("From your agent: designobo license KEY", {variant = .Label, tone = .Muted, width = ui.grow()})
	}
}

@(private = "file")
price_card :: proc() {
	if ui.open(
		{width = ui.grow(), padding = {x = 16, y = 16}, gap = 8, radius = 8, fill = theme.SURFACE, line = theme.LINE},
	) {
		if ui.open({dir = .Row, gap = 6, align = .End}) {
			ui.label("$89", {variant = .Heading, weight = .Heading})
			if ui.open({padding = {bottom = 3}}) {
				ui.label("per year", {tone = .Muted})
			}
		}
		ui.gap(4)
		for line in ([]string{"Commercial use, for you", "Up to 3 Macs", "Email support"}) {
			if ui.open({dir = .Row, gap = 10, align = .Center}) {
				ui.icon(.Check, theme.SUCCESS, 14)
				ui.label(line)
			}
		}
		ui.gap(8)
		if ui.button("Buy license", .Inverse, width = ui.grow()) {
			open_url(BUY_URL)
		}
	}
}

@(private = "file")
license_active_pane :: proc() -> (done: bool) {
	license := license_ui.license
	who := license.name if license.name != "" else license.email
	status_text := "Active"
	if who != "" {
		status_text = tprintf("Active · licensed to %s", who)
	}
	status_line(theme.SUCCESS, status_text)
	ui.text("Designobo license", {variant = .Title, weight = .Heading})
	ui.gap(6)
	ui.text("Commercial use on up to 3 Macs. Thanks for supporting Designobo.", {tone = .Muted, width = ui.grow()})

	ui.gap(24)
	busy := license_ui.job != nil
	if ui.open(
		{width = ui.grow(), padding = {x = 16, y = 14}, gap = 12, radius = 8, fill = theme.SURFACE, line = theme.LINE},
	) {
		ui.label("This Mac", {variant = .Label, weight = .Medium, tone = .Secondary})
		if ui.open({dir = .Row, width = ui.grow(), gap = 10, align = .Center}) {
			dot(theme.SUCCESS)
			ui.label(license.machine, {width = ui.grow()})
			remove_text := "Remove from this Mac"
			if busy {
				remove_text = "Removing…"
			}
			if ui.button(remove_text, height = 32) && !busy {
				license_run(.Remove, license)
			}
		}
		ui.text(
			"Works on up to 3 Macs. See all of them in Manage subscription.",
			{variant = .Label, tone = .Muted, width = ui.grow()},
		)
	}

	if license_ui.error != "" {
		ui.gap(8)
		ui.text(license_ui.error, {variant = .Label, tone = .Danger, width = ui.grow()})
	}

	ui.gap(16)
	if ui.open({dir = .Row, width = ui.grow(), gap = 12}) {
		if ui.button("Manage subscription") {
			open_url(MANAGE_URL)
		}
		if ui.button("Done", .Inverse, width = ui.grow()) {
			done = true
		}
	}
	return
}

@(private = "file")
about_pane :: proc() {
	if ui.open({dir = .Row, gap = 14, align = .Center}) {
		ui.icon(.Logo, theme.WHITE, 40)
		if ui.open({gap = 2}) {
			ui.label("Designobo", {variant = .Title, weight = .Heading})
			ui.label(tprintf("Version %s", APP_VERSION), {tone = .Muted})
		}
	}

	ui.gap(28)
	ui.label("Open-source software", {variant = .Label, weight = .Medium, tone = .Secondary})
	ui.gap(8)
	if ui.open({width = ui.grow(), radius = 8, line = theme.LINE, dividers = theme.LINE_SUBTLE}) {
		for credit, i in credit_libraries {
			credit_row(credit, i)
		}
		for credit, i in credit_fonts {
			credit_row(credit, len(credit_libraries) + i)
		}
	}
}

@(private = "file")
credit_row :: proc(credit: Credit, index: int) {
	if ui.open(
		{dir = .Row, width = ui.grow(), height = ui.fixed(36), padding = {x = 14}, align = .Center, key = index},
	) {
		ui.label(credit.name, {width = ui.grow()})
		ui.label(credit.license, {tone = .Muted})
	}
}

@(private = "file")
status_line :: proc(color: Color, text: string) {
	if ui.open({dir = .Row, gap = 8, align = .Center, height = ui.fixed(20)}) {
		dot(color)
		ui.label(text, {variant = .Label, weight = .Semibold, color = color, role = "status"})
	}
	ui.gap(8)
}

@(private = "file")
dot :: proc(color: Color) {
	ui.box({width = ui.fixed(8), height = ui.fixed(8), radius = 4, fill = color})
}

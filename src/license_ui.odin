package designobo

import "app:applog"
import "app:db"
import "app:look"
import "app:theme"
import "base:runtime"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "libs:dui"
import sdl "libs:dui/libs/sdl3"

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
	key_field: strings.Builder,
	settings:  bool,
	section:   Settings_Section,
}

license_reload :: proc() {
	license_ui.license = license_load(swap(&license_ui.mem))
}

license_start :: proc() {
	license_reload()
	trial_days_left()
	if license_due(license_ui.license) do license_run(.Validate, license_ui.license)
}

license_licensed :: proc() -> bool {
	return license_status(license_ui.license) == .Active
}

@(private = "file")
license_run :: proc(kind: License_Job_Kind, license: License, key := "") {
	if license_ui.job != nil do return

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
	if job == nil do return

	if !sync.atomic_load(&job.done) {
		wake_in(0.1)
		return
	}

	license_ui.job = nil
	switch job.kind {
	case .Activate:
		if job.result == .Ok {
			license_save(job.license)
			license_ui.key_text = ""
			strings.builder_reset(&license_ui.key_field)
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
	license_ui.settings = false
}

open_url :: proc(url: string) {
	_ = sdl.OpenURL(strings.clone_to_cstring(url, context.temp_allocator))
}

license_pill :: proc() {
	if license_licensed() do return

	ui := dui_host.ui
	id := dui.make_id(ui, #location())
	if dui.interact(ui, id).clicked {
		open_settings(.License)
	}

	pill := dui.Box {
		dir       = .Row,
		height    = dui.fixed(36),
		padding   = dui.pad(14, 0),
		gap       = 8,
		align     = .Center,
		radius    = 8,
		gradient  = dui.linear_gradient(90, PILL_FROM, PILL_TO),
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = "Get a work license",
	}
	dui.enter_node(ui, id, pill)
	dk_icon(.Key, theme.WHITE, 14)
	_ = dk_label("Get a work license", {weight = .Semibold, color = theme.WHITE})
	dui.leave(ui)
}

work_banner_due :: proc() -> bool {
	if license_licensed() || trial_days_left() > 0 {
		return false
	}

	snoozed_pref := db.pref_get("license_snoozed", context.temp_allocator) or_else ""
	snoozed, _ := strconv.parse_i64(snoozed_pref)
	return unix_now() - snoozed > BANNER_SNOOZE_DAYS * 86400
}

work_banner :: proc() {
	if !work_banner_due() do return

	ui := dui_host.ui
	banner := dui.Box {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(56),
		padding = {left = 16, right = 10},
		gap = 12,
		align = .Center,
		radius = 8,
		fill = theme.CANVAS,
		border = theme.LINE,
		border_width = 1,
	}
	if dui.row(ui, banner) {
		badge := dui.Box {
			width   = dui.fixed(32),
			height  = dui.fixed(32),
			radius  = 6,
			fill    = BANNER_ICON_FILL,
			align   = .Center,
			justify = .Center,
		}
		if dui.column(ui, badge) {
			dk_icon(.Briefcase, theme.BRAND, 16)
		}
		title := dk_text_options({weight = .Semibold})
		title.nowrap = true
		title.ellipsis = true
		title.role = .Banner
		_ = dui.text(ui, "Using Designobo at work?", title)
		_ = dk_label(
			"A license is $89 a year. Personal use stays free.",
			{tone = .Muted, width = dui.grow()},
		)
		if dk_button("Not now", .Ghost, height = 32) {
			db.pref_set("license_snoozed", tprintf("%d", unix_now()))
		}
		if dk_button("Buy license", .Inverse, height = 32) {
			open_url(BUY_URL)
		}
	}
}

settings :: proc() {
	if !license_ui.settings do return

	ui := dui_host.ui
	open := true
	close := false
	style := new_clone(ui.styles.dialog, tick_alloc())
	style.panel.padding = {}

	if dui.dialog(ui, &open, {no_close = true, width = SETTINGS_W, clip = true, style = style}) {
		if dui.row(ui, {width = dui.grow(), height = dui.fixed(SETTINGS_H)}) {
			settings_nav()
			content := dui.Box {
				width = dui.grow(),
				height = dui.grow(),
				padding = {left = 32, right = 32, top = 22, bottom = 32},
			}
			if dui.scroll(ui, content) {
				if dui.row(ui, {width = dui.grow(), height = dui.fixed(32), align = .Center}) {
					title := "License"
					if license_ui.section == .About {
						title = "About"
					}
					dk_label(title, {weight = .Semibold, width = dui.grow()})
					if dk_icon_button(.Close, "Close") do close = true
				}

				dui.gap(dui_host.ui, 16, 0)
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

	if close || !open do close_settings()
}

@(private = "file")
settings_nav :: proc() {
	ui := dui_host.ui
	nav := dui.Box {
		width = dui.fixed(SETTINGS_NAV_W + hairline()),
		height = dui.grow(),
		padding = {left = 12, right = 12 + hairline(), top = 24},
		gap = 4,
		fill = theme.CANVAS,
		border = theme.LINE,
		border_sides = {right = hairline()},
	}
	if dui.column(ui, nav) {
		if dui.column(ui, {height = dui.fixed(24), padding = {left = 10}, justify = .Center}) {
			dk_label("Settings", {variant = .Label, tone = .Muted})
		}
		dui.gap(dui_host.ui, 4, 0)
		settings_nav_item(.License, .Key, "License")
		settings_nav_item(.About, .Info, "About")
	}
}

@(private = "file")
settings_nav_item :: proc(section: Settings_Section, icon: look.Icon, text: string) {
	ui := dui_host.ui
	id := dui.make_id(ui, #location(), u64(section))
	result := dui.interact(ui, id)
	if result.clicked do license_ui.section = section

	on := license_ui.section == section
	item := dui.Box {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(32),
		padding = {left = 10},
		gap = 10,
		align = .Center,
		radius = 6,
		clickable = true,
		focusable = true,
		role = .Button,
		label = text,
	}
	if on {
		item.fill = theme.SELECTED
	} else {
		item.hover.fill = theme.SURFACE
	}
	dui.enter_node(ui, id, item)

	ink := theme.MUTED
	tone := look.Tone.Secondary
	if on {
		ink = theme.INK
		tone = .Ink
	}

	dk_icon(icon, ink)
	dk_label(text, {weight = .Medium, tone = tone})
	dui.leave(ui)
}

@(private = "file")
license_personal_pane :: proc() {
	ui := dui_host.ui
	license := license_ui.license
	status := license_status(license)

	switch status {
	case .Offline:
		status_line(
			theme.WARNING,
			tprintf(
				"Not checked for %d days · connect to the internet to check it",
				LICENSE_OFFLINE_DAYS,
			),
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
	dk_text(heading, {variant = .Title, weight = .Heading})
	dui.gap(dui_host.ui, 6, 0)
	dk_text(body, {tone = .Muted, width = dui.grow()})
	if status == .Personal {
		days := trial_days_left()
		if days > 0 {
			dui.gap(dui_host.ui, 4, 0)
			dk_text(
				tprintf("%d days left in your free work trial.", days),
				{tone = .Muted, width = dui.grow()},
			)
		}
	}

	dui.gap(dui_host.ui, 24, 0)
	if status == .Ended {
		if dui.row(ui, {width = dui.grow(), gap = 12}) {
			if dk_button("Manage subscription") {
				open_url(MANAGE_URL)
			}
			if dk_button("Use a different key", .Ghost) {
				license_run(.Remove, license)
			}
		}
	} else {
		price_card()
	}

	if status == .Ended do return

	dui.gap(dui_host.ui, 28, 0)
	dk_label("Have a license key?", {variant = .Label, weight = .Medium, tone = .Secondary})
	dui.gap(dui_host.ui, 8, 0)
	busy := license_ui.job != nil
	activate := false
	if dui.row(ui, {width = dui.grow(), gap = 8}) {
		field_options := dui.Field {
			label       = "License key",
			placeholder = "DESIGNOBO-XXXXXXXX-XXXX-…",
			width       = dui.grow(),
			style       = dk_field_style(36, 12),
		}
		if dui.field(ui, &license_ui.key_field, field_options).submitted {
			activate = true
		}

		button_text := "Activate"
		if busy do button_text = "Activating…"
		if dk_button(button_text) && !busy do activate = true
	}

	if activate && !busy {
		key := strings.trim_space(strings.to_string(license_ui.key_field))
		if key == "" {
			license_set_error("Paste your license key first.")
		} else {
			license_ui.key_text = swap_clone(&license_ui.key_mem, key)
			license_run(.Activate, license, key)
		}
	}

	dui.gap(dui_host.ui, 8, 0)
	if license_ui.error != "" {
		dk_text(license_ui.error, {variant = .Label, tone = .Danger, width = dui.grow()})
	} else {
		dk_text(
			"From your agent: designobo license KEY",
			{variant = .Label, tone = .Muted, width = dui.grow()},
		)
	}
}

@(private = "file")
price_card :: proc() {
	ui := dui_host.ui
	card := dui.Box {
		width        = dui.grow(),
		padding      = dui.all(16),
		gap          = 8,
		radius       = 8,
		fill         = theme.SURFACE,
		border       = theme.LINE,
		border_width = 1,
	}
	if dui.column(ui, card) {
		if dui.row(ui, {gap = 6, align = .End}) {
			dk_label("$89", {variant = .Heading, weight = .Heading})
			if dui.column(ui, {padding = {bottom = 3}}) {
				dk_label("per year", {tone = .Muted})
			}
		}
		dui.gap(dui_host.ui, 4, 0)
		for line, i in ([]string{"Commercial use, for you", "Up to 3 Macs", "Email support"}) {
			if dui.row(ui, {gap = 10, align = .Center, key = u64(i)}) {
				dk_icon(.Check, theme.SUCCESS, 14)
				dk_label(line)
			}
		}
		dui.gap(dui_host.ui, 8, 0)
		if dk_button("Buy license", .Inverse, width = dui.grow()) {
			open_url(BUY_URL)
		}
	}
}

@(private = "file")
license_active_pane :: proc() -> (done: bool) {
	ui := dui_host.ui
	license := license_ui.license

	who := license.name
	if who == "" do who = license.email

	status_text := "Active"
	if who != "" do status_text = tprintf("Active · licensed to %s", who)
	status_line(theme.SUCCESS, status_text)
	dk_text("Designobo license", {variant = .Title, weight = .Heading})
	dui.gap(dui_host.ui, 6, 0)
	dk_text(
		"Commercial use on up to 3 Macs. Thanks for supporting Designobo.",
		{tone = .Muted, width = dui.grow()},
	)

	dui.gap(dui_host.ui, 24, 0)
	busy := license_ui.job != nil
	card := dui.Box {
		width        = dui.grow(),
		padding      = dui.pad(16, 14),
		gap          = 12,
		radius       = 8,
		fill         = theme.SURFACE,
		border       = theme.LINE,
		border_width = 1,
	}
	if dui.column(ui, card) {
		dk_label("This Mac", {variant = .Label, weight = .Medium, tone = .Secondary})
		if dui.row(ui, {width = dui.grow(), gap = 10, align = .Center}) {
			dot(theme.SUCCESS)
			dk_label(license.machine, {width = dui.grow()})
			remove_text := "Remove from this Mac"
			if busy {
				remove_text = "Removing…"
			}
			if dk_button(remove_text, height = 32) && !busy {
				license_run(.Remove, license)
			}
		}
		dk_text(
			"Works on up to 3 Macs. See all of them in Manage subscription.",
			{variant = .Label, tone = .Muted, width = dui.grow()},
		)
	}

	if license_ui.error != "" {
		dui.gap(dui_host.ui, 8, 0)
		dk_text(license_ui.error, {variant = .Label, tone = .Danger, width = dui.grow()})
	}

	dui.gap(dui_host.ui, 16, 0)
	if dui.row(ui, {width = dui.grow(), gap = 12}) {
		if dk_button("Manage subscription") {
			open_url(MANAGE_URL)
		}
		if dk_button("Done", .Inverse, width = dui.grow()) {
			done = true
		}
	}

	return done
}

@(private = "file")
about_pane :: proc() {
	ui := dui_host.ui
	if dui.row(ui, {gap = 14, align = .Center}) {
		dk_icon(.Logo, theme.WHITE, 40)
		if dui.column(ui, {gap = 2}) {
			dk_label(tprintf("Designobo %s", APP_VERSION), {variant = .Title, weight = .Heading})
			dk_label("A design canvas for your coding agent.", {tone = .Muted})
			dk_label(app_build_text(), {variant = .Label, tone = .Muted})
		}
	}

	dui.gap(dui_host.ui, 20, 0)
	update_card()

	dui.gap(dui_host.ui, 28, 0)
	dk_label("Open-source software", {variant = .Label, weight = .Medium, tone = .Secondary})
	dui.gap(dui_host.ui, 8, 0)
	list := dui.Box {
		width        = dui.grow(),
		radius       = 8,
		border       = theme.LINE,
		border_width = 1,
	}
	if dui.column(ui, list) {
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
	ui := dui_host.ui
	row := dui.Box {
		width   = dui.grow(),
		height  = dui.fixed(36),
		padding = dui.pad(14, 0),
		align   = .Center,
		border  = theme.LINE_SUBTLE,
		key     = u64(index),
	}
	if index > 0 {
		row.height = dui.fixed(36 + hairline())
		row.padding.top = hairline()
		row.border_sides = {
			top = hairline(),
		}
	}
	if dui.row(ui, row) {
		dk_label(credit.name, {width = dui.grow()})
		dk_label(credit.license, {tone = .Muted})
	}
}

@(private = "file")
status_line :: proc(color: Color, text: string) {
	ui := dui_host.ui
	if dui.row(ui, {gap = 8, align = .Center, height = dui.fixed(20)}) {
		dot(color)
		options := dk_text_options({variant = .Label, weight = .Semibold, color = color})
		options.nowrap = true
		options.role = .Status
		_ = dui.text(ui, text, options)
	}
	dui.gap(dui_host.ui, 8, 0)
}

@(private = "file")
dot :: proc(color: Color) {
	_ = dui.leaf(
		dui_host.ui,
		{width = dui.fixed(8), height = dui.fixed(8), radius = 4, fill = color},
	)
}

package designobo

import "app:look"
import "app:theme"
import "core:strings"
import "libs:dui"

// Settings, Shortcuts: every shortcut of the app, and the recorder that changes them. As in
// Raycast, the recorder shows the keys as they're pressed and saves them on its own after a moment.
// One that another command has waits for Replace instead.

@(private = "file")
RECORDER_SAVE_S :: 1.5

@(private = "file")
RECORDER_W :: 288

@(private = "file")
SHORTCUT_ROW_H :: 40

shortcuts_ui: struct {
	query:      strings.Builder,
	recording:  Command, // .None while the recorder is closed
	pressed:    Shortcut, // the last one pressed in it
	pressed_at: f64,
	resetting:  bool, // pressed is a default that another command has, not a key pressed
	focus:      bool, // the search field takes the keyboard once it's there
}

@(private = "file")
recorder_open :: proc(command: Command) {
	if !shortcuts.loaded && !shortcuts_load() do return
	shortcuts_ui.recording = command
	shortcuts_ui.pressed = {}
	shortcuts_ui.resetting = false
}

// Puts back command's default shortcuts. The recorder asks first about one that another has.
@(private = "file")
reset_ask :: proc(command: Command) {
	if !shortcuts.loaded && !shortcuts_load() do return
	for shortcut in COMMANDS[command].keys {
		owner := shortcut_command(shortcut)
		if owner == .None || owner == command do continue

		recorder_open(command)
		shortcuts_ui.pressed = shortcut
		shortcuts_ui.resetting = true
		return
	}

	shortcut_reset(command)
}

@(private = "file")
recorder_close :: proc() {
	shortcuts_ui.recording = .None
}

@(private = "file")
recorder_save :: proc() {
	command := shortcuts_ui.recording
	if shortcuts_ui.pressed.key == .None {
		recorder_close()
		return
	}

	if shortcuts_ui.resetting {
		// The second default can be another command's too: that one is asked about next.
		second := COMMANDS[command].keys[1]
		owner := shortcut_command(second)
		if shortcuts_ui.pressed != second && owner != .None && owner != command {
			shortcuts_ui.pressed = second
			return
		}

		shortcut_reset(command)
		recorder_close()
		return
	}

	problem, _ := shortcut_problem(command, shortcuts_ui.pressed)
	if problem != .None && problem != .Taken do return

	// Pressing one it already has keeps the other too.
	if shortcut_command(shortcuts_ui.pressed) != command {
		shortcut_set(command, {shortcuts_ui.pressed, {}})
	}
	recorder_close()
}

// The recorder takes every key while it's open.
shortcut_recorder_keys :: proc() {
	for &event in dui_host.ui.events {
		if shortcuts_ui.recording == .None do return
		if event.handled do continue

		if event.kind == .Text do event.handled = true
		if event.kind != .Key do continue

		event.handled = true
		if event.repeat do continue

		pressed := shortcut_of_event(event)
		switch pressed {
		case {{}, .Escape}:
			recorder_close()
		case {{}, .Enter}:
			recorder_save()
		case {{}, .Backspace}:
			shortcut_set(shortcuts_ui.recording, {})
			recorder_close()
		case:
			shortcuts_ui.pressed = pressed
			shortcuts_ui.pressed_at = clock.time
			shortcuts_ui.resetting = false
		}
	}
}

shortcuts_pane :: proc() {
	ui := dui_host.ui
	if dui.row(ui, {width = dui.grow(), gap = 8, align = .Center}) {
		style := dk_field_style(36, 12)
		style.gap = 8
		search := dui.Field {
			label       = "Search shortcuts",
			placeholder = "Search by name or keys",
			width       = dui.grow(),
			style       = style,
			id          = dui.make_id(ui, #location()),
		}
		if shortcuts_ui.focus {
			dui.focus(ui, search.id)
			shortcuts_ui.focus = false
		}
		_ = dui.field_begin(ui, &shortcuts_ui.query, search)
		dk_icon(.Search, theme.MUTED, 14)
		dui.field_text(ui)
		dui.field_end(ui)

		if shortcuts_any_changed() {
			if dk_button("Reset all", .Ghost) do shortcuts_reset_all()
		}
	}
	dui.gap(ui, 8, 0)

	list := dui.Box {
		width = dui.grow(),
		height = dui.grow(),
		padding = {bottom = 32},
	}
	if dui.scroll(ui, list) {
		found := false
		for section in Shortcut_Section {
			if shortcut_section(section) do found = true
		}
		if !found {
			dui.gap(ui, 16, 0)
			dk_text("Nothing matches.", {tone = .Muted})
		}
	}
}

@(private = "file")
shortcut_section :: proc(section: Shortcut_Section) -> bool {
	ui := dui_host.ui
	query := strings.to_string(shortcuts_ui.query)

	commands := make([dynamic]Command, tick_alloc())
	for info, command in COMMANDS {
		if command == .None || info.section != section do continue

		keys := shortcuts.keys[command]
		if shortcut_matches(query, info.name, keys[:]) do append(&commands, command)
	}

	fixed_ones := make([dynamic]Fixed_Shortcut, tick_alloc())
	for fixed in FIXED_SHORTCUTS {
		if fixed.section != section do continue
		if shortcut_matches(query, fixed.name, fixed.keys) do append(&fixed_ones, fixed)
	}

	if len(commands) + len(fixed_ones) == 0 do return false

	heading := dui.Box {
		height = dui.fixed(40),
		padding = {bottom = 8},
		justify = .End,
		key = u64(section),
	}
	if dui.column(ui, heading) {
		title := ""
		switch section {
		case .General:
			title = "General"
		case .View:
			title = "View"
		case .Edit:
			title = "Edit"
		}
		dk_label(title, {variant = .Label, weight = .Medium, tone = .Secondary})
	}

	rows := dui.Box {
		width        = dui.grow(),
		radius       = theme.RADIUS_LG,
		border       = theme.LINE,
		border_width = 1,
		key          = u64(section),
	}
	if dui.column(ui, rows) {
		for command, i in commands {
			command_row(command, i == 0)
		}
		for fixed, i in fixed_ones {
			fixed_row(fixed, len(commands) + i)
		}
	}

	return true
}

@(private = "file")
shortcut_row_box :: proc(first: bool) -> dui.Box {
	row := dui.Box {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(SHORTCUT_ROW_H),
		padding = {left = 14, right = 6},
		gap = 4,
		align = .Center,
		border = theme.LINE_SUBTLE,
	}
	if !first {
		row.height = dui.fixed(SHORTCUT_ROW_H + hairline())
		row.padding.top = hairline()
		row.border_sides = {
			top = hairline(),
		}
	}
	return row
}

@(private = "file")
command_row :: proc(command: Command, first: bool) {
	ui := dui_host.ui
	info := COMMANDS[command]
	keys := shortcuts.keys[command]
	recording := shortcuts_ui.recording == command

	row_id := dui.make_id(ui, #location(), u64(command))
	previous, was_drawn := dui.prev_get(ui, row_id)
	hovered := was_drawn && dui.rect_contains(previous.rect, dui.pointer_pos(ui))
	hovered &&= shortcuts_ui.recording == .None

	dui.enter_node(ui, row_id, shortcut_row_box(first))
	dk_label(info.name, {width = dui.grow()})

	if shortcut_changed(command) {
		default_text := strings.concatenate(shortcut_caps(info.keys[0]), tick_alloc())
		reset_tip := tprintf("Reset to %s", default_text)
		if dk_icon_button(.Reset, reset_tip, size = 28, key = int(command)) {
			reset_ask(command)
		}
	}
	if hovered && keys[0].key != .None {
		if dk_icon_button(.Close, "Remove shortcut", size = 28, key = int(command)) {
			shortcut_set(command, {})
		}
	}

	button_id := dui.make_id(ui, #location(), u64(command))
	result := dui.interact(ui, button_id)
	if result.clicked do recorder_open(command)

	button := dui.Box {
		dir = .Row,
		height = dui.fixed(28),
		padding = dui.pad(4, 0),
		gap = 8,
		align = .Center,
		radius = theme.RADIUS_MD,
		border_width = 1,
		hover = {fill = theme.FILL, border = theme.LINE_STRONG},
		clickable = true,
		cursor = .Pointer,
		focusable = true,
		role = .Button,
		label = tprintf("Record the shortcut of %s", info.name),
	}
	if recording {
		button.border = theme.ACCENT
		button.hover.border = theme.ACCENT
	}
	dui.enter_node(ui, button_id, button)
	if keys[0].key == .None {
		tone := look.Tone.Muted
		if result.hovered || recording do tone = .Ink
		if dui.row(ui, {padding = dui.pad(4, 0)}) {
			dk_label("Record shortcut", {variant = .Label, tone = tone})
		}
	}
	for shortcut, i in keys {
		if shortcut.key != .None do key_caps(shortcut_caps(shortcut), i)
	}
	dui.leave(ui)
	dui.leave(ui)

	if recording do shortcut_recorder(button_id)
}

@(private = "file")
fixed_row :: proc(fixed: Fixed_Shortcut, index: int) {
	ui := dui_host.ui
	row := shortcut_row_box(index == 0)
	row.padding.right = 11
	row.gap = 6
	row.key = u64(index)
	if dui.row(ui, row) {
		dk_label(fixed.name, {width = dui.grow()})
		if fixed.before != "" {
			dk_label(fixed.before, {variant = .Label, tone = .Muted})
		}
		key_caps(fixed.caps, 0, fixed = true)
	}
}

// Faint outlines for the ones that can't be changed.
@(private = "file")
key_caps :: proc(caps: []string, key: int, fixed := false) {
	ui := dui_host.ui
	if dui.row(ui, {gap = 3, align = .Center, key = u64(key)}) {
		for cap_text, i in caps {
			cap_box := dui.Box {
				height  = dui.fixed(20),
				width   = dui.fit(20),
				padding = dui.pad(5, 0),
				radius  = theme.RADIUS_SM,
				fill    = theme.FILL_STRONG,
				align   = .Center,
				justify = .Center,
				key     = u64(i),
			}
			tone := look.Tone.Ink
			if fixed {
				cap_box.fill = {}
				cap_box.border = theme.LINE
				cap_box.border_width = 1
				tone = .Muted
			}
			if dui.row(ui, cap_box) {
				dk_keys(cap_text, {variant = .Label, tone = tone})
			}
		}
	}
}

@(private = "file")
shortcut_recorder :: proc(anchor: dui.Id) {
	ui := dui_host.ui
	command := shortcuts_ui.recording
	pressed := shortcuts_ui.pressed
	problem, owner := shortcut_problem(command, pressed)
	ready := pressed.key != .None && problem == .None

	held_s := clock.time - shortcuts_ui.pressed_at
	if ready && held_s >= RECORDER_SAVE_S {
		recorder_save()
		return
	}
	if ready do clock.animating = true

	style := new_clone(ui.styles.popover, tick_alloc())
	style.surface.padding = {}
	style.gap = 0
	options := dui.Popover {
		width  = dui.fixed(RECORDER_W),
		side   = .Bottom,
		align  = .End,
		anchor = anchor,
		label  = "Shortcut recorder",
		style  = style,
	}
	open := true
	if dui.popover(ui, &open, options) {
		body := dui.Box {
			width = dui.grow(),
			padding = {left = 16, right = 16, top = 20, bottom = 14},
			align = .Center,
		}
		if dui.column(ui, body) {
			recorder_caps(pressed, pressed.key != .None && !ready)
			dui.gap(ui, 14, 0)

			message := "Press the new shortcut"
			tone := look.Tone.Secondary
			if ready do message = COMMANDS[command].name
			if pressed.key != .None && !ready {
				tone = .Danger
				switch problem {
				case .Needs_Modifier:
					message = "Add ⌘ or ⌃ to it"
				case .System:
					message = "macOS uses it"
				case .Fixed:
					message = tprintf("“%s” always has it", owner)
				case .Taken:
					message = tprintf("“%s” has it", owner)
				case .None:
				}
			}
			dk_text(message, {weight = .Medium, tone = tone, align = .Center, width = dui.grow()})

			dui.gap(ui, 12, 0)
			track := dui.Box {
				dir    = .Row,
				width  = dui.grow(),
				height = dui.fixed(2),
				radius = 1,
			}
			if ready do track.fill = theme.FILL_STRONG
			if dui.row(ui, track) {
				if ready {
					// Fills up until it saves.
					bar := dui.Box {
						width  = dui.fixed(f32(held_s / RECORDER_SAVE_S) * (RECORDER_W - 34)),
						height = dui.fixed(2),
						radius = 1,
						fill   = theme.ACCENT,
					}
					_ = dui.leaf(ui, bar)
				}
			}

			if pressed.key != .None && problem == .Taken {
				dui.gap(ui, 12, 0)
				if dk_button("Replace", height = 32, width = dui.grow()) {
					recorder_save()
				}
			}

			dui.gap(ui, 12, 0)
			if dui.row(ui, {gap = 14, align = .Center}) {
				if ready || (pressed.key != .None && problem == .Taken) {
					recorder_hint("Enter", "Save")
				}
				recorder_hint("Delete", "Remove")
				recorder_hint("Esc", "Cancel")
			}
		}
	}

	if !open do recorder_close()
}

@(private = "file")
recorder_hint :: proc(key, action: string) {
	ui := dui_host.ui
	if dui.row(ui, {gap = 5, align = .Center, key = u64(len(action))}) {
		dk_label(key, {variant = .Label, tone = .Secondary})
		dk_label(action, {variant = .Label, tone = .Muted})
	}
}

// What was pressed, or the modifiers held so far.
@(private = "file")
recorder_caps :: proc(pressed: Shortcut, wrong: bool) {
	ui := dui_host.ui
	caps := shortcut_caps(pressed)
	if pressed.key == .None {
		held := mods_caps(ui.mods)
		caps = held[:]
	}

	waiting := len(caps) == 0
	if waiting do caps = {"⌘", "K"}

	if dui.row(ui, {gap = 6, align = .Center}) {
		for cap_text, i in caps {
			cap_box := dui.Box {
				height       = dui.fixed(36),
				width        = dui.fit(36),
				padding      = dui.pad(10, 0),
				radius       = theme.RADIUS_LG,
				fill         = theme.FILL_STRONG,
				border       = theme.LINE_STRONG,
				border_width = 1,
				align        = .Center,
				justify      = .Center,
				key          = u64(i),
			}
			tone := look.Tone.Ink
			if wrong {
				cap_box.border = theme.DANGER
				tone = .Danger
			}
			if waiting {
				cap_box.fill = {}
				cap_box.border = theme.LINE
				tone = .Faint
			}
			if dui.row(ui, cap_box) {
				dk_keys(cap_text, {weight = .Semibold, tone = tone}, 16)
			}
		}
	}
}

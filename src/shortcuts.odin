package designobo

import "app:db"
import "core:fmt"
import "core:strings"
import "libs:dui"

// Every shortcut of the app in one table. The ones of a Command can be changed in Settings
// (shortcuts_ui.odin) and are kept in the "shortcuts" pref, only those that differ from the
// default. Fixed ones are the system's or the canvas's own keys: they're listed there too, and no
// command can take them.

Shortcut :: struct {
	mods: dui.Mods,
	key:  dui.Key, // .None for no shortcut
}

// The pref names them, so renaming one forgets its shortcut.
Command :: enum {
	None,
	Search,
	Search_Frames,
	Back,
	Forward,
	Settings,
	Shortcuts,
	Move_Tool,
	Hand_Tool,
	Note_Tool,
	Focus,
	Sidebar,
	Zoom_In,
	Zoom_Out,
	Zoom_Fit,
	Zoom_Selection,
	Zoom_100,
	Performance,
	Duplicate,
}

Shortcut_Section :: enum {
	General,
	View,
	Edit,
}

// A command's shortcuts: a second one only comes by default.
Shortcut_Keys :: [2]Shortcut

Command_Info :: struct {
	section: Shortcut_Section,
	name:    string,
	keys:    Shortcut_Keys,
	canvas:  bool, // only while the canvas has the keyboard, so a letter alone will do
}

@(rodata)
COMMANDS := [Command]Command_Info {
	.None           = {},
	.Search         = {.General, "Search projects, pages and notes", {{{.Cmd}, .K}, {}}, false},
	.Search_Frames  = {.General, "Search frames", {{{.Cmd}, .F}, {}}, false},
	.Back           = {.General, "Back", {{{.Cmd}, .Left_Bracket}, {}}, false},
	.Forward        = {.General, "Forward", {{{.Cmd}, .Right_Bracket}, {}}, false},
	.Settings       = {.General, "Settings", {{{.Cmd}, .Comma}, {}}, false},
	.Shortcuts      = {.General, "Keyboard shortcuts", {{{.Cmd}, .Slash}, {}}, false},
	.Move_Tool      = {.View, "Move tool", {{{}, .V}, {}}, true},
	.Hand_Tool      = {.View, "Hand tool", {{{}, .H}, {}}, true},
	.Note_Tool      = {.View, "Note tool", {{{}, .T}, {}}, true},
	.Focus          = {.View, "Focus: hide the panels", {{{}, .F}, {}}, true},
	.Sidebar        = {.View, "Show or hide the sidebar", {{{.Cmd}, .B}, {}}, true},
	.Zoom_In        = {.View, "Zoom in", {{{.Cmd}, .Equals}, {}}, true},
	.Zoom_Out       = {.View, "Zoom out", {{{.Cmd}, .Minus}, {}}, true},
	.Zoom_Fit       = {.View, "Zoom to fit", {{{.Shift}, .N1}, {{.Cmd}, .N0}}, true},
	.Zoom_Selection = {.View, "Zoom to selection", {{{.Shift}, .N2}, {}}, true},
	.Zoom_100       = {.View, "Zoom to 100%", {{{.Shift}, .N0}, {}}, true},
	.Performance    = {.View, "Performance overlay", {{{.Ctrl}, .F}, {}}, false},
	.Duplicate      = {.Edit, "Duplicate", {{{.Cmd}, .D}, {}}, true},
}

Fixed_Shortcut :: struct {
	section: Shortcut_Section,
	name:    string,
	before:  string, // written before the caps
	caps:    []string,
	keys:    []Shortcut, // what no command can take
}

@(rodata)
FIXED_SHORTCUTS := [?]Fixed_Shortcut {
	{.General, "Close", "", {"⌘", "W"}, {{{.Cmd}, .W}}},
	{.View, "Pan", "Hold", {"Space"}, {{{}, .Space}}},
	{.View, "Measure distances", "Hold", {"⌥"}, {}},
	{.Edit, "Undo", "", {"⌘", "Z"}, {{{.Cmd}, .Z}}},
	{.Edit, "Redo", "", {"⇧", "⌘", "Z"}, {{{.Cmd, .Shift}, .Z}}},
	{.Edit, "Cut", "", {"⌘", "X"}, {{{.Cmd}, .X}}},
	{.Edit, "Copy", "", {"⌘", "C"}, {{{.Cmd}, .C}}},
	{.Edit, "Paste", "", {"⌘", "V"}, {{{.Cmd}, .V}}},
	{.Edit, "Select all frames", "", {"⌘", "A"}, {{{.Cmd}, .A}}},
	{.Edit, "Delete", "", {"Delete"}, {{{}, .Backspace}, {{}, .Delete}}},
	{.Edit, "Edit the text, or select what's inside", "", {"Enter"}, {{{}, .Enter}}},
	{.Edit, "Select the parent, or nothing", "", {"Esc"}, {{{}, .Escape}}},
	{.Edit, "Select the next layer", "", {"Tab"}, {{{}, .Tab}}},
	{.Edit, "Select the previous layer", "", {"⇧", "Tab"}, {{{.Shift}, .Tab}}},
	{
		.Edit,
		"Move by 1 px",
		"",
		{"←", "↑", "↓", "→"},
		{{{}, .Left}, {{}, .Up}, {{}, .Down}, {{}, .Right}},
	},
	{
		.Edit,
		"Move by 10 px",
		"",
		{"⇧", "←", "↑", "↓", "→"},
		{{{.Shift}, .Left}, {{.Shift}, .Up}, {{.Shift}, .Down}, {{.Shift}, .Right}},
	},
}

// macOS takes these before the app, or people expect it to.
@(private = "file", rodata)
SYSTEM_SHORTCUTS := [?]Shortcut {
	{{.Cmd}, .Q},
	{{.Cmd}, .H},
	{{.Cmd, .Alt}, .H},
	{{.Cmd}, .M},
	{{.Cmd}, .Tab},
	{{.Cmd}, .Space},
	{{.Cmd, .Ctrl}, .F},
	{{.Cmd, .Ctrl}, .Space},
	{{.Cmd, .Ctrl}, .Q},
}

@(private = "file")
SHORTCUTS_PREF :: "shortcuts"

shortcuts: struct {
	keys:    [Command]Shortcut_Keys,
	loaded:  bool,
	unknown: string,
	mem:     Swap,
}

shortcuts_load :: proc() -> bool {
	for info, command in COMMANDS {
		shortcuts.keys[command] = info.keys
	}

	changed: bit_set[Command]
	saved, err := db.pref_get(SHORTCUTS_PREF, tick_alloc())
	shortcuts.loaded = err == nil
	if !db_saved(err, "Can't read the shortcuts") do return false

	unknown := strings.builder_make(swap(&shortcuts.mem))
	for line in strings.split_lines(saved, tick_alloc()) {
		name, _, keys_text := strings.partition(line, "=")
		command := command_named(name)
		if command == .None {
			if line != "" do fmt.sbprintf(&unknown, "%s\n", line)
			continue
		}

		keys: Shortcut_Keys
		for key_text, i in strings.split(keys_text, " ", tick_alloc()) {
			if i < len(keys) do keys[i] = shortcut_parse(key_text)
		}
		shortcuts.keys[command] = keys
		changed += {command}
	}

	// A default newer than the user's own shortcuts doesn't take a key from them.
	for command in changed {
		for shortcut in shortcuts.keys[command] {
			for &keys, other in shortcuts.keys {
				if other not_in changed do shortcut_drop(&keys, shortcut)
			}
		}
	}
	shortcuts.unknown = strings.to_string(unknown)
	return true
}

@(private = "file")
shortcuts_save :: proc() {
	saved := strings.builder_make(tick_alloc())
	strings.write_string(&saved, shortcuts.unknown)
	for keys, command in shortcuts.keys {
		if !shortcut_changed(command) do continue

		fmt.sbprintf(&saved, "%v=", command)
		for shortcut, i in keys {
			if shortcut.key == .None do continue

			if i > 0 do strings.write_string(&saved, " ")
			shortcut_write(&saved, shortcut)
		}
		strings.write_string(&saved, "\n")
	}

	db_saved(db.pref_set(SHORTCUTS_PREF, strings.to_string(saved)), "Can't save the shortcuts")
}

@(private = "file")
command_named :: proc(name: string) -> Command {
	for command in Command {
		if fmt.tprint(command) == name do return command
	}

	return .None
}

// "ctrl+shift+left_bracket", as the pref keeps it.
@(private = "file")
shortcut_write :: proc(out: ^strings.Builder, shortcut: Shortcut) {
	if .Ctrl in shortcut.mods do strings.write_string(out, "ctrl+")
	if .Alt in shortcut.mods do strings.write_string(out, "alt+")
	if .Shift in shortcut.mods do strings.write_string(out, "shift+")
	if .Cmd in shortcut.mods do strings.write_string(out, "cmd+")
	strings.write_string(out, strings.to_lower(fmt.tprint(shortcut.key), tick_alloc()))
}

@(private = "file")
shortcut_parse :: proc(text: string) -> Shortcut {
	shortcut: Shortcut
	for part in strings.split(text, "+", tick_alloc()) {
		switch part {
		case "ctrl":
			shortcut.mods += {.Ctrl}
		case "alt":
			shortcut.mods += {.Alt}
		case "shift":
			shortcut.mods += {.Shift}
		case "cmd":
			shortcut.mods += {.Cmd}
		case:
			for key in dui.Key {
				if strings.equal_fold(fmt.tprint(key), part) do shortcut.key = key
			}
		}
	}

	if shortcut.key == .None do return {}

	return shortcut
}

shortcut_changed :: proc(command: Command) -> bool {
	return shortcuts.keys[command] != COMMANDS[command].keys
}

// Whether query finds something of that name and shortcut: by its words, or by keys ("cmd d", "⌘D").
shortcut_matches :: proc(query, name: string, shortcut_list: []Shortcut) -> bool {
	found_in := strings.builder_make(tick_alloc())
	strings.write_string(&found_in, name)
	for shortcut in shortcut_list {
		if shortcut.key == .None do continue

		strings.write_string(&found_in, " ")
		shortcut_write(&found_in, shortcut)
		strings.write_string(&found_in, " ")
		strings.write_string(&found_in, strings.concatenate(shortcut_caps(shortcut), tick_alloc()))
	}

	text := strings.to_lower(strings.to_string(found_in), tick_alloc())
	for word in strings.fields(strings.to_lower(query, tick_alloc()), tick_alloc()) {
		if !strings.contains(text, word) do return false
	}

	return true
}

shortcuts_any_changed :: proc() -> bool {
	for command in Command {
		if shortcut_changed(command) do return true
	}

	return false
}

// Takes shortcut out of keys, the one after it moving up.
@(private = "file")
shortcut_drop :: proc(keys: ^Shortcut_Keys, shortcut: Shortcut) {
	if shortcut.key == .None do return

	if keys[1] == shortcut do keys[1] = {}
	if keys[0] == shortcut {
		keys[0] = keys[1]
		keys[1] = {}
	}
}

// Gives command its shortcuts, or none. Commands that had one of them lose it.
shortcut_set :: proc(command: Command, keys: Shortcut_Keys) {
	if !shortcuts.loaded && !shortcuts_load() do return
	for shortcut in keys {
		for &other_keys, other in shortcuts.keys {
			if other != command do shortcut_drop(&other_keys, shortcut)
		}
	}

	shortcuts.keys[command] = keys
	shortcuts_save()
}

shortcut_reset :: proc(command: Command) {
	shortcut_set(command, COMMANDS[command].keys)
}

shortcuts_reset_all :: proc() {
	if !shortcuts.loaded && !shortcuts_load() do return
	// An explicit Reset all also clears commands from other versions.
	shortcuts.unknown = ""
	for info, command in COMMANDS {
		shortcuts.keys[command] = info.keys
	}
	shortcuts_save()
}

Shortcut_Problem :: enum {
	None,
	Needs_Modifier,
	System, // macOS has it
	Fixed, // one of FIXED_SHORTCUTS has it
	Taken, // another command has it, and can lose it
}

// What stands in the way of giving shortcut to command, and the name of what has it.
shortcut_problem :: proc(command: Command, shortcut: Shortcut) -> (Shortcut_Problem, string) {
	for system_shortcut in SYSTEM_SHORTCUTS {
		if system_shortcut == shortcut do return .System, "macOS"
	}

	for fixed in FIXED_SHORTCUTS {
		for fixed_shortcut in fixed.keys {
			if fixed_shortcut == shortcut do return .Fixed, fixed.name
		}
	}

	if !COMMANDS[command].canvas && shortcut.mods & {.Cmd, .Ctrl} == {} {
		return .Needs_Modifier, ""
	}

	owner := shortcut_command(shortcut)
	if owner != .None && owner != command {
		return .Taken, COMMANDS[owner].name
	}

	return .None, ""
}

// Shift doesn't count with =, so ⌘+ works with and without it.
shortcut_of_event :: proc(event: dui.Event) -> Shortcut {
	shortcut := Shortcut{event.mods, event.key}
	if event.key == .Equals do shortcut.mods -= {.Shift}
	return shortcut
}

// The command a shortcut runs.
shortcut_command :: proc(shortcut: Shortcut) -> Command {
	if shortcut.key == .None do return .None

	for keys, command in shortcuts.keys {
		if keys[0] == shortcut || keys[1] == shortcut {
			return command
		}
	}

	return .None
}

// Whether command's shortcut was pressed, for the app at large (see take_key).
take_shortcut :: proc(command: Command) -> bool {
	for shortcut in shortcuts.keys[command] {
		if shortcut.key != .None && take_key(shortcut.key, shortcut.mods) {
			return true
		}
	}

	return false
}

// The same for what's in a layer of its own, which take_shortcut doesn't reach.
shortcut_pressed :: proc(command: Command) -> bool {
	for shortcut in shortcuts.keys[command] {
		if shortcut.key != .None && dui.key_pressed(dui_host.ui, shortcut.key, shortcut.mods) {
			return true
		}
	}

	return false
}

// "⇧⌘F", or "" when command has no shortcut.
shortcut_text :: proc(command: Command) -> string {
	shortcut := shortcuts.keys[command][0]
	return strings.concatenate(shortcut_caps(shortcut), tick_alloc())
}

// A tooltip with command's shortcut after it, as dk_icon_button splits them.
shortcut_tip :: proc(tip: string, command: Command) -> string {
	keys := shortcut_text(command)
	if keys == "" do return tip

	return tprintf("%s  %s", tip, keys)
}

// A key cap per key, in the order macOS writes them.
shortcut_caps :: proc(shortcut: Shortcut) -> []string {
	caps := mods_caps(shortcut.mods)
	if shortcut.key != .None {
		append(&caps, key_cap(shortcut.key))
	}

	return caps[:]
}

mods_caps :: proc(mods: dui.Mods) -> [dynamic]string {
	caps := make([dynamic]string, tick_alloc())
	if .Ctrl in mods do append(&caps, "⌃")
	if .Alt in mods do append(&caps, "⌥")
	if .Shift in mods do append(&caps, "⇧")
	if .Cmd in mods do append(&caps, "⌘")
	return caps
}

@(private = "file")
key_cap :: proc(key: dui.Key) -> string {
	#partial switch key {
	case .N0 ..= .N9:
		return tprintf("%d", int(key) - int(dui.Key.N0))
	case .Escape:
		return "Esc"
	case .Left:
		return "←"
	case .Right:
		return "→"
	case .Up:
		return "↑"
	case .Down:
		return "↓"
	case .Page_Up:
		return "Page Up"
	case .Page_Down:
		return "Page Down"
	case .Comma:
		return ","
	case .Period:
		return "."
	case .Slash:
		return "/"
	case .Minus:
		return "-"
	case .Equals:
		return "+"
	case .Left_Bracket:
		return "["
	case .Right_Bracket:
		return "]"
	}

	return tprintf("%v", key)
}

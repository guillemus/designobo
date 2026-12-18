package dui

import "core:strings"

// Commands of the standard menu bar that the app carries out. On macOS they sit in the native
// File and Edit menus, enabled only while the app asks for them each frame.
App_Command :: enum u8 {
	New,
	Open,
	Save,
	Save_As,
	Print,
	Settings,
	Find,
	Find_Next,
	Find_Previous,
}

App_Commands :: bit_set[App_Command;u16]

@(private)
APP_COMMAND_KEYS := [App_Command]struct {
	key:   Key,
	shift: bool,
} {
	.New           = {.N, false},
	.Open          = {.O, false},
	.Save          = {.S, false},
	.Save_As       = {.S, true},
	.Print         = {.P, false},
	.Settings      = {.Comma, false},
	.Find          = {.F, false},
	.Find_Next     = {.G, false},
	.Find_Previous = {.G, true},
}

@(private)
MAX_HELP_ITEMS :: 8

@(private)
App_Menu :: struct {
	handled:         App_Commands,
	next:            App_Commands,
	picked:          App_Commands,
	picked_now:      App_Commands,
	help:            [dynamic]string,
	help_next:       [dynamic]string,
	help_picked:     string,
	help_now:        string,
	changed:         bool,
	edit:            Edit_Caps,
	edit_next:       Edit_Caps,
	// The window toolbar's items, shown by the host's native toolbar when it has one.
	native_toolbar:  bool,
	toolbar:         [dynamic]Native_Toolbar_Item,
	toolbar_next:    [dynamic]Native_Toolbar_Item,
	toolbar_picked:  int,
	toolbar_changed: bool,
}

@(private)
Native_Toolbar_Item :: struct {
	label:    string,
	disabled: bool,
	index:    int,
}

// What the focused widget can do with the Edit menu, for validating its items.
Edit_Caps :: struct {
	text:      bool,
	editable:  bool,
	selection: bool,
	undo:      bool,
	redo:      bool,
	typing:    bool,
}

// True in the frame the user picks the command from the menu bar or presses its shortcut.
app_command :: proc(ui: ^UI, command: App_Command) -> bool {
	menu := &ui.app_menu

	// A modal dialog blocks the window's commands, as a sheet does.
	if command != .Settings && has_modal_layer(ui) {
		return false
	}

	menu.next += {command}
	if command in menu.picked_now {
		menu.picked_now -= {command}
		return true
	}

	keys := APP_COMMAND_KEYS[command]
	mods: Mods = {primary_mod(ui)}
	if keys.shift do mods += {.Shift}

	return key_pressed(ui, keys.key, mods)
}

// An item the app adds to the Help menu; true in the frame it is picked.
help_item :: proc(ui: ^UI, label: string) -> bool {
	menu := &ui.app_menu

	if len(menu.help_next) < MAX_HELP_ITEMS {
		append(&menu.help_next, strings.clone(label, ui.temp))
	}

	if menu.help_now != "" && menu.help_now == label {
		delete(menu.help_now, ui.allocator)
		menu.help_now = ""
		return true
	}

	return false
}

@(private)
app_menu_begin :: proc(ui: ^UI) {
	menu := &ui.app_menu
	menu.picked_now = menu.picked
	menu.picked = {}

	if menu.help_picked != "" {
		delete(menu.help_now, ui.allocator)
		menu.help_now = menu.help_picked
		menu.help_picked = ""
	}

	menu.next = {}
	menu.edit_next = {}

	if menu.help_next == nil {
		menu.help_next = make([dynamic]string, 0, MAX_HELP_ITEMS, ui.allocator)
	}
	clear(&menu.help_next)

	if menu.toolbar_next == nil {
		menu.toolbar_next = make([dynamic]Native_Toolbar_Item, ui.allocator)
	}
	clear(&menu.toolbar_next)
}

@(private)
app_menu_end :: proc(ui: ^UI) {
	menu := &ui.app_menu
	menu.handled = menu.next
	menu.edit = menu.edit_next
	// A pick lives for one frame: an item the app no longer shows drops it.
	delete(menu.help_now, ui.allocator)
	menu.help_now = ""
	menu.toolbar_picked = 0
	app_menu_end_toolbar(ui)

	same := len(menu.help) == len(menu.help_next)
	for label, label_idx in menu.help_next {
		if same && menu.help[label_idx] != label {
			same = false
		}
	}
	if same do return

	for label in menu.help {
		delete(label, ui.allocator)
	}
	clear(&menu.help)
	for label in menu.help_next {
		append(&menu.help, strings.clone(label, ui.allocator))
	}

	menu.changed = true
}

@(private)
app_menu_end_toolbar :: proc(ui: ^UI) {
	menu := &ui.app_menu
	same := len(menu.toolbar) == len(menu.toolbar_next)
	for item, item_idx in menu.toolbar_next {
		if same && menu.toolbar[item_idx].label != item.label {
			same = false
		}
	}

	if same {
		for item, item_idx in menu.toolbar_next {
			menu.toolbar[item_idx].disabled = item.disabled
		}
		return
	}

	for item in menu.toolbar {
		delete(item.label, ui.allocator)
	}
	clear(&menu.toolbar)
	for item in menu.toolbar_next {
		kept := item
		kept.label = strings.clone(item.label, ui.allocator)
		append(&menu.toolbar, kept)
	}

	menu.toolbar_changed = true
}

@(private)
app_menu_destroy :: proc(ui: ^UI) {
	menu := &ui.app_menu
	for item in menu.toolbar {
		delete(item.label, ui.allocator)
	}
	delete(menu.toolbar)
	delete(menu.toolbar_next)
	for label in menu.help {
		delete(label, ui.allocator)
	}
	delete(menu.help)
	delete(menu.help_next)
	delete(menu.help_now, ui.allocator)
	delete(menu.help_picked, ui.allocator)
}

// Called by the host when the user picks an item of the native menu bar.
@(private)
app_menu_pick :: proc(ui: ^UI, command: App_Command) {
	ui.app_menu.picked += {command}
	ui.dirty = true
}

@(private)
app_menu_pick_help :: proc(ui: ^UI, label: string) {
	delete(ui.app_menu.help_picked, ui.allocator)
	ui.app_menu.help_picked = strings.clone(label, ui.allocator)
	ui.dirty = true
}

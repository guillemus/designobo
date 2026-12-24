#+build !js
#+private
package dui

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import sdl "libs/sdl3"
import AK "vendor:darwin/AppKit"

@(private = "file")
send :: intrinsics.objc_send

// Tags of the menu bar items dui answers; App_Command values come first.
@(private = "file")
Bar_Action :: enum NS.Integer {
	Undo = 100,
	Redo,
	Cut,
	Copy,
	Paste,
	Paste_Match,
	Delete,
	Select_All,
	Close,
	Minimize,
	Zoom,
	Full_Screen,
	Toolbar_Shown,
	Customize_Toolbar,
	Help = 200,
}

NATIVE_TOOLBAR :: true

@(private = "file")
Bar_Toolbar :: struct {
	toolbar: ^NS.Object,
	win:     ^Window,
}

@(private = "file")
bar: struct {
	toolbars:  [dynamic]Bar_Toolbar,
	win:       ^Window,
	first:     ^Window,
	windows:   ^NS.Object,
	target:    ^NS.Object,
	help:      ^NS.Object,
	help_base: int,
}

@(private = "file")
ns_text :: proc(text: string) -> ^NS.String {
	return NS.String.alloc()->initWithOdinString(text)->autorelease()
}

@(private = "file")
ns_cls :: proc(name: cstring) -> ^NS.Object {
	return (^NS.Object)(objc.objc_lookUpClass(name))
}

@(private = "file")
EVENT_KEY_DOWN :: 10
@(private = "file")
MASK_SHIFT :: 1 << 17
@(private = "file")
MASK_CONTROL :: 1 << 18
@(private = "file")
MASK_OPTION :: 1 << 19
@(private = "file")
MASK_COMMAND :: 1 << 20

@(private = "file")
bar_menu :: proc(title: string) -> ^NS.Object {
	menu := send(^NS.Object, ns_cls("NSMenu"), "alloc")
	return send(^NS.Object, menu, "initWithTitle:", ns_text(title))
}

// An item sent to dui's target when tag is set, else to the first responder with action.
@(private = "file")
add_item :: proc(
	menu: ^NS.Object,
	title, key: string,
	mask: NS.UInteger = MASK_COMMAND,
	tag: NS.Integer = -1,
	action: cstring = "duiMenu:",
) -> ^NS.Object {
	item := send(^NS.Object, ns_cls("NSMenuItem"), "alloc")
	item = send(
		^NS.Object,
		item,
		"initWithTitle:action:keyEquivalent:",
		ns_text(title),
		objc.sel_registerName(action),
		ns_text(key),
	)
	if key != "" {
		send(nil, item, "setKeyEquivalentModifierMask:", mask)
	}
	if tag >= 0 {
		send(nil, item, "setTag:", tag)
		send(nil, item, "setTarget:", bar.target)
	}
	send(nil, menu, "addItem:", item)
	send(nil, item, "release")
	return item
}

@(private = "file")
add_separator :: proc(menu: ^NS.Object) {
	separator := send(^NS.Object, ns_cls("NSMenuItem"), "separatorItem")
	send(nil, menu, "addItem:", separator)
}

@(private = "file")
add_submenu :: proc(parent: ^NS.Object, title: string) -> ^NS.Object {
	item := add_item(parent, title, "", 0, -1, "submenuAction:")
	send(nil, item, "setAction:", rawptr(nil))
	menu := bar_menu(title)
	send(nil, item, "setSubmenu:", menu)
	send(nil, menu, "release")
	return menu
}

@(private = "file")
add_top :: proc(main_menu: ^NS.Object, title: string) -> ^NS.Object {
	return add_submenu(main_menu, title)
}

@(private = "file")
command_tag :: proc(command: App_Command) -> NS.Integer {
	return NS.Integer(command)
}

@(private = "file")
action_tag :: proc(action: Bar_Action) -> NS.Integer {
	return NS.Integer(action)
}

// The standard macOS menu bar: SDL's App menu, then File, Edit, View, Window and Help.
menubar_install :: proc(win: ^Window) {
	if windowless do return

	bar.win = win
	bar.first = win
	bar_context = context
	app := (^NS.Object)(AK.Application_sharedApplication())
	main_menu := send(^NS.Object, app, "mainMenu")
	if main_menu == nil do return
	if bar.target != nil do return

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	class := objc.objc_allocateClassPair(objc.objc_lookUpClass("NSObject"), "DuiMenubarTarget", 0)
	objc.class_addMethod(
		class,
		objc.sel_registerName("duiMenu:"),
		objc.IMP(rawptr(on_menu)),
		"v@:@",
	)
	objc.class_addMethod(
		class,
		objc.sel_registerName("validateMenuItem:"),
		objc.IMP(rawptr(on_validate)),
		"c@:@",
	)
	objc.class_addMethod(
		class,
		objc.sel_registerName("duiToolbar:"),
		objc.IMP(rawptr(on_toolbar_item)),
		"v@:@",
	)
	objc.class_addMethod(
		class,
		objc.sel_registerName("validateToolbarItem:"),
		objc.IMP(rawptr(on_validate_toolbar_item)),
		"c@:@",
	)
	objc.class_addMethod(
		class,
		objc.sel_registerName("toolbarAllowedItemIdentifiers:"),
		objc.IMP(rawptr(on_toolbar_allowed)),
		"@@:@",
	)
	objc.class_addMethod(
		class,
		objc.sel_registerName("toolbarDefaultItemIdentifiers:"),
		objc.IMP(rawptr(on_toolbar_default)),
		"@@:@",
	)
	objc.class_addMethod(
		class,
		objc.sel_registerName("toolbar:itemForItemIdentifier:willBeInsertedIntoToolbar:"),
		objc.IMP(rawptr(on_toolbar_make_item)),
		"@@:@@c",
	)
	objc.objc_registerClassPair(class)
	bar.target = (^NS.Object)(objc.class_createInstance(class, 0))

	defaults := send(^NS.Object, ns_cls("NSUserDefaults"), "standardUserDefaults")
	send(nil, defaults, "setBool:forKey:", NS.BOOL(true), ns_text("NSDisabledDictationMenuItem"))
	send(
		nil,
		defaults,
		"setBool:forKey:",
		NS.BOOL(true),
		ns_text("NSDisabledCharacterPaletteMenuItem"),
	)
	send(
		nil,
		defaults,
		"setBool:forKey:",
		NS.BOOL(false),
		ns_text("NSFullScreenMenuItemEverywhere"),
	)

	for send(NS.Integer, main_menu, "numberOfItems") > 1 {
		send(nil, main_menu, "removeItemAtIndex:", NS.Integer(1))
	}

	file := add_top(main_menu, "File")
	add_item(file, "New", "n", MASK_COMMAND, command_tag(.New))
	add_item(file, "Open…", "o", MASK_COMMAND, command_tag(.Open))
	add_separator(file)
	add_item(file, "Close", "w", MASK_COMMAND, action_tag(.Close))
	add_item(file, "Save…", "s", MASK_COMMAND, command_tag(.Save))
	add_item(file, "Save As…", "s", MASK_COMMAND | MASK_SHIFT, command_tag(.Save_As))
	add_separator(file)
	add_item(file, "Print…", "p", MASK_COMMAND, command_tag(.Print))

	edit := add_top(main_menu, "Edit")
	add_item(edit, "Undo", "z", MASK_COMMAND, action_tag(.Undo))
	add_item(edit, "Redo", "z", MASK_COMMAND | MASK_SHIFT, action_tag(.Redo))
	add_separator(edit)
	add_item(edit, "Cut", "x", MASK_COMMAND, action_tag(.Cut))
	add_item(edit, "Copy", "c", MASK_COMMAND, action_tag(.Copy))
	add_item(edit, "Paste", "v", MASK_COMMAND, action_tag(.Paste))
	add_item(
		edit,
		"Paste and Match Style",
		"v",
		MASK_COMMAND | MASK_OPTION | MASK_SHIFT,
		action_tag(.Paste_Match),
	)
	add_item(edit, "Delete", "", 0, action_tag(.Delete))
	add_item(edit, "Select All", "a", MASK_COMMAND, action_tag(.Select_All))
	add_separator(edit)
	add_item(edit, "Find…", "f", MASK_COMMAND, command_tag(.Find))
	add_item(edit, "Find Next", "g", MASK_COMMAND, command_tag(.Find_Next))
	add_item(edit, "Find Previous", "g", MASK_COMMAND | MASK_SHIFT, command_tag(.Find_Previous))
	substitutions := add_submenu(edit, "Substitutions")
	add_item(substitutions, "Show Substitutions", "", 0, -1, "orderFrontSubstitutionsPanel:")
	add_item(substitutions, "Smart Quotes", "", 0, -1, "toggleAutomaticQuoteSubstitution:")
	add_item(substitutions, "Smart Dashes", "", 0, -1, "toggleAutomaticDashSubstitution:")
	transformations := add_submenu(edit, "Transformations")
	add_item(transformations, "Make Upper Case", "", 0, -1, "uppercaseWord:")
	add_item(transformations, "Make Lower Case", "", 0, -1, "lowercaseWord:")
	add_item(transformations, "Capitalize", "", 0, -1, "capitalizeWord:")
	add_separator(edit)
	add_item(edit, "Start Dictation…", "", 0, -1, "startDictation:")
	add_item(
		edit,
		"Emoji & Symbols",
		" ",
		MASK_COMMAND | MASK_CONTROL,
		-1,
		"orderFrontCharacterPalette:",
	)

	view := add_top(main_menu, "View")
	add_item(view, "Show Toolbar", "t", MASK_COMMAND | MASK_OPTION, action_tag(.Toolbar_Shown))
	add_item(view, "Customize Toolbar…", "", 0, action_tag(.Customize_Toolbar))
	add_separator(view)
	add_item(view, "Show Sidebar", "s", MASK_COMMAND | MASK_CONTROL, -1, "toggleSidebar:")
	add_item(view, "Enter Full Screen", "f", MASK_COMMAND | MASK_CONTROL, action_tag(.Full_Screen))

	window := add_top(main_menu, "Window")
	add_item(window, "Minimize", "m", MASK_COMMAND, action_tag(.Minimize))
	add_item(window, "Zoom", "", 0, action_tag(.Zoom))
	add_separator(window)
	add_item(window, "Bring All to Front", "", 0, -1, "arrangeInFront:")
	send(nil, app, "setWindowsMenu:", window)
	bar.windows = window

	bar.help = add_top(main_menu, "Help")
	// Without a help book, showHelp: only says that help isn't available.
	if has_help_book() {
		title := strings.clone_from_cstring(sdl.GetWindowTitle(win.window), context.temp_allocator)
		help_title := strings.concatenate({title, " Help"}, context.temp_allocator)
		add_item(bar.help, help_title, "?", MASK_COMMAND, -1, "showHelp:")
		bar.help_base = 1
	}
	send(nil, app, "setHelpMenu:", bar.help)
}

@(private = "file")
has_help_book :: proc() -> bool {
	bundle := send(^NS.Object, ns_cls("NSBundle"), "mainBundle")
	key := ns_text("CFBundleHelpBookName")
	return send(^NS.Object, bundle, "objectForInfoDictionaryKey:", key) != nil
}

// Puts the app's own Help items after the standard one when they changed, and checks the key
// window in the Window menu's list as dui sees it.
menubar_sync :: proc(win: ^Window) {
	ui := win.ui
	sync_window_check(win)
	if ui.app_menu.toolbar_changed && bar.target != nil {
		ui.app_menu.toolbar_changed = false
		sync_toolbar(win)
	}
	if bar.help == nil || bar.win != win || !ui.app_menu.changed {
		return
	}

	ui.app_menu.changed = false

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	for NS.Integer(bar.help_base) < send(NS.Integer, bar.help, "numberOfItems") {
		send(nil, bar.help, "removeItemAtIndex:", NS.Integer(bar.help_base))
	}
	if bar.help_base > 0 && len(ui.app_menu.help) > 0 {
		add_separator(bar.help)
	}
	for label, label_idx in ui.app_menu.help {
		add_item(bar.help, label, "", 0, action_tag(.Help) + NS.Integer(label_idx))
	}
}

@(private = "file")
sync_window_check :: proc(win: ^Window) {
	if bar.windows == nil do return

	props := sdl.GetWindowProperties(win.window)
	nswindow := (^NS.Object)(
		sdl.GetPointerProperty(props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil),
	)
	want := NS.Integer(0)
	if win.ui.window_focused {
		want = 1
	}
	for item_idx in 0 ..< send(NS.Integer, bar.windows, "numberOfItems") {
		item := send(^NS.Object, bar.windows, "itemAtIndex:", item_idx)
		if send(^NS.Object, item, "target") != nswindow do continue
		if send(bool, nswindow, "isMiniaturized") do continue

		if send(NS.Integer, item, "state") != want {
			send(nil, item, "setState:", want)
		}
	}
}

// The menu bar follows the key window: its picks go there and its Help items come from there.
@(private)
menubar_focus :: proc(win: ^Window) {
	if bar.target == nil || bar.win == win do return

	bar.win = win
	win.ui.app_menu.changed = true
}

// The window toolbar's items as a native NSToolbar, which AppKit shows, hides and customizes.
@(private = "file")
sync_toolbar :: proc(win: ^Window) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	nswindow := ns_window_for(win)
	if nswindow == nil do return

	toolbar := send(^NS.Object, nswindow, "toolbar")
	// A custom title bar's empty toolbar gives way to dui's; the window keeps its toolbar style.
	if toolbar == nil || toolbar_window(toolbar) == nil {
		if len(win.ui.app_menu.toolbar) == 0 do return

		toolbar = send(^NS.Object, ns_cls("NSToolbar"), "alloc")
		toolbar = send(^NS.Object, toolbar, "initWithIdentifier:", ns_text("dui"))
		append(&bar.toolbars, Bar_Toolbar{toolbar, win})
		send(nil, toolbar, "setDelegate:", bar.target)
		send(nil, toolbar, "setAllowsUserCustomization:", NS.BOOL(true))
		// Items are bordered buttons with their title, so no label below them.
		send(nil, toolbar, "setDisplayMode:", NS.UInteger(2))
		send(nil, nswindow, "setToolbar:", toolbar)
		send(nil, toolbar, "release")
		window_titlebar_measure(win)
		return
	}
	for {
		items := send(^NS.Object, toolbar, "items")
		if send(NS.UInteger, items, "count") == 0 do break

		send(nil, toolbar, "removeItemAtIndex:", NS.Integer(0))
	}

	for item, item_idx in win.ui.app_menu.toolbar {
		send(
			nil,
			toolbar,
			"insertItemWithItemIdentifier:atIndex:",
			ns_text(item.label),
			NS.Integer(item_idx),
		)
	}
}

@(private = "file")
ns_window_for :: proc(win: ^Window) -> ^NS.Object {
	props := sdl.GetWindowProperties(win.window)
	window_pointer := sdl.GetPointerProperty(props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil)
	return (^NS.Object)(window_pointer)
}

@(private = "file")
toolbar_window :: proc(toolbar: ^NS.Object) -> ^Window {
	for entry in bar.toolbars {
		if entry.toolbar == toolbar do return entry.win
	}
	return nil
}

@(private = "file")
toolbar_identifiers :: proc(toolbar: ^NS.Object, spaces: bool) -> ^NS.Object {
	ids := send(^NS.Object, ns_cls("NSMutableArray"), "array")
	if win := toolbar_window(toolbar); win != nil {
		for item in win.ui.app_menu.toolbar {
			send(nil, ids, "addObject:", ns_text(item.label))
		}
	}
	if spaces {
		send(nil, ids, "addObject:", ns_text("NSToolbarFlexibleSpaceItem"))
		send(nil, ids, "addObject:", ns_text("NSToolbarSpaceItem"))
	}
	return ids
}

@(private = "file")
on_toolbar_allowed :: proc "c" (self: NS.id, cmd: NS.SEL, toolbar: ^NS.Object) -> ^NS.Object {
	context = bar_context
	return toolbar_identifiers(toolbar, true)
}

@(private = "file")
on_toolbar_default :: proc "c" (self: NS.id, cmd: NS.SEL, toolbar: ^NS.Object) -> ^NS.Object {
	context = bar_context
	return toolbar_identifiers(toolbar, false)
}

@(private = "file")
on_toolbar_make_item :: proc "c" (
	self: NS.id,
	cmd: NS.SEL,
	toolbar: ^NS.Object,
	id: ^NS.String,
	inserted: bool,
) -> ^NS.Object {
	context = bar_context
	win := toolbar_window(toolbar)
	if win == nil do return nil

	label := id->odinString()
	for entry in win.ui.app_menu.toolbar {
		if entry.label != label do continue

		item := send(^NS.Object, ns_cls("NSToolbarItem"), "alloc")
		item = send(^NS.Object, item, "initWithItemIdentifier:", id)
		send(nil, item, "setLabel:", id)
		send(nil, item, "setPaletteLabel:", id)
		send(nil, item, "setTitle:", id)
		send(nil, item, "setBordered:", NS.BOOL(true))
		send(nil, item, "setTag:", NS.Integer(entry.index))
		send(nil, item, "setTarget:", bar.target)
		send(nil, item, "setAction:", objc.sel_registerName("duiToolbar:"))
		return send(^NS.Object, item, "autorelease")
	}
	return nil
}

@(private = "file")
sender_window :: proc(item: ^NS.Object) -> ^Window {
	toolbar := send(^NS.Object, item, "toolbar")
	if win := toolbar_window(toolbar); win != nil do return win

	return bar.win
}

@(private = "file")
on_toolbar_item :: proc "c" (self: NS.id, cmd: NS.SEL, item: ^NS.Object) {
	context = bar_context
	win := sender_window(item)
	if win == nil do return

	win.ui.app_menu.toolbar_picked = int(send(NS.Integer, item, "tag"))
	win.ui.dirty = true
	window_wake(win)
}

@(private = "file")
on_validate_toolbar_item :: proc "c" (self: NS.id, cmd: NS.SEL, item: ^NS.Object) -> bool {
	context = bar_context
	win := sender_window(item)
	if win == nil do return false

	tag := int(send(NS.Integer, item, "tag"))
	for entry in win.ui.app_menu.toolbar {
		if entry.index == tag do return !entry.disabled
	}
	return false
}

@(private)
menubar_forget :: proc(win: ^Window) {
	for entry, entry_idx in bar.toolbars {
		if entry.win == win {
			unordered_remove(&bar.toolbars, entry_idx)
			break
		}
	}
	when DUI_ASSERTS {
		for entry in bar.toolbars {
			invariant(entry.win != win, "dui: forgotten window still has a toolbar entry")
		}
	}
	// The menus outlive the windows: SDL_Quit still runs the event loop, where AppKit validates
	// them for an accessibility client.
	if bar.first == win do bar.first = nil
	if bar.win != win do return

	bar.win = bar.first
	if bar.first != nil {
		bar.first.ui.app_menu.changed = true
	}
}

@(private = "file")
press :: proc(ui: ^UI, key: Key, mods: Mods = {.Cmd}) {
	input_key(ui, key, mods, true)
	input_key(ui, key, mods, false)
}

@(private = "file")
on_menu :: proc "c" (self: NS.id, cmd: NS.SEL, item: ^NS.Object) {
	context = bar_context
	win := bar.win
	if win == nil do return

	ui := win.ui

	// Key equivalents also reach dui as SDL key events, which do the work.
	shared_app := (^NS.Object)(AK.Application_sharedApplication())
	event := send(^NS.Object, shared_app, "currentEvent")
	if event != nil {
		toggles_toolbar := send(NS.Integer, item, "tag") == action_tag(.Toolbar_Shown)
		key_down := send(NS.UInteger, event, "type") == EVENT_KEY_DOWN
		if !toggles_toolbar && key_down {
			key := send(^NS.String, item, "keyEquivalent")
			typed := send(^NS.String, event, "charactersIgnoringModifiers")
			if key != nil && typed != nil && key->length() > 0 {
				if strings.equal_fold(key->odinString(), typed->odinString()) do return
			}
		}
	}

	tag := send(NS.Integer, item, "tag")
	if tag >= 0 && tag < NS.Integer(len(App_Command)) {
		app_menu_pick(ui, App_Command(tag))
		window_wake(win)
		return
	}
	if tag >= action_tag(.Help) {
		help_idx := int(tag - action_tag(.Help))
		if help_idx < len(ui.app_menu.help) {
			app_menu_pick_help(ui, ui.app_menu.help[help_idx])
		}
		window_wake(win)
		return
	}

	#partial switch Bar_Action(tag) {
	case .Undo:
		press(ui, .Z)
	case .Redo:
		press(ui, .Z, {.Cmd, .Shift})
	case .Cut:
		press(ui, .X)
	case .Copy:
		press(ui, .C)
	case .Paste, .Paste_Match:
		press(ui, .V)
	case .Delete:
		press(ui, .Backspace, {})
	case .Select_All:
		press(ui, .A)
	case .Close:
		if ui.closes_tab {
			press(ui, .W)
			break
		}
		event: sdl.Event
		event.type = .WINDOW_CLOSE_REQUESTED
		event.window.windowID = sdl.GetWindowID(win.window)
		_ = sdl.PushEvent(&event)
	case .Minimize:
		_ = sdl.MinimizeWindow(win.window)
	case .Zoom:
		if .MAXIMIZED in sdl.GetWindowFlags(win.window) {
			_ = sdl.RestoreWindow(win.window)
		} else {
			_ = sdl.MaximizeWindow(win.window)
		}
	case .Full_Screen:
		_ = sdl.SetWindowFullscreen(win.window, .FULLSCREEN not_in sdl.GetWindowFlags(win.window))
	case .Toolbar_Shown:
		send(nil, ns_window_for(win), "toggleToolbarShown:", item)
	case .Customize_Toolbar:
		send(nil, ns_window_for(win), "runToolbarCustomizationPalette:", item)
	}
	ui.dirty = true
	window_wake(win)
}

@(private = "file")
on_validate :: proc "c" (self: NS.id, cmd: NS.SEL, item: ^NS.Object) -> bool {
	context = bar_context
	win := bar.win
	if win == nil do return false

	ui := win.ui
	edit := ui.app_menu.edit

	tag := send(NS.Integer, item, "tag")
	if tag >= 0 && tag < NS.Integer(len(App_Command)) {
		return App_Command(tag) in ui.app_menu.handled
	}
	if tag >= action_tag(.Help) do return true

	set_title :: proc(item: ^NS.Object, title: string) {
		send(nil, item, "setTitle:", ns_text(title))
	}

	#partial switch Bar_Action(tag) {
	case .Undo:
		undo_title := "Undo"
		if edit.undo && edit.typing {
			undo_title = "Undo Typing"
		}
		set_title(item, undo_title)
		return edit.editable && edit.undo
	case .Redo:
		redo_title := "Redo"
		if edit.redo && edit.typing {
			redo_title = "Redo Typing"
		}
		set_title(item, redo_title)
		return edit.editable && edit.redo
	case .Cut, .Delete:
		return edit.editable && edit.selection
	case .Copy:
		return edit.selection
	case .Paste, .Paste_Match:
		if !edit.editable || ui.host.clipboard_get == nil {
			return false
		}
		return ui.host.clipboard_get(ui.host.user, context.temp_allocator) != ""
	case .Select_All:
		return edit.text
	case .Full_Screen:
		full := .FULLSCREEN in sdl.GetWindowFlags(win.window)
		full_title := "Enter Full Screen"
		if full {
			full_title = "Exit Full Screen"
		}
		set_title(item, full_title)
		return true
	case .Zoom:
		return .RESIZABLE in sdl.GetWindowFlags(win.window)
	case .Toolbar_Shown:
		toolbar := send(^NS.Object, ns_window_for(win), "toolbar")
		toolbar_title := "Show Toolbar"
		if toolbar != nil && send(bool, toolbar, "isVisible") {
			toolbar_title = "Hide Toolbar"
		}
		set_title(item, toolbar_title)
		return toolbar != nil
	case .Customize_Toolbar:
		toolbar := send(^NS.Object, ns_window_for(win), "toolbar")
		return(
			toolbar != nil &&
			send(bool, toolbar, "allowsUserCustomization") &&
			send(bool, toolbar, "isVisible") \
		)
	case .Close:
		close_title := "Close"
		if ui.closes_tab {
			close_title = "Close Tab"
		}
		set_title(item, close_title)
		return ui.closes_tab || !has_modal_layer(ui)
	}
	return true
}

@(private = "file")
bar_context: runtime.Context

#+build !js
package dui

import "base:intrinsics"
import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import sdl "libs/sdl3"
import AK "vendor:darwin/AppKit"

@(private = "file")
send :: intrinsics.objc_send

system_prefers_reduced_motion :: proc() -> bool {
	workspace := AK.Workspace.sharedWorkspace()
	if workspace == nil do return false

	return workspace->accessibilityDisplayShouldReduceMotion()
}

foreign import carbon_input "system:Carbon.framework"

@(default_calling_convention = "c")
foreign carbon_input {
	EnableSecureEventInput :: proc() -> i32 ---
	DisableSecureEventInput :: proc() -> i32 ---
}

// Secure event input keeps other processes from reading keystrokes while a password field is focused.
system_secure_input :: proc(on: bool) {
	if windowless do return

	if on {
		EnableSecureEventInput()
	} else {
		DisableSecureEventInput()
	}
}

@(private = "file")
ns_class :: proc(name: cstring) -> ^NS.Object {
	return (^NS.Object)(objc.objc_lookUpClass(name))
}

@(private = "file")
ns_str :: proc(text: string) -> ^NS.String {
	return NS.String.alloc()->initWithOdinString(text)->autorelease()
}

@(private = "file")
user_default :: proc(key: string) -> ^NS.Object {
	defaults := send(^NS.Object, ns_class("NSUserDefaults"), "standardUserDefaults")
	return send(^NS.Object, defaults, "objectForKey:", ns_str(key))
}

// AppleAccentColor is absent under Multicolor, and AppleHighlightColor ends in the colour's name.
@(private = "file")
read_accent :: proc() -> Accent {
	number := user_default("AppleAccentColor")
	if number == nil do return .App

	switch send(NS.Integer, number, "integerValue") {
	case -1:
		return .Graphite
	case 0:
		return .Red
	case 1:
		return .Orange
	case 2:
		return .Yellow
	case 3:
		return .Green
	case 4:
		return .Blue
	case 5:
		return .Purple
	case 6:
		return .Pink
	}

	return .App
}

@(private = "file")
read_highlight :: proc() -> Accent {
	value := (^NS.String)(user_default("AppleHighlightColor"))
	if value == nil do return .App

	text := value->odinString()
	last_space := strings.last_index_byte(text, ' ')
	name := text[last_space + 1:]
	for accent in Accent {
		if accent != .App && strings.equal_fold(name, ACCENT_NAMES[accent]) {
			return accent
		}
	}
	return .App
}

@(private = "file")
read_hour_cycle :: proc() -> int {
	locale := send(^NS.Object, ns_class("NSLocale"), "currentLocale")
	format := send(
		^NS.String,
		ns_class("NSDateFormatter"),
		"dateFormatFromTemplate:options:locale:",
		ns_str("j"),
		NS.UInteger(0),
		locale,
	)
	if format == nil do return 24

	text := format->odinString()
	if strings.contains_any(text, "Hk") do return 24

	return 12
}

system_settings_read :: proc() -> System_Settings {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	settings := default_system_settings()
	settings.accent = read_accent()
	settings.highlight = read_highlight()
	if workspace := AK.Workspace.sharedWorkspace(); workspace != nil {
		settings.more_contrast = workspace->accessibilityDisplayShouldIncreaseContrast()
		settings.reduce_transparency = workspace->accessibilityDisplayShouldReduceTransparency()
		settings.differentiate = workspace->accessibilityDisplayShouldDifferentiateWithoutColor()
	}

	if blink_on := user_default("NSTextInsertionPointBlinkPeriodOn"); blink_on != nil {
		ms := send(f64, blink_on, "doubleValue")
		settings.caret_blink = ms / 1000
		if ms >= CARET_NEVER_BLINKS_MS do settings.caret_blink = 0
	}

	settings.double_click = send(f64, ns_class("NSEvent"), "doubleClickInterval")
	settings.full_keyboard_access = send(
		bool,
		(^NS.Object)(AK.Application_sharedApplication()),
		"isFullKeyboardAccessEnabled",
	)

	settings.mouse = send(NS.Integer, ns_class("NSScroller"), "preferredScrollerStyle") == 0
	if show := (^NS.String)(user_default("AppleShowScrollBars")); show != nil {
		switch show->odinString() {
		case "WhenScrolling":
			settings.scrollbars = .When_Scrolling
		case "Always":
			settings.scrollbars = .Always
		}
	}

	if jump := user_default("AppleScrollerPagingBehavior"); jump != nil {
		settings.scroll_jump_to_spot = send(bool, jump, "boolValue")
	}

	settings.hour_cycle = read_hour_cycle()
	if hide := user_default("_HIHideMenuBar"); hide != nil {
		settings.menubar_auto_hide = send(bool, hide, "boolValue")
	}

	return settings
}

@(private = "file")
CARET_NEVER_BLINKS_MS :: 1e6

@(private = "file")
settings_event: u32

@(private = "file")
observer: ^NS.Object

@(private = "file")
on_settings_changed :: proc "c" (self: NS.id, cmd: NS.SEL, note: ^NS.Object) {
	event: sdl.Event
	event.type = sdl.EventType(settings_event)
	_ = sdl.PushEvent(&event)
}

// Pushes an SDL event of type event_type whenever macOS reports a display, colour, scroller,
// locale or keyboard setting change.
system_settings_watch :: proc(event_type: u32) {
	settings_event = event_type
	if observer != nil do return

	class := objc.objc_allocateClassPair(
		objc.objc_lookUpClass("NSObject"),
		"DuiSettingsObserver",
		0,
	)
	action := objc.sel_registerName("duiSettingsChanged:")
	objc.class_addMethod(class, action, objc.IMP(rawptr(on_settings_changed)), "v@:@")
	objc.objc_registerClassPair(class)
	observer = (^NS.Object)(objc.class_createInstance(class, 0))

	add :: proc(center: ^NS.Object, name: string, action: objc.SEL) {
		send(
			nil,
			center,
			"addObserver:selector:name:object:",
			observer,
			action,
			ns_str(name),
			rawptr(nil),
		)
	}

	workspace := send(^NS.Object, ns_class("NSWorkspace"), "sharedWorkspace")
	workspace_center := send(^NS.Object, workspace, "notificationCenter")
	add(workspace_center, "NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification", action)

	local := send(^NS.Object, ns_class("NSNotificationCenter"), "defaultCenter")
	add(local, "NSSystemColorsDidChangeNotification", action)
	add(local, "NSPreferredScrollerStyleDidChangeNotification", action)
	add(local, "NSCurrentLocaleDidChangeNotification", action)

	distributed := send(^NS.Object, ns_class("NSDistributedNotificationCenter"), "defaultCenter")
	add(distributed, "AppleColorPreferencesChangedNotification", action)
	add(distributed, "AppleInterfaceMenuBarHidingChangedNotification", action)
	add(distributed, "AppleShowScrollBarsSettingChanged", action)
	add(distributed, "com.apple.KeyboardUIModeDidChange", action)
}

system_hide_app :: proc(others: bool) {
	if windowless do return

	app := (^NS.Object)(AK.Application_sharedApplication())
	if others {
		send(nil, app, "hideOtherApplications:", app)
	} else {
		send(nil, app, "hide:", app)
	}
}

// Runs what waits on this thread's run loop and, on the main thread, on the main dispatch queue,
// for up to wait_ns.
@(private)
system_run_loop :: proc(wait_ns: u64) {
	mode := CF.StringMakeConstantString("kCFRunLoopDefaultMode")
	seconds := CF.TimeInterval(f64(wait_ns) / NS_PER_SECOND)
	result := CF.RunLoopRunInMode(mode, seconds, true)
	// With nothing to wait on it returns at once.
	if result == .Finished do sdl.DelayNS(wait_ns)
}

@(private = "file")
reopen_window: ^sdl.Window

@(private = "file")
on_reopen :: proc "c" (self: NS.id, cmd: NS.SEL, app: ^NS.Object, visible: bool) -> bool {
	window := reopen_window
	if window == nil do return true

	flags := sdl.GetWindowFlags(window)
	if .HIDDEN in flags do _ = sdl.ShowWindow(window)
	if .MINIMIZED in flags do _ = sdl.RestoreWindow(window)

	return false
}

// A Dock click with the window closed or minimized brings it back (applicationShouldHandleReopen).
system_watch_reopen :: proc(window: ^sdl.Window) {
	if windowless do return

	reopen_window = window
	delegate := send(^NS.Object, (^NS.Object)(AK.Application_sharedApplication()), "delegate")
	if delegate == nil do return

	class := objc.object_getClass(delegate)
	selector := objc.sel_registerName("applicationShouldHandleReopen:hasVisibleWindows:")
	objc.class_replaceMethod(class, selector, objc.IMP(rawptr(on_reopen)), "c@:@c")
}

// Zoom fills the screen but stops at the window's maximum size, keeping its top-left corner
// where the screen allows (windowWillUseStandardFrame:defaultFrame:).
@(private = "file")
on_standard_frame :: proc "c" (
	self: NS.id,
	cmd: NS.SEL,
	window: ^NS.Object,
	screen: NS.Rect,
) -> NS.Rect {
	frame := send(NS.Rect, window, "frame")
	content := send(NS.Rect, window, "contentRectForFrameRect:", screen)
	limit := send(NS.Size, window, "contentMaxSize")
	if limit.width > 0 {
		content.size.width = min(content.size.width, limit.width)
	}
	if limit.height > 0 {
		content.size.height = min(content.size.height, limit.height)
	}

	zoomed := send(NS.Rect, window, "frameRectForContentRect:", content)
	top := frame.origin.y + frame.size.height
	zoomed.origin.x = clamp(
		frame.origin.x,
		screen.origin.x,
		screen.origin.x + screen.size.width - zoomed.size.width,
	)
	zoomed.origin.y = clamp(
		top - zoomed.size.height,
		screen.origin.y,
		screen.origin.y + screen.size.height - zoomed.size.height,
	)
	return zoomed
}

system_watch_zoom :: proc(window: ^sdl.Window) {
	nswindow := ns_window_of(window)
	if nswindow == nil do return

	delegate := send(^NS.Object, nswindow, "delegate")
	if delegate == nil do return

	selector := objc.sel_registerName("windowWillUseStandardFrame:defaultFrame:")
	types :: "{CGRect={CGPoint=dd}{CGSize=dd}}@:@{CGRect={CGPoint=dd}{CGSize=dd}}"
	objc.class_replaceMethod(
		objc.object_getClass(delegate),
		selector,
		objc.IMP(rawptr(on_standard_frame)),
		types,
	)
}

// Puts the sidebar material behind the window's content, where its see-through parts show it.
// SDL's GPU API refuses SDL_WINDOW_TRANSPARENT, so the window and its Metal layer are made
// see-through here.
system_vibrancy :: proc(window: ^sdl.Window) -> bool {
	nswindow := ns_window_of(window)
	if nswindow == nil do return false

	content := send(^NS.Object, nswindow, "contentView")
	metal := objc.objc_lookUpClass("CAMetalLayer")
	views := send(^NS.Object, content, "subviews")
	for view_idx in 0 ..< send(NS.UInteger, views, "count") {
		view := send(^NS.Object, views, "objectAtIndex:", view_idx)
		layer := send(^NS.Object, view, "layer")
		if layer != nil && send(bool, layer, "isKindOfClass:", metal) {
			send(nil, layer, "setOpaque:", NS.BOOL(false))
		}
	}

	layer := send(^NS.Object, content, "layer")
	if layer != nil && send(bool, layer, "isKindOfClass:", metal) {
		send(nil, layer, "setOpaque:", NS.BOOL(false))
	}

	send(nil, nswindow, "setOpaque:", NS.BOOL(false))
	clear_color := send(^NS.Object, ns_class("NSColor"), "clearColor")
	send(nil, nswindow, "setBackgroundColor:", clear_color)

	effect := send(^NS.Object, ns_class("NSVisualEffectView"), "alloc")
	bounds := send(NS.Rect, content, "bounds")
	effect = send(^NS.Object, effect, "initWithFrame:", bounds)
	send(nil, effect, "setMaterial:", NS.Integer(7))
	send(nil, effect, "setBlendingMode:", NS.Integer(0))
	send(nil, effect, "setAutoresizingMask:", NS.UInteger(2 | 16))
	send(nil, content, "addSubview:positioned:relativeTo:", effect, NS.Integer(-1), rawptr(nil))
	send(nil, effect, "release")
	return true
}

// The window background colour in the window's appearance, which the sidebar material turns
// into under Reduce Transparency, when the window is see-through.
window_backdrop :: proc(window: ^sdl.Window) -> (color: [3]u8, see_through: bool) {
	nswindow := ns_window_of(window)
	if nswindow == nil || send(bool, nswindow, "isOpaque") {
		return {}, false
	}

	appearance_class := ns_class("NSAppearance")
	saved := send(^NS.Object, appearance_class, "currentAppearance")
	window_appearance := send(^NS.Object, nswindow, "effectiveAppearance")
	send(nil, appearance_class, "setCurrentAppearance:", window_appearance)
	defer send(nil, appearance_class, "setCurrentAppearance:", saved)

	background := send(^NS.Object, ns_class("NSColor"), "windowBackgroundColor")
	srgb := send(^NS.Object, ns_class("NSColorSpace"), "sRGBColorSpace")
	background = send(^NS.Object, background, "colorUsingColorSpace:", srgb)
	if background == nil do return {}, true

	r, g, b, a: NS.Float
	send(nil, background, "getRed:green:blue:alpha:", &r, &g, &b, &a)
	return {u8(r * 255 + 0.5), u8(g * 255 + 0.5), u8(b * 255 + 0.5)}, true
}

// The material follows dui's light or dark theme, not the system's, so text stays readable on it.
vibrancy_sync :: proc(win: ^Window) {
	ui := win.ui
	if !ui.vibrancy do return

	background := ui.styles.background
	luminance :=
		0.2126 * f32(background.r) + 0.7152 * f32(background.g) + 0.0722 * f32(background.b)
	dark := luminance < 128
	if dark == win.vibrancy_dark && win.vibrancy_set {
		return
	}

	win.vibrancy_dark = dark
	win.vibrancy_set = true

	name := "NSAppearanceNameAqua"
	if dark do name = "NSAppearanceNameDarkAqua"

	appearance_class := ns_class("NSAppearance")
	appearance := send(^NS.Object, appearance_class, "appearanceNamed:", ns_str(name))
	nswindow := ns_window_of(win.window)
	send(nil, nswindow, "setAppearance:", appearance)
}

// Places a new window down and right of another, wrapping back to the top-left of the screen
// when it would run off, as AppKit cascades document windows.
@(private)
window_cascade :: proc(window, from: ^sdl.Window) {
	new_window := ns_window_of(window)
	from_window := ns_window_of(from)
	if new_window == nil || from_window == nil {
		return
	}

	top_left := send(NS.Point, from_window, "cascadeTopLeftFromPoint:", NS.Point{})
	_ = send(NS.Point, new_window, "cascadeTopLeftFromPoint:", top_left)
}

@(private = "file")
ns_window_of :: proc(window: ^sdl.Window) -> ^NS.Object {
	props := sdl.GetWindowProperties(window)
	return (^NS.Object)(sdl.GetPointerProperty(props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
}

// Shows the window's document as AppKit does: the edited dot and the file's proxy icon.
@(private)
shell_sync :: proc(win: ^Window) {
	drag_out_sync(win)
	drop_sync(win)

	shell := &win.ui.shell
	doc := &shell.doc
	edited := doc.used && doc.edited
	path := ""
	if doc.used do path = doc.path
	if edited == shell.shown_edited && path == shell.shown_path {
		return
	}

	nswindow := ns_window_of(win.window)
	if nswindow == nil do return

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	if edited != shell.shown_edited {
		send(nil, nswindow, "setDocumentEdited:", NS.BOOL(edited))
		shell.shown_edited = edited
	}

	if path != shell.shown_path {
		if path == "" {
			send(nil, nswindow, "setRepresentedURL:", rawptr(nil))
		} else {
			send(nil, nswindow, "setRepresentedFilename:", ns_str(path))
		}
		delete(shell.shown_path)
		shell.shown_path = strings.clone(path)
	}
}

@(private)
reopen_reset :: proc() {
	reopen_window = nil
}

// dui runs its own event loop, so nothing else drains what AppKit and AccessKit autorelease
// while it handles events and draws a frame.
@(private, deferred_out = frame_pool_drain)
frame_pool :: proc() -> ^NS.AutoreleasePool {
	return NS.AutoreleasePool.alloc()->init()
}

@(private)
frame_pool_drain :: proc(pool: ^NS.AutoreleasePool) {
	pool->drain()
}

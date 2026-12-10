package dui

import "base:runtime"
import "core:math"
import win "core:sys/windows"
import sdl "libs/sdl3"

// The Windows settings dui follows. Dark mode and the title bar's dark frame are SDL's.

// Off when Settings > Accessibility > Visual effects > Animation effects is off.
system_prefers_reduced_motion :: proc() -> bool {
	on: win.BOOL = true
	if !win.SystemParametersInfoW(win.SPI_GETCLIENTAREAANIMATION, 0, &on, 0) do return false
	return !bool(on)
}

system_settings_read :: proc() -> System_Settings {
	settings := default_system_settings()

	// Text selections follow the accent, as in WinUI apps.
	if color, ok := reg_dword(win.L(`Software\Microsoft\Windows\DWM`), win.L("AccentColor")); ok {
		settings.accent = nearest_accent({u8(color), u8(color >> 8), u8(color >> 16), 255})
	}
	if on, ok := reg_dword(
		win.L(`Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`),
		win.L("EnableTransparency"),
	); ok {
		settings.reduce_transparency = on == 0
	}
	// Settings > Accessibility > Visual effects > Always show scroll bars; unset means they hide.
	settings.scrollbars_auto_hide = true
	accessibility: win.wstring = win.L(`Control Panel\Accessibility`)
	if hide, ok := reg_dword(accessibility, win.L("DynamicScrollbars")); ok {
		settings.scrollbars_auto_hide = hide != 0
	}

	contrast := HIGHCONTRASTW {
		cbSize = size_of(HIGHCONTRASTW),
	}
	if win.SystemParametersInfoW(win.SPI_GETHIGHCONTRAST, contrast.cbSize, &contrast, 0) {
		settings.forced_colors = contrast.dwFlags & HCF_HIGHCONTRASTON != 0
	}

	switch blink := GetCaretBlinkTime(); blink {
	case 0:
	case win.INFINITE:
		settings.caret_blink = 0
	case:
		settings.caret_blink = f64(blink) / 1000
	}
	if click := GetDoubleClickTime(); click > 0 {
		settings.double_click = f64(click) / 1000
	}
	return settings
}

// Lines (or a screen, WHEEL_PAGESCROLL) per notch, as a script set them (display:wheel-lines); 0 reads Windows'.
@(private)
script_wheel_lines: u32

// Points per notch down (the lines setting) and across (the characters setting); "one screen at a
// time" scrolls the window's height.
@(private)
system_wheel_notch :: proc(window_height: f32) -> Vec2 {
	LINE :: f32(WHEEL_STEP) / 3
	lines, chars: u32 = 3, 3
	win.SystemParametersInfoW(win.SPI_GETWHEELSCROLLLINES, 0, &lines, 0)
	win.SystemParametersInfoW(win.SPI_GETWHEELSCROLLCHARS, 0, &chars, 0)
	if script_wheel_lines != 0 do lines = script_wheel_lines
	down := f32(lines) * LINE
	if lines == win.WHEEL_PAGESCROLL do down = window_height
	return {f32(chars) * LINE, down}
}

@(private = "file")
settings_event: u32

@(private = "file")
settings_window: win.HWND

// A hidden top-level window hears the settings broadcasts (WM_SETTINGCHANGE and the like) that a
// message hook on SDL's loop misses, as they are sent rather than posted.
system_settings_watch :: proc(event_type: u32) {
	settings_event = event_type
	if settings_window != nil do return

	instance := win.HINSTANCE(win.GetModuleHandleW(nil))
	class := win.WNDCLASSEXW {
		cbSize        = size_of(win.WNDCLASSEXW),
		lpfnWndProc   = on_settings_message,
		hInstance     = instance,
		lpszClassName = win.L("DuiSettingsWatch"),
	}
	win.RegisterClassExW(&class)
	settings_window = win.CreateWindowExW(
		win.WS_EX_TOOLWINDOW,
		class.lpszClassName,
		nil,
		0,
		0,
		0,
		0,
		0,
		nil,
		nil,
		instance,
		nil,
	)
}

@(private = "file")
WM_DWMCOLORIZATIONCOLORCHANGED :: 0x0320

@(private = "file")
on_settings_message :: proc "system" (
	window: win.HWND,
	message: win.UINT,
	wparam: win.WPARAM,
	lparam: win.LPARAM,
) -> win.LRESULT {
	switch message {
	case win.WM_SETTINGCHANGE,
	     win.WM_SYSCOLORCHANGE,
	     win.WM_THEMECHANGED,
	     WM_DWMCOLORIZATIONCOLORCHANGED:
		context = runtime.default_context()
		event: sdl.Event
		event.type = sdl.EventType(settings_event)
		_ = sdl.PushEvent(&event)
	}
	return win.DefWindowProcW(window, message, wparam, lparam)
}

// The named accent closest in hue to the Windows one, which can be any colour; greys are Graphite.
@(private = "file")
nearest_accent :: proc(color: Color) -> Accent {
	hue, saturation := hue_saturation(color)
	if saturation < 0.2 do return .Graphite

	best, best_distance := Accent.Blue, f32(360)
	for accent in Accent {
		if accent == .App || accent == .Graphite do continue
		accent_hue, _ := hue_saturation(ACCENT_LIGHT[accent])
		distance := abs(hue - accent_hue)
		distance = min(distance, 360 - distance)
		if distance < best_distance do best, best_distance = accent, distance
	}
	return best
}

@(private = "file")
hue_saturation :: proc(color: Color) -> (hue: f32, saturation: f32) {
	r, g, b := f32(color.r) / 255, f32(color.g) / 255, f32(color.b) / 255
	high, low := max(r, g, b), min(r, g, b)
	if high == 0 || high == low do return 0, 0

	spread := high - low
	switch high {
	case r:
		hue = 60 * math.mod((g - b) / spread, 6)
	case g:
		hue = 60 * ((b - r) / spread + 2)
	case:
		hue = 60 * ((r - g) / spread + 4)
	}
	if hue < 0 do hue += 360
	return hue, spread / high
}

@(private = "file")
reg_dword :: proc(path, name: win.wstring) -> (value: u32, ok: bool) {
	size := win.DWORD(size_of(value))
	status := win.RegGetValueW(
		win.HKEY_CURRENT_USER,
		path,
		name,
		win.RRF_RT_REG_DWORD,
		nil,
		&value,
		&size,
	)
	return value, status == 0
}

@(private = "file")
HIGHCONTRASTW :: struct {
	cbSize:            win.UINT,
	dwFlags:           win.DWORD,
	lpszDefaultScheme: win.wstring,
}

@(private = "file")
HCF_HIGHCONTRASTON :: 0x1

foreign import user32 "system:User32.lib"

@(private = "file", default_calling_convention = "system")
foreign user32 {
	GetCaretBlinkTime :: proc() -> win.UINT ---
	GetDoubleClickTime :: proc() -> win.UINT ---
}

// A new window opens a title bar's height down and right of the one it came from, as Windows
// cascades them, and back at the work area's top left once it would run off it.
@(private)
window_cascade :: proc(window, from: ^sdl.Window) {
	x, y, w, h: i32
	if !sdl.GetWindowPosition(from, &x, &y) || !sdl.GetWindowSize(window, &w, &h) do return

	display := sdl.GetDisplayForWindow(from)
	step := i32(math.round(CASCADE_STEP * max(sdl.GetDisplayContentScale(display), 1)))
	x += step
	y += step
	area: sdl.Rect
	if sdl.GetDisplayUsableBounds(display, &area) {
		if x + w > area.x + area.w || y + h > area.y + area.h {
			x, y = area.x + step, area.y + step
		}
	}
	_ = sdl.SetWindowPosition(window, x, y)
}

@(private = "file")
CASCADE_STEP :: 30

// After the display scale changes, SDL keeps the window's size in pixels; Windows' own apps keep
// it in points, which the last frame's size (in points) gives back.
@(private)
window_keep_points :: proc(window: ^sdl.Window, points: Vec2) {
	if points.x <= 0 || points.y <= 0 do return
	if sdl.GetWindowFlags(window) & {.FULLSCREEN, .MAXIMIZED, .MINIMIZED} != {} do return

	units := window_units(window)
	w, h: i32
	_ = sdl.GetWindowSize(window, &w, &h)
	want_w := i32(points.x * units + 0.5)
	want_h := i32(points.y * units + 0.5)
	if abs(want_w - w) > 1 || abs(want_h - h) > 1 {
		_ = sdl.SetWindowSize(window, want_w, want_h)
	}
}

// A window larger than the work area, frame included, shrinks to fit it and centres there:
// Windows would open it with its title bar off screen, where AppKit keeps it on.
@(private)
window_fit_screen :: proc(window: ^sdl.Window) {
	area: sdl.Rect
	if !sdl.GetDisplayUsableBounds(sdl.GetDisplayForWindow(window), &area) do return

	top, left, bottom, right, w, h: i32
	_ = sdl.GetWindowBordersSize(window, &top, &left, &bottom, &right)
	_ = sdl.GetWindowSize(window, &w, &h)
	room_w := area.w - left - right
	room_h := area.h - top - bottom
	if w <= room_w && h <= room_h do return

	w, h = min(w, room_w), min(h, room_h)
	_ = sdl.SetWindowSize(window, w, h)
	x := area.x + left + (room_w - w) / 2
	y := area.y + top + (room_h - h) / 2
	_ = sdl.SetWindowPosition(window, x, y)
}

#+build !js
#+private
package dui

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import sdl "libs/sdl3"

@(private = "file")
Display_Script :: struct {
	frames_mark: int,
	paints_mark: int,
	textures:    map[string]int,
}

@(private = "file")
display_script: Display_Script

// Display options dui has no setting for, so the OS can't feed them (wheel-lines is read on Windows only).
@(private = "file")
UNREAD_DISPLAY_OPTIONS :: [?]string{"wheel-lines"}

@(private = "file")
CAPTURE_TRIES :: 8
@(private = "file")
SCHEME_DARK_LUMINANCE :: 0.2
@(private = "file")
HUE_MIN_SATURATION :: 0.15
@(private = "file")
HUE_MIN_VALUE :: 0.3
@(private = "file")
UI_MIN_SHARE :: 0.02
@(private = "file")
ICON_MAX_SHARE :: 0.25
@(private = "file")
TEXT_MATCH_DISTANCE :: 60
@(private = "file")
RING_MATCH_DISTANCE :: 48
@(private = "file")
BOLD_WEIGHT_MIN :: 600

script_display :: proc(host: ^Sdl_Host, command, arg: string) -> bool {
	step := fmt.tprintf("%s:%s", command, arg)
	switch command {
	case "display":
		display_set(host, arg, step)
		display_burst(host)
	case "expect-display":
		display_expect(host, arg, step)
	case "locale":
		locale_set(host, arg, step)
	case "expect-scheme":
		expect_scheme(host, arg, step)
	case "expect-scale":
		want, _ := strconv.parse_f32(arg)
		got := fmt.tprintf("gpu %g, ui %g", host.win.gpu.density, host.ui.density)
		report(
			host,
			abs(host.win.gpu.density - want) < 0.01 && abs(host.ui.density - want) < 0.01,
			step,
			got,
		)
	case "expect-layer":
		expect_layer(host, arg, step)
	case "expect-hue":
		expect_hue(host, arg, step)
	case "expect-contrast":
		expect_contrast(host, arg, step)
	case "expect-weight":
		expect_weight(host, arg, step)
	case "expect-opaque":
		expect_opaque(host, arg, step)
	case "expect-focus-ring":
		expect_focus_ring(host, arg, step)
	case "gpu":
		gpu_step(host, arg, step)
	case "frames":
		if arg != "mark" {
			report(host, false, step, "want frames:mark")
			return true
		}

		display_script.frames_mark = host.paints
		host.slowest_ns = 0
	case "expect-frames":
		frames := host.paints - display_script.frames_mark
		report(host, in_range(frames, arg), step, fmt.tprintf("%d", frames))
	case "expect-paints":
		paints := host.paints - display_script.paints_mark
		display_script.paints_mark = host.paints
		if arg == "*" do return true

		most, ok := strconv.parse_int(arg)
		report(host, ok && paints <= most, step, fmt.tprintf("%d", paints))
	case "expect-frame-ms":
		most, ok := strconv.parse_f64(arg)
		slowest := f64(host.slowest_ns) / NS_PER_MS
		report(host, ok && slowest <= most, step, fmt.tprintf("slowest frame %.0f ms", slowest))
	case "expect-paint":
		ms, _ := strconv.parse_f64(arg)
		ago := (now(host) - host.paint_at) * 1000
		report(
			host,
			host.paints > 0 && ago <= ms,
			step,
			fmt.tprintf("last paint %.0f ms ago", ago),
		)
	case "textures-mark":
		display_script.textures[strings.clone(arg)] = live_textures(&host.win.gpu)
	case "expect-textures":
		saved, ok := display_script.textures[arg]
		live := live_textures(&host.win.gpu)
		if !ok {
			report(host, false, step, "no textures-mark with that name")
			return true
		}

		report(host, live == saved, step, fmt.tprintf("%d live, %d at mark", live, saved))
	case:
		return false
	}

	return true
}

@(private = "file")
split_option :: proc(arg: string) -> (name, value: string) {
	if eq_idx := strings.index_byte(arg, '='); eq_idx >= 0 {
		return arg[:eq_idx], arg[eq_idx + 1:]
	}

	return arg, ""
}

@(private = "file")
unread_option :: proc(name: string) -> bool {
	for option in UNREAD_DISPLAY_OPTIONS {
		if option == name do return true
	}

	return false
}

@(private = "file")
push_window_event :: proc(host: ^Sdl_Host, type: sdl.EventType) {
	event: sdl.Event
	event.type = type
	event.window.windowID = sdl.GetWindowID(host.window)
	push_at(host, event, 0)
}

@(private = "file")
display_set :: proc(host: ^Sdl_Host, arg, step: string) {
	name, value := split_option(arg)
	switch name {
	case "appearance":
		if value != "light" && value != "dark" {
			report(host, false, step, "want light or dark")
			return
		}
		host.ui.prefers_dark = value == "dark"
		push_window_event(host, .SYSTEM_THEME_CHANGED)
	case "motion":
		if value != "reduce" && value != "full" {
			report(host, false, step, "want reduce or full")
			return
		}
		host.ui.prefers_reduced_motion = value == "reduce"
		host.ui.dirty = true
		wake_frame(host)
	case "scale":
		scale, ok := strconv.parse_f32(value)
		if !ok || scale <= 0 {
			report(host, false, step, "want a positive scale")
			return
		}

		if abs(scale - sdl.GetWindowPixelDensity(host.window) * window_units(host.window)) <
		   0.001 {
			scale = 0
		}

		host.win.scale = scale
		host.win.gpu.scale = scale
		push_window_event(host, .WINDOW_DISPLAY_SCALE_CHANGED)
	case "changed":
		push_window_event(host, .WINDOW_DISPLAY_CHANGED)
	case "wheel-lines":
		when ODIN_OS == .Windows {
			lines, ok := strconv.parse_uint(value)
			if value == "page" do lines, ok = uint(max(u32)), true
			if !ok || lines == 0 {
				report(host, false, step, "want a number of lines or page")
				return
			}

			script_wheel_lines = u32(lines)
		} else {
			report(host, false, step, "dui reads no wheel-lines setting")
		}
	case "attach":
		attached, problem := on_off(value, "on", "off")
		if problem != "" {
			report(host, false, step, problem)
			return
		}

		host.win.detached = !attached
		event: sdl.Event
		event.type = .DISPLAY_REMOVED
		if attached do event.type = .DISPLAY_ADDED
		event.display.displayID = sdl.GetDisplayForWindow(host.window)
		push_at(host, event, 0)
	case:
		if unread_option(name) {
			report(host, false, step, fmt.tprintf("dui reads no %s setting", name))
			return
		}

		problem, known := set_setting(&host.ui.system, name, value)
		if !known {
			report(host, false, step, "unknown display option")
			return
		}
		if problem != "" {
			report(host, false, step, problem)
			return
		}

		host.ui.dirty = true
		wake_frame(host)
	}
}

// Takes the first tag dui knows, like the OS walking the preferred languages.
@(private = "file")
locale_set :: proc(host: ^Sdl_Host, arg, step: string) {
	for tag in strings.split(arg, ",", context.temp_allocator) {
		found, ok := locale(tag)
		if !ok || !strings.equal_fold(found.tag, strings.trim_space(tag)) {
			continue
		}

		host.ui.locale = found
		host.ui.dirty = true
		wake_frame(host)
		return
	}

	report(host, false, step, fmt.tprintf("dui has no locale %s", arg))
}

// The OS posts one change for a burst of settings, so a run of display steps lands in one frame.
@(private = "file")
display_burst :: proc(host: ^Sdl_Host) {
	script := &host.script
	for script.at < len(script.steps) && strings.has_prefix(script.steps[script.at], "display:") {
		step := script.steps[script.at]
		script.at += 1
		display_set(host, step[len("display:"):], step)
	}
}

@(private = "file")
on_off :: proc(value, on, off: string) -> (bool, string) {
	switch value {
	case on:
		return true, ""
	case off:
		return false, ""
	}

	return false, fmt.tprintf("want %s or %s", on, off)
}

// Sets one simulated OS setting; returns a problem with the value, or known = false.
@(private = "file")
set_setting :: proc(
	system: ^System_Settings,
	name, value: string,
) -> (
	problem: string,
	known: bool,
) {
	known = true
	switch name {
	case "accent", "highlight":
		pick: Maybe(Accent)
		for accent in Accent {
			if ACCENT_NAMES[accent] == value do pick = accent
		}
		accent, ok := pick.?
		if !ok do return "want multicolor or an accent colour name", true

		if name == "accent" {
			system.accent = accent
		} else {
			system.highlight = accent
		}
	case "contrast":
		system.more_contrast, problem = on_off(value, "more", "normal")
	case "transparency":
		system.reduce_transparency, problem = on_off(value, "reduce", "normal")
	case "differentiate":
		system.differentiate, problem = on_off(value, "on", "off")
	case "forced-colors":
		system.forced_colors, problem = on_off(value, "on", "off")
	case "bold-text":
		system.bold_text, problem = on_off(value, "on", "off")
	case "key-repeat":
		system.key_repeat, problem = on_off(value, "on", "off")
	case "full-keyboard-access":
		system.full_keyboard_access, problem = on_off(value, "on", "off")
	case "mouse":
		system.mouse, problem = on_off(value, "connected", "none")
	case "auto-hide-scrollbars":
		system.scrollbars_auto_hide, problem = on_off(value, "on", "off")
	case "paging":
		system.scroll_jump_to_spot, problem = on_off(value, "spot", "page")
	case "text-scale":
		scale, ok := strconv.parse_f32(value)
		if !ok || scale <= 0 do return "want a positive scale", true

		system.text_scale = scale
	case "caret-blink":
		switch value {
		case "on":
			system.caret_blink = CARET_BLINK
		case "off":
			system.caret_blink = 0
		case:
			ms, ok := strconv.parse_f64(value)
			if !ok || ms < 0 do return "want on, off or a period in ms", true

			system.caret_blink = ms / 1000
		}
	case "double-click":
		ms, ok := strconv.parse_f64(value)
		if !ok || ms <= 0 do return "want an interval in ms", true

		system.double_click = ms / 1000
	case "scrollbars":
		switch value {
		case "automatic":
			system.scrollbars = .Automatic
		case "when-scrolling":
			system.scrollbars = .When_Scrolling
		case "always":
			system.scrollbars = .Always
		case:
			return "want automatic, when-scrolling or always", true
		}
	case "menubar":
		system.menubar_auto_hide, problem = on_off(value, "auto-hide", "shown")
	case "hour-cycle":
		switch value {
		case "12":
			system.hour_cycle = 12
		case "24":
			system.hour_cycle = 24
		case:
			return "want 12 or 24", true
		}
	case:
		known = false
	}

	return problem, known
}

@(private = "file")
setting_text :: proc(system: System_Settings, name: string) -> (string, bool) {
	pick :: proc(on: bool, yes, no: string) -> string {
		if on do return yes

		return no
	}

	switch name {
	case "accent":
		return ACCENT_NAMES[system.accent], true
	case "highlight":
		return ACCENT_NAMES[system.highlight], true
	case "contrast":
		return pick(system.more_contrast, "more", "normal"), true
	case "transparency":
		return pick(system.reduce_transparency, "reduce", "normal"), true
	case "differentiate":
		return pick(system.differentiate, "on", "off"), true
	case "forced-colors":
		return pick(system.forced_colors, "on", "off"), true
	case "bold-text":
		return pick(system.bold_text, "on", "off"), true
	case "key-repeat":
		return pick(system.key_repeat, "on", "off"), true
	case "full-keyboard-access":
		return pick(system.full_keyboard_access, "on", "off"), true
	case "mouse":
		return pick(system.mouse, "connected", "none"), true
	case "auto-hide-scrollbars":
		return pick(system.scrollbars_auto_hide, "on", "off"), true
	case "paging":
		return pick(system.scroll_jump_to_spot, "spot", "page"), true
	case "text-scale":
		return fmt.tprintf("%g", system.text_scale), true
	case "caret-blink":
		return pick(system.caret_blink > 0, "on", "off"), true
	case "double-click":
		return fmt.tprintf("%.0f", system.double_click * 1000), true
	case "scrollbars":
		switch system.scrollbars {
		case .Automatic:
			return "automatic", true
		case .When_Scrolling:
			return "when-scrolling", true
		case .Always:
			return "always", true
		}
	case "hour-cycle":
		return fmt.tprint(system.hour_cycle), true
	case "menubar":
		return pick(system.menubar_auto_hide, "auto-hide", "shown"), true
	}

	return "", false
}

@(private = "file")
display_expect :: proc(host: ^Sdl_Host, arg, step: string) {
	name, value := split_option(arg)
	got: string
	switch name {
	case "appearance":
		got = "light"
		if host.ui.prefers_dark do got = "dark"
	case "motion":
		got = "full"
		if host.ui.prefers_reduced_motion do got = "reduce"
	case "language":
		got = host.ui.locale.tag
	case "scale":
		want, _ := strconv.parse_f32(value)
		report(host, abs(host.ui.density - want) < 0.01, step, fmt.tprintf("%g", host.ui.density))
		return
	case:
		if unread_option(name) {
			report(host, false, step, fmt.tprintf("dui reads no %s setting", name))
			return
		}

		known: bool
		got, known = setting_text(host.ui.system, name)
		if !known {
			report(host, false, step, "unknown display option")
			return
		}
	}

	report(host, got == value, step, got)
}

@(private = "file")
in_range :: proc(n: int, spec: string) -> bool {
	if dots_idx := strings.index(spec, ".."); dots_idx >= 0 {
		low, low_ok := strconv.parse_int(spec[:dots_idx])
		high, high_ok := strconv.parse_int(spec[dots_idx + 2:])
		return low_ok && high_ok && n >= low && n <= high
	}

	want, ok := strconv.parse_int(spec)
	return ok && n == want
}

@(private = "file")
live_textures :: proc(renderer: ^Renderer) -> int {
	live := 0
	for gpu_texture, handle in renderer.textures {
		if handle > 0 && gpu_texture.texture != nil do live += 1
	}

	return live
}

@(private = "file")
gpu_step :: proc(host: ^Sdl_Host, arg, step: string) {
	switch arg {
	case "lose":
		// What the renderer notes when the device stops answering; the next frame recreates it.
		host.win.gpu.lost = true
		host.win.painted = false
		wake_frame(host)
	case "oom":
		renderer := &host.win.gpu
		renderer.oom = true
		renderer.prev_valid = false
		renderer.screen_valid = false
		gpu_delete_texture(renderer, renderer.main.texture)
		renderer.main.texture = 0
		host.win.painted = false
		wake_frame(host)
	case:
		report(host, false, step, "want gpu:lose or gpu:oom")
	}
}

@(private = "file")
expect_layer :: proc(host: ^Sdl_Host, arg, step: string) {
	if arg != "match" {
		report(host, false, step, "want expect-layer:match")
		return
	}

	renderer := &host.win.gpu
	width, height: i32
	_ = sdl.GetWindowSizeInPixels(host.window, &width, &height)
	if renderer.scale > 0 {
		_ = sdl.GetWindowSize(host.window, &width, &height)
		scale := renderer.scale / window_units(host.window)
		width = i32(math.round(f32(width) * scale))
		height = i32(math.round(f32(height) * scale))
	}

	target: Gpu_Texture
	if int(renderer.main.texture) < len(renderer.textures) {
		target = renderer.textures[renderer.main.texture]
	}
	tw, th := target.w, target.h
	has_target := target.texture != nil
	if !has_target && host.win.idle_trimmed && renderer.frame_w > 0 && renderer.frame_h > 0 {
		has_target = true
		tw, th = renderer.frame_w, renderer.frame_h
	}
	when ODIN_OS == .Darwin {
		if !has_target &&
		   renderer.layer_has_drawables &&
		   renderer.frame_w > 0 &&
		   renderer.frame_h > 0 {
			has_target = true
			tw, th = renderer.frame_w, renderer.frame_h
		}
	}
	ok := has_target && tw == u32(width) && th == u32(height)
	report(host, ok, step, fmt.tprintf("drawable %dx%d, window %dx%d px", tw, th, width, height))
}

@(private = "file")
Capture :: struct {
	pixels: []u8,
	w, h:   int,
	scale:  f32,
}

@(private = "file")
Px_Box :: struct {
	x0, y0, x1, y1: int,
}

@(private = "file")
RGB :: [3]u8

// Renders the current draw list offscreen and reads it back, as the next paint would show it.
@(private = "file")
capture_frame :: proc(host: ^Sdl_Host) -> (Capture, bool) {
	renderer := &host.win.gpu
	if host.out == nil do return {}, false

	for _ in 0 ..< CAPTURE_TRIES {
		render(
			renderer,
			host.out.commands,
			host.out.clear_color,
			has_gpu = host.out.has_gpu,
			direct = false,
			force_present = true,
		)
		if !renderer.partial do break

		gpu_end_frame(renderer, false)
	}

	pixels, w, h, ok := gpu_capture(renderer)
	gpu_end_frame(renderer, false)

	// What shows through a see-through window is the material behind it, kept out of alpha.
	if backdrop, see_through := window_backdrop(host.window); ok && see_through {
		pixels_backdrop(pixels, backdrop)
	}

	return {pixels, int(w), int(h), renderer.density}, ok
}

@(private = "file")
px_box :: proc(capture: Capture, rect: Rect) -> Px_Box {
	scale := capture.scale
	left := int(math.floor(rect.x * scale))
	top := int(math.floor(rect.y * scale))
	right := int(math.ceil((rect.x + rect.w) * scale))
	bottom := int(math.ceil((rect.y + rect.h) * scale))
	return {
		clamp(left, 0, capture.w),
		clamp(top, 0, capture.h),
		clamp(right, 0, capture.w),
		clamp(bottom, 0, capture.h),
	}
}

@(private = "file")
px_at :: proc(capture: Capture, x, y: int) -> RGB {
	pixel_idx := (y * capture.w + x) * 4
	return {
		capture.pixels[pixel_idx],
		capture.pixels[pixel_idx + 1],
		capture.pixels[pixel_idx + 2],
	}
}

@(private = "file")
alpha_at :: proc(capture: Capture, x, y: int) -> u8 {
	return capture.pixels[(y * capture.w + x) * 4 + 3]
}

@(private = "file")
channel_linear :: proc(v: u8) -> f64 {
	f := f64(v) / 255
	if f <= 0.04045 do return f / 12.92

	return math.pow((f + 0.055) / 1.055, 2.4)
}

@(private = "file")
luminance :: proc(c: RGB) -> f64 {
	return(
		0.2126 * channel_linear(c.r) +
		0.7152 * channel_linear(c.g) +
		0.0722 * channel_linear(c.b) \
	)
}

@(private = "file")
contrast :: proc(a, b: RGB) -> f64 {
	luminance_a := luminance(a)
	luminance_b := luminance(b)
	return (max(luminance_a, luminance_b) + 0.05) / (min(luminance_a, luminance_b) + 0.05)
}

@(private = "file")
distance :: proc(a, b: RGB) -> int {
	dr := int(a.r) - int(b.r)
	dg := int(a.g) - int(b.g)
	db := int(a.b) - int(b.b)
	return int(math.sqrt(f64(dr * dr + dg * dg + db * db)))
}

@(private = "file")
blend :: proc(color: Color, alpha: f32, under: RGB) -> RGB {
	a := clamp(f32(color.a) / 255 * alpha, 0, 1)
	mix :: proc(top, bottom: u8, a: f32) -> u8 {
		return u8(math.round(f32(top) * a + f32(bottom) * (1 - a)))
	}

	return {mix(color.r, under.r, a), mix(color.g, under.g, a), mix(color.b, under.b, a)}
}

@(private = "file")
hex :: proc(c: RGB) -> string {
	return fmt.tprintf("#%02x%02x%02x", c.r, c.g, c.b)
}

// Colours bucketed at 4 bits a channel; a bucket's colour is the mean of its pixels.
@(private = "file")
Hist :: struct {
	count: [4096]int,
	sum:   [4096][3]int,
	total: int,
}

@(private = "file")
hist_add :: proc(hist: ^Hist, c: RGB) {
	bucket := int(c.r >> 4) << 8 | int(c.g >> 4) << 4 | int(c.b >> 4)
	hist.count[bucket] += 1
	hist.sum[bucket] += {int(c.r), int(c.g), int(c.b)}
	hist.total += 1
}

@(private = "file")
hist_color :: proc(hist: ^Hist, bucket: int) -> RGB {
	count := max(hist.count[bucket], 1)
	sum := hist.sum[bucket]
	return {u8(sum[0] / count), u8(sum[1] / count), u8(sum[2] / count)}
}

@(private = "file")
hist_mode :: proc(hist: ^Hist) -> (RGB, bool) {
	best := -1
	for count, bucket in hist.count {
		if count > 0 && (best < 0 || count > hist.count[best]) {
			best = bucket
		}
	}

	if best < 0 do return {}, false

	return hist_color(hist, best), true
}

@(private = "file")
hist_box :: proc(hist: ^Hist, capture: Capture, box: Px_Box, skip: Px_Box = {}) {
	for y in box.y0 ..< box.y1 {
		for x in box.x0 ..< box.x1 {
			if x >= skip.x0 && x < skip.x1 && y >= skip.y0 && y < skip.y1 {
				continue
			}

			hist_add(hist, px_at(capture, x, y))
		}
	}
}

@(private = "file")
grow :: proc(rect: Rect, by: f32) -> Rect {
	return {rect.x - by, rect.y - by, rect.w + by * 2, rect.h + by * 2}
}

@(private = "file")
intersect :: proc(a, b: Rect) -> Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.w, b.x + b.w)
	y1 := min(a.y + a.h, b.y + b.h)
	return {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

@(private = "file")
contains :: proc(outer, inner: Rect, slack: f32 = 0.5) -> bool {
	return(
		inner.x >= outer.x - slack &&
		inner.y >= outer.y - slack &&
		inner.x + inner.w <= outer.x + outer.w + slack &&
		inner.y + inner.h <= outer.y + outer.h + slack \
	)
}

@(private = "file")
has_point :: proc(rect: Rect, point: Vec2) -> bool {
	return(
		point.x >= rect.x &&
		point.x <= rect.x + rect.w &&
		point.y >= rect.y &&
		point.y <= rect.y + rect.h \
	)
}

@(private = "file")
window_rect :: proc(host: ^Sdl_Host) -> Rect {
	return {0, 0, host.ui.size.x, host.ui.size.y}
}

// The part of the node inside the window and every scroll area around it.
@(private = "file")
shown_rect :: proc(host: ^Sdl_Host, node: A11y_Node) -> Rect {
	nodes := host.out.a11y
	rect := intersect(node.rect, window_rect(host))
	for parent_idx := node.parent; parent_idx >= 0; parent_idx = nodes[parent_idx].parent {
		parent := nodes[parent_idx]
		if parent.role == .Scroll_Area || parent.role == .Listbox {
			rect = intersect(rect, parent.rect)
		}
	}

	return rect
}

@(private = "file")
node_disabled :: proc(host: ^Sdl_Host, node: A11y_Node) -> bool {
	nodes := host.out.a11y
	if .Disabled in node.states do return true

	for parent_idx := node.parent; parent_idx >= 0; parent_idx = nodes[parent_idx].parent {
		if .Disabled in nodes[parent_idx].states do return true
	}

	return false
}

// The deepest node whose rect holds the point.
@(private = "file")
owner_of :: proc(host: ^Sdl_Host, point: Vec2) -> (A11y_Node, bool) {
	best_idx := -1
	best_area: f32
	for node, node_idx in host.out.a11y {
		if node.rect.w <= 0 || !has_point(node.rect, point) do continue

		area := node.rect.w * node.rect.h
		if best_idx < 0 || area <= best_area {
			best_idx = node_idx
			best_area = area
		}
	}
	if best_idx < 0 do return {}, false

	return host.out.a11y[best_idx], true
}

@(private = "file")
find_node :: proc(host: ^Sdl_Host, spec, step: string) -> (A11y_Node, bool) {
	node, found := find_label(host.out.a11y, strings.trim_prefix(spec, "@"))
	if !found do report(host, false, step, "no such node")

	return node, found
}

@(private = "file")
Text_Span :: struct {
	rect:    Rect,
	shown:   Rect,
	color:   Color,
	opacity: f32,
	text:    string,
	font:    Font,
	icon:    bool,
}

// Every text run in the draw list with its box, the part left after clipping, and its opacity.
@(private = "file")
text_spans :: proc(host: ^Sdl_Host) -> [dynamic]Text_Span {
	spans := make([dynamic]Text_Span, context.temp_allocator)
	window := window_rect(host)
	clip := window
	opacities := make([dynamic]f32, context.temp_allocator)
	opacity: f32 = 1

	for command in host.out.commands {
		#partial switch command.kind {
		case .Clip:
			clip = window
			if command.rect.w >= 0 do clip = intersect(command.rect, window)
		case .Group_Begin:
			append(&opacities, opacity)
			opacity *= command.opacity
		case .Group_End:
			if len(opacities) > 0 {
				opacity = pop(&opacities)
			}
		case .Text:
			shaped := shape(&host.ui, command.font, command.size, command.text, command.rtl)
			height := shaped.ascent + shaped.descent
			if height <= 0 do height = command.size * 1.2

			rect := Rect{command.rect.x, command.rect.y, shaped.width, height}
			append(
				&spans,
				Text_Span {
					rect,
					intersect(rect, clip),
					command.color,
					opacity,
					command.text,
					command.font,
					false,
				},
			)
		case .Line:
			half := command.width / 2
			low := Vec2{min(command.a.x, command.b.x), min(command.a.y, command.b.y)} - half
			high := Vec2{max(command.a.x, command.b.x), max(command.a.y, command.b.y)} + half
			rect := Rect{low.x, low.y, high.x - low.x, high.y - low.y}
			append(
				&spans,
				Text_Span{rect, intersect(rect, clip), command.color, opacity, "", 0, true},
			)
		case .Rect:
			color := command.border
			if command.color.a > 0 do color = command.color
			if color.a == 0 do continue

			append(
				&spans,
				Text_Span {
					command.rect,
					intersect(command.rect, clip),
					color,
					opacity,
					"",
					0,
					true,
				},
			)
		case .Svg:
			if command.color.a == 0 do continue

			append(
				&spans,
				Text_Span {
					command.rect,
					intersect(command.rect, clip),
					command.color,
					opacity * command.opacity,
					"",
					0,
					true,
				},
			)
		}
	}

	return spans
}

// The text colour and the background it sits on, sampled from the rows above and below the glyphs.
@(private = "file")
span_contrast :: proc(capture: Capture, span: Text_Span) -> (ratio: f64, fg, bg: RGB, seen: bool) {
	if span.shown.w < 1 || span.shown.h < 1 || span.color.a == 0 || span.opacity <= 0 {
		return ratio, fg, bg, seen
	}

	box := px_box(capture, span.shown)
	if box.x1 <= box.x0 || box.y1 <= box.y0 do return ratio, fg, bg, seen

	edges := new(Hist, context.temp_allocator)
	pad := max(int(capture.scale * 2), 1)
	hist_box(edges, capture, {box.x0, box.y0, box.x1, min(box.y0 + pad, box.y1)})
	hist_box(edges, capture, {box.x0, max(box.y1 - pad, box.y0), box.x1, box.y1})

	ok: bool
	bg, ok = hist_mode(edges)
	if !ok do return ratio, fg, bg, seen

	fg = blend(span.color, span.opacity, bg)
	matches := 0
	for y in box.y0 ..< box.y1 {
		for x in box.x0 ..< box.x1 {
			if distance(px_at(capture, x, y), fg) <= TEXT_MATCH_DISTANCE {
				matches += 1
			}
		}
	}

	return contrast(fg, bg), fg, bg, matches >= 3
}

// An icon's colour against the colour just around its strokes.
@(private = "file")
icon_contrast :: proc(capture: Capture, icon: Text_Span) -> (ratio: f64, fg, bg: RGB, seen: bool) {
	if icon.shown.w < 1 || icon.shown.h < 1 || icon.opacity <= 0 {
		return ratio, fg, bg, seen
	}

	ring := new(Hist, context.temp_allocator)
	hist_box(ring, capture, px_box(capture, grow(icon.shown, 2)), px_box(capture, icon.shown))

	ok: bool
	bg, ok = hist_mode(ring)
	if !ok do return ratio, fg, bg, seen

	fg = blend(icon.color, icon.opacity, bg)
	box := px_box(capture, icon.shown)
	matches := 0
	for y in box.y0 ..< box.y1 {
		for x in box.x0 ..< box.x1 {
			if distance(px_at(capture, x, y), fg) <= TEXT_MATCH_DISTANCE {
				matches += 1
			}
		}
	}

	return contrast(fg, bg), fg, bg, matches >= 3
}

// How far the node stands out from what surrounds it: the best contrast between a colour covering
// part of it and the colour just outside it. Text boxes are left out of the node's colours.
@(private = "file")
boundary_contrast :: proc(
	capture: Capture,
	rect: Rect,
	spans: []Text_Span,
) -> (
	ratio: f64,
	inside, outside: RGB,
) {
	ring := new(Hist, context.temp_allocator)
	hist_box(ring, capture, px_box(capture, grow(rect, 4)), px_box(capture, grow(rect, 1)))

	ok: bool
	outside, ok = hist_mode(ring)
	if !ok do return ratio, inside, outside

	box := px_box(capture, rect)
	interior := new(Hist, context.temp_allocator)
	for y in box.y0 ..< box.y1 {
		row: for x in box.x0 ..< box.x1 {
			for span in spans {
				text_box := px_box(capture, span.shown)
				if x >= text_box.x0 && x < text_box.x1 && y >= text_box.y0 && y < text_box.y1 {
					continue row
				}
			}
			hist_add(interior, px_at(capture, x, y))
		}
	}

	for count, bucket in interior.count {
		if count == 0 || f64(count) < f64(interior.total) * UI_MIN_SHARE {
			continue
		}

		color := hist_color(interior, bucket)
		if color_contrast := contrast(color, outside); color_contrast > ratio {
			ratio = color_contrast
			inside = color
		}
	}

	return ratio, inside, outside
}

@(private = "file")
spans_in :: proc(spans: []Text_Span, rect: Rect) -> [dynamic]Text_Span {
	inside := make([dynamic]Text_Span, context.temp_allocator)
	for span in spans {
		if has_point(rect, {span.rect.x + 1, span.rect.y + span.rect.h / 2}) {
			append(&inside, span)
		}
	}

	return inside
}

@(private = "file")
text_role :: proc(role: Role) -> bool {
	#partial switch role {
	case .None, .Static_Text, .Heading, .Link:
		return true
	}

	return false
}

// Drawn almost transparent, like a close button that shows on hover.
@(private = "file")
node_faded :: proc(host: ^Sdl_Host, id: Id) -> bool {
	alpha: f32 = 1
	for node_idx := ui_node_index(host, id);
	    node_idx >= 0;
	    node_idx = host.ui.nodes[node_idx].parent {
		n := &host.ui.nodes[node_idx]
		if .Has_Opacity in n.bits {
			opacity := host.ui.node_extras[n.extra_idx].opacity
			if opacity > 0 && opacity < 1 do alpha *= opacity
		}
	}

	return alpha < 0.1
}

@(private = "file")
ui_role :: proc(role: Role) -> bool {
	#partial switch role {
	case .Button,
	     .Checkbox,
	     .Switch,
	     .Radio,
	     .Slider,
	     .Text_Field,
	     .Text_Area,
	     .Password_Field,
	     .Search_Field,
	     .Combobox:
		return true
	}

	return false
}

@(private = "file")
short :: proc(text: string) -> string {
	if len(text) <= 24 do return text

	return fmt.tprintf("%s…", text[:24])
}

@(private = "file")
Contrast_Miss :: struct {
	what:  string,
	ratio: f64,
}

// A segment shows its label and nothing else, unlike a checkbox or a radio with its mark.
@(private = "file")
holds_only_text :: proc(host: ^Sdl_Host, id: Id) -> bool {
	node_idx := ui_node_index(host, id)
	if node_idx < 0 do return false

	first := host.ui.nodes[node_idx].first
	return first >= 0 && host.ui.nodes[first].kind == .Text && host.ui.nodes[first].next < 0
}

// The node's contrast: text nodes by their text, controls by their boundary, and buttons and
// segments by their boundary or their label, whichever stands out more (WCAG 1.4.11 asks for a
// boundary only where nothing else shows the control).
@(private = "file")
node_contrast :: proc(
	capture: Capture,
	host: ^Sdl_Host,
	node: A11y_Node,
	spans: []Text_Span,
) -> (
	ratio: f64,
	detail: string,
	measured: bool,
) {
	rect := shown_rect(host, node)
	if rect.w < 2 || rect.h < 2 do return ratio, detail, measured

	inside := spans_in(spans, rect)
	texts := make([dynamic]Text_Span, context.temp_allocator)
	icon: Text_Span
	has_icon := false
	for span in inside {
		if !span.icon {
			append(&texts, span)
		} else if span.rect.w * span.rect.h > rect.w * rect.h * ICON_MAX_SHARE ||
		   !contains(rect, span.rect) {
			continue
		} else if !has_icon {
			icon = span
			has_icon = true
		} else {
			x0 := min(icon.rect.x, span.rect.x)
			y0 := min(icon.rect.y, span.rect.y)
			x1 := max(icon.rect.x + icon.rect.w, span.rect.x + span.rect.w)
			y1 := max(icon.rect.y + icon.rect.h, span.rect.y + span.rect.h)
			icon.rect = {x0, y0, x1 - x0, y1 - y0}
		}
	}

	text_ratio := -1.0
	for span in texts {
		span_ratio, fg, bg, seen := span_contrast(capture, span)
		if !seen do continue

		if text_ratio < 0 || span_ratio < text_ratio {
			text_ratio = span_ratio
			detail = fmt.tprintf("text %s on %s", hex(fg), hex(bg))
		}
	}

	if text_role(node.role) {
		return text_ratio, detail, text_ratio >= 0
	}

	if has_icon && node.role == .Button {
		icon.shown = intersect(icon.rect, rect)
		icon_ratio, fg, bg, seen := icon_contrast(capture, icon)
		if seen && (text_ratio < 0 || icon_ratio < text_ratio) {
			text_ratio = icon_ratio
			detail = fmt.tprintf("icon %s on %s", hex(fg), hex(bg))
		}
	}

	edge, in_color, out_color := boundary_contrast(capture, rect, texts[:])
	named_by_text := node.role == .Button || holds_only_text(host, node.id)
	if named_by_text && text_ratio > edge {
		return text_ratio, detail, true
	}

	return edge, fmt.tprintf("%s on %s", hex(in_color), hex(out_color)), edge > 0
}

@(private = "file")
expect_contrast :: proc(host: ^Sdl_Host, arg, step: string) {
	parts := strings.split(arg, "|", context.temp_allocator)
	if len(parts) != 2 {
		report(host, false, step, "want kind|ratio")
		return
	}

	want, ratio_ok := strconv.parse_f64(parts[1])
	if !ratio_ok {
		report(host, false, step, "bad ratio")
		return
	}

	capture, captured := capture_frame(host)
	if !captured {
		report(host, false, step, "frame capture failed")
		return
	}

	spans := text_spans(host)

	kind := parts[0]
	if strings.has_prefix(kind, "@") {
		node, found := find_node(host, kind, step)
		if !found do return

		ratio, detail, measured := node_contrast(capture, host, node, spans[:])
		if !measured {
			report(host, false, step, "nothing drawn to measure")
			return
		}

		report(host, ratio >= want, step, fmt.tprintf("%.2f:1, %s", ratio, detail))
		return
	}

	misses := make([dynamic]Contrast_Miss, context.temp_allocator)
	checked := 0
	switch kind {
	case "text":
		for span in spans {
			if span.icon do continue

			owner, owned := owner_of(host, {span.rect.x + 1, span.rect.y + span.rect.h / 2})
			if owned && node_disabled(host, owner) do continue

			span_ratio, fg, bg, seen := span_contrast(capture, span)
			if !seen do continue

			checked += 1
			if span_ratio < want {
				append(
					&misses,
					Contrast_Miss {
						fmt.tprintf("%q %s on %s", short(span.text), hex(fg), hex(bg)),
						span_ratio,
					},
				)
			}
		}
	case "placeholder":
		for node in host.out.a11y {
			if node.placeholder == "" || node.value != "" do continue

			for span in spans_in(spans[:], shown_rect(host, node)) {
				if span.icon || span.text != node.placeholder do continue

				span_ratio, fg, bg, seen := span_contrast(capture, span)
				if !seen do continue

				checked += 1
				if span_ratio < want {
					append(
						&misses,
						Contrast_Miss {
							fmt.tprintf("%q %s on %s", short(span.text), hex(fg), hex(bg)),
							span_ratio,
						},
					)
				}
			}
		}
	case "ui":
		for node in host.out.a11y {
			if !ui_role(node.role) || node_disabled(host, node) || node_faded(host, node.id) {
				continue
			}

			node_ratio, detail, measured := node_contrast(capture, host, node, spans[:])
			if !measured do continue

			checked += 1
			if node_ratio < want {
				what := fmt.tprintf("%s %q %s", role_name(node), short(node.label), detail)
				append(&misses, Contrast_Miss{what, node_ratio})
			}
		}
	case:
		report(host, false, step, "want text, ui, placeholder or @label")
		return
	}

	if checked == 0 {
		report(host, false, step, fmt.tprintf("no %s drawn", kind))
		return
	}

	builder := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&builder, "%d of %d below", len(misses), checked)
	for miss, miss_idx in misses {
		if miss_idx == 6 {
			strings.write_string(&builder, ", ...")
			break
		}
		fmt.sbprintf(&builder, "; %s %.2f:1", miss.what, miss.ratio)
	}

	report(host, len(misses) == 0, step, strings.to_string(builder))
}

@(private = "file")
hsv :: proc(c: RGB) -> (hue, saturation, value: f64) {
	r := f64(c.r) / 255
	g := f64(c.g) / 255
	b := f64(c.b) / 255
	high := max(r, g, b)
	low := min(r, g, b)

	value = high
	if high <= 0 do return hue, saturation, value

	span := high - low
	saturation = span / high
	if span <= 0 do return hue, saturation, value

	switch high {
	case r:
		hue = 60 * math.mod((g - b) / span, 6)
	case g:
		hue = 60 * ((b - r) / span + 2)
	case:
		hue = 60 * ((r - g) / span + 4)
	}
	if hue < 0 do hue += 360

	return hue, saturation, value
}

@(private = "file")
hue_name :: proc(hue: f64) -> string {
	switch {
	case hue < 15 || hue >= 345:
		return "red"
	case hue < 38:
		return "orange"
	case hue < 70:
		return "yellow"
	case hue < 170:
		return "green"
	case hue < 260:
		return "blue"
	case hue < 315:
		return "purple"
	}

	return "pink"
}

@(private = "file")
expect_hue :: proc(host: ^Sdl_Host, arg, step: string) {
	parts := strings.split(arg, "|", context.temp_allocator)
	if len(parts) != 2 {
		report(host, false, step, "want @label|name")
		return
	}

	node, found := find_node(host, parts[0], step)
	if !found do return

	capture, captured := capture_frame(host)
	if !captured {
		report(host, false, step, "frame capture failed")
		return
	}

	rect := shown_rect(host, node)
	selected := node.sel_end != node.sel_start
	if selected && rect.w > 8 && rect.h > 8 {
		rect = grow(rect, -2)
	}

	box := px_box(capture, rect)
	bins: [36]int
	total := 0
	saturated := 0
	for y in box.y0 ..< box.y1 {
		for x in box.x0 ..< box.x1 {
			total += 1
			hue, saturation, value := hsv(px_at(capture, x, y))
			if saturation < HUE_MIN_SATURATION || value < HUE_MIN_VALUE do continue

			bins[int(hue / 10) % 36] += 1
			saturated += 1
		}
	}

	got := "graphite"
	if saturated >= 12 && (selected || saturated >= total / 50) {
		best_bin := 0
		best_count := -1
		for i in 0 ..< 36 {
			around := bins[(i + 35) % 36] + bins[i] + bins[(i + 1) % 36]
			if around > best_count {
				best_bin = i
				best_count = around
			}
		}

		weighted := 0.0
		for offset in -1 ..= 1 {
			weighted +=
				f64(bins[(best_bin + offset + 36) % 36]) * f64(best_bin * 10 + 5 + offset * 10)
		}

		hue := math.mod(weighted / f64(max(best_count, 1)) + 360, 360)
		got = fmt.tprintf(
			"%s (hue %.0f, %d%% saturated)",
			hue_name(hue),
			hue,
			saturated * 100 / max(total, 1),
		)
	}

	report(
		host,
		strings.has_prefix(got, parts[1]) &&
		(len(got) == len(parts[1]) || got[len(parts[1])] == ' '),
		step,
		got,
	)
}

@(private = "file")
expect_scheme :: proc(host: ^Sdl_Host, arg, step: string) {
	if arg != "dark" && arg != "light" {
		report(host, false, step, "want dark or light")
		return
	}

	capture, captured := capture_frame(host)
	if !captured {
		report(host, false, step, "frame capture failed")
		return
	}

	hist := new(Hist, context.temp_allocator)
	for y := 0; y < capture.h; y += 3 {
		for x := 0; x < capture.w; x += 3 {
			hist_add(hist, px_at(capture, x, y))
		}
	}
	background, _ := hist_mode(hist)

	got := "light"
	if luminance(background) < SCHEME_DARK_LUMINANCE do got = "dark"

	report(host, got == arg, step, fmt.tprintf("%s (background %s)", got, hex(background)))
}

@(private = "file")
expect_weight :: proc(host: ^Sdl_Host, arg, step: string) {
	parts := strings.split(arg, "|", context.temp_allocator)
	if len(parts) != 2 || (parts[1] != "bold" && parts[1] != "regular") {
		report(host, false, step, "want @label|bold or regular")
		return
	}

	node, found := find_node(host, parts[0], step)
	if !found do return

	fonts := &host.win.gpu.fonts
	inside := make([dynamic]Text_Span, context.temp_allocator)
	for span in spans_in(text_spans(host)[:], node.rect) {
		if !span.icon do append(&inside, span)
	}

	if len(inside) == 0 {
		report(host, false, step, "no text drawn in the node")
		return
	}

	ok := true
	builder := strings.builder_make(context.temp_allocator)
	for span, span_idx in inside {
		weight: u16
		emboldened := false
		if face_idx := primary_face(fonts, span.font); face_idx != NO_FACE {
			face := fonts.faces[face_idx]
			weight = face.weight
			emboldened = face.embolden > 0
		}
		bold := weight >= BOLD_WEIGHT_MIN || emboldened
		if bold != (parts[1] == "bold") {
			ok = false
		}

		if span_idx > 0 do strings.write_string(&builder, ", ")
		fmt.sbprintf(&builder, "%q weight %d", short(span.text), weight)
	}

	report(host, ok, step, strings.to_string(builder))
}

@(private = "file")
expect_opaque :: proc(host: ^Sdl_Host, arg, step: string) {
	parts := strings.split(arg, "|", context.temp_allocator)
	if len(parts) != 2 || (parts[1] != "yes" && parts[1] != "no") {
		report(host, false, step, "want @label|yes or no")
		return
	}

	node, found := find_node(host, parts[0], step)
	if !found do return

	capture, captured := capture_frame(host)
	if !captured {
		report(host, false, step, "frame capture failed")
		return
	}

	lowest: u8 = 255
	box := px_box(capture, shown_rect(host, node))
	for y in box.y0 ..< box.y1 {
		for x in box.x0 ..< box.x1 {
			lowest = min(lowest, alpha_at(capture, x, y))
		}
	}

	_, see_through := window_backdrop(host.window)
	opaque := !see_through || lowest == 255

	opaque_text := "no"
	if opaque do opaque_text = "yes"

	window_text := "opaque"
	if see_through do window_text = "transparent"

	got := fmt.tprintf("%s (lowest alpha %d, window %s)", opaque_text, lowest, window_text)
	report(host, opaque == (parts[1] == "yes"), step, got)
}

@(private = "file")
Ring :: struct {
	rect:  Rect,
	clip:  Rect,
	color: Color,
	width: f32,
	alpha: f32,
}

@(private = "file")
expect_focus_ring :: proc(host: ^Sdl_Host, arg, step: string) {
	parts := strings.split(arg, "|", context.temp_allocator)
	if len(parts) != 2 {
		report(host, false, step, "want px|ratio")
		return
	}

	want_width, width_ok := strconv.parse_f32(parts[0])
	want_ratio, ratio_ok := strconv.parse_f64(parts[1])
	if !width_ok || !ratio_ok {
		report(host, false, step, "want px|ratio")
		return
	}

	focused: A11y_Node
	has_focus := false
	for node in host.out.a11y {
		if .Focused in node.states && node.rect.w > 0 {
			focused = node
			has_focus = true
		}
	}
	if !has_focus {
		report(host, false, step, "no focused node")
		return
	}

	window := window_rect(host)
	clip := window
	opacities := make([dynamic]f32, context.temp_allocator)
	opacity: f32 = 1
	rings := make([dynamic]Ring, context.temp_allocator)
	for command in host.out.commands {
		#partial switch command.kind {
		case .Clip:
			clip = window
			if command.rect.w >= 0 do clip = intersect(command.rect, window)
		case .Group_Begin:
			append(&opacities, opacity)
			opacity *= command.opacity
		case .Group_End:
			if len(opacities) > 0 {
				opacity = pop(&opacities)
			}
		case .Rect:
			if command.border.a == 0 || command.border_width <= 0 do continue

			if !contains(command.rect, focused.rect) ||
			   !contains(grow(focused.rect, 12), command.rect) {
				continue
			}

			append(&rings, Ring{command.rect, clip, command.border, command.border_width, opacity})
		case .Shadow:
			spread := (command.rect.w - command.uv.w) / 2
			if command.color.a == 0 || command.width > 0.5 || spread <= 0 do continue

			if !contains(command.rect, focused.rect) ||
			   !contains(grow(focused.rect, 12), command.rect) {
				continue
			}

			append(&rings, Ring{command.rect, clip, command.color, spread, opacity})
		}
	}

	if len(rings) == 0 {
		report(
			host,
			false,
			step,
			fmt.tprintf("no ring drawn around %s %q", role_name(focused), focused.label),
		)
		return
	}

	capture, captured := capture_frame(host)
	if !captured {
		report(host, false, step, "frame capture failed")
		return
	}

	builder := strings.builder_make(context.temp_allocator)
	passed := false
	for ring, ring_idx in rings {
		around := new(Hist, context.temp_allocator)
		hist_box(
			around,
			capture,
			px_box(capture, grow(ring.rect, 4)),
			px_box(capture, grow(ring.rect, 1)),
		)
		background, _ := hist_mode(around)
		color := blend(ring.color, ring.alpha, background)

		band := ring.width * 0.5
		samples := [?]Rect {
			{ring.rect.x + ring.rect.w / 2 - 2, ring.rect.y + band - 0.5, 4, 1},
			{ring.rect.x + ring.rect.w / 2 - 2, ring.rect.y + ring.rect.h - band - 0.5, 4, 1},
			{ring.rect.x + band - 0.5, ring.rect.y + ring.rect.h / 2 - 2, 1, 4},
			{ring.rect.x + ring.rect.w - band - 0.5, ring.rect.y + ring.rect.h / 2 - 2, 1, 4},
		}
		total := 0
		matching := 0
		for sample in samples {
			box := px_box(capture, sample)
			for y in box.y0 ..< box.y1 {
				for x in box.x0 ..< box.x1 {
					total += 1
					if distance(px_at(capture, x, y), color) <= RING_MATCH_DISTANCE {
						matching += 1
					}
				}
			}
		}

		ratio := contrast(color, background)
		clipped := !contains(ring.clip, ring.rect)
		drawn := total > 0 && matching * 2 >= total
		if drawn && !clipped && ring.width >= want_width && ratio >= want_ratio {
			passed = true
		}

		if ring_idx > 0 do strings.write_string(&builder, "; ")
		fmt.sbprintf(
			&builder,
			"%gpx %s on %s %.2f:1, %d of %d ring pixels drawn",
			ring.width,
			hex(color),
			hex(background),
			ratio,
			matching,
			total,
		)
		if clipped do strings.write_string(&builder, ", clipped")
	}

	report(host, passed, step, strings.to_string(builder))
}

display_reset :: proc() {
	display_script = {}
	when ODIN_OS == .Windows do script_wheel_lines = 0
}

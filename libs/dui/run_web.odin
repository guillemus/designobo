#+build js
package dui

App_Proc :: proc(ui: ^Context, data: rawptr)

Config :: struct {
	title:            cstring,
	size:             [2]i32,
	font:             cstring,
	font_medium:      cstring,
	font_bold:        cstring,
	font_mono:        cstring,
	font_italic:      cstring,
	font_bold_italic: cstring,
	fallbacks:        []cstring,
	styles:           Maybe(Styles),
}

Stats :: struct {
	build_ms:   f64,
	end_ms:     f64,
	render_ms:  f64,
	present_ms: f64,
	builds:     int,
	paints:     int,
	nodes:      int,
	commands:   int,
}

// The web has one window per page.
open_window :: proc(ui: ^Context) {}

window_index :: proc(ui: ^Context) -> int {
	return 0
}

stats :: proc(ui: ^Context) -> Stats {
	return (^Web_Host)(ui.host.user).stats
}

run :: proc {
	run_typed,
	run_plain,
}

run_typed :: proc(config: Config, app: proc(ui: ^Context, data: ^$T), data: ^T) -> int {
	return run_raw(config, transmute(App_Proc)app, data)
}

run_plain :: proc(config: Config, app: proc(ui: ^Context)) -> int {
	return run_raw(config, run_plain_tramp, rawptr(app))
}

@(private)
run_plain_tramp :: proc(ui: ^Context, data: rawptr) {
	(proc(ui: ^Context))(data)(ui)
}

run_raw :: proc(config: Config, app: App_Proc, data: rawptr = nil) -> int {
	host = new(Web_Host)
	host.ctx = context
	host.app = app
	host.data = data

	if config.title != nil {
		title := string(config.title)
		web_set_title(raw_data(title), len(title))
	}

	web_host := Host {
		user          = host,
		platform      = platform(),
		shape         = shape_tramp,
		clipboard_get = clip_get,
		clipboard_set = clip_set,
		image         = image_tramp,
		wake          = wake_tramp,
	}
	context_init(&host.ui, web_host)
	if styles, ok := config.styles.?; ok {
		host.ui.styles = styles
	}

	{ 	// set fonts

		sans :: "system-ui, -apple-system, Segoe UI, sans-serif"
		mono :: "ui-monospace, SFMono-Regular, Menlo, Consolas, monospace"

		index: i32
		fonts := &host.ui.fonts
		fonts.regular = add_font(&index, config.font, sans, 400)

		medium_font := config.font
		if config.font_medium != nil do medium_font = config.font_medium
		fonts.medium = add_font(&index, medium_font, sans, 500)

		bold_font := config.font
		bold_weight: i32 = 700
		if config.font_bold != nil {
			bold_font = config.font_bold
			bold_weight = 400
		}
		fonts.bold = add_font(&index, bold_font, sans, bold_weight)
		fonts.mono = add_font(&index, config.font_mono, mono, 400)

		italic_font := config.font
		if config.font_italic != nil do italic_font = config.font_italic
		fonts.italic = add_font(&index, italic_font, sans, 400, config.font_italic == nil)

		if config.font_bold_italic != nil {
			fonts.bold_italic = add_font(&index, config.font_bold_italic, sans, 400)
		} else if config.font_bold != nil {
			fonts.bold_italic = add_font(&index, config.font_bold, sans, 400, true)
		} else {
			fonts.bold_italic = add_font(&index, config.font, sans, 700, true)
		}
	}

	return 0
}

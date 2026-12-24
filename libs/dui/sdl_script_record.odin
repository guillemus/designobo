#+build !js
#+private
package dui

import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import sdl "libs/sdl3"

RECORD_FPS :: 30
AGAIN_SECONDS :: 0.01
RECORD_TAIL_SECONDS :: 0.5
RECORD_SHEET_FRAMES :: 12
TRAVEL_MIN_MS :: 250
TRAVEL_MAX_MS :: 800
TRAVEL_MS_PER_POINT :: 0.45
TRAVEL_REST :: 0.14
TRAVEL_MIN_DISTANCE :: 3

// A video of the run: while one records the app runs on the video's clock, a frame per 1/30 s
// however long a frame takes to draw, so animations and waits come out at their real pace.
Record :: struct {
	on:      bool,
	path:    string,
	ffmpeg:  ^libc.FILE,
	log:     ^libc.FILE,
	size:    [2]u32,
	frames:  int,
	clock:   f64,
	// Added to the real clock once a recording ends, so the app's time doesn't jump back.
	shift:   f64,
	tailed:  bool,
	caption: string,
	ticker:  [3]string,
	quiet:   bool,
}

script_host :: proc(ui: ^UI) -> ^Sdl_Host {
	host := (^Sdl_Host)(ui.host.user)
	if host.main != nil do host = host.main
	return host
}

script_clone :: proc(script: ^Script, step: string) -> string {
	return strings.clone(step)
}

script_now :: proc(host: ^Sdl_Host, real: f64) -> f64 {
	record := &host.script.record
	if record.on do return record.clock
	if script_args.virtual && host.script.active do return host.script.clock
	return real + record.shift
}

script_app_step :: proc(host: ^Sdl_Host, command, arg: string) -> bool {
	for step in script_hooks.steps {
		if step.name != command do continue

		switch step.run(&host.ui, arg, host.data) {
		case .Next:
		case .Again:
			host.script.at -= 1
			host.script.wait_until = now(host) + AGAIN_SECONDS
		case .Settle:
			host.script.idle = true
			host.script.idle_until = now(host) + idle_seconds()
		}
		wake_frame(host)
		return true
	}
	return false
}

script_busy :: proc(host: ^Sdl_Host) -> bool {
	if host.ui.awaited_at > 0 || host.out.next_frame || momentum_running() do return true
	// The host asks for frames of its own.
	if host.out.wake_at != host.ui.wake_at do return true
	if script_hooks.busy != nil do return script_hooks.busy(&host.ui, host.data)
	return false
}

app_targets :: proc(host: ^Sdl_Host) -> []Script_Target {
	if script_hooks.targets == nil do return nil

	out := make([dynamic]Script_Target, context.temp_allocator)
	script_hooks.targets(&host.ui, host.data, &out)
	return out[:]
}

// An app target by [role:]label[#n]: the nth exact label, else the nth starting with it.
find_app_target :: proc(host: ^Sdl_Host, spec: string) -> (A11y_Node, bool) {
	targets := app_targets(host)
	if len(targets) == 0 do return {}, false

	label := spec
	nth := 1
	if hash_idx := strings.last_index_byte(label, '#'); hash_idx > 0 {
		if wanted, ok := strconv.parse_int(label[hash_idx + 1:]); ok && wanted > 0 {
			nth = wanted
			label = label[:hash_idx]
		}
	}
	role := ""
	if colon_idx := strings.index_byte(label, ':'); colon_idx > 0 {
		role = label[:colon_idx]
		label = label[colon_idx + 1:]
	}

	for prefix in ([2]bool{false, true}) {
		seen := 0
		for found in targets {
			if role != "" && found.role != role do continue
			if found.rect.w <= 0 || found.rect.h <= 0 do continue

			hit := found.label == label
			if prefix do hit = strings.has_prefix(found.label, label)
			if !hit do continue

			seen += 1
			if seen == nth do return A11y_Node{label = found.label, rect = found.rect}, true
		}
	}
	return {}, false
}

snapshot_app_targets :: proc(host: ^Sdl_Host) {
	for found in app_targets(host) {
		rect := found.rect
		out_printfln(
			"%s %q @%.0f,%.0f",
			found.role,
			found.label,
			rect.x + rect.w / 2,
			rect.y + rect.h / 2,
		)
	}
}

script_record :: proc(host: ^Sdl_Host, command, arg: string) -> bool {
	script := &host.script
	record := &script.record
	switch command {
	case "record":
		record_start(host, arg)

	case "record-stop":
		record_stop(script)

	case "caption":
		delete(record.caption)
		record.caption = strings.clone(arg)
		wake_frame(host)

	case "ticker":
		record.quiet = arg == "off"

	case "note":
		out_println("note:", arg)
		record_log(host, arg)

	case "wait-real":
		ms, _ := strconv.parse_f64(arg)
		script.real_until = sdl.GetTicksNS() + u64(ms * NS_PER_MS)

	case "notch", "cmdwheel":
		parts := strings.split(arg, "|", context.temp_allocator)
		if len(parts) < 2 {
			report(host, false, fmt.tprintf("%s:%s", command, arg), "want target|n")
			return true
		}

		pos, pos_ok := pointer_at(host, parts[0])
		if !pos_ok do return true

		amount, _ := strconv.parse_f32(parts[1])
		with_cmd := command == "cmdwheel" || len(parts) > 2 && parts[2] == "cmd"
		push_at(host, ev_move(host, pos), 0)
		if with_cmd do with_mod(host, {.LGUI}, sdl.K_LGUI, true)
		if command == "notch" {
			event := ev_wheel(host, pos, {})
			event.wheel.y = amount
			event.wheel.integer_y = i32(amount)
			push_at(host, event, STEP_GAP)
		} else {
			push_at(host, ev_wheel(host, pos, {0, amount}), STEP_GAP)
		}
		if with_cmd do with_mod(host, {.LGUI}, sdl.K_LGUI, false)

	case:
		return false
	}
	return true
}

record_start :: proc(host: ^Sdl_Host, path: string) {
	script := &host.script
	record_stop(script)
	if libc.system(HAS_FFMPEG) != 0 {
		out_println("FAIL record needs ffmpeg on the PATH")
		script.fails += 1
		return
	}

	if dir, _ := os.split_path(path); dir != "" {
		_ = os.make_directory_all(dir)
	}
	record := &script.record
	record.clock = now(host)
	record.on = true
	record.path = strings.clone(path)
	record.frames = 0
	record.size = {}
	record.tailed = false
	log_path := fmt.ctprintf("%s.log", strings.trim_suffix(path, ".mp4"))
	record.log = libc.fopen(log_path, "w")
	out_println("recording", path)
}

// Ends the video, and saves a contact sheet of 12 of its frames beside it (path-sheet.png), to
// look it over without watching it.
record_stop :: proc(script: ^Script) {
	record := &script.record
	if !record.on do return

	record.on = false
	script.clock = record.clock
	record.shift = record.clock - f64(sdl.GetTicksNS()) / NS_PER_SECOND
	if record.ffmpeg != nil {
		posix.pclose((^posix.FILE)(record.ffmpeg))
		record.ffmpeg = nil
	}
	if record.log != nil {
		libc.fclose(record.log)
		record.log = nil
	}
	out_printfln("recorded %d frames (%.1f s)", record.frames, f64(record.frames) / RECORD_FPS)
	defer {
		delete(record.path)
		record.path = ""
	}
	if record.frames == 0 do return

	base := strings.trim_suffix(record.path, ".mp4")
	sheet := fmt.tprintf("%s-sheet.png", base)
	// Without -nostdin, ffmpeg sets up the terminal it inherits, and macOS stops it for good when the
	// app runs in the background there.
	sheet_command := fmt.ctprintf(
		"ffmpeg -nostdin -loglevel error -y -i %s -vf \"select=not(mod(n\\,%d)),scale=480:-2,tile=4x3\" -frames:v 1 -fps_mode vfr %s",
		sh_quote(record.path),
		max(record.frames / RECORD_SHEET_FRAMES, 1),
		sh_quote(sheet),
	)
	if libc.system(sheet_command) == 0 {
		out_println("sheet", sheet)
	}
}

// At the end of the script a recording keeps going a moment, for the last step's effect.
record_tail :: proc(host: ^Sdl_Host) -> bool {
	record := &host.script.record
	if !record.on do return false

	if !record.tailed {
		record.tailed = true
		host.script.wait_until = now(host) + RECORD_TAIL_SECONDS
		return true
	}
	record_stop(&host.script)
	return false
}

// After the frame is drawn, before it is shown: saves a shot, adds a video frame.
script_rendered :: proc(host: ^Sdl_Host) {
	script := &host.script
	if script.pending_shot != "" && !host.win.gpu.held {
		backdrop: Maybe([3]u8)
		if color, see_through := window_backdrop(host.window); see_through do backdrop = color
		if screenshot(&host.win.gpu, script.pending_shot, backdrop) {
			out_println("shot", script.pending_shot)
		} else {
			out_println("FAIL shot", script.pending_shot, sdl.GetError())
			script.fails += 1
		}
		delete(script.pending_shot)
		script.pending_shot = ""
	}

	// A frame still waiting on glyphs or images is left out; the video's clock waits for them.
	record := &script.record
	if !record.on || script.real_until > 0 || host.win.gpu.held do return

	pixels, w, h, ok := gpu_capture(&host.win.gpu)
	if !ok do return

	if record.ffmpeg == nil {
		ffmpeg_command := fmt.ctprintf(
			"ffmpeg -loglevel error -y -f rawvideo -pix_fmt rgba -s %dx%d -framerate %d -i - -vf \"pad=ceil(iw/2)*2:ceil(ih/2)*2\" -c:v libx264 -preset ultrafast -pix_fmt yuv420p %s",
			w,
			h,
			RECORD_FPS,
			sh_quote(record.path),
		)
		// A failed ffmpeg must stop the recording, not kill the app on the next write.
		when ODIN_OS != .Windows do posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
		record.ffmpeg = (^libc.FILE)(posix.popen(ffmpeg_command, PIPE_WRITE))
		record.size = {w, h}
		if record.ffmpeg == nil {
			out_println("FAIL record can't start ffmpeg")
			script.fails += 1
			record_stop(script)
			return
		}
	}
	if record.size != {w, h} {
		out_println("recording stopped: the window changed size")
		record_stop(script)
		return
	}

	libc.fwrite(raw_data(pixels), 1, uint(len(pixels)), record.ffmpeg)
	record.frames += 1
	record.clock += 1.0 / RECORD_FPS
}

record_log :: proc(host: ^Sdl_Host, line: string) {
	record := &host.script.record
	if record.log == nil do return

	seconds := f64(record.frames) / RECORD_FPS
	minutes := int(seconds) / 60
	stamped := fmt.tprintf("[%02d:%04.1f] %s\n", minutes, seconds - f64(minutes * 60), line)
	libc.fwrite(raw_data(stamped), 1, uint(len(stamped)), record.log)
	libc.fflush(record.log)
}

// Logs a step in the recording, and shows it in the ticker at the bottom of the video.
record_step :: proc(host: ^Sdl_Host, step: string) {
	record := &host.script.record
	if !record.on do return

	record_log(host, fmt.tprintf("> %s", step))
	command, _, arg := strings.partition(step, ":")
	text := step
	switch command {
	case "wait",
	     "wait-real",
	     "idle",
	     "caption",
	     "ticker",
	     "record",
	     "record-stop",
	     "log",
	     "snapshot",
	     "shot":
		return
	case "note":
		text = arg
	}

	delete(record.ticker[0])
	record.ticker[0] = record.ticker[1]
	record.ticker[1] = record.ticker[2]
	record.ticker[2] = strings.clone(text)
}

// While recording, the pointer travels to where a step presses first, as a person's would.
record_travel :: proc(host: ^Sdl_Host, to: [2]f32) {
	if !host.script.record.on do return

	from := host.ui.pointer.raw_pos
	delta := to - from
	distance := abs(delta.x) + abs(delta.y)
	if distance < TRAVEL_MIN_DISTANCE do return

	ms := clamp(TRAVEL_MIN_MS + TRAVEL_MS_PER_POINT * distance, TRAVEL_MIN_MS, TRAVEL_MAX_MS)
	glide_eased(host, from, to, f64(ms))
	push_at(host, ev_move(host, to), TRAVEL_REST)
}

// Moves the pointer from a to b over ms, a move per video frame, easing in and out.
glide_eased :: proc(host: ^Sdl_Host, from, to: [2]f32, ms: f64) {
	steps := max(int(ms / 1000 * RECORD_FPS), 1)
	push_at(host, ev_move(host, from), 0)
	for step_idx in 1 ..= steps {
		t := f32(step_idx) / f32(steps)
		eased := t * t * (3 - 2 * t)
		push_at(host, ev_move(host, from + (to - from) * eased), 1.0 / RECORD_FPS)
	}
}

// Recordings show the pointer (a dot, bigger while pressed), a caption and the last steps.
script_overlay :: proc(host: ^Sdl_Host, commands: []Command) -> []Command {
	record := &host.script.record
	if !record.on do return commands

	ui := &host.ui
	out := make([dynamic]Command, 0, len(commands) + 16, context.temp_allocator)
	append(&out, ..commands)
	append(&out, Command{kind = .Clip, rect = {-1, -1, -1, -1}})

	font := ui.fonts.medium
	if font == 0 do font = ui.fonts.regular
	if record.caption != "" {
		size: f32 = 15
		width := shape(ui, font, size, record.caption).width
		pill := Rect{(ui.size.x - width) / 2 - 20, 24, width + 40, 44}
		append(
			&out,
			Command{kind = .Shadow, rect = pill, radius = 22, width = 24, color = {0, 0, 0, 90}},
		)
		append(
			&out,
			Command {
				kind = .Rect,
				rect = pill,
				radius = 22,
				color = {28, 28, 30, 235},
				border = {255, 255, 255, 40},
				border_width = 1,
			},
		)
		text_pos := Rect{pill.x + 20, pill.y + pill.h / 2 - size * 0.62, 0, 0}
		append(
			&out,
			Command {
				kind = .Text,
				rect = text_pos,
				text = record.caption,
				font = font,
				size = size,
				color = {255, 255, 255, 255},
			},
		)
	}

	if !record.quiet {
		size: f32 = 12
		y := ui.size.y - 16
		for step_idx := len(record.ticker) - 1; step_idx >= 0; step_idx -= 1 {
			text := record.ticker[step_idx]
			if text == "" do continue

			newest := step_idx == len(record.ticker) - 1
			width := min(shape(ui, ui.fonts.regular, size, text).width, ui.size.x / 2)
			row := Rect{16, y - 24, width + 16, 24}
			fill := Color{0, 0, 0, 120}
			ink := Color{220, 220, 220, 255}
			if newest {
				fill = {0, 0, 0, 200}
				ink = {255, 196, 64, 255}
			}
			append(&out, Command{kind = .Rect, rect = row, radius = 6, color = fill})
			append(&out, Command{kind = .Clip, rect = row})
			text_pos := Rect{row.x + 8, row.y + 12 - size * 0.62, 0, 0}
			append(
				&out,
				Command {
					kind = .Text,
					rect = text_pos,
					text = text,
					font = ui.fonts.regular,
					size = size,
					color = ink,
				},
			)
			append(&out, Command{kind = .Clip, rect = {-1, -1, -1, -1}})
			y -= 28
		}
	}

	dot_size: f32 = 22
	dot_alpha: u8 = 110
	if ui.pointer.down[.Left] {
		dot_size = 30
		dot_alpha = 150
	}
	pos := ui.pointer.raw_pos
	dot := Rect{pos.x - dot_size / 2, pos.y - dot_size / 2, dot_size, dot_size}
	append(
		&out,
		Command {
			kind = .Rect,
			rect = dot,
			radius = dot_size / 2,
			color = {255, 255, 255, dot_alpha},
			border = {0, 0, 0, 140},
			border_width = 2,
		},
	)
	return out[:]
}

// Windows runs commands with cmd, where only double quotes quote, and its pipes are text unless
// asked for binary.
when ODIN_OS == .Windows {
	HAS_FFMPEG :: "where ffmpeg >nul 2>nul"
	PIPE_WRITE :: "wb"

	// No Windows path has a double quote in it.
	sh_quote :: proc(text: string) -> string {
		return strings.concatenate({`"`, text, `"`}, context.temp_allocator)
	}
} else {
	HAS_FFMPEG :: "command -v ffmpeg >/dev/null"
	PIPE_WRITE :: "w"

	sh_quote :: proc(text: string) -> string {
		escaped, _ := strings.replace_all(text, "'", `'\''`, context.temp_allocator)
		return strings.concatenate({"'", escaped, "'"}, context.temp_allocator)
	}
}

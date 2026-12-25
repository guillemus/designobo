package designobo

import "app:config"
import "core:c"
import "core:encoding/json"
import "core:fmt"
import "core:image/png"
import "core:math"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "libs:dui"

// Commands of test builds (DUI_TEST) that save the tests from starting a process per question:
//
//   designobo batch                    CLI commands from stdin, [{"args": [...], "stdin": "..."}, ...]
//   designobo pixels size FILE         a PNG's width and height
//   designobo pixels count FILE LOW HIGH [WxH+X+Y]
//                                      pixels whose red, green and blue are all within LOW..HIGH,
//                                      each r,g,b
//   designobo pixels block FILE LOW HIGH N [WxH+X+Y]
//                                      the box, WxH+X+Y in the crop, around every N by N block of
//                                      such pixels; nothing without one
//   designobo pixels diff A B [WxH+X+Y]
//                                      how much differs, as ImageMagick's AE: each pixel's mean
//                                      difference over its four channels, added up. Rounded up, so
//                                      only equal pictures give 0. For two folders, a line for each
//                                      PNG of A: its name, a tab and the difference

// What timeout(1) exits with when it ran out.
@(private = "file")
TIMED_OUT :: 124

// Ends every command of the batch, followed by its exit code.
@(private = "file")
BATCH_MARK :: "\x1e"

// DESIGNOBO_TIMEOUT: ends a CLI command that hangs.
test_timeout_start :: proc(seconds: int) {
	if seconds <= 0 do return

	posix.signal(.SIGALRM, proc "c" (_: posix.Signal) {
		posix._exit(TIMED_OUT)
	})
	posix.alarm(c.uint(seconds))
}

// How many test processes may have the GPU open at once: 5 of any kind, and a CLI command that draws.
// A case's app keeps its slot while its commands draw, so they have one of their own besides, or all
// could wait on each other. css-test, the renderer's tests and Chrome take the apps' slots, through
// with-gpu-slot in tools/lib.nu, which has the same count.
@(private = "file")
GPU_APPS :: 5
@(private = "file")
GPU_COMMANDS :: 1

@(private = "file")
GPU_SLOT_POLL :: 5 * time.Millisecond

// As long as a whole suite may keep them. Past it something holds one that shouldn't.
@(private = "file")
GPU_SLOT_WAIT :: 180 * time.Second

// What lockf(1) exits with when it can't have the lock.
@(private = "file")
GPU_SLOT_BUSY :: 75

foreign import libc "system:c"

@(private = "file")
LOCK_EX :: 2
@(private = "file")
LOCK_NB :: 4

foreign libc {
	// Not fcntl's locks: lockf(1) takes these.
	@(private = "file")
	flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}

// With DESIGNOBO_GPU_SLOTS, waits for a slot before the GPU is opened. The process keeps it, and
// the system frees it however the process ends.
test_gpu_slot_take :: proc(for_app: bool) {
	folder := config.env.gpu_slots
	if folder == "" || (for_app && config.env.null_gpu) do return

	// A command takes an app's when its own is taken: it waits for nobody while it has it.
	slots: [GPU_COMMANDS + GPU_APPS]posix.FD
	count := 0
	if !for_app {
		for i in 0 ..< GPU_COMMANDS {
			slots[count] = gpu_slot_open(folder, "command", i)
			count += 1
		}
	}
	for i in 0 ..< GPU_APPS {
		slots[count] = gpu_slot_open(folder, "app", i)
		count += 1
	}

	// Waiting for others isn't the command's own time: what was left of it goes on afterwards.
	seconds_left := posix.alarm(0)
	started := time.tick_now()
	for !gpu_slot_try(slots[:count], folder) {
		if time.tick_since(started) > GPU_SLOT_WAIT {
			gpu_slot_fail(
				"no GPU slot came free in %v: other tests hold every one of %s (lsof %s/* lists them)",
				GPU_SLOT_WAIT,
				folder,
				folder,
			)
		}
		time.sleep(GPU_SLOT_POLL)
	}
	posix.alarm(seconds_left)

	// The harness gives the app its time to start from here on.
	if for_app do fmt.println("designobo: has a GPU slot")
}

@(private = "file")
gpu_slot_open :: proc(folder, kind: string, idx: int) -> posix.FD {
	path := fmt.ctprintf("%s/%s-%d", folder, kind, idx)
	slot := posix.open(path, {.CREAT, .RDWR, .CLOEXEC}, {.IRUSR, .IWUSR})
	if slot < 0 do gpu_slot_fail("can't open the GPU slot %s: %v", path, posix.errno())
	return slot
}

@(private = "file")
gpu_slot_try :: proc(slots: []posix.FD, folder: string) -> bool {
	for slot in slots {
		if flock(slot, LOCK_EX | LOCK_NB) == 0 do return true

		err := posix.errno()
		// Another process has it, or a signal came: the next round tries again.
		if err == .EWOULDBLOCK || err == .EAGAIN || err == .EINTR do continue

		gpu_slot_fail("can't lock a GPU slot of %s: %v", folder, err)
	}
	return false
}

@(private = "file")
gpu_slot_fail :: proc(format: string, args: ..any) -> ! {
	fmt.eprint("designobo: ")
	fmt.eprintfln(format, ..args)
	os.exit(GPU_SLOT_BUSY)
}

// Whether this process runs a CLI command that draws. The others open the renderer only to measure.
@(private = "file")
cli_draws: bool

@(private = "file")
cli_gpu_null: bool

test_gpu_command :: proc(command: string) {
	if command == "screenshot" || command == "board" do cli_draws = true
}

// Before a CLI command opens the renderer: with DESIGNOBO_GPU_SLOTS, one that draws takes a slot and
// one that measures leaves the GPU alone.
test_gpu_cli :: proc() {
	if config.env.gpu_slots == "" do return

	if cli_draws {
		test_gpu_slot_take(for_app = false)
	} else {
		cli_gpu_null = true
		dui.script_null_gpu()
	}
}

test_gpu_drawing :: proc() {
	if cli_gpu_null do panic("a command test_gpu_command doesn't know draws")
}

// The same for the app, which DESIGNOBO_GPU=null leaves without one; CLI commands ignore that.
test_gpu_app_drawing :: proc() {
	if config.env.null_gpu do panic("the app makes a picture, and DESIGNOBO_GPU=null draws none")
}

// How far apart two pixels can be: ImageMagick's mean counts alpha too.
@(private = "file")
OFF_PIXEL :: 4 * 255

@(private = "file")
Batch_Command :: struct {
	args:  []string,
	stdin: string,
}

// Runs each command as cli_main does, on a connection of its own.
test_batch :: proc() -> int {
	source, read_err := read_stdin()
	commands: []Batch_Command
	parse_err := json.unmarshal(transmute([]u8)source, &commands)
	if read_err != nil || parse_err != nil {
		fmt.eprintln("designobo: batch takes a JSON list of {args, stdin}")
		return 2
	}

	for batch_command in commands {
		if len(batch_command.args) > 0 do test_gpu_command(batch_command.args[0])
	}

	// Commands never free what they make.
	arena: virtual.Arena
	batch_allocator := context.allocator
	exit_code := 0
	for batch_command in commands {
		if len(batch_command.args) == 0 do continue
		if !batch_stdin(batch_command.stdin) {
			fmt.eprintln("designobo: can't give the command its stdin")
			return 2
		}

		context.allocator = virtual.arena_allocator(&arena)
		code := 0
		if err := cli_run(batch_command.args[0], batch_command.args[1:]); err != "" {
			fmt.println("designobo:", err)
			code = 1
			exit_code = 1
		}
		fmt.printf("%s%d\n", BATCH_MARK, code)
		context.allocator = batch_allocator
	}
	return exit_code
}

// Through a file: a pipe would block on a long text.
@(private = "file")
batch_stdin :: proc(text: string) -> bool {
	file := posix.tmpfile()
	if file == nil do return false
	defer posix.fclose(file)

	if len(text) > 0 {
		written := posix.fwrite(raw_data(text), 1, uint(len(text)), file)
		if written != uint(len(text)) do return false
	}
	posix.rewind(file)
	return posix.dup2(posix.fileno(file), posix.STDIN_FILENO) >= 0
}

test_pixels :: proc(args: []string) -> int {
	what := ""
	if len(args) > 1 do what = args[0]

	err := "pixels size FILE, pixels count FILE LOW HIGH [WxH+X+Y], pixels block FILE LOW HIGH N [WxH+X+Y] or pixels diff A B [WxH+X+Y]"
	switch {
	case what == "size":
		picture: Pixels
		picture, err = pixels_load(args[1])
		if err == "" do fmt.printfln("%d %d", picture.w, picture.h)
	case what == "count" && len(args) >= 4:
		err = pixels_count(args[1:])
	case what == "block" && len(args) >= 5:
		err = pixels_block(args[1:])
	case what == "diff" && len(args) >= 3:
		err = pixels_diff(args[1:])
	}

	if err != "" {
		fmt.eprintln("designobo:", err)
		return 1
	}
	return 0
}

// Straight sRGB. ImageIO multiplies color by alpha, so a picture you can see through goes through
// Odin's slower reader.
@(private = "file")
Pixels :: struct {
	bytes: []u8,
	w, h:  int,
}

@(private = "file")
pixels_load :: proc(path: string) -> (Pixels, string) {
	file_bytes, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil do return {}, fmt.aprintf("can't read %s: %v", path, read_err)
	defer delete(file_bytes)

	if decoded, ok := dui.image_decode(file_bytes); ok {
		opaque := true
		for alpha_at := 3; alpha_at < len(decoded.pixels); alpha_at += 4 {
			if decoded.pixels[alpha_at] != 255 do opaque = false
		}
		if opaque do return {decoded.pixels, int(decoded.w), int(decoded.h)}, ""
		delete(decoded.pixels)
	}

	picture, err := png.load_from_bytes(file_bytes, {.alpha_add_if_missing})
	if err != nil do return {}, fmt.aprintf("can't read %s: %v", path, err)
	if picture.depth != 8 || picture.channels != 4 {
		return {}, fmt.aprintf("%s isn't 8 bits a channel, in color", path)
	}
	return {picture.pixels[:], picture.width, picture.height}, ""
}

// The box to look at, x0, y0, x1, y1: all of the picture without a crop, WxH+X+Y.
@(private = "file")
pixels_box :: proc(picture: Pixels, crops: []string) -> ([4]int, string) {
	whole := [4]int{0, 0, picture.w, picture.h}
	crop := ""
	if len(crops) > 0 do crop = strings.trim(crops[0], "[]")
	if crop == "" do return whole, ""

	numbers: [4]int
	parts := strings.split_multi(crop, {"x", "+"})
	if len(parts) != 4 do return whole, fmt.aprintf("%q isn't WxH+X+Y", crop)
	for part, i in parts {
		number, ok := strconv.parse_int(part)
		if !ok do return whole, fmt.aprintf("%q isn't WxH+X+Y", crop)
		numbers[i] = number
	}

	box := [4]int {
		numbers[2],
		numbers[3],
		min(numbers[2] + numbers[0], picture.w),
		min(numbers[3] + numbers[1], picture.h),
	}
	if box[0] >= box[2] || box[1] >= box[3] do return whole, fmt.aprintf("%s is off the picture", crop)
	return box, ""
}

@(private = "file")
pixels_color :: proc(text: string) -> ([3]u8, string) {
	color: [3]u8
	parts := strings.split(text, ",")
	if len(parts) != 3 do return color, fmt.aprintf("%q isn't r,g,b", text)
	for part, i in parts {
		number, ok := strconv.parse_int(strings.trim_space(part))
		if !ok do return color, fmt.aprintf("%q isn't r,g,b", text)
		color[i] = u8(math.clamp(number, 0, 255))
	}
	return color, ""
}

// The pixels asked about: a box of a picture, and the colors that count there.
@(private = "file")
Pixels_Range :: struct {
	picture:   Pixels,
	box:       [4]int,
	low, high: [3]u8,
}

@(private = "file")
pixels_range :: proc(file, low, high: string, crops: []string) -> (Pixels_Range, string) {
	range: Pixels_Range
	err: string
	range.picture, err = pixels_load(file)
	if err != "" do return range, err
	range.low, err = pixels_color(low)
	if err != "" do return range, err
	range.high, err = pixels_color(high)
	if err != "" do return range, err
	range.box, err = pixels_box(range.picture, crops)
	return range, err
}

@(private = "file")
pixels_in_range :: proc(range: Pixels_Range, x, y: int) -> bool #no_bounds_check {
	pixel := range.picture.bytes[(y * range.picture.w + x) * 4:]
	red := pixel[0] >= range.low[0] && pixel[0] <= range.high[0]
	green := pixel[1] >= range.low[1] && pixel[1] <= range.high[1]
	blue := pixel[2] >= range.low[2] && pixel[2] <= range.high[2]
	return red && green && blue
}

@(private = "file")
pixels_count :: proc(args: []string) -> string {
	range, err := pixels_range(args[0], args[1], args[2], args[3:])
	if err != "" do return err

	count := 0
	for y in range.box[1] ..< range.box[3] {
		for x in range.box[0] ..< range.box[2] {
			if pixels_in_range(range, x, y) do count += 1
		}
	}
	fmt.println(count)
	return ""
}

@(private = "file")
pixels_block :: proc(args: []string) -> string {
	range, err := pixels_range(args[0], args[1], args[2], args[4:])
	if err != "" do return err
	size, ok := strconv.parse_int(args[3])
	if !ok || size < 1 do return fmt.aprintf("%q isn't a block's size", args[3])

	// For each column, how many rows up to this one end a run of size pixels there.
	w := range.box[2] - range.box[0]
	rows := make([]int, w)
	found := [4]int{max(int), max(int), min(int), min(int)}
	for y in 0 ..< range.box[3] - range.box[1] {
		run := 0
		for x in 0 ..< w {
			run += 1
			if !pixels_in_range(range, range.box[0] + x, range.box[1] + y) do run = 0
			rows[x] += 1
			if run < size do rows[x] = 0
			if rows[x] < size do continue

			found[0] = min(found[0], x - size + 1)
			found[1] = min(found[1], y - size + 1)
			found[2] = max(found[2], x + 1)
			found[3] = max(found[3], y + 1)
		}
	}
	if found[0] == max(int) do return ""

	fmt.printfln("%dx%d+%d+%d", found[2] - found[0], found[3] - found[1], found[0], found[1])
	return ""
}

@(private = "file")
pixels_diff :: proc(args: []string) -> string {
	if !os.is_dir(args[0]) {
		count, err := pixels_differing(args[0], args[1], args[2:])
		if err == "" do fmt.println(count)
		return err
	}

	files, read_err := os.read_all_directory_by_path(args[0], context.allocator)
	if read_err != nil do return fmt.aprintf("can't list %s: %v", args[0], read_err)
	for file in files {
		if !strings.has_suffix(file.name, ".png") do continue

		other := fmt.aprintf("%s/%s", args[1], file.name)
		count, err := pixels_differing(file.fullpath, other, args[2:])
		if err != "" do return err
		fmt.printfln("%s\t%d", file.name, count)
	}
	return ""
}

@(private = "file")
pixels_differing :: proc(a_path, b_path: string, crops: []string) -> (int, string) {
	a_bytes, a_read_err := os.read_entire_file(a_path, context.allocator)
	b_bytes, b_read_err := os.read_entire_file(b_path, context.allocator)
	defer delete(a_bytes)
	defer delete(b_bytes)
	if a_read_err != nil do return 0, fmt.aprintf("can't read %s: %v", a_path, a_read_err)
	if b_read_err != nil do return 0, fmt.aprintf("can't read %s: %v", b_path, b_read_err)
	if string(a_bytes) == string(b_bytes) do return 0, ""

	a, a_err := pixels_load(a_path)
	if a_err != "" do return 0, a_err
	b, b_err := pixels_load(b_path)
	if b_err != "" do return 0, b_err
	if a.w != b.w || a.h != b.h {
		return 0, fmt.aprintf("%s is %dx%d and %s %dx%d", a_path, a.w, a.h, b_path, b.w, b.h)
	}
	box, box_err := pixels_box(a, crops)
	if box_err != "" do return 0, box_err

	off := 0
	for y in box[1] ..< box[3] {
		from := (y * a.w + box[0]) * 4
		row_bytes := (box[2] - box[0]) * 4
		row_a := a.bytes[from:][:row_bytes]
		row_b := b.bytes[from:][:row_bytes]
		for value, i in row_a {
			off += abs(int(value) - int(row_b[i]))
		}
	}
	return (off + OFF_PIXEL - 1) / OFF_PIXEL, ""
}

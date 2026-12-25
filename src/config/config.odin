package config

import "base:runtime"
import "core:os"
import "core:strconv"
import "core:strings"

// Every environment variable Designobo reads, read once before main.
Config :: struct {
	// DESIGNOBO_DB: the database to open; empty picks tmp/dev.db or main.db.
	db:            string,
	// DESIGNOBO_SIZE=WxH: a fixed window size; zero opens maximized.
	size:          [2]i32,
	// DESIGNOBO_HZ: the frame rate; zero follows the display.
	hz:            f64,
	// DESIGNOBO_DO: script steps for test builds, ; apart.
	steps:         string,
	// DESIGNOBO_SHOW: shows the window of a scripted run.
	show:          bool,
	// DESIGNOBO_CLOCK=virtual: the app's clock skips its waits, in test builds.
	virtual_clock: bool,
	// DESIGNOBO_GPU=null: draws nothing and leaves the GPU alone, in test builds.
	null_gpu:      bool,
	// DESIGNOBO_SYNC=off: never waits for the disk, in test builds. Only a power cut could lose data.
	sync_off:      bool,
	// DESIGNOBO_GPU_SLOTS: a folder of locks that keeps how many test processes draw at once, all
	// over the Mac, to a number it can take (src/testing.odin).
	gpu_slots:     string,
	// DESIGNOBO_TIMEOUT: the seconds a CLI command may take, in test builds.
	timeout:       int,
	// DESIGNOBO_NOTIFY: the first port open apps are told of writes on, in test builds, which tests
	// keep apart from each other and from the user's app; zero is the usual one.
	notify:        int,
	// DESIGNOBO_CONTROL: 1 or a port, lets `designobo ctl` drive a test build.
	control:       string,
	// DESIGNOBO_TRACE: the file a trace build writes its trace to.
	trace:         string,
	// DESIGNOBO_FONTS=offline: no font downloads.
	fonts_offline: bool,
	// DESIGNOBO_FAKE_POLAR: a fake license server answer, in sandbox and test builds.
	fake_polar:    string,
	// DESIGNOBO_FAKE_UPDATE, DESIGNOBO_FAKE_FONTS: how those downloads go, in test builds (src/fake.odin).
	fake_update:   string,
	fake_fonts:    string,
	// DESIGNOBO_DEV_RUNNER: set by tools/dev.nu, which reopens the app on ⌘R.
	dev_runner:    bool,
	home:          string,
	path:          string,
	shell:         string,
	// APPIMAGE: the AppImage this binary runs from, on Linux.
	appimage:      string,
}

env: Config

@(init)
load :: proc "contextless" () {
	context = runtime.default_context()

	env.db = os.get_env("DESIGNOBO_DB", context.allocator)

	width, _, height := strings.partition(
		os.get_env("DESIGNOBO_SIZE", context.temp_allocator),
		"x",
	)
	if height != "" {
		parsed_width, _ := strconv.parse_int(width)
		parsed_height, _ := strconv.parse_int(height)
		env.size = {i32(parsed_width), i32(parsed_height)}
	}

	env.hz, _ = strconv.parse_f64(os.get_env("DESIGNOBO_HZ", context.temp_allocator))
	env.steps = os.get_env("DESIGNOBO_DO", context.allocator)
	env.show = os.get_env("DESIGNOBO_SHOW", context.temp_allocator) != ""
	env.virtual_clock = os.get_env("DESIGNOBO_CLOCK", context.temp_allocator) == "virtual"
	env.null_gpu = os.get_env("DESIGNOBO_GPU", context.temp_allocator) == "null"
	env.gpu_slots = os.get_env("DESIGNOBO_GPU_SLOTS", context.allocator)
	env.sync_off = os.get_env("DESIGNOBO_SYNC", context.temp_allocator) == "off"
	env.timeout, _ = strconv.parse_int(os.get_env("DESIGNOBO_TIMEOUT", context.temp_allocator))
	env.notify, _ = strconv.parse_int(os.get_env("DESIGNOBO_NOTIFY", context.temp_allocator))
	env.control = os.get_env("DESIGNOBO_CONTROL", context.allocator)
	env.trace = os.get_env("DESIGNOBO_TRACE", context.allocator)
	env.fonts_offline = os.get_env("DESIGNOBO_FONTS", context.temp_allocator) == "offline"
	env.fake_polar = os.get_env("DESIGNOBO_FAKE_POLAR", context.allocator)
	env.fake_update = os.get_env("DESIGNOBO_FAKE_UPDATE", context.allocator)
	env.fake_fonts = os.get_env("DESIGNOBO_FAKE_FONTS", context.allocator)
	env.dev_runner = os.get_env("DESIGNOBO_DEV_RUNNER", context.temp_allocator) != ""
	env.home = os.get_env("HOME", context.allocator)
	env.path = os.get_env("PATH", context.allocator)
	env.shell = os.get_env("SHELL", context.allocator)
	env.appimage = os.get_env("APPIMAGE", context.allocator)
}

package applog

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"

MAX_BYTES :: 5 * 1024 * 1024

@(private)
state: struct {
	mutex:  sync.Mutex,
	file:   ^os.File,
	failed: bool,
}

checkout_dir :: proc() -> (string, bool) {
	if !strings.contains_rune(os.args[0], '/') {
		return "", false
	}

	exe, _ := os.get_absolute_path(os.args[0], context.temp_allocator)
	exe_dir, _ := os.split_path(exe)
	checkout, exe_dir_name := os.split_path(exe_dir)
	if exe_dir_name != "build" || !os.exists(fmt.tprintf("%s/mise.toml", checkout)) {
		return "", false
	}

	return checkout, true
}

path :: proc() -> string {
	if checkout, ok := checkout_dir(); ok {
		return fmt.tprintf("%s/tmp/designobo.log", checkout)
	}

	home := os.get_env("HOME", context.temp_allocator)
	return fmt.tprintf("%s/Library/Logs/Designobo/designobo.log", home)
}

old_path :: proc() -> string {
	return fmt.tprintf("%s.old.log", strings.trim_suffix(path(), ".log"))
}

logger :: proc() -> runtime.Logger {
	return runtime.Logger{procedure = logger_proc, lowest_level = .Info}
}

@(private)
logger_proc :: proc(
	data: rawptr,
	level: runtime.Logger_Level,
	text: string,
	options: runtime.Logger_Options,
	location := #caller_location,
) {
	write(level, text)
}

assertion_failure :: proc(prefix, message: string, location: runtime.Source_Code_Location) -> ! {
	text := fmt.tprintf("%s: %s at %s:%d", prefix, message, location.file_path, location.line)
	write(.Fatal, text, to_stderr = false)
	runtime.default_assertion_failure_proc(prefix, message, location)
}

thread_context :: proc() -> runtime.Context {
	thread_context := runtime.default_context()
	thread_context.logger = context.logger
	thread_context.assertion_failure_proc = context.assertion_failure_proc
	return thread_context
}

@(private)
write :: proc(level: runtime.Logger_Level, text: string, to_stderr := true) {
	if to_stderr && level >= .Warning {
		fmt.eprintln("designobo:", text)
	}

	sync.guard(&state.mutex)
	if state.file == nil && !state.failed {
		open_file()
	}
	if state.file == nil do return

	stamp, _ := time.time_to_rfc3339(
		time.now(),
		include_nanos = false,
		allocator = context.temp_allocator,
	)
	line := fmt.tprintf("%s %s %s\n", stamp, level_name(level), text)
	_, _ = os.write_string(state.file, line)
}

@(private)
level_name :: proc(level: runtime.Logger_Level) -> string {
	switch {
	case level >= .Fatal:
		return "FATAL"
	case level >= .Error:
		return "ERROR"
	case level >= .Warning:
		return "WARN"
	case level >= .Info:
		return "INFO"
	}
	return "DEBUG"
}

@(private)
open_file :: proc() {
	file_path := path()
	if dir, _ := os.split_path(file_path); dir != "" {
		_ = os.make_directory_all(dir)
	}

	info, stat_err := os.stat(file_path, context.temp_allocator)
	if stat_err == nil && info.size > MAX_BYTES {
		_ = os.rename(file_path, old_path())
	}

	file, err := os.open(file_path, {.Write, .Create, .Append}, os.Permissions_Default_File)
	if err != nil {
		state.failed = true
		fmt.eprintln("designobo: can't write the log at", file_path)
		return
	}

	state.file = file
}

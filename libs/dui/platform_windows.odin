#+private
package dui

import "core:fmt"
import "core:os"
import win "core:sys/windows"

// The process primitives the harness and the trace need, as platform_posix.odin has them.

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
	GetThreadTimes :: proc(thread: win.HANDLE, creation, exit, kernel, user: ^win.FILETIME) -> win.BOOL ---
}

@(private = "file")
transition_file: win.HANDLE

// Takes, without waiting, the lock test apps share to take turns at window transitions. A lock
// the process already holds counts as taken: Windows refuses a second one on the same handle.
transition_lock :: proc() -> bool {
	if transition_file != nil do return true

	dir, err := os.temp_directory(context.temp_allocator)
	if err != nil do return false
	path := win.utf8_to_wstring(
		os.join_path({dir, "dui-window-transition.lock"}, context.temp_allocator) or_else "",
	)
	file := win.CreateFileW(
		path,
		win.GENERIC_READ | win.GENERIC_WRITE,
		win.FILE_SHARE_READ | win.FILE_SHARE_WRITE,
		nil,
		win.OPEN_ALWAYS,
		win.FILE_ATTRIBUTE_NORMAL,
		nil,
	)
	if file == win.INVALID_HANDLE_VALUE do return false

	overlapped: win.OVERLAPPED
	flags := win.LOCKFILE_EXCLUSIVE_LOCK | win.LOCKFILE_FAIL_IMMEDIATELY
	if !win.LockFileEx(file, flags, 0, 1, 0, &overlapped) {
		win.CloseHandle(file)
		return false
	}
	transition_file = file
	return true
}

// Closing the handle releases its lock.
transition_unlock :: proc() {
	if transition_file == nil do return
	win.CloseHandle(transition_file)
	transition_file = nil
}

// Ends the process at once, as a crash would.
kill_self :: proc() {
	win.TerminateProcess(win.GetCurrentProcess(), 1)
}

// Windows counts thread time in scheduler ticks (about 15.6 ms), so short frames read as 0 or a
// whole tick.
thread_cpu_ns :: proc() -> i64 {
	creation, exit, kernel, user: win.FILETIME
	if !GetThreadTimes(win.GetCurrentThread(), &creation, &exit, &kernel, &user) do return 0
	ticks :=
		(i64(kernel.dwHighDateTime) << 32 | i64(kernel.dwLowDateTime)) +
		(i64(user.dwHighDateTime) << 32 | i64(user.dwLowDateTime))
	return ticks * 100
}

// Test builds draw with the WARP that DUI_WARP names, when set, instead of the one in Windows,
// which fails on dui's shaders. Direct3D 12 takes a d3d10warp.dll already loaded; one beside the
// exe it would load by itself, and SDL would find no backend if that failed. A path that doesn't
// load ends the run.
gpu_warp_load :: proc() {
	@(static) loaded: bool
	if loaded do return
	path := os.get_env("DUI_WARP", context.temp_allocator)
	if path == "" do return
	if win.LoadLibraryW(win.utf8_to_wstring(path)) == nil {
		code := win.GetLastError()
		fmt.eprintfln("DUI_WARP: LoadLibraryW(%s) failed with Windows error %d", path, code)
		os.exit(1)
	}
	loaded = true
}

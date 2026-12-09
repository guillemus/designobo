#+private
package dui

import "core:fmt"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import "core:sys/posix"

foreign import carbon "system:Carbon.framework"

foreign import libc "system:System.framework"

@(default_calling_convention = "c")
foreign libc {
	flock :: proc(fd: i32, operation: i32) -> i32 ---
}

LOCK_SH :: 1
LOCK_EX :: 2
LOCK_NB :: 4
LOCK_UN :: 8

// Secure event input is one state for the whole login session, on while any process has it on,
// so test apps running side by side would see each other's. Each holds a shared lock on a file
// while it has it on, and a check takes that lock exclusively, so only its own app's counts. A
// test that checks holds a second lock from launch, which keeps other apps from turning it on
// meanwhile and other checking tests waiting.
Secure_Lock :: struct {
	fd, check: posix.FD,
	holders:   int,
	checking:  bool,
	since:     f64,
}

secure_lock: Secure_Lock

@(private = "file")
secure_lock_open :: proc() -> bool {
	if secure_lock.fd == 0 {
		mode := posix.mode_t{.IRUSR, .IWUSR, .IRGRP, .IWGRP, .IROTH, .IWOTH}
		secure_lock.fd = posix.open("/tmp/dui-secure-input.lock", {.CREAT, .RDWR, .CLOEXEC}, mode)
		secure_lock.check = posix.open(
			"/tmp/dui-secure-input-check.lock",
			{.CREAT, .RDWR, .CLOEXEC},
			mode,
		)
	}

	return secure_lock.fd >= 0 && secure_lock.check >= 0
}

keys_secure_claim :: proc(script: ^Script) {
	for step in script.steps {
		if strings.has_prefix(step, "expect-secure-input:") && secure_lock_open() {
			secure_lock.checking = flock(i32(secure_lock.check), LOCK_EX) == 0
			return
		}
	}
}

keys_secure_hold :: proc(on: bool) {
	if !secure_lock_open() do return

	delta := -1
	if on do delta = 1
	secure_lock.holders += delta

	if on && secure_lock.holders == 1 {
		if !secure_lock.checking {
			flock(i32(secure_lock.check), LOCK_SH)
		}
		flock(i32(secure_lock.fd), LOCK_SH)
		if !secure_lock.checking {
			flock(i32(secure_lock.check), LOCK_UN)
		}
	}

	if !on && secure_lock.holders == 0 {
		flock(i32(secure_lock.fd), LOCK_UN)
	}
}

// Waits, a frame at a time, for no other test app to have secure input on, then reads it.
keys_expect_secure :: proc(host: ^Sdl_Host, step: string, want: bool) {
	if !secure_lock.checking {
		report(host, false, step, "could not take the secure input lock")
		return
	}

	current := real_now(host)
	if secure_lock.since == 0 do secure_lock.since = current

	got := flock(i32(secure_lock.fd), LOCK_EX | LOCK_NB) == 0
	enabled := got && bool(carbon_secure_input())

	// A change from shared to exclusive, failed or not, gives up the shared lock.
	if got || secure_lock.holders > 0 {
		lock_mode: i32 = LOCK_UN
		if secure_lock.holders > 0 do lock_mode = LOCK_SH
		flock(i32(secure_lock.fd), lock_mode)
	}

	if !got && current - secure_lock.since < 20 {
		host.script.at -= 1
		script_settle(host, 0.02)
		return
	}

	secure_lock.since = 0
	if !got {
		report(host, false, step, "other test apps kept secure input on")
		return
	}

	got_text := "off"
	if enabled do got_text = "on"

	// The session names one process holding it; another one means an app outside the lock.
	if enabled {
		holder := secure_input_holder()
		if holder != int(posix.getpid()) {
			got_text = fmt.tprintf("on, held by process %d", holder)
		}
	}

	report(host, enabled == want, step, got_text)
}

@(private = "file")
secure_input_holder :: proc() -> int {
	session := CGSessionCopyCurrentDictionary()
	if session == nil do return -1

	defer session->release()

	pid_key := NS.String.alloc()->initWithOdinString("kCGSSessionSecureInputPID")->autorelease()
	pid := (^NS.Number)(session->objectForKey(pid_key))
	if pid == nil do return -1

	return int(pid->integerValue())
}

foreign import cg "system:CoreGraphics.framework"

@(default_calling_convention = "c")
foreign cg {
	CGSessionCopyCurrentDictionary :: proc() -> ^NS.Dictionary ---
}

@(default_calling_convention = "c")
foreign carbon {
	@(link_name = "IsSecureEventInputEnabled")
	carbon_secure_input :: proc() -> b8 ---
}

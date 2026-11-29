#+build !js
#+private
package dui

import "core:fmt"
import "core:strconv"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import "core:sys/posix"
import "core:unicode/utf8"
import sdl "libs/sdl3"

REPEAT_GAP :: 0.033

Key_Layout :: enum {
	US,
	Russian,
	German,
	French,
}

Script_Keys :: struct {
	locks:  sdl.Keymod,
	layout: Key_Layout,
}

script_keys_state: Script_Keys

when ODIN_OS == .Darwin {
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
			secure_lock.check = posix.open("/tmp/dui-secure-input-check.lock", {.CREAT, .RDWR, .CLOEXEC}, mode)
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

		current := now(host)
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
			host.script.wait_until = current + 0.02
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
}

script_keys :: proc(host: ^Sdl_Host, command, arg: string) -> bool {
	switch command {
	case "keydown", "keyup", "keyrepeat", "keytext", "tap":
		events, err := keys_spec_events(host, command, arg)
		if err != "" {
			report(host, false, fmt.tprintf("%s:%s", command, arg), err)
			return true
		}

		for event in events {
			push_at(host, event, TYPE_GAP)
		}

	case "repeat":
		bar_idx := strings.index_byte(arg, '|')
		count, count_ok := strconv.parse_int(arg[:max(bar_idx, 0)])
		if bar_idx < 0 || !count_ok || count < 1 {
			report(host, false, fmt.tprintf("repeat:%s", arg), "want repeat:N|spec")
			return true
		}

		events, err := keys_spec(host, arg[bar_idx + 1:])
		if err != "" {
			report(host, false, fmt.tprintf("repeat:%s", arg), err)
			return true
		}

		for press_idx in 0 ..< count {
			for event, event_idx in events {
				gap := TYPE_GAP
				if event_idx == 0 && press_idx > 0 do gap = REPEAT_GAP
				push_at(host, event, gap)
			}
		}

	case "burst":
		all: [dynamic]sdl.Event
		all.allocator = context.temp_allocator
		for spec in strings.split(arg, "|", context.temp_allocator) {
			events, err := keys_spec(host, spec)
			if err != "" {
				report(host, false, fmt.tprintf("burst:%s", arg), err)
				return true
			}
			append(&all, ..events)
		}

		for &event in all {
			_ = sdl.PushEvent(&event)
		}

	case "dead":
		keys_dead(host, arg)

	case "capslock", "numlock", "fn":
		if arg != "on" && arg != "off" {
			report(host, false, fmt.tprintf("%s:%s", command, arg), "want on or off")
			return true
		}

		if command == "fn" {
			out_println("log: fn: SDL key events carry no Fn modifier, so they stay the same")
			return true
		}

		flag: sdl.KeymodFlag = .CAPS
		keycode: sdl.Keycode = sdl.K_CAPSLOCK
		if command == "numlock" {
			flag = .NUM
			keycode = sdl.K_NUMLOCKCLEAR
		}
		if (flag in script_keys_state.locks) == (arg == "on") {
			return true
		}

		if arg == "on" {
			script_keys_state.locks += {flag}
		} else {
			script_keys_state.locks -= {flag}
		}

		push_at(host, ev_key(host, keycode, {}, true), TYPE_GAP)
		push_at(host, ev_key(host, keycode, {}, false), TYPE_GAP)

	case "input-source":
		switch arg {
		case "ABC", "U.S.", "US":
			script_keys_state.layout = .US
		case "Russian", "Russian - PC":
			script_keys_state.layout = .Russian
		case "German":
			script_keys_state.layout = .German
		case "French", "French (AZERTY)", "French - PC":
			script_keys_state.layout = .French
		case:
			report(host, false, fmt.tprintf("input-source:%s", arg), "unknown input source")
			return true
		}

		event: sdl.Event
		event.type = .KEYMAP_CHANGED
		push_at(host, event, TYPE_GAP)

	case "expect-last-key":
		keys_expect_last(host, arg)

	case "expect-secure-input":
		step := fmt.tprintf("expect-secure-input:%s", arg)
		if arg != "on" && arg != "off" {
			report(host, false, step, "want on or off")
			return true
		}

		when ODIN_OS == .Darwin {
			keys_expect_secure(host, step, arg == "on")
		} else {
			report(host, false, step, "secure event input is macOS only")
		}

	case "expect-text-input":
		step := fmt.tprintf("expect-text-input:%s", arg)
		if arg != "on" && arg != "off" {
			report(host, false, step, "want on or off")
			return true
		}

		active := sdl.TextInputActive(host.window)
		active_text := "off"
		if active do active_text = "on"

		report(host, active == (arg == "on"), step, active_text)

	case:
		return false
	}

	return true
}

// Splits "command:arg" and returns the SDL events it sends, for repeat: and burst:.
keys_spec :: proc(host: ^Sdl_Host, spec: string) -> ([]sdl.Event, string) {
	colon_idx := strings.index_byte(spec, ':')
	if colon_idx < 0 do return nil, fmt.tprintf("bad spec %q", spec)

	return keys_spec_events(host, spec[:colon_idx], spec[colon_idx + 1:])
}

keys_spec_events :: proc(host: ^Sdl_Host, command, arg: string) -> ([]sdl.Event, string) {
	events := make([dynamic]sdl.Event, context.temp_allocator)
	platform := host.ui.host.platform

	switch command {
	case "type":
		for typed_rune in arg {
			encoded, byte_count := utf8_encode(typed_rune)
			append(&events, ev_text(host, string(encoded[:byte_count]), false))
		}

	case "paste":
		append(&events, ev_text(host, arg, false))

	case "key", "keydown", "keyup", "keyrepeat":
		keycode, keymod, ok := parse_key(arg, platform)
		if !ok do return nil, fmt.tprintf("unknown key %s", arg)

		if command != "keyup" {
			down := ev_key(host, keycode, keymod, true)
			down.key.repeat = command == "keyrepeat"
			append(&events, down)
		}

		if command == "key" || command == "keyup" {
			append(&events, ev_key(host, keycode, keymod, false))
		}

	case "keytext":
		bar_idx := -1
		if len(arg) > 1 do bar_idx = strings.index_byte(arg[1:], '|')
		if bar_idx < 0 do return nil, "want keytext:key|text"

		key_spec := arg[:bar_idx + 1]
		keycode, keymod, ok := parse_key(key_spec, platform)
		if !ok do return nil, fmt.tprintf("unknown key %s", key_spec)

		append(&events, ev_key(host, keycode, keymod, true))
		append(&events, ev_text(host, arg[bar_idx + 2:], false))
		append(&events, ev_key(host, keycode, keymod, false))

	case "tap":
		keycode: sdl.Keycode
		keymod: sdl.Keymod
		switch arg {
		case "alt", "opt":
			keycode = sdl.K_LALT
			keymod = {.LALT}
		case "shift":
			keycode = sdl.K_LSHIFT
			keymod = {.LSHIFT}
		case "ctrl":
			keycode = sdl.K_LCTRL
			keymod = {.LCTRL}
		case "cmd":
			keycode = sdl.K_LGUI
			keymod = {.LGUI}
		case:
			return nil, "tap takes alt, shift, ctrl or cmd"
		}

		append(&events, ev_key(host, keycode, keymod, true))
		append(&events, ev_key(host, keycode, {}, false))

	case:
		return nil, fmt.tprintf("%s: is not a key step", command)
	}

	return events[:], ""
}

Dead_Key :: struct {
	name:     string,
	key:      u8,
	spacing:  string,
	base:     string,
	composed: string,
}

DEAD_KEYS := [?]Dead_Key {
	{"acute", 'e', "´", "aeiouyAEIOUY", "áéíóúýÁÉÍÓÚÝ"},
	{"grave", '`', "`", "aeiouAEIOU", "àèìòùÀÈÌÒÙ"},
	{"circumflex", 'i', "ˆ", "aeiouAEIOU", "âêîôûÂÊÎÔÛ"},
	{"tilde", 'n', "˜", "anoANO", "ãñõÃÑÕ"},
	{"umlaut", 'u', "¨", "aeiouyAEIOUY", "äëïöüÿÄËÏÖÜŸ"},
}

// Option-<key> as macOS sends it: a key down whose keycode is the spacing accent, so no
// shortcut matches, plus the accent as marked text. A following key:<letter> commits the
// composed character, as the OS does.
keys_dead :: proc(host: ^Sdl_Host, arg: string) {
	dead: Dead_Key
	for candidate in DEAD_KEYS {
		if candidate.name == arg || arg == "diaeresis" && candidate.name == "umlaut" {
			dead = candidate
		}
	}

	if dead.name == "" {
		report(host, false, fmt.tprintf("dead:%s", arg), "unknown dead key")
		return
	}

	accent, _ := utf8.decode_rune(dead.spacing)
	accent_keycode := sdl.Keycode(accent)
	down := ev_key(host, accent_keycode, {.LALT}, true)
	up := ev_key(host, accent_keycode, {.LALT}, false)
	down.key.scancode = keys_scancode(sdl.Keycode(dead.key))
	up.key.scancode = down.key.scancode

	push_at(host, down, TYPE_GAP)
	push_at(host, ev_text(host, dead.spacing, true), 0)
	push_at(host, up, TYPE_GAP)

	script := &host.script
	if script.at >= len(script.steps) do return

	next := script.steps[script.at]
	if !strings.has_prefix(next, "key:") || len(next) != len("key:") + 1 {
		return
	}

	letter := rune(next[len("key:")])
	script.at += 1

	commit := fmt.tprintf("%s%c", dead.spacing, letter)
	base_runes := utf8.string_to_runes(dead.base, context.temp_allocator)
	composed_runes := utf8.string_to_runes(dead.composed, context.temp_allocator)
	for base_rune, rune_idx in base_runes {
		if base_rune == letter {
			commit = utf8.runes_to_string(composed_runes[rune_idx:rune_idx + 1], context.temp_allocator)
		}
	}

	keycode := sdl.Keycode(letter)
	if 'A' <= letter && letter <= 'Z' {
		keycode = sdl.Keycode(letter - 'A' + 'a')
	}

	push_at(host, ev_key(host, keycode, {}, true), TYPE_GAP)
	push_at(host, ev_text(host, "", true), 0)
	push_at(host, ev_text(host, commit, false), 0)
	push_at(host, ev_key(host, keycode, {}, false), TYPE_GAP)
}

keys_expect_last :: proc(host: ^Sdl_Host, arg: string) {
	step := fmt.tprintf("expect-last-key:%s", arg)
	eq_idx := strings.index_byte(arg, '=')
	if eq_idx < 0 {
		report(host, false, step, "want code=, key= or location=")
		return
	}

	field := arg[:eq_idx]
	want := arg[eq_idx + 1:]
	switch field {
	case "code":
		got := w3c_code(last_key_info(&host.ui))
		report(host, got == want, step, got)
	case "location":
		got := strings.to_lower(fmt.tprint(host.ui.last_location), context.temp_allocator)
		report(host, got == want, step, got)
	case "key":
		info := last_key_info(&host.ui)
		if info.text != "" && utf8.rune_count(want) == 1 {
			report(host, info.text == want, step, info.text)
			return
		}

		got := fmt.tprint(host.ui.last_key)
		want_key := Key.None
		if utf8.rune_count(want) == 1 {
			want_rune, _ := utf8.decode_rune(want)
			if 'A' <= want_rune && want_rune <= 'Z' do want_rune += 'a' - 'A'
			want_key = key_of(sdl.Keycode(want_rune))
		} else {
			for key in Key {
				if strings.equal_fold(fmt.tprint(key), want) {
					want_key = key
				}
			}
		}

		if want_key == .None {
			report(host, false, step, fmt.tprintf("dui has no key for %q, last key %s", want, got))
			return
		}

		report(host, host.ui.last_key == want_key, step, got)
	case:
		report(host, false, step, "want code=, key= or location=")
	}
}

// Physical key for a keycode on the current input source, so events carry a scancode as
// SDL would send them. Letters keep US keycodes on non-Latin layouts, like SDL's default
// latin_letters option.
keys_scancode :: proc(keycode: sdl.Keycode) -> sdl.Scancode {
	if keycode & sdl.K_SCANCODE_MASK != 0 {
		return sdl.Scancode(keycode &~ sdl.K_SCANCODE_MASK)
	}
	if keycode >= 0x80 do return .UNKNOWN

	char := u8(keycode)
	if 'A' <= char && char <= 'Z' do char += 'a' - 'A'

	moved := ""
	switch script_keys_state.layout {
	case .US:
	case .Russian:
		moved = "./"
	case .German:
		moved = "yzzy-/"
	case .French:
		moved = "aqqazwwzm;,m;,:."
	}
	for pair_idx := 0; pair_idx + 1 < len(moved); pair_idx += 2 {
		if moved[pair_idx] == char {
			char = moved[pair_idx + 1]
			break
		}
	}

	switch char {
	case 'a' ..= 'z':
		return sdl.Scancode(int(sdl.Scancode.A) + int(char - 'a'))
	case '1' ..= '9':
		return sdl.Scancode(int(sdl.Scancode._1) + int(char - '1'))
	case '0':
		return ._0
	case '\r':
		return .RETURN
	case 0x1b:
		return .ESCAPE
	case '\b':
		return .BACKSPACE
	case '\t':
		return .TAB
	case ' ':
		return .SPACE
	case 0x7f:
		return .DELETE
	}

	punct_idx := strings.index_byte("-=[]\\_;'`,./", char)
	if punct_idx >= 0 && punct_idx != 5 {
		return sdl.Scancode(int(sdl.Scancode.MINUS) + punct_idx)
	}

	shifted_idx := strings.index_byte("_+{}|_:\"~<>?", char)
	if shifted_idx >= 0 && shifted_idx != 5 {
		return sdl.Scancode(int(sdl.Scancode.MINUS) + shifted_idx)
	}

	if digit_idx := strings.index_byte("!@#$%^&*()", char); digit_idx >= 0 {
		return sdl.Scancode(int(sdl.Scancode._1) + digit_idx)
	}

	return .UNKNOWN
}

// What Shift types at a scancode on the simulated input source, so scripts don't depend on the
// machine's keyboard layout.
keys_shifted :: proc(scancode: sdl.Scancode) -> sdl.Keycode {
	// Shifted characters of 1..0, then of - = [ ] \ # ; ' ` , . / at their US places.
	digits, punct: string
	switch script_keys_state.layout {
	case .US:
		digits = "!@#$%^&*()"
		punct = "_+{}|\x00:\"~<>?"
	case .German:
		digits = "!\"§$%&/()="
		punct = "?`\x00*'\x00\x00\x00°;:_"
	case .French:
		digits = "1234567890"
		punct = "°_¨*£\x00\x00%\x00./+"
	case .Russian:
		digits = "!\"№;%:?*()"
		punct = "_+\x00\x00/\x00\x00\x00\x00\x00\x00,"
	}

	char_idx := -1
	text := digits
	#partial switch scancode {
	case ._1 ..= ._9:
		char_idx = int(scancode) - int(sdl.Scancode._1)
	case ._0:
		char_idx = 9
	case .MINUS ..= .SLASH:
		char_idx = int(scancode) - int(sdl.Scancode.MINUS)
		text = punct
	}
	if char_idx < 0 do return sdl.GetKeyFromScancode(scancode, {}, false)

	runes := utf8.string_to_runes(text, context.temp_allocator)
	if char_idx >= len(runes) do return 0

	return sdl.Keycode(runes[char_idx])
}

// The UI Events KeyboardEvent.code name for a key's place: KeyQ, Digit1, Numpad1, Enter.
w3c_code :: proc(info: Key_Info) -> string {
	code := info.code
	switch {
	case code >= .A && code <= .Z:
		return fmt.tprintf("Key%c", 'A' + int(code - .A))
	case code >= .N0 && code <= .N9:
		prefix := "Digit"
		if info.location == .Numpad do prefix = "Numpad"
		return fmt.tprintf("%s%d", prefix, int(code - .N0))
	case code == .Enter && info.location == .Numpad:
		return "NumpadEnter"
	}

	return fmt.tprint(code)
}

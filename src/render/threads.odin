package renderer

import "base:runtime"
import "core:sync"

// Who may touch what, checked while the app runs. There are three rules:
//
//   main_only     the canvas, images, svgs, FreeType and changes to the fonts: the main thread
//   fonts_read    reading the fonts: the main thread, or a maker between fonts_read_begin and
//                 fonts_read_end
//   shaping_only  calling HarfBuzz: between shaping_begin and shaping_end
//
// A broken rule panics where it was broken, whatever the other threads were doing at the time, so
// any test that runs the line finds it. The build that ships has no checks.
THREAD_CHECKS :: #config(THREAD_CHECKS, #config(DUI_TEST, false))

// Leaves the makers' locks out and keeps broken rules quiet, for test:tsan to see that
// ThreadSanitizer would find it.
THREAD_FAULT :: #config(THREAD_FAULT, false)

@(private = "file")
main_known: bool

@(private = "file", thread_local)
on_main: bool

// How often this thread holds the fonts for reading, and HarfBuzz as a maker.
@(private = "file", thread_local)
reads_held: int

@(private = "file", thread_local)
shaping_held: int

// ThreadSanitizer can't see into HarfBuzz and FreeType, which come built, so it watches these
// change instead.
@(private = "file")
harfbuzz_calls: int

@(private = "file")
freetype_calls: int

// threads_init makes this thread the main one.
@(private)
threads_init :: proc() {
	on_main = true
	main_known = true
}

main_only :: #force_inline proc "contextless" (loc := #caller_location) {
	when THREAD_CHECKS {
		if !main_rule_holds() do rule_broken("only the main thread may do this", loc)
	}
}

@(private)
fonts_read :: #force_inline proc "contextless" (loc := #caller_location) {
	when THREAD_CHECKS {
		if !fonts_rule_holds() do rule_broken("reading the fonts needs fonts_read_begin", loc)
	}
}

@(private)
shaping_only :: #force_inline proc "contextless" (loc := #caller_location) {
	when THREAD_CHECKS {
		if !shaping_rule_holds() do rule_broken("HarfBuzz needs shaping_begin", loc)
		harfbuzz_calls += 1
	}
}

@(private)
freetype_only :: #force_inline proc "contextless" (loc := #caller_location) {
	when THREAD_CHECKS {
		main_only(loc)
		freetype_calls += 1
	}
}

// Before renderer_init, as in the CLI, there is only one thread.
@(private)
main_rule_holds :: proc "contextless" () -> bool {
	return on_main || !main_known
}

@(private)
fonts_rule_holds :: proc "contextless" () -> bool {
	return main_rule_holds() || reads_held > 0
}

@(private)
shaping_rule_holds :: proc "contextless" () -> bool {
	if main_rule_holds() do return !main_known || fonts_write_depth > 0

	return reads_held > 0 && shaping_held > 0
}

@(private = "file")
rule_broken :: proc "contextless" (rule: string, loc: runtime.Source_Code_Location) {
	when !THREAD_FAULT {
		runtime.panic_contextless(rule, loc)
	}
}

// --- The locks behind the rules.

@(private)
fonts_lock: sync.RW_Mutex

// HarfBuzz is built for one thread, so makers take turns with it.
@(private = "file")
makers_shaping: sync.Mutex

@(private = "file")
fonts_write_depth: int

@(private = "file")
fonts_wanted: bool

// fonts_write_begin keeps the makers out while the main thread changes the fonts. It nests.
@(private)
fonts_write_begin :: proc(loc := #caller_location) {
	main_only(loc)
	if fonts_write_depth == 0 {
		sync.atomic_store(&fonts_wanted, true)
		sync.lock(&fonts_lock)
		sync.atomic_store(&fonts_wanted, false)
	}

	fonts_write_depth += 1
}

@(private)
fonts_write_end :: proc() {
	fonts_write_depth -= 1
	if fonts_write_depth == 0 do sync.unlock(&fonts_lock)
}

@(private)
fonts_read_begin :: proc() {
	when !THREAD_FAULT do sync.shared_lock(&fonts_lock)
	reads_held += 1
}

@(private)
fonts_read_end :: proc() {
	reads_held -= 1
	when !THREAD_FAULT do sync.shared_unlock(&fonts_lock)
}

@(private)
fonts_are_wanted :: proc() -> bool {
	return sync.atomic_load(&fonts_wanted)
}

// shaping_begin takes HarfBuzz: a maker, which is reading the fonts, from the other makers, and the
// main thread from all of them.
@(private)
shaping_begin :: proc(loc := #caller_location) {
	if frame_maker != nil {
		when !THREAD_FAULT do sync.lock(&makers_shaping)
		shaping_held += 1
	} else {
		fonts_write_begin(loc)
	}
}

@(private)
shaping_end :: proc() {
	if frame_maker != nil {
		shaping_held -= 1
		when !THREAD_FAULT do sync.unlock(&makers_shaping)
	} else {
		fonts_write_end()
	}
}

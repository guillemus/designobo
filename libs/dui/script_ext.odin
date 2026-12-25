package dui

import "core:fmt"

_ :: fmt

// An app's own script steps, aimable targets and busy check, for the test harness (builds with
// -define:DUI_TEST=true, run with --dui-do). Other builds keep the hooks but never call them.
// Call script_extend before run.

Script_Result :: enum u8 {
	// The step is done; the next one runs on a later frame.
	Next,
	// Run this step again on the next frame, to wait for something.
	Again,
	// Done, but the next step waits until the window settles, as idle does.
	Settle,
}

Script_Step :: struct {
	name: string,
	// data is the pointer given to run.
	run:  proc(ui: ^UI, arg: string, data: rawptr) -> Script_Result,
}

// Something on screen a step can aim at as @role:label or @label, for what the accessibility tree
// doesn't hold, like shapes on a canvas. rect is in window points.
Script_Target :: struct {
	role:  string,
	label: string,
	rect:  Rect,
}

Script_Hooks :: struct {
	// Looked up before dui's own steps, so an app step shadows a dui step of the same name.
	steps:     []Script_Step,
	// Appends the app's targets on screen now; asked after the accessibility tree has no match.
	targets:   proc(ui: ^UI, data: rawptr, out: ^[dynamic]Script_Target),
	// True while the app has work the screen waits on (loads on threads), so idle waits too.
	busy:      proc(ui: ^UI, data: rawptr) -> bool,
	// True while some of that work is on threads or outside the app, so --dui-clock=virtual runs in
	// real time meanwhile. The rest, such as animations, it skips through. Nil: all of it is outside.
	outside:   proc(ui: ^UI, data: rawptr) -> bool,
	// True when Config.on_rendered has no use for the next frame, so that a hidden run may skip
	// painting the ones between two steps, as it does without on_rendered.
	unseen:    proc(ui: ^UI, data: rawptr) -> bool,
	// Finds an @target the app's own way, asked before dui looks; rect is in window points.
	find:      proc(ui: ^UI, data: rawptr, spec: string) -> (Rect, bool),
	// Gets the harness's output, a line or more at a time, instead of stdout.
	print:     proc(text: string),
	// Called when the steps run out, instead of quitting: the app keeps running, and script_run
	// gives it more, e.g. from a remote control.
	done:      proc(ui: ^UI, data: rawptr),
	// Sees each step as it starts, e.g. for a trace.
	on_step:   proc(ui: ^UI, data: rawptr, index: int, step: string),
	// A failed step drops the steps after it.
	fail_fast: bool,
	// A step aiming at an @target first waits up to this many seconds for the window to settle,
	// as idle does.
	aim_wait:  f64,
	// The longest idle waits without an argument, and after a step that returns Settle; 3 s when 0.
	idle_max:  f64,
}

@(private)
script_hooks: Script_Hooks

script_extend :: proc(hooks: Script_Hooks) {
	script_hooks = hooks
}

// Steps to run as --dui-do runs them, e.g. from the app's own environment; --dui-do wins. show
// keeps the window on screen, as --dui-show does; virtual runs on the clock of --dui-clock=virtual.
// null_gpu, on macOS, runs the renderer on a device that draws nothing. Call before run.
script_start :: proc(steps: string, show := false, virtual := false, null_gpu := false) {
	when ODIN_OS != .JS {
		when DUI_TEST {
			script_args.steps = steps
			script_args.show = show
			script_args.virtual = virtual
			script_args.null_gpu = null_gpu
		}
	}
}

// The frame just painted lacks some text or pictures, which the next ones add: a test's capture of
// the window waits for them.
renderer_unfinished :: proc(renderer: ^Renderer) -> bool {
	return renderer.partial || image_cache_loading(&renderer.images)
}

// Runs an offscreen renderer on script_start's null_gpu, for a test that lays out without drawing.
// Call before offscreen_init.
script_null_gpu :: proc() {
	when ODIN_OS != .JS {
		when DUI_TEST do script_args.null_gpu = true
	}
}

// Adds steps to run after those waiting, in a scripted run (see Script_Hooks.done).
script_run :: proc(ui: ^UI, steps: string) {
	when ODIN_OS != .JS {
		when DUI_TEST {
			script_add(&script_host(ui).script, steps)
			wake_frame(script_host(ui))
		}
	}
}

// True when a --dui-do script drives this run.
scripted :: proc(ui: ^UI) -> bool {
	when ODIN_OS != .JS {
		when DUI_TEST {
			return script_host(ui).script.active
		}
	}
	return false
}

// Fails the script: prints a FAIL line and the run exits with 1. The steps after it still run.
script_fail :: proc(ui: ^UI, format: string, args: ..any) {
	when ODIN_OS != .JS {
		when DUI_TEST {
			host := script_host(ui)
			line := fmt.tprintf(format, ..args)
			out_println("FAIL", line)
			record_log(host, fmt.tprintf("FAIL %s", line))
			host.script.fails += 1
		}
	}
}

// Counts a passed check, printed as an ok line.
script_pass :: proc(ui: ^UI, format: string, args: ..any) {
	when ODIN_OS != .JS {
		when DUI_TEST {
			host := script_host(ui)
			out_println("ok  ", fmt.tprintf(format, ..args))
			host.script.passes += 1
		}
	}
}

// Prints a line of output, and puts it in the recording's log.
script_say :: proc(ui: ^UI, format: string, args: ..any) {
	when ODIN_OS != .JS {
		when DUI_TEST {
			line := fmt.tprintf(format, ..args)
			out_println(line)
			record_log(script_host(ui), line)
		}
	}
}

// Drops the steps not run yet; the script ends after this one.
script_stop :: proc(ui: ^UI) {
	when ODIN_OS != .JS {
		when DUI_TEST {
			host := script_host(ui)
			host.script.at = len(host.script.steps)
		}
	}
}

// Runs step next, before the steps already waiting; steps queued in one call run in order.
script_later :: proc(ui: ^UI, step: string) {
	when ODIN_OS != .JS {
		when DUI_TEST {
			script := &script_host(ui).script
			inject_at(&script.steps, script.insert_at, script_clone(script, step))
			script.insert_at += 1
		}
	}
}

// Holds the next step back for ms, on the script's clock (the video's while recording).
script_wait :: proc(ui: ^UI, ms: f64) {
	when ODIN_OS != .JS {
		when DUI_TEST {
			host := script_host(ui)
			host.script.wait_until = now(host) + ms / 1000
		}
	}
}

// Where a step argument aims: x,y or @target, as dui's own steps read them.
script_point :: proc(ui: ^UI, spec: string) -> ([2]f32, bool) {
	when ODIN_OS != .JS {
		when DUI_TEST {
			return target(script_host(ui), spec)
		}
	}
	return {}, false
}

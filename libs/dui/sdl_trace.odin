#+build !js
#+private
package dui

import "core:fmt"
import "core:os"
import "core:slice"
import "core:sys/posix"
import sdl "libs/sdl3"

FRAME_BUDGET_MS :: 8.33
MISSED_FRAME_MS :: FRAME_BUDGET_MS * 1.5
MOTION_GAP_MS :: 50
ZONE_REPORT_MIN_MS :: 0.3
SLOWEST_FRAMES_SHOWN :: 10

Frame_Record :: struct {
	time_ms:  f64,
	work_ms:  f64,
	cpu_ms:   f64,
	wait_ms:  f64,
	painted:  bool,
	nodes:    int,
	commands: int,
	zone_ms:  [Zone]f64,
	counters: [Counter]int,
}

Trace :: struct {
	file:       ^os.File,
	records:    [dynamic]Frame_Record,
	work_start: u64,
	cpu_start:  i64,
	paints:     int,
}

// Builds with -define:DUI_TRACE=true write per-frame timings to TRACE_PATH.
DUI_TRACE :: #config(DUI_TRACE, false)
TRACE_PATH :: "trace.tsv"

trace_open :: proc(host: ^Sdl_Host) {
	path := TRACE_PATH
	file, err := os.create(path)
	if err != nil {
		fmt.eprintln("DUI_TRACE: cannot create", path)
		return
	}

	host.trace.file = file
	profile.enabled = true

	fmt.fprint(file, "time_ms\twork_ms\tcpu_ms\twait_ms\tpainted\tnodes\tcommands")
	for zone in Zone {
		fmt.fprintf(file, "\t%v_ms", zone)
	}
	for counter in Counter {
		fmt.fprintf(file, "\t%v", counter)
	}
	fmt.fprintln(file)
}

trace_work_start :: proc(host: ^Sdl_Host) {
	if host.trace.file == nil do return

	host.trace.work_start = sdl.GetTicksNS()
	host.trace.cpu_start = thread_cpu_ns()
	profile.zone_ns = {}
	profile.counters = {}
}

trace_work_end :: proc(host: ^Sdl_Host) {
	trace := &host.trace
	if trace.file == nil do return

	total_ns := f64(sdl.GetTicksNS() - trace.work_start)
	wait_ns := f64(profile.zone_ns[.Present])

	record := Frame_Record {
		time_ms  = now(host) * 1000,
		work_ms  = (total_ns - wait_ns) / NS_PER_MS,
		cpu_ms   = f64(thread_cpu_ns() - trace.cpu_start) / NS_PER_MS,
		wait_ms  = wait_ns / NS_PER_MS,
		painted  = host.paints != trace.paints,
		nodes    = len(host.ui.nodes),
		commands = len(host.out.commands),
		counters = profile.counters,
	}
	for zone in Zone {
		record.zone_ms[zone] = f64(profile.zone_ns[zone]) / NS_PER_MS
	}

	trace.paints = host.paints
	append(&trace.records, record)

	fmt.fprintf(
		trace.file,
		"%.2f\t%.3f\t%.3f\t%.3f\t%d\t%d\t%d",
		record.time_ms,
		record.work_ms,
		record.cpu_ms,
		record.wait_ms,
		int(record.painted),
		record.nodes,
		record.commands,
	)
	for zone in Zone {
		fmt.fprintf(trace.file, "\t%.3f", record.zone_ms[zone])
	}
	for counter in Counter {
		fmt.fprintf(trace.file, "\t%d", record.counters[counter])
	}
	fmt.fprintln(trace.file)
}

trace_close :: proc(host: ^Sdl_Host) {
	trace := &host.trace
	if trace.file == nil do return

	defer delete(trace.records)
	defer os.close(trace.file)

	painted := make([dynamic]Frame_Record, 0, len(trace.records), context.temp_allocator)
	for record in trace.records {
		if record.painted do append(&painted, record)
	}

	if len(painted) == 0 do return

	work_times := make([]f64, len(painted), context.temp_allocator)
	cpu_times := make([]f64, len(painted), context.temp_allocator)
	over_budget := 0
	missed := 0
	for record, record_idx in painted {
		work_times[record_idx] = record.work_ms
		cpu_times[record_idx] = record.cpu_ms
		if record.cpu_ms > FRAME_BUDGET_MS do over_budget += 1

		if record_idx == 0 do continue

		gap := record.time_ms - painted[record_idx - 1].time_ms
		if gap > MISSED_FRAME_MS && gap < MOTION_GAP_MS {
			missed += 1
		}
	}

	slice.sort(work_times)
	slice.sort(cpu_times)

	fmt.printfln("trace: %d painted frames, %d missed vblanks during motion", len(painted), missed)
	fmt.printfln(
		"  wall ms (no sdl_present): p50 %.2f p95 %.2f p99 %.2f max %.2f",
		percentile(work_times, 50),
		percentile(work_times, 95),
		percentile(work_times, 99),
		work_times[len(work_times) - 1],
	)
	fmt.printfln(
		"  cpu ms:               p50 %.2f p95 %.2f p99 %.2f max %.2f, %d over %.2f ms",
		percentile(cpu_times, 50),
		percentile(cpu_times, 95),
		percentile(cpu_times, 99),
		cpu_times[len(cpu_times) - 1],
		over_budget,
		FRAME_BUDGET_MS,
	)

	slice.sort_by(painted[:], proc(a, b: Frame_Record) -> bool {
		return a.cpu_ms > b.cpu_ms
	})

	shown := min(SLOWEST_FRAMES_SHOWN, len(painted))
	fmt.printfln("slowest %d frames:", shown)
	for record in painted[:shown] {
		fmt.printf(
			"  t=%.0f cpu %.2f wall %.2f ms, nodes %d, commands %d |",
			record.time_ms,
			record.cpu_ms,
			record.work_ms,
			record.nodes,
			record.commands,
		)
		for zone in Zone {
			if zone == .Present do continue

			if record.zone_ms[zone] >= ZONE_REPORT_MIN_MS {
				fmt.printf(" %v %.2f", zone, record.zone_ms[zone])
			}
		}
		fmt.print(" |")
		for counter in Counter {
			fmt.printf(" %v %d", counter, record.counters[counter])
		}
		fmt.println()
	}
}

@(private)
percentile :: proc(sorted: []f64, pct: int) -> f64 {
	sample_idx := min(len(sorted) - 1, len(sorted) * pct / 100)
	return sorted[sample_idx]
}

@(private)
thread_cpu_ns :: proc() -> i64 {
	spec: posix.timespec
	posix.clock_gettime(.THREAD_CPUTIME_ID, &spec)
	return i64(spec.tv_sec) * 1_000_000_000 + i64(spec.tv_nsec)
}

#+build !darwin
package prof

import "core:os"

VIDEO_ENCODER :: "libx264"

Gpu_Stats :: struct {}

set_thread_name :: proc(name: string) {}

footprint :: proc() -> u64 {
	return 0
}

gpu_allocated :: proc() -> int {
	return 0
}

gpu_stats_open :: proc() -> Gpu_Stats {
	return {}
}

gpu_stats_read :: proc(stats: ^Gpu_Stats) -> Gpu_Sample {
	return {}
}

threads :: proc(out: []Thread_Cpu, names: ^map[u64]string) -> int {
	return 0
}

cpu_sampler_start :: proc(out_path: string) -> (os.Process, bool) {
	return {}, false
}

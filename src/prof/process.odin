package prof

MAX_THREADS :: 48

Thread_Cpu :: struct {
	id:     u64,
	cpu_ns: u64,
}

Gpu_Sample :: struct {
	utilization: [3]i32,
	mem:         u64,
}

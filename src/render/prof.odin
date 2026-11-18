package renderer

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sync"
import sdl "vendor:sdl3"

Zone_Event :: struct {
	name:  string,
	start: u64,
	dur:   u64,
}

Zone_Track :: struct {
	mu:     sync.Mutex,
	tid:    u64,
	name:   string,
	events: [dynamic]Zone_Event,
}

Zones :: struct {
	tid:    u64,
	name:   string,
	events: []Zone_Event,
}

Profiler :: struct {
	on:     bool,
	mu:     sync.Mutex,
	tracks: [dynamic]^Zone_Track,
}

prof: Profiler

@(thread_local, private = "file")
my_track: ^Zone_Track

@(thread_local, private = "file")
my_name: string

foreign import pthread "system:System"

@(private = "file")
foreign pthread {
	pthread_setname_np :: proc(name: cstring) -> i32 ---
}

thread_label :: proc(name: string) {
	my_name = name
	pthread_setname_np(strings.clone_to_cstring(name, runtime.heap_allocator()))
}

prof_on :: #force_inline proc "contextless" () -> bool {
	return intrinsics.atomic_load_explicit(&prof.on, .Relaxed)
}

@(thread_local, private = "file")
zstack: [64]u64

@(thread_local, private = "file")
zdepth: int

@(deferred_in = zone_end)
zone :: proc(name: string) {
	if zdepth < len(zstack) do zstack[zdepth] = prof_on() ? u64(sdl.GetTicksNS()) : 0
	zdepth += 1
}

zone_end :: proc(name: string) {
	zdepth -= 1
	if zdepth < 0 || zdepth >= len(zstack) do return
	if t0 := zstack[zdepth]; t0 != 0 do zone_add(name, t0, u64(sdl.GetTicksNS()))
}

zone_add :: proc(name: string, t0, t1: u64) {
	if !prof_on() do return
	t := my_track
	if t == nil {
		heap := runtime.heap_allocator()
		t = new(Zone_Track, heap)
		t.tid = thread_id()
		t.name = my_name
		t.events = make([dynamic]Zone_Event, 0, 4096, heap)
		sync.mutex_lock(&prof.mu)
		append(&prof.tracks, t)
		sync.mutex_unlock(&prof.mu)
		my_track = t
	}
	sync.mutex_lock(&t.mu)
	append(&t.events, Zone_Event{name, t0, t1 - t0})
	sync.mutex_unlock(&t.mu)
}

thread_id :: proc() -> u64 {
	return u64(sync.current_thread_id())
}

prof_start :: proc() {
	sync.mutex_lock(&prof.mu)
	if prof.tracks.allocator.procedure == nil do prof.tracks.allocator = runtime.heap_allocator()
	for t in prof.tracks {
		sync.mutex_lock(&t.mu)
		clear(&t.events)
		sync.mutex_unlock(&t.mu)
	}
	sync.mutex_unlock(&prof.mu)
	intrinsics.atomic_store(&prof.on, true)
}

prof_stop :: proc() {
	intrinsics.atomic_store(&prof.on, false)
}

prof_take :: proc(allocator := context.allocator) -> []Zones {
	sync.mutex_lock(&prof.mu)
	defer sync.mutex_unlock(&prof.mu)
	out := make([]Zones, len(prof.tracks), allocator)
	for t, i in prof.tracks {
		sync.mutex_lock(&t.mu)
		out[i] = {t.tid, t.name, make([]Zone_Event, len(t.events), allocator)}
		copy(out[i].events, t.events[:])
		clear(&t.events)
		sync.mutex_unlock(&t.mu)
	}
	return out
}

VIDEO_PERIOD_NS :: 1_000_000_000 / 30

Video_Slot :: struct {
	buf:   ^sdl.GPUTransferBuffer,
	fence: ^sdl.GPUFence,
	at:    u64,
	seq:   u64,
	mouse: [3]f32,
}

Video :: struct {
	on:       bool,
	seq:      u64,
	tex:      ^sdl.GPUTexture,
	w, h:     u32,
	scale:    f32,
	bgra:     bool,
	dirty:    bool,
	drawn_at: u64,
	last:     u64,
	mouse:    [3]f32,
	drawn:    [3]f32,
	slots:    [3]Video_Slot,
	sink:     proc(px: []u8, at: u64, mouse: [3]f32),
}

video: Video

video_start :: proc(max_w: u32, sink: proc(px: []u8, at: u64, mouse: [3]f32)) -> (w, h: u32, bgra: bool) {
	fw, fh := max(host.frame_w, 1), max(host.frame_h, 1)
	s := 1 / max(st.dpr, 1)
	s = min(s, f32(max_w) / f32(fw))
	w = max(u32(f32(fw) * s) &~ 1, 2)
	h = max(u32(f32(fh) * s) &~ 1, 2)

	video.w, video.h, video.scale = w, h, s
	video.bgra = host.format == .B8G8R8A8_UNORM
	video.sink = sink
	video.seq = 0
	video.dirty = false
	video.last = 0
	video.tex = sdl.CreateGPUTexture(
		host.dev,
		{
			type = .D2,
			format = host.format,
			usage = {.COLOR_TARGET, .SAMPLER},
			width = w,
			height = h,
			layer_count_or_depth = 1,
			num_levels = 1,
		},
	)
	for &s in video.slots {
		s.buf = sdl.CreateGPUTransferBuffer(host.dev, {usage = .DOWNLOAD, size = w * h * 4})
		s.fence = nil
	}
	video.on = true
	return w, h, video.bgra
}

video_stop :: proc() {
	if !video.on do return
	video_drain(true)
	video.on = false
	for &s in video.slots {
		sdl.ReleaseGPUTransferBuffer(host.dev, s.buf)
		s = {}
	}
	sdl.ReleaseGPUTexture(host.dev, video.tex)
	video.tex = nil
}

video_blit :: proc(cmd: ^sdl.GPUCommandBuffer) {
	if !video.on || host.target == nil do return
	s := video.scale
	dw := min(video.w, u32(f32(host.frame_w) * s))
	dh := min(video.h, u32(f32(host.frame_h) * s))
	if dw == 0 || dh == 0 do return
	sw := min(host.frame_w, u32(f32(dw) / s + 0.5))
	sh := min(host.frame_h, u32(f32(dh) / s + 0.5))
	sdl.BlitGPUTexture(
		cmd,
		{
			source = {texture = host.target, w = sw, h = sh},
			destination = {texture = video.tex, w = dw, h = dh},
			load_op = .CLEAR,
			clear_color = {0, 0, 0, 1},
			filter = .LINEAR,
		},
	)
	video.dirty = true
	video.drawn_at = u64(sdl.GetTicksNS())
	video.drawn = video.mouse
}

@(private = "file")
video_oldest :: proc() -> ^Video_Slot {
	next: ^Video_Slot
	for &s in video.slots do if s.fence != nil && (next == nil || s.seq < next.seq) do next = &s
	return next
}

@(private = "file")
video_drain :: proc(wait: bool) -> bool {
	for {
		s := video_oldest()
		if s == nil do return false
		if !sdl.QueryGPUFence(host.dev, s.fence) {
			if !wait do return true
			_ = sdl.WaitForGPUFences(host.dev, true, &s.fence, 1)
		}
		sdl.ReleaseGPUFence(host.dev, s.fence)
		s.fence = nil
		px := ([^]u8)(sdl.MapGPUTransferBuffer(host.dev, s.buf, false))
		if px != nil {
			if video.sink != nil do video.sink(px[:video.w * video.h * 4], s.at, s.mouse)
			sdl.UnmapGPUTransferBuffer(host.dev, s.buf)
		}
	}
}

@(private = "file")
video_download :: proc(s: ^Video_Slot) {
	cmd := sdl.AcquireGPUCommandBuffer(host.dev)
	cp := sdl.BeginGPUCopyPass(cmd)
	sdl.DownloadFromGPUTexture(
		cp,
		{texture = video.tex, w = video.w, h = video.h, d = 1},
		{transfer_buffer = s.buf, pixels_per_row = video.w, rows_per_layer = video.h},
	)
	sdl.EndGPUCopyPass(cp)
	s.fence = sdl.SubmitGPUCommandBufferAndAcquireFence(cmd)
	s.at = video.drawn_at
	s.mouse = video.drawn
	s.seq = video.seq
	video.seq += 1
	video.dirty = false
}

// Takes the frame just drawn into the video, waiting for the oldest download
// when all are in flight. False when no frame was drawn since the last one.
video_frame :: proc() -> bool {
	if !video.on || !video.dirty do return false
	zone("video capture")
	_ = video_drain(false)
	for {
		for &s in video.slots do if s.fence == nil {
			video_download(&s)
			return true
		}
		o := video_oldest()
		_ = sdl.WaitForGPUFences(host.dev, true, &o.fence, 1)
		_ = video_drain(false)
	}
}

video_tick :: proc(idle: bool) -> f64 {
	if !video.on do return -1
	zone("video capture")
	pending := video_drain(idle)

	now := u64(sdl.GetTicksNS())
	if video.dirty && now - video.last >= VIDEO_PERIOD_NS {
		for &s in video.slots do if s.fence == nil {
			video_download(&s)
			video.last = now
			pending = true
			break
		}
	}

	if pending do return 0.002
	if video.dirty do return f64(VIDEO_PERIOD_NS - min(now - video.last, VIDEO_PERIOD_NS)) / 1e9 + 0.001
	return -1
}

package renderer

import "libs:dui"

// The frame scheduler: in the app dui's renderer's, which the app points this at; alone, one of
// its own that never starts a frame, so everything has room.
sched: ^dui.Scheduler = &own_sched
own_sched: dui.Scheduler

unit_install: dui.Unit_Kind
unit_view: dui.Unit_Kind
unit_full: dui.Unit_Kind
unit_picture: dui.Unit_Kind
unit_strip: dui.Unit_Kind
unit_card: dui.Unit_Kind
unit_live: dui.Unit_Kind
unit_sweep: dui.Unit_Kind
unit_pics: dui.Unit_Kind

units_init :: proc() {
	unit_install = dui.sched_kind("install")
	unit_view = dui.sched_kind("view")
	unit_full = dui.sched_kind("full")
	unit_picture = dui.sched_kind("picture")
	unit_strip = dui.sched_kind("strip")
	unit_card = dui.sched_kind("card")
	unit_live = dui.sched_kind("live", {.Own_Time})
	unit_sweep = dui.sched_kind("sweep")
	unit_pics = dui.sched_kind("pics", {.Reserved})
	sched.queued_ms = sched_queued_ms
}

// dui closes the frame's schedule before after_frame. Reopened, work there still has to fit what is
// left of the frame; closed, everything has room.
sched_reopen :: proc() {
	// Without a GPU no frame ever starts.
	if sched.start == 0 do return

	sched.on = true
	sched.refused = false
}

sched_close :: proc() {
	sched.on = false
	if sched.refused && !sched.ran do sched.stalled = true
}

// What the renderer has queued for the GPU: pictures to draw and bytes to upload.
sched_queued_ms :: proc() -> f64 {
	return sched_pics_ms(len(state.preview.batch.instances))
}

sched_pics_ms :: proc(instance_count: int) -> f64 {
	if instance_count > 0 {
		return dui.sched_estimate(sched, unit_pics, instance_count >> 6)
	}

	return 0
}

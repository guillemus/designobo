package renderer

unit_install: Unit_Kind
unit_view: Unit_Kind
unit_full: Unit_Kind
unit_picture: Unit_Kind
unit_strip: Unit_Kind
unit_card: Unit_Kind
unit_live: Unit_Kind
unit_sweep: Unit_Kind
unit_pics: Unit_Kind

units_init :: proc() {
	unit_install = sched_kind("install")
	unit_view = sched_kind("view")
	unit_full = sched_kind("full")
	unit_picture = sched_kind("picture")
	unit_strip = sched_kind("strip")
	unit_card = sched_kind("card")
	unit_live = sched_kind("live", {.Own_Time})
	unit_sweep = sched_kind("sweep")
	unit_pics = sched_kind("pics", {.Reserved})
	scheduler.queued_ms = proc() -> f64 {
		return sched_pics_ms(len(state.preview.batch.instances))
	}
}

sched_pics_ms :: proc(instance_count: int) -> f64 {
	if instance_count > 0 {
		return sched_estimate(unit_pics, instance_count >> 6)
	}

	return 0
}

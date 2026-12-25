package designobo

import "app:config"
import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"

// Stand-ins for the network in test builds, so tools/screens.nu can reach every state.

update_is_fake :: proc() -> bool {
	return DUI_TEST && config.env.fake_update != ""
}

// checking and downloading stay there, offline and damaged fail, current finds nothing new,
// behind finds an older one, and ready goes all the way.
update_work_fake :: proc(job: ^Update_Job) {
	scenario := config.env.fake_update
	if job.kind == .Check {
		if scenario == "offline" {
			job.error = strings.clone("offline")
			return
		}
		for scenario == "checking" {
			time.sleep(time.Second)
		}

		job.version = strings.clone("9.9.9")
		switch scenario {
		case "current":
			job.build = APP_BUILD
		case "behind":
			job.build = APP_BUILD - 1
		case:
			job.build = APP_BUILD + 1
		}
		return
	}

	sync.atomic_store(&job.total, 10_700_000)
	sync.atomic_store(&job.now, 4_300_000)
	for scenario == "downloading" && !sync.atomic_load(&job.cancel) {
		time.sleep(50 * time.Millisecond)
	}
	if scenario == "damaged" do job.error = strings.clone("The download was damaged. Try again.")
}

// The scenarios whose job never ends, which nothing should wait for.
update_fake_stays :: proc() -> bool {
	scenario := config.env.fake_update
	return update_is_fake() && (scenario == "checking" || scenario == "downloading")
}

// inter gives Inter for every font, broken fails them all, and stuck never asks.
fonts_are_fake :: proc() -> bool {
	return DUI_TEST && config.env.fake_fonts != ""
}

font_fake :: proc() -> ([]u8, bool) {
	if config.env.fake_fonts != "inter" do return nil, false

	inter := FONTS[0]
	return slice.clone(inter, runtime.heap_allocator()), true
}

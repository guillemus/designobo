package designobo

import "app:applog"
import "app:theme"
import "base:runtime"
import "core:c"
import "core:crypto/hash"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "libs:dui"
import sdl "libs:dui/libs/sdl3"
import curl "vendor:curl"

// Stamped by tools/stamp.nu. A stable build has a version; everything else is "dev".
APP_VERSION :: #config(APP_VERSION, "dev")
APP_BUILD :: #config(APP_BUILD, 0)
APP_CHANNEL :: #config(APP_CHANNEL, "dev")
APP_COMMIT :: APP_COMMIT_STAMP[1:]

@(private = "file")
APP_COMMIT_STAMP :: #config(APP_COMMIT, "g")

UPDATE_REPO :: "guillemus/designobo"
UPDATE_TEAM :: "4M58KVWA8M"
UPDATE_EVERY_SECONDS :: 6 * 3600

@(private = "file")
UPDATE_REQUIREMENT ::
	`=anchor apple generic and identifier "com.designobo.desktop" and certificate leaf[subject.OU] = "` +
	UPDATE_TEAM +
	`"`

Update_State :: enum {
	Idle,
	Checking,
	Current,
	Available,
	Downloading,
	Ready,
	Failed,
}

Update_Job_Kind :: enum {
	Check,
	Download,
}

Update_Job :: struct {
	kind:    Update_Job_Kind,
	build:   int,
	bundle:  string,
	version: string,
	sha256:  string,
	error:   string,
	done:    bool,
	cancel:  bool,
	now:     i64,
	total:   i64,
}

Update_Latest :: struct {
	version: string,
	build:   int,
	sha256:  string,
}

update: struct {
	state:     Update_State,
	job:       ^Update_Job,
	latest:    Update_Latest,
	error:     string,
	checked:   i64,
	mem:       Swap,
	error_mem: Swap,
}

// Installed apps check for updates, dev installs too; builds run from build/ don't.
update_enabled :: proc() -> bool {
	return APP_BUILD > 0 && setup_bundled(setup_exe())
}

// Like "build 185 · 103345e".
app_build_text :: proc() -> string {
	if APP_BUILD == 0 do return "unstamped build"
	return tprintf("build %d · %s · %s", APP_BUILD, APP_COMMIT, APP_CHANNEL)
}

update_tick :: proc() {
	job := update.job
	if job != nil {
		if !sync.atomic_load(&job.done) {
			wake_in(0.1)
			return
		}
		update_finish(job)
		return
	}

	if update.state == .Available || update.state == .Ready do return
	if !update_enabled() do return
	if unix_now() - update.checked >= UPDATE_EVERY_SECONDS do update_check()
}

update_check :: proc() {
	if update.job != nil do return
	update.checked = unix_now()
	update.state = .Checking
	update_run(.Check)
}

// Downloads, checks and stages the update next to the app; update_restart swaps it in.
update_download :: proc() {
	if update.job != nil || update.state != .Available do return

	exe := setup_exe()
	if setup_temporary(exe) {
		update_fail("Move Designobo to your Applications folder to update it.")
		return
	}
	update.state = .Downloading
	update_run(.Download)
}

update_retry :: proc() {
	if update.latest.build > APP_BUILD {
		update.state = .Available
		update_download()
	} else {
		update_check()
	}
}

update_restart :: proc() {
	if update.state != .Ready do return

	bundle := update_bundle(setup_exe())
	parent := bundle[:strings.last_index_byte(bundle, '/')]
	staged := tprintf("%s/.Designobo.app.new", parent)
	old := tprintf("%s/.Designobo.app.old", parent)
	if !os.exists(staged) {
		update.state = .Available
		update_download()
		return
	}

	os.remove_all(old)
	if os.rename(bundle, old) != nil {
		update_fail("Couldn't replace Designobo.app.")
		return
	}
	if os.rename(staged, bundle) != nil {
		os.rename(old, bundle)
		update_fail("Couldn't replace Designobo.app.")
		return
	}
	os.remove_all(old)
	update_relaunch(bundle)
}

update_cancel :: proc() {
	if update.job != nil do sync.atomic_store(&update.job.cancel, true)
}

update_progress :: proc() -> (now, total: i64) {
	if update.job == nil do return 0, 0
	return sync.atomic_load(&update.job.now), sync.atomic_load(&update.job.total)
}

@(private = "file")
update_fail :: proc(text: string) {
	update.state = .Failed
	update.error = swap_clone(&update.error_mem, text)
}

@(private = "file")
update_run :: proc(kind: Update_Job_Kind) {
	heap := runtime.heap_allocator()
	job := new(Update_Job, heap)
	job.kind = kind
	job.bundle = strings.clone(update_bundle(setup_exe()), heap)
	job.version = strings.clone(update.latest.version, heap)
	job.sha256 = strings.clone(update.latest.sha256, heap)
	update.job = job

	thread.create_and_start_with_poly_data(
		job,
		update_work,
		init_context = applog.thread_context(),
		self_cleanup = true,
	)
}

@(private = "file")
update_bundle :: proc(exe: string) -> string {
	at := strings.index(exe, ".app/Contents/MacOS/")
	if at < 0 do return ""
	return exe[:at + len(".app")]
}

@(private = "file")
update_finish :: proc(job: ^Update_Job) {
	update.job = nil
	heap := runtime.heap_allocator()
	defer {
		delete(job.bundle, heap)
		delete(job.version, heap)
		delete(job.sha256, heap)
		delete(job.error, heap)
		free(job, heap)
	}

	switch job.kind {
	case .Check:
		if job.error != "" {
			log.warn("update check:", job.error)
			update_fail("Couldn't check for updates. Check your internet connection.")
			return
		}
		mem := swap(&update.mem)
		update.latest = {
			strings.clone(job.version, mem),
			job.build,
			strings.clone(job.sha256, mem),
		}
		update.error = ""
		update.state = job.build > APP_BUILD ? .Available : .Current
	case .Download:
		if sync.atomic_load(&job.cancel) {
			update.state = .Available
			return
		}
		if job.error != "" {
			log.warn("update download:", job.error)
			update_fail(job.error)
			return
		}
		update.state = .Ready
	}
}

// Opens the new app once this one has quit.
@(private = "file")
update_relaunch :: proc(bundle: string) {
	script := `while kill -0 "$0" 2>/dev/null; do sleep 0.2; done; open "$1"`
	description := os.Process_Desc {
		command = {"/bin/sh", "-c", script, tprintf("%d", os.get_pid()), bundle},
	}
	if _, err := os.process_start(description); err != nil {
		update_fail("Updated. Quit and open Designobo to finish.")
		return
	}
	log.info("updated, relaunching", bundle)
	app_quit()
}

@(private = "file")
update_work :: proc(job: ^Update_Job) {
	context.allocator = runtime.heap_allocator()
	switch job.kind {
	case .Check:
		update_work_check(job)
	case .Download:
		if err := update_work_download(job); err != "" {
			job.error = strings.clone(err)
		}
	}

	sync.atomic_store(&job.done, true)
	wake := sdl.Event {
		type = .USER,
	}
	_ = sdl.PushEvent(&wake)
}

@(private = "file")
update_work_check :: proc(job: ^Update_Job) {
	url := "https://github.com/" + UPDATE_REPO + "/releases/latest/download/latest.json"
	body, ok := http_get(url)
	if !ok {
		job.error = strings.clone("couldn't download latest.json")
		return
	}
	defer delete(body)

	latest: Update_Latest
	if err := json.unmarshal(body, &latest); err != nil || latest.version == "" {
		job.error = fmt.aprint("bad latest.json:", err)
		return
	}
	delete(job.version)
	delete(job.sha256)
	job.version = latest.version
	job.build = latest.build
	job.sha256 = latest.sha256
}

@(private = "file")
update_work_download :: proc(job: ^Update_Job) -> string {
	if job.bundle == "" do return "Couldn't find Designobo.app."
	parent := job.bundle[:strings.last_index_byte(job.bundle, '/')]
	parent_cstring := strings.clone_to_cstring(parent, context.temp_allocator)
	if posix.access(parent_cstring, {.W_OK}) != .OK {
		return fmt.tprintf("Can't write to %s. Move Designobo to a folder you own.", parent)
	}

	url := fmt.tprintf(
		"https://github.com/%s/releases/download/v%s/Designobo.dmg",
		UPDATE_REPO,
		job.version,
	)
	dmg_bytes, downloaded := update_fetch(job, url)
	defer delete(dmg_bytes)
	if sync.atomic_load(&job.cancel) do return ""
	if !downloaded do return "Couldn't download the update. Check your internet connection."

	digest := hash.hash_bytes(.SHA256, dmg_bytes[:], context.temp_allocator)
	hex := strings.builder_make(context.temp_allocator)
	for b in digest do fmt.sbprintf(&hex, "%02x", b)
	if strings.to_string(hex) != job.sha256 do return "The download was damaged. Try again."

	sync.atomic_store(&job.now, sync.atomic_load(&job.total))
	tmp, tmp_err := os.make_directory_temp("", "designobo-update-*", context.temp_allocator)
	if tmp_err != nil do return "Couldn't make a folder for the update."
	defer os.remove_all(tmp)

	dmg := fmt.tprintf("%s/Designobo.dmg", tmp)
	if os.write_entire_file(dmg, dmg_bytes[:]) != nil do return "Couldn't save the update."

	mount := fmt.tprintf("%s/mount", tmp)
	if !update_exec(
		{
			"/usr/bin/hdiutil",
			"attach",
			"-nobrowse",
			"-readonly",
			"-noautoopen",
			"-mountpoint",
			mount,
			dmg,
		},
	) {
		return "Couldn't open the update."
	}
	defer update_exec({"/usr/bin/hdiutil", "detach", "-force", mount})

	app := fmt.tprintf("%s/Designobo.app", mount)
	if !update_exec({"/usr/bin/codesign", "--verify", "--strict", "-R", UPDATE_REQUIREMENT, app}) {
		return "The update isn't signed by Designobo."
	}

	staged := fmt.tprintf("%s/.Designobo.app.new", parent)
	os.remove_all(staged)
	if !update_exec({"/usr/bin/ditto", app, staged}) {
		os.remove_all(staged)
		return "Couldn't copy the update."
	}
	return ""
}

@(private = "file")
update_exec :: proc(command: []string) -> bool {
	state, stdout, stderr, err := os.process_exec({command = command}, context.allocator)
	defer delete(stdout)
	defer delete(stderr)
	if err != nil || !state.success {
		log.warn("update:", command[0], "failed:", err, string(stderr))
		return false
	}
	return true
}

@(private = "file")
update_fetch :: proc(job: ^Update_Job, url: string) -> ([dynamic]u8, bool) {
	body := make([dynamic]u8)
	handle := http_handle()
	if handle == nil do return body, false
	defer curl.easy_cleanup(handle)

	write_body :: proc "c" (data: [^]byte, size, count: c.size_t, user: rawptr) -> c.size_t {
		context = runtime.default_context()
		context.allocator = runtime.heap_allocator()
		out := (^[dynamic]u8)(user)
		byte_count := size * count
		append(out, ..data[:byte_count])
		return byte_count
	}
	progress :: proc "c" (user: rawptr, total, now, _, _: curl.off_t) -> c.int {
		job := (^Update_Job)(user)
		sync.atomic_store(&job.total, i64(total))
		sync.atomic_store(&job.now, i64(now))
		return sync.atomic_load(&job.cancel) ? 1 : 0
	}

	url_cstring := strings.clone_to_cstring(url, context.temp_allocator)
	curl.easy_setopt(handle, .URL, url_cstring)
	curl.easy_setopt(handle, .FOLLOWLOCATION, c.long(1))
	curl.easy_setopt(handle, .FAILONERROR, c.long(1))
	curl.easy_setopt(handle, .NOSIGNAL, c.long(1))
	curl.easy_setopt(handle, .CONNECTTIMEOUT, c.long(10))
	curl.easy_setopt(handle, .USERAGENT, cstring("Designobo"))
	curl.easy_setopt(handle, .WRITEFUNCTION, write_body)
	curl.easy_setopt(handle, .WRITEDATA, &body)
	curl.easy_setopt(handle, .NOPROGRESS, c.long(0))
	curl.easy_setopt(handle, .XFERINFOFUNCTION, progress)
	curl.easy_setopt(handle, .XFERINFODATA, job)

	// Not in the return: it would take body before the download fills it.
	ok := curl.easy_perform(handle) == .E_OK
	return body, ok
}

// The top bar's update button: check, then download, then restart, all in place.
update_button :: proc() {
	if !update_enabled() do return

	ui := dui_host.ui
	switch update.state {
	case .Ready:
		if dk_button("Restart to update", .Primary, icon = .Refresh, pad = 12) do update_restart()
		dk_tooltip(tprintf("Designobo %s is downloaded", update.latest.version), ui.last_id, false)
		return
	case .Downloading:
		update_progress_pill()
		return
	case .Idle, .Checking, .Current, .Available, .Failed:
	}

	id := dui.make_id(ui, #location())
	result := dui.interact(ui, id)
	button := dui.Box {
		width        = dui.fixed(36),
		height       = dui.fixed(36),
		align        = .Center,
		justify      = .Center,
		radius       = theme.RADIUS_MD,
		fill         = result.hovered ? theme.SURFACE_RAISED : theme.SURFACE,
		border       = theme.LINE,
		border_width = 1,
		clickable    = true,
		cursor       = .Pointer,
		role         = .Button,
		label        = "Check for updates",
	}

	tip := "Check for updates"
	#partial switch update.state {
	case .Available:
		if result.clicked do update_download()
		button.fill = result.hovered ? {0x0d, 0x99, 0xff, 70} : theme.ACCENT_SOFT
		button.border = {0x0d, 0x99, 0xff, 115}
		button.label = "Download update"
		tip = tprintf("Download Designobo %s", update.latest.version)
		dui.enter_node(ui, id, button)
		dk_icon(.Download, theme.ACCENT, 15)
	case .Checking:
		button.fill = theme.SURFACE
		button.clickable = false
		button.cursor = .Default
		tip = "Checking for updates…"
		dui.enter_node(ui, id, button)
		dui.spinner(ui, {size = 16})
	case .Failed:
		if result.clicked do update_retry()
		tip = update.error
		dui.enter_node(ui, id, button)
		dk_icon(.Refresh, theme.BRAND, 16)
	case:
		if result.clicked do update_check()
		dui.enter_node(ui, id, button)
		dk_icon(.Refresh, result.hovered ? theme.INK : theme.INK_SECONDARY, 16)
	}
	dui.leave(ui)
	dk_tooltip(tip, id, false)
}

@(private = "file")
update_progress_pill :: proc() {
	ui := dui_host.ui
	now, total := update_progress()
	text := "Downloading…"
	if total > 0 do text = tprintf("Downloading %d%%", now * 100 / total)
	if total > 0 && now >= total do text = "Verifying…"

	id := dui.make_id(ui, #location())
	pill := dui.Box {
		dir          = .Row,
		height       = dui.fixed(36),
		padding      = dui.pad(12, 0),
		gap          = 8,
		align        = .Center,
		radius       = theme.RADIUS_MD,
		fill         = theme.ACCENT_SOFT,
		border       = {0x0d, 0x99, 0xff, 115},
		border_width = 1,
		role         = .Status,
		label        = text,
	}
	dui.enter_node(ui, id, pill)
	dui.spinner(ui, {size = 14, color = theme.ACCENT})
	dk_label(text, {color = theme.ACCENT, weight = .Medium, nowrap = true})
	dui.leave(ui)
	dk_tooltip(tprintf("Downloading Designobo %s", update.latest.version), id, false)
}

// The updates card in Settings › About.
update_card :: proc() {
	ui := dui_host.ui
	card := dui.Box {
		width        = dui.grow(),
		padding      = dui.pad(14, 12),
		gap          = 6,
		radius       = theme.RADIUS_LG,
		fill         = theme.SURFACE,
		border       = theme.LINE,
		border_width = 1,
	}
	if dui.column(ui, card) do update_card_body()
}

@(private = "file")
update_card_body :: proc() {
	ui := dui_host.ui
	title, detail := "", ""
	detail_tone := Dk_Text {
		variant = .Label,
		tone    = .Muted,
		width   = dui.grow(),
	}
	now, total := update_progress()

	switch update.state {
	case .Idle, .Current:
		title = "Up to date"
		detail = update_checked_text()
		if !update_enabled() {
			title = tprintf("Designobo %s", APP_VERSION)
			detail = "This build doesn't update itself."
		}
	case .Checking:
		title = tprintf("Designobo %s", APP_VERSION)
		detail = "Checking for updates…"
	case .Available:
		title = tprintf("Version %s is available", update.latest.version)
		detail = tprintf("You have %s, %s.", APP_VERSION, app_build_text())
		detail_tone.tone = .Secondary
	case .Downloading:
		title = tprintf("Downloading %s", update.latest.version)
		detail = "Starting…"
		if total > 0 do detail = tprintf("%.1f of %.1f MB", f64(now) / 1e6, f64(total) / 1e6)
		if total > 0 && now >= total do detail = "Checking the download…"
	case .Ready:
		title = tprintf("Version %s is ready", update.latest.version)
		detail = "Restart Designobo to finish updating."
		detail_tone.tone = .Secondary
	case .Failed:
		title = tprintf("Designobo %s", APP_VERSION)
		detail = update.error
		detail_tone.color = theme.BRAND
	}

	if dui.row(ui, {width = dui.grow(), gap = 12, align = .Center}) {
		if dui.column(ui, {width = dui.grow(), gap = 2}) {
			dk_label(title, {weight = .Medium, width = dui.grow()})
			dk_text(detail, detail_tone)
		}

		switch update.state {
		case .Idle, .Current:
			if update_enabled() && dk_button("Check for updates", height = 32, pad = 12) {
				update_check()
			}
		case .Checking:
			_ = dk_button("Checking…", height = 32, pad = 12)
		case .Available:
			if dk_button("Download", .Primary, icon = .Download, height = 32, pad = 12) {
				update_download()
			}
		case .Downloading:
			if dk_button("Cancel", height = 32, pad = 12) do update_cancel()
		case .Ready:
			if dk_button("Restart to update", .Primary, icon = .Refresh, height = 32, pad = 12) {
				update_restart()
			}
		case .Failed:
			if dk_button("Try again", height = 32, pad = 12) do update_retry()
		}
	}

	if update.state == .Downloading {
		fraction: f32 = 0
		if total > 0 do fraction = f32(now) / f32(total)
		track := dui.Box {
			width  = dui.grow(),
			height = dui.fixed(4),
			radius = 2,
			fill   = theme.LINE,
		}
		if dui.row(ui, track) {
			bar := dui.Box {
				width  = dui.percent(fraction * 100),
				height = dui.grow(),
				radius = 2,
				fill   = theme.ACCENT,
			}
			_ = dui.leaf(ui, bar)
		}
	}
}

@(private = "file")
update_checked_text :: proc() -> string {
	if update.checked == 0 do return "Not checked yet."
	minutes := (unix_now() - update.checked) / 60
	switch {
	case minutes < 1:
		return "Checked just now."
	case minutes == 1:
		return "Checked a minute ago."
	case minutes < 60:
		return tprintf("Checked %d minutes ago.", minutes)
	case:
		return tprintf("Checked %d hours ago.", minutes / 60)
	}
}

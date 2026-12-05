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
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "libs:dui"
import sdl "libs:dui/libs/sdl3"
import curl "vendor:curl"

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
	Installing,
	Failed,
}

Update_Job_Kind :: enum {
	Check,
	Install,
}

Update_Job :: struct {
	kind:    Update_Job_Kind,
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

update_enabled :: proc() -> bool {
	when DUI_TEST do return false
	if APP_VERSION == "dev" do return false
	exe := setup_exe()
	return setup_bundled(exe)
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

	if update.state == .Available do return
	if !update_enabled() do return
	if unix_now() - update.checked >= UPDATE_EVERY_SECONDS do update_check()
}

update_check :: proc() {
	if update.job != nil do return
	update.checked = unix_now()
	update.state = .Checking
	update_run(.Check)
}

update_install :: proc() {
	if update.job != nil || update.state != .Available do return

	exe := setup_exe()
	if setup_temporary(exe) {
		update_fail("Move Designobo to your Applications folder to update it.")
		return
	}
	update.state = .Downloading
	update_run(.Install)
}

update_cancel :: proc() {
	if update.job != nil do sync.atomic_store(&update.job.cancel, true)
}

update_progress :: proc() -> (now, total: i64) {
	if update.job == nil do return 0, 0
	return sync.atomic_load(&update.job.now), sync.atomic_load(&update.job.total)
}

// Whether a is a newer version than b, both like 1.2.3.
version_newer :: proc(a, b: string) -> bool {
	a_parts := strings.split(a, ".", context.temp_allocator)
	b_parts := strings.split(b, ".", context.temp_allocator)
	for i in 0 ..< max(len(a_parts), len(b_parts)) {
		x, y := 0, 0
		if i < len(a_parts) do x, _ = strconv.parse_int(a_parts[i])
		if i < len(b_parts) do y, _ = strconv.parse_int(b_parts[i])
		if x != y do return x > y
	}
	return false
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
		update.latest = {strings.clone(job.version, mem), strings.clone(job.sha256, mem)}
		update.error = ""
		update.state = version_newer(job.version, APP_VERSION) ? .Available : .Current
	case .Install:
		if sync.atomic_load(&job.cancel) {
			update.state = .Available
			return
		}
		if job.error != "" {
			log.warn("update install:", job.error)
			update_fail(job.error)
			return
		}
		update_relaunch(job.bundle)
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
	case .Install:
		if err := update_work_install(job); err != "" {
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
	job.sha256 = latest.sha256
}

@(private = "file")
update_work_install :: proc(job: ^Update_Job) -> string {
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
	dmg_bytes, downloaded := update_download(job, url)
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
	old := fmt.tprintf("%s/.Designobo.app.old", parent)
	os.remove_all(staged)
	os.remove_all(old)
	if !update_exec({"/usr/bin/ditto", app, staged}) {
		os.remove_all(staged)
		return "Couldn't copy the update."
	}

	if os.rename(job.bundle, old) != nil {
		os.remove_all(staged)
		return "Couldn't replace Designobo.app."
	}
	if os.rename(staged, job.bundle) != nil {
		os.rename(old, job.bundle)
		os.remove_all(staged)
		return "Couldn't replace Designobo.app."
	}
	os.remove_all(old)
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
update_download :: proc(job: ^Update_Job, url: string) -> ([dynamic]u8, bool) {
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

	return body, curl.easy_perform(handle) == .E_OK
}

update_button :: proc() {
	#partial switch update.state {
	case .Available, .Downloading, .Installing:
	case:
		return
	}

	ui := dui_host.ui
	id := dui.make_id(ui, #location())
	if dui.interact(ui, id).clicked {
		open_settings(.About)
		update_install()
	}

	button := dui.Box {
		width        = dui.fixed(36),
		height       = dui.fixed(36),
		align        = .Center,
		justify      = .Center,
		radius       = theme.RADIUS_MD,
		fill         = theme.ACCENT_SOFT,
		border       = {0x0d, 0x99, 0xff, 115},
		border_width = 1,
		clickable    = true,
		cursor       = .Pointer,
		role         = .Button,
		label        = "Update Designobo",
	}
	dui.enter_node(ui, id, button)
	dk_icon(.Download, theme.ACCENT, 15)
	dui.leave(ui)
	dk_tooltip(tprintf("Update to %s", update.latest.version), id, false)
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
		detail = tprintf("You have %s.", APP_VERSION)
		detail_tone.tone = .Secondary
	case .Downloading:
		title = tprintf("Downloading %s", update.latest.version)
		detail = "Starting…"
		if total > 0 do detail = tprintf("%.1f of %.1f MB", f64(now) / 1e6, f64(total) / 1e6)
		if total > 0 && now >= total do title = tprintf("Installing %s", update.latest.version)
	case .Installing:
		title = tprintf("Installing %s", update.latest.version)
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
			if dk_button("Update", .Primary, icon = .Download, height = 32, pad = 12) {
				update_install()
			}
		case .Downloading:
			if dk_button("Cancel", height = 32, pad = 12) do update_cancel()
		case .Installing:
		case .Failed:
			if dk_button("Try again", height = 32, pad = 12) do update_check()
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

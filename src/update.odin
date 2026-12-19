package designobo

import "app:applog"
import "app:db"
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

// Stamped by tools/stamp.nu. A published build is a stable version or "nightly"; a local one is "dev".
APP_VERSION :: #config(APP_VERSION, "dev")
APP_BUILD :: #config(APP_BUILD, 0)
APP_CHANNEL :: #config(APP_CHANNEL, "nightly")
APP_RELEASED :: #config(APP_RELEASED, false)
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

Update_Channel :: enum {
	Stable,
	Nightly,
}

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
	channel: Update_Channel,
	// The channel changed while it ran, so its result is dropped.
	stale:   bool,
	build:   int,
	bundle:  string,
	version: string,
	sha256:  string,
	// The release holding the dmg, from latest.json; older feeds lack it.
	tag:     string,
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
	tag:     string,
}

update: struct {
	channel:   Update_Channel,
	state:     Update_State,
	job:       ^Update_Job,
	latest:    Update_Latest,
	error:     string,
	checked:   i64,
	mem:       Swap,
	error_mem: Swap,
}

// Installed releases update themselves; builds from source don't.
update_enabled :: proc() -> bool {
	if update_is_fake() do return true
	return APP_RELEASED && APP_BUILD > 0 && setup_bundled(setup_exe())
}

// By build number. A stable release cut from a nightly's own commit shares it, and still replaces it.
update_newer :: proc(version: string, build: int) -> bool {
	if build != APP_BUILD do return build > APP_BUILD
	return APP_VERSION == "nightly" && version != "nightly"
}

update_start :: proc() {
	pref := db.pref_get("update_channel", context.temp_allocator) or_else ""
	if pref == "" do pref = APP_CHANNEL
	// "dev" is the nightly channel's name before the rename.
	update.channel = pref == "nightly" || pref == "dev" ? .Nightly : .Stable
}

update_set_channel :: proc(channel: Update_Channel) {
	if channel == update.channel do return
	pref := channel == .Nightly ? "nightly" : "stable"
	if !db_saved(db.pref_set("update_channel", pref), "Can't save the update channel") do return

	update.channel = channel
	update.latest = {}
	update.error = ""
	if update.job != nil {
		update.job.stale = true
		update_cancel()
		update.state = .Checking
		return
	}
	update_check()
}

// "0.0.11", or "nightly build 213".
update_name :: proc(version: string, build: int) -> string {
	if version == "nightly" do return tprintf("nightly build %d", build)
	return version
}

@(private = "file")
update_title :: proc(version: string, build: int) -> string {
	if version == "nightly" do return tprintf("Nightly build %d", build)
	return tprintf("Version %s", version)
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
	// A nightly may have been replaced since the check, so that one is checked again.
	if update.latest.version != "nightly" &&
	   update_newer(update.latest.version, update.latest.build) {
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
	job.channel = update.channel
	job.bundle = strings.clone(update_bundle(setup_exe()), heap)
	job.version = strings.clone(update.latest.version, heap)
	job.sha256 = strings.clone(update.latest.sha256, heap)
	job.tag = strings.clone(update.latest.tag, heap)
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
		delete(job.tag, heap)
		delete(job.error, heap)
		free(job, heap)
	}

	if job.stale {
		update_check()
		return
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
			strings.clone(job.tag, mem),
		}
		update.error = ""
		update.state = update_newer(job.version, job.build) ? .Available : .Current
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
	switch {
	case update_is_fake():
		update_work_fake(job)
	case job.kind == .Check:
		update_work_check(job)
	case:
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

// Nightly takes whichever of the two feeds is newer, so it never falls behind stable.
@(private = "file")
update_work_check :: proc(job: ^Update_Job) {
	latest, err := update_feed("latest/download")
	if err != "" {
		job.error = strings.clone(err)
		return
	}
	if job.channel == .Nightly {
		// Missing until the first nightly release.
		nightly, nightly_err := update_feed("download/nightly")
		if nightly_err != "" {
			log.info("update check, nightly:", nightly_err)
		} else if nightly.build > latest.build {
			latest = nightly
		}
	}
	delete(job.version)
	delete(job.sha256)
	delete(job.tag)
	job.version = latest.version
	job.build = latest.build
	job.sha256 = latest.sha256
	job.tag = latest.tag
}

@(private = "file")
update_feed :: proc(path: string) -> (latest: Update_Latest, error: string) {
	url := fmt.tprintf("https://github.com/%s/releases/%s/latest.json", UPDATE_REPO, path)
	body, ok := http_get(url)
	if !ok do return {}, "couldn't download latest.json"
	defer delete(body)

	if err := json.unmarshal(body, &latest); err != nil || latest.version == "" {
		return {}, fmt.tprint("bad latest.json:", err)
	}
	return latest, ""
}

@(private = "file")
update_work_download :: proc(job: ^Update_Job) -> string {
	if job.bundle == "" do return "Couldn't find Designobo.app."
	parent := job.bundle[:strings.last_index_byte(job.bundle, '/')]
	parent_cstring := strings.clone_to_cstring(parent, context.temp_allocator)
	if posix.access(parent_cstring, {.W_OK}) != .OK {
		return fmt.tprintf("Can't write to %s. Move Designobo to a folder you own.", parent)
	}

	tag := job.tag
	if tag == "" do tag = job.version == "nightly" ? "nightly" : fmt.tprintf("v%s", job.version)
	url := fmt.tprintf(
		"https://github.com/%s/releases/download/%s/Designobo.dmg",
		UPDATE_REPO,
		tag,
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

// A square icon button in the dashboard's top bar.
top_bar_button_box :: proc(label: string, hovered: bool) -> dui.Box {
	fill := theme.SURFACE
	if hovered do fill = theme.SURFACE_RAISED

	return {
		width = dui.fixed(36),
		height = dui.fixed(36),
		align = .Center,
		justify = .Center,
		radius = theme.RADIUS_MD,
		fill = fill,
		border = theme.LINE,
		border_width = 1,
		clickable = true,
		cursor = .Pointer,
		role = .Button,
		label = label,
	}
}

// The top bar's update button: check, then download, then restart, all in place.
update_button :: proc() {
	if !update_enabled() do return

	ui := dui_host.ui
	switch update.state {
	case .Ready:
		if dk_button("Restart to update", .Primary, icon = .Refresh, pad = 12) do update_restart()
		dk_tooltip(
			tprintf(
				"Designobo %s is downloaded",
				update_name(update.latest.version, update.latest.build),
			),
			ui.last_id,
			false,
		)
		return
	case .Downloading:
		update_progress_pill()
		return
	case .Idle, .Checking, .Current, .Available, .Failed:
	}

	id := dui.make_id(ui, #location())
	result := dui.interact(ui, id)
	button := top_bar_button_box("Check for updates", result.hovered)

	tip := "Check for updates"
	#partial switch update.state {
	case .Available:
		if result.clicked do update_download()
		button.fill = result.hovered ? {0x0d, 0x99, 0xff, 70} : theme.ACCENT_SOFT
		button.border = {0x0d, 0x99, 0xff, 115}
		button.label = "Download update"
		tip = tprintf(
			"Download Designobo %s",
			update_name(update.latest.version, update.latest.build),
		)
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
	dk_tooltip(
		tprintf(
			"Downloading Designobo %s",
			update_name(update.latest.version, update.latest.build),
		),
		id,
		false,
	)
}

// The updates card in Settings › About.
update_card :: proc() {
	ui := dui_host.ui
	card := dui.Box {
		width        = dui.grow(),
		radius       = theme.RADIUS_LG,
		fill         = theme.SURFACE,
		border       = theme.LINE,
		border_width = 1,
	}
	if dui.column(ui, card) {
		if dui.column(ui, {width = dui.grow(), padding = dui.pad(14, 12), gap = 6}) {
			update_card_body()
		}
		if update_enabled() do update_channel_row()
	}
}

@(private = "file")
update_channel_detail :: proc(channel: Update_Channel) -> (name, note, detail: string) {
	switch channel {
	case .Stable:
		return "Stable", "Finished releases only.", "Finished releases."
	case .Nightly:
		return "Nightly", "Latest work in progress. May break.", "Latest work in progress."
	}
	return
}

@(private = "file")
update_channel_row :: proc() {
	ui := dui_host.ui
	row := dui.Box {
		width = dui.grow(),
		padding = dui.pad(14, 12),
		gap = 12,
		align = .Center,
		border = theme.LINE,
		border_sides = {top = hairline()},
	}
	if dui.row(ui, row) {
		name, note, _ := update_channel_detail(update.channel)
		if dui.column(ui, {width = dui.grow(), gap = 2}) {
			dk_label("Update channel", {weight = .Medium, width = dui.grow()})
			dk_text(note, {variant = .Label, tone = .Muted, width = dui.grow()})
		}

		pressed := dk_button(name, height = 32, pad = 12, chevron = true, press = true)
		button := ui.last_id
		menu := dui.sub_id(button, 1)
		if pressed do dui.toggle_menu(ui, menu)

		style := new_clone(ui.styles.menu, tick_alloc())
		style.item_height = 48
		options := dui.Menu {
			id     = menu,
			anchor = button,
			width  = 282,
			align  = .End,
			style  = style,
		}
		if dui.menu(ui, {}, options) do update_channel_items()
	}
}

@(private = "file")
update_channel_items :: proc() {
	ui := dui_host.ui
	for channel in Update_Channel {
		name, _, detail := update_channel_detail(channel)
		checked := update.channel == channel
		pressed := dui.menu_item_begin(ui, name, {checked = checked, key = u64(channel)})
		if dui.column(ui, {width = dui.grow(), key = u64(channel)}) {
			dui.menu_item_text(ui)
			dk_label(detail, {variant = .Label, tone = .Muted})
		}
		dui.menu_item_end(ui)
		if pressed do update_set_channel(channel)
	}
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
		ahead := update.latest.build > 0 && update.latest.build < APP_BUILD
		if update.channel == .Stable && ahead {
			title = "You're ahead of stable"
			detail = "You'll move over with the next stable release."
		}
		if !APP_RELEASED && !update_is_fake() {
			title = "Dev build"
			detail = "Built from source, so it doesn't update itself."
		} else if !update_enabled() {
			title = tprintf("Designobo %s", update_name(APP_VERSION, APP_BUILD))
			detail = "This build doesn't update itself."
		}
	case .Checking:
		title = tprintf("Designobo %s", update_name(APP_VERSION, APP_BUILD))
		detail = "Checking for updates…"
	case .Available:
		title = tprintf(
			"%s is available",
			update_title(update.latest.version, update.latest.build),
		)
		detail = tprintf("You have %s.", update_name(APP_VERSION, APP_BUILD))
		detail_tone.tone = .Secondary
	case .Downloading:
		title = tprintf("Downloading %s", update_name(update.latest.version, update.latest.build))
		detail = "Starting…"
		if total > 0 do detail = tprintf("%.1f of %.1f MB", f64(now) / 1e6, f64(total) / 1e6)
		if total > 0 && now >= total do detail = "Checking the download…"
	case .Ready:
		title = tprintf("%s is ready", update_title(update.latest.version, update.latest.build))
		detail = "Restart Designobo to finish updating."
		detail_tone.tone = .Secondary
	case .Failed:
		title = tprintf("Designobo %s", update_name(APP_VERSION, APP_BUILD))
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

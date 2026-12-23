package designobo

import "app:applog"
import "app:config"
import "app:db"
import "app:design"
import "app:prof"
import "app:render"
import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync/chan"
import "core:thread"
import sdl "libs:dui/libs/sdl3"
import curl "vendor:curl"

FONT_RETRY_S :: 30.0
FONT_JOBS_CAPACITY :: 257
FONT_DONE_CAPACITY :: 256
FONT_WORKERS :: 3
FONT_PREVIEW_WORKERS :: 4

Font_Job :: struct {
	key, family, url: string,
}

Font_Done :: struct {
	key, family: string,
	bytes:       []u8,
	ok:          bool,
}

Custom_Face :: struct {
	key:    string,
	weight: int,
	italic: bool,
}

Font_Store :: struct {
	jobs:           chan.Chan(Font_Job),
	preview_jobs:   chan.Chan(Font_Job),
	done:           chan.Chan(Font_Done),
	workers:        [FONT_WORKERS + FONT_PREVIEW_WORKERS]^thread.Thread,
	started:        bool,
	queued:         map[string]bool,
	failed:         map[string]f64,
	custom:         map[string][dynamic]Custom_Face,
	offline:        bool,
	hash:           i64,
	custom_hash:    i64,
	installed_hash: i64,
	installed:      map[string][dynamic]Installed_Face,
	cached:         map[string]bool,
}

fonts: Font_Store

fonts_init :: proc() {
	fonts.offline = config.env.fonts_offline
	render.family_source = font_source
	fonts.cached = make(map[string]bool, runtime.heap_allocator())

	render.host.font_bytes = proc(key: string) -> []u8 {
		if strings.has_prefix(key, INSTALLED_KEY) do return installed_bytes(key)

		return db.font_bytes(key, runtime.heap_allocator()) or_else nil
	}
}

font_key :: proc(
	kind, family: string,
	weight: int,
	italic: bool,
	allocator := context.temp_allocator,
) -> string {
	style := "n"
	if italic do style = "i"

	return fmt.aprintf("%s/%s/%d/%s", kind, family, weight, style, allocator = allocator)
}

load_custom_fonts :: proc() {
	render.main_only()

	context.allocator = runtime.heap_allocator()

	for _, faces in fonts.custom {
		for face in faces {
			delete(face.key)
		}
		delete(faces)
	}
	clear(&fonts.custom)

	keys, _ := db.font_custom_keys()
	defer delete(keys)

	keys_hash: u64
	for key in keys {
		bytes, _ := db.font_bytes(key, context.temp_allocator)
		keys_hash += hash.fnv64a(bytes, hash.fnv64a(transmute([]u8)key))
	}
	fonts.custom_hash = i64(keys_hash)
	fonts.hash = fonts.custom_hash ~ fonts.installed_hash

	for key in keys {
		parts := strings.split(key, "/", context.temp_allocator)

		if len(parts) != 4 {
			delete(key)
			continue
		}

		weight, _ := strconv.parse_int(parts[2])
		lower_family := strings.to_lower(parts[1])
		if lower_family not_in fonts.custom {
			fonts.custom[lower_family] = make([dynamic]Custom_Face)
		}

		face := Custom_Face {
			key    = key,
			weight = weight,
			italic = parts[3] == "i",
		}
		append(&fonts.custom[lower_family], face)
	}

	for _, faces in fonts.custom {
		first_key_parts := strings.split(faces[0].key, "/", context.temp_allocator)
		family := first_key_parts[1]

		weights := make([dynamic]int, context.temp_allocator)
		italics := make([dynamic]int, context.temp_allocator)
		for face in faces {
			if face.italic {
				append(&italics, face.weight)
			} else {
				append(&weights, face.weight)
			}
		}

		font := design.Font {
			family   = family,
			category = "custom",
			weights  = weights[:],
			italics  = italics[:],
			wght     = custom_wght(faces[:]),
		}
		design.register_font(font)
	}
}

custom_wght :: proc(faces: []Custom_Face) -> []f64 {
	for face in faces {
		bytes, _ := db.font_bytes(face.key, context.temp_allocator)

		info, ok := render.font_file_info(bytes, context.temp_allocator)
		if ok && info.variable {
			wght_range := []f64{f64(info.wght[0]), f64(info.wght[1])}
			return slice.clone(wght_range, context.temp_allocator)
		}
	}

	return nil
}

install_font :: proc(bytes: []u8) -> (family: string, err: string) {
	info, ok := render.font_file_info(bytes, context.temp_allocator)
	if !ok do return "", "isn't a font file (TTF or OTF)"

	if strings.contains(info.family, "/") {
		return "", "has a family name with a slash"
	}

	key := font_key("custom", info.family, info.weight, info.italic)
	if err := db.font_put(key, bytes); err != nil {
		return "", fmt.tprintf("couldn't be saved: %s", cli_db_error(err))
	}
	load_custom_fonts()

	return strings.clone(info.family), ""
}

remove_custom_font :: proc(family: string) -> (err: db.Error) {
	keys := db.font_custom_keys(context.temp_allocator) or_return
	db.begin() or_return
	defer if err != nil do db.rollback()

	for key in keys {
		parts := strings.split(key, "/", context.temp_allocator)
		if len(parts) == 4 && strings.equal_fold(parts[1], family) {
			db.font_delete(key) or_return
		}
	}
	db.font_set_starred(family, false) or_return
	db.commit() or_return

	design.unregister_font(family)
	load_custom_fonts()
	render.font_family_gone(family)
	return nil
}

font_uses :: proc(project: i64, family: string) -> int {
	wanted := strings.to_lower(family, context.temp_allocator)
	uses := 0
	for frame_id in db.frame_list_placing(project, family, context.temp_allocator) or_else nil {
		html := db.frame_html(frame_id, context.temp_allocator) or_continue

		rest := strings.to_lower(html, context.temp_allocator)
		for {
			at := strings.index(rest, "font")
			if at < 0 do break

			rest = rest[at + len("font"):]
			if !strings.has_prefix(rest, ":") && !strings.has_prefix(rest, "-family:") {
				continue
			}

			value_end := strings.index_any(rest, ";\"}")
			if value_end < 0 {
				value_end = len(rest)
			}
			if strings.contains(rest[:value_end], wanted) {
				uses += 1
			}
		}
	}

	return uses
}

google_face_key :: proc(font: design.Font, weight: int) -> string {
	return font_key("google", font.family, nearest_weight(font.weights, weight), false)
}

nearest_weight :: proc(available: []int, want: int) -> int {
	if len(available) == 0 do return want
	if slice.contains(available, want) do return want

	sorted := slice.clone(available, context.temp_allocator)
	slice.sort(sorted)

	below := -1
	above := -1
	for weight in sorted {
		if weight < want {
			below = weight
		}
		if weight > want && above < 0 {
			above = weight
		}
	}

	if want >= 400 && want <= 500 {
		for weight in sorted {
			if weight > want && weight <= 500 {
				return weight
			}
		}
		if below >= 0 do return below

		return above
	}

	if want < 400 {
		if below >= 0 do return below

		return above
	}

	if above >= 0 do return above

	return below
}

font_source :: proc(
	family: string,
	weight: i32,
	italic: bool,
) -> (
	key: string,
	synth: bool,
	ok: bool,
	loading: bool,
) {
	render.main_only()

	if strings.has_prefix(family, FONT_PREVIEW) {
		key, synth, ok = preview_source(family[len(FONT_PREVIEW):])
		return
	}
	if strings.has_prefix(family, FONT_SAMPLE) {
		key, synth, ok = sample_source(family[len(FONT_SAMPLE):], weight)
		return
	}

	lower_family := strings.to_lower(family, context.temp_allocator)
	faces, found := fonts.custom[lower_family]
	if found {
		pool := make([dynamic]int, context.temp_allocator)
		for face in faces {
			if face.italic == italic {
				append(&pool, face.weight)
			}
		}

		want_italic := italic && len(pool) > 0

		if len(pool) == 0 {
			for face in faces {
				if !face.italic {
					append(&pool, face.weight)
				}
			}
		}
		if len(pool) == 0 {
			for face in faces {
				append(&pool, face.weight)
			}
		}

		chosen_weight := nearest_weight(pool[:], int(weight))

		for face in faces {
			style_matches := face.italic == want_italic || len(faces) == 1
			if face.weight == chosen_weight && style_matches {
				return face.key, italic && !face.italic, true, false
			}
		}

		for face in faces {
			if face.weight == chosen_weight {
				return face.key, italic && !face.italic, true, false
			}
		}

		return "", false, false, false
	}

	font, is_google := design.lookup_google_font(family)
	if !is_google {
		key, synth, ok = installed_source(family, weight, italic)
		return key, synth, ok, false
	}

	use_italic := italic && len(font.italics) > 0

	available := font.weights
	if use_italic do available = font.italics

	chosen_weight := nearest_weight(available, int(weight))
	key = font_key("google", font.family, chosen_weight, use_italic)
	if font_cached(key) {
		return key, italic && !use_italic, true, false
	}

	family_query, _ := strings.replace_all(font.family, " ", "+", context.temp_allocator)

	italic_axis := 0
	if use_italic do italic_axis = 1

	url := fmt.tprintf(
		"https://fonts.googleapis.com/css2?family=%s:ital,wght@%d,%d",
		family_query,
		italic_axis,
		chosen_weight,
	)
	font_fetch(key, font.family, url)

	return "", false, false, key in fonts.queued
}

FONT_PREVIEW :: "preview/"

preview_source :: proc(name: string) -> (key: string, synth: bool, ok: bool) {
	font := design.lookup_google_font(name) or_return
	key = strings.concatenate({FONT_PREVIEW, font.family}, context.temp_allocator)
	if font_cached(key) do return key, false, true

	family_query, _ := strings.replace_all(font.family, " ", "+", context.temp_allocator)
	url := fmt.tprintf(
		"https://fonts.googleapis.com/css2?family=%s&text=%s",
		family_query,
		url_escape(font.family),
	)
	font_fetch(key, key, url)
	return "", false, false
}

FONT_SAMPLE :: "sample/"
FONT_SAMPLE_TEXT :: "Aa" + FP_SAMPLE + FP_UPPER + FP_LOWER

sample_key :: proc(font: design.Font, weight: int) -> string {
	return fmt.tprintf("%s%s/%d", FONT_SAMPLE, font.family, nearest_weight(font.weights, weight))
}

// Just the characters the font picker's specimen shows, at one weight: a few kB, not the whole font.
sample_source :: proc(name: string, weight: i32) -> (key: string, synth: bool, ok: bool) {
	font := design.lookup_google_font(name) or_return
	key = sample_key(font, int(weight))
	if font_cached(key) do return key, false, true

	family_query, _ := strings.replace_all(font.family, " ", "+", context.temp_allocator)
	text := strings.concatenate({font.family, FONT_SAMPLE_TEXT}, context.temp_allocator)
	url := fmt.tprintf(
		"https://fonts.googleapis.com/css2?family=%s:wght@%d&text=%s",
		family_query,
		nearest_weight(font.weights, int(weight)),
		url_escape(text),
	)
	font_fetch(key, strings.concatenate({FONT_SAMPLE, font.family}, context.temp_allocator), url)
	return "", false, false
}

previews_pending :: proc() -> int {
	pending := 0
	for key in fonts.queued {
		if strings.has_prefix(key, FONT_PREVIEW) do pending += 1
	}
	return pending
}

url_escape :: proc(text: string) -> string {
	hex := "0123456789ABCDEF"
	builder := strings.builder_make(context.temp_allocator)
	for i in 0 ..< len(text) {
		char := text[i]
		is_plain :=
			(char >= 'a' && char <= 'z') ||
			(char >= 'A' && char <= 'Z') ||
			(char >= '0' && char <= '9') ||
			char == '-' ||
			char == '_' ||
			char == '.'
		if is_plain {
			strings.write_byte(&builder, char)
		} else {
			strings.write_byte(&builder, '%')
			strings.write_byte(&builder, hex[char >> 4])
			strings.write_byte(&builder, hex[char & 15])
		}
	}
	return strings.to_string(builder)
}

font_cached :: proc(key: string) -> bool {
	render.main_only()

	if key in fonts.cached do return true
	exists := db.font_exists(key) or_else false
	if !exists do return false

	fonts.cached[strings.clone(key, runtime.heap_allocator())] = true
	return true
}

font_fetch :: proc(key, family, url: string) {
	render.main_only()

	if fonts.offline || key in fonts.queued {
		return
	}
	if fonts_are_fake() && config.env.fake_fonts == "stuck" do return

	failed_at, failed := fonts.failed[key]
	if failed && now() - failed_at < FONT_RETRY_S {
		return
	}

	context.allocator = runtime.heap_allocator()

	if !fonts.started {
		fonts.started = true
		fonts.jobs, _ = chan.create(chan.Chan(Font_Job), FONT_JOBS_CAPACITY, context.allocator)
		fonts.preview_jobs, _ = chan.create(
			chan.Chan(Font_Job),
			FONT_JOBS_CAPACITY,
			context.allocator,
		)
		fonts.done, _ = chan.create(chan.Chan(Font_Done), FONT_DONE_CAPACITY, context.allocator)
		for &worker, i in fonts.workers {
			jobs := fonts.preview_jobs
			if i < FONT_WORKERS do jobs = fonts.jobs

			worker = thread.create_and_start_with_poly_data(
				jobs,
				font_worker,
				applog.thread_context(),
			)
		}
	}

	job := Font_Job {
		key    = strings.clone(key),
		family = strings.clone(family),
		url    = strings.clone(url),
	}

	jobs := fonts.jobs
	if strings.has_prefix(key, FONT_PREVIEW) do jobs = fonts.preview_jobs

	if !chan.try_send(jobs, job) {
		delete(job.key)
		delete(job.family)
		delete(job.url)
		return
	}

	fonts.queued[strings.clone(key)] = true
}

fonts_pending :: proc() -> bool {
	return len(fonts.queued) > 0
}

font_worker :: proc(jobs: chan.Chan(Font_Job)) {
	context.allocator = runtime.heap_allocator()
	prof.thread_label("fonts")

	handle := http_handle()
	defer curl.easy_cleanup(handle)

	for job in chan.recv(jobs) {
		bytes: []u8
		ok: bool
		if fonts_are_fake() {
			bytes, ok = font_fake()
		} else {
			bytes, ok = fetch_google_face(handle, job.url)
		}
		delete(job.url)

		result := Font_Done {
			key    = job.key,
			family = job.family,
			bytes  = bytes,
			ok     = ok,
		}
		chan.send(fonts.done, result)

		wake := sdl.Event {
			type = .USER,
		}
		_ = sdl.PushEvent(&wake)

		free_all(context.temp_allocator)
	}
}

fetch_google_face :: proc(handle: ^curl.CURL, css_url: string) -> ([]u8, bool) {
	if handle == nil do return nil, false

	css, ok := http_get_on(handle, css_url)
	if !ok do return nil, false

	defer delete(css)

	text := string(css)
	url_start := strings.index(text, "url(")
	if url_start < 0 do return nil, false

	url_length := strings.index_byte(text[url_start:], ')')
	if url_length < 0 do return nil, false

	quoted_url := text[url_start + len("url("):url_start + url_length]
	face_url := strings.trim(quoted_url, `"'`)
	bytes, got := http_get_on(handle, face_url)
	if !got do return nil, false

	if !is_sfnt(bytes) {
		delete(bytes)
		return nil, false
	}

	return bytes, true
}

is_sfnt :: proc(data: []u8) -> bool {
	if len(data) < 12 do return false

	tag := string(data[:4])
	return tag == "\x00\x01\x00\x00" || tag == "OTTO" || tag == "true"
}

@(private = "file")
put_fonts :: proc(done: []Font_Done, transaction: bool) -> (err: db.Error) {
	if transaction {
		db.begin() or_return
	}
	defer if err != nil && transaction do db.rollback()

	for result in done {
		if result.ok {
			db.font_put(result.key, result.bytes) or_return
		}
	}
	if !transaction do return nil

	return db.commit()
}

// A CLI command takes them inside its transaction.
take_fonts :: proc(transaction := true) -> bool {
	render.main_only()

	if !fonts.started do return false

	done := make([dynamic]Font_Done, context.temp_allocator)
	for result in chan.try_recv(fonts.done) {
		append(&done, result)
	}
	if len(done) == 0 do return false

	context.allocator = runtime.heap_allocator()

	if err := put_fonts(done[:], transaction); err != nil {
		db_saved(err, "Can't save fonts")
		for &result in done do result.ok = false
	}

	for result in done {
		if queued_key, _ := delete_key(&fonts.queued, result.key); queued_key != "" {
			delete(queued_key)
		}

		if result.ok {
			render.font_family_arrived(result.family)
		} else {
			render.font_family_failed(result.family)
			if result.key in fonts.failed {
				fonts.failed[result.key] = now()
			} else {
				fonts.failed[strings.clone(result.key)] = now()
			}
		}

		delete(result.bytes)
		delete(result.key)
		delete(result.family)
	}

	return true
}

is_font_path :: proc(path: string) -> bool {
	extension := strings.to_lower(filepath.ext(path), context.temp_allocator)
	return(
		extension == ".ttf" ||
		extension == ".otf" ||
		extension == ".woff2" ||
		extension == ".woff" \
	)
}

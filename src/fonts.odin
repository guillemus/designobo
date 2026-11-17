package designobo

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import d "design"
import r "render"
import sdl "vendor:sdl3"

FONT_RETRY_S :: 30.0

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
	mutex:   sync.Mutex,
	sema:    sync.Sema,
	jobs:    [dynamic]Font_Job,
	done:    [dynamic]Font_Done,
	worker:  ^thread.Thread,
	queued:  map[string]bool,
	failed:  map[string]f64,
	custom:  map[string][dynamic]Custom_Face,
	offline: bool,
}

fonts: Font_Store

fonts_init :: proc() {
	fonts.offline = os.get_env("DESIGNOBO_FONTS", context.temp_allocator) == "offline"
	r.host.font_source = font_source

	r.host.font_bytes = proc(key: string) -> []u8 {
		s := db_prepare(`SELECT bytes FROM fonts WHERE key = ?`, key)
		defer sqlite3_finalize(s)
		if sqlite3_step(s) == SQLITE_ROW do return col_blob(s, 0, runtime.heap_allocator())
		return nil
	}
}

font_key :: proc(kind, family: string, weight: int, italic: bool, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("%s/%s/%d/%s", kind, family, weight, italic ? "i" : "n", allocator = allocator)
}

load_custom_fonts :: proc() {
	context.allocator = runtime.heap_allocator()

	for _, faces in fonts.custom {
		for f in faces do delete(f.key)
		delete(faces)
	}
	clear(&fonts.custom)

	s := db_prepare(`SELECT key FROM fonts WHERE key LIKE 'custom/%' ORDER BY key`)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW {
		key := col_text(s, 0)
		parts := strings.split(key, "/", context.temp_allocator)

		if len(parts) != 4 {
			delete(key)
			continue
		}

		weight, _ := strconv.parse_int(parts[2])
		low := strings.to_lower(parts[1])
		if low not_in fonts.custom do fonts.custom[low] = make([dynamic]Custom_Face)
		append(&fonts.custom[low], Custom_Face{key, weight, parts[3] == "i"})
	}

	for _, faces in fonts.custom {
		family := strings.split(faces[0].key, "/", context.temp_allocator)[1]
		weights := make([dynamic]int, context.temp_allocator)
		italics := make([dynamic]int, context.temp_allocator)
		for f in faces do append(f.italic ? &italics : &weights, f.weight)

		d.register_font(
			d.Font {
				family = family,
				category = "custom",
				weights = weights[:],
				italics = italics[:],
				wght = custom_wght(faces[:]),
			},
		)
	}
}

custom_wght :: proc(faces: []Custom_Face) -> []f64 {
	for f in faces {
		s := db_prepare(`SELECT bytes FROM fonts WHERE key = ?`, f.key)
		bytes := sqlite3_step(s) == SQLITE_ROW ? col_blob(s, 0, context.temp_allocator) : nil
		sqlite3_finalize(s)

		if info, ok := r.font_file_info(bytes, context.temp_allocator); ok && info.variable {
			return slice.clone([]f64{f64(info.wght[0]), f64(info.wght[1])}, context.temp_allocator)
		}
	}

	return nil
}

install_font :: proc(bytes: []u8) -> (family: string, err: string) {
	info, ok := r.font_file_info(bytes, context.temp_allocator)
	if !ok do return "", "isn't a font file (TTF or OTF)"
	if strings.contains(info.family, "/") do return "", "has a family name with a slash"

	key := font_key("custom", info.family, info.weight, info.italic)
	db_exec(`INSERT OR REPLACE INTO fonts (key, bytes) VALUES (?, ?)`, key, Blob(bytes))
	load_custom_fonts()

	return strings.clone(info.family), ""
}

nearest_weight :: proc(available: []int, want: int) -> int {
	if len(available) == 0 do return want
	if slice.contains(available, want) do return want

	sorted := slice.clone(available, context.temp_allocator)
	slice.sort(sorted)

	below, above := -1, -1
	for w in sorted {
		if w < want do below = w
		if w > want && above < 0 do above = w
	}

	if want >= 400 && want <= 500 {
		for w in sorted do if w > want && w <= 500 do return w
		if below >= 0 do return below
		return above
	}

	if want < 400 do return below >= 0 ? below : above
	return above >= 0 ? above : below
}

font_source :: proc(family: string, weight: i32, italic: bool) -> (key: string, synth: bool, ok: bool) {
	if faces, found := fonts.custom[strings.to_lower(family, context.temp_allocator)]; found {
		pool := make([dynamic]int, context.temp_allocator)
		for f in faces do if f.italic == italic do append(&pool, f.weight)
		want_italic := italic && len(pool) > 0
		if len(pool) == 0 do for f in faces do if !f.italic do append(&pool, f.weight)
		if len(pool) == 0 do for f in faces do append(&pool, f.weight)
		w := nearest_weight(pool[:], int(weight))

		for f in faces {
			if f.weight == w && (f.italic == want_italic || len(faces) == 1) do return f.key, italic && !f.italic, true
		}

		for f in faces do if f.weight == w do return f.key, italic && !f.italic, true
		return "", false, false
	}

	font, google := d.lookup_google_font(family)
	if !google do return "", false, false

	ital := italic && len(font.italics) > 0
	w := nearest_weight(ital ? font.italics : font.weights, int(weight))
	key = font_key("google", font.family, w, ital)
	if font_cached(key) do return key, italic && !ital, true

	plus, _ := strings.replace_all(font.family, " ", "+", context.temp_allocator)
	url := fmt.tprintf("https://fonts.googleapis.com/css2?family=%s:ital,wght@%d,%d", plus, ital ? 1 : 0, w)
	font_fetch(key, font.family, url)

	return "", false, false
}

font_cached :: proc(key: string) -> bool {
	s := db_prepare(`SELECT 1 FROM fonts WHERE key = ?`, key)
	defer sqlite3_finalize(s)
	return sqlite3_step(s) == SQLITE_ROW
}

font_fetch :: proc(key, family, url: string) {
	if fonts.offline || key in fonts.queued do return
	if t, failed := fonts.failed[key]; failed && now() - t < FONT_RETRY_S do return

	context.allocator = runtime.heap_allocator()

	if fonts.worker == nil {
		fonts.worker = thread.create_and_start(font_worker)
	}

	fonts.queued[strings.clone(key)] = true
	sync.mutex_lock(&fonts.mutex)
	append(&fonts.jobs, Font_Job{strings.clone(key), strings.clone(family), strings.clone(url)})
	sync.mutex_unlock(&fonts.mutex)
	sync.sema_post(&fonts.sema)
}

fonts_pending :: proc() -> bool {
	return len(fonts.queued) > 0
}

font_worker :: proc() {
	context.allocator = runtime.heap_allocator()
	for {
		sync.sema_wait(&fonts.sema)
		sync.mutex_lock(&fonts.mutex)

		if len(fonts.jobs) == 0 {
			sync.mutex_unlock(&fonts.mutex)
			continue
		}

		job := pop_front(&fonts.jobs)
		sync.mutex_unlock(&fonts.mutex)

		bytes, ok := fetch_google_face(job.url)
		delete(job.url)

		sync.mutex_lock(&fonts.mutex)
		append(&fonts.done, Font_Done{job.key, job.family, bytes, ok})
		sync.mutex_unlock(&fonts.mutex)

		wake := sdl.Event {
			type = .USER,
		}
		_ = sdl.PushEvent(&wake)

		free_all(context.temp_allocator)
	}
}

fetch_google_face :: proc(css_url: string) -> ([]u8, bool) {
	css, ok := http_get(css_url)
	if !ok do return nil, false
	defer delete(css)

	text := string(css)
	i := strings.index(text, "url(")
	if i < 0 do return nil, false
	j := strings.index_byte(text[i:], ')')
	if j < 0 do return nil, false

	bytes, got := http_get(strings.trim(text[i + 4:i + j], `"'`))
	if !got do return nil, false

	if !is_sfnt(bytes) {
		delete(bytes)
		return nil, false
	}

	return bytes, true
}

is_sfnt :: proc(b: []u8) -> bool {
	if len(b) < 12 do return false
	tag := string(b[:4])
	return tag == "\x00\x01\x00\x00" || tag == "OTTO" || tag == "true"
}

fonts_poll :: proc() -> bool {
	sync.mutex_lock(&fonts.mutex)
	done := fonts.done
	fonts.done = make([dynamic]Font_Done, runtime.heap_allocator())
	sync.mutex_unlock(&fonts.mutex)

	defer delete(done)
	if len(done) == 0 do return false

	context.allocator = runtime.heap_allocator()

	db_begin()
	for x in done {
		if x.ok do db_exec(`INSERT OR REPLACE INTO fonts (key, bytes) VALUES (?, ?)`, x.key, Blob(x.bytes))
	}
	db_commit()

	for x in done {
		if key, _ := delete_key(&fonts.queued, x.key); key != "" do delete(key)

		if x.ok {
			r.font_family_arrived(x.family)
		} else if x.key in fonts.failed {
			fonts.failed[x.key] = now()
		} else {
			fonts.failed[strings.clone(x.key)] = now()
		}

		delete(x.bytes)
		delete(x.key)
		delete(x.family)
	}
	return true
}

is_font_path :: proc(path: string) -> bool {
	ext := strings.to_lower(filepath.ext(path), context.temp_allocator)
	return ext == ".ttf" || ext == ".otf" || ext == ".woff2" || ext == ".woff"
}

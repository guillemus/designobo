package designobo

import "app:applog"
import "app:config"
import "app:db"
import "app:design"
import "app:prof"
import "app:render"
import "base:runtime"
import "core:c"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import sdl "libs:dui/libs/sdl3"

// Fonts installed on this computer. The list is kept in prefs so a start knows them at once; a
// background scan of the font folders refreshes it.

INSTALLED_PREF :: "installed_fonts"
INSTALLED_KEY :: "installed/"
INSTALLED_NORMAL_WIDTH :: 5

Installed_Face :: struct {
	path:     string,
	index:    int,
	weight:   int,
	italic:   bool,
	variable: bool,
	wght:     [2]f32,
}

Installed_Scan :: struct {
	mutex:  sync.Mutex,
	result: string,
	ready:  bool,
	done:   bool,
	worker: ^thread.Thread,
}

installed_scan: Installed_Scan

installed_dirs :: proc() -> []string {
	home := config.env.home
	dirs := []string {
		"/System/Library/Fonts",
		"/Library/Fonts",
		strings.concatenate({home, "/Library/Fonts"}, context.temp_allocator),
	}
	return slice.clone(dirs, context.temp_allocator)
}

installed_load :: proc() {
	installed := db.pref_get(INSTALLED_PREF, context.temp_allocator) or_else ""
	installed_apply(installed)
}

installed_scan_start :: proc() {
	if installed_scan.worker != nil do return

	installed_scan.worker = thread.create_and_start(installed_scan_run, applog.thread_context())
}

installed_scan_running :: proc() -> bool {
	return installed_scan.worker != nil && !thread.is_done(installed_scan.worker)
}

@(private = "file")
installed_scan_run :: proc() {
	context.allocator = runtime.heap_allocator()
	prof.thread_label("installed fonts")

	lines := make([dynamic]string, context.temp_allocator)
	for dir in installed_dirs() {
		installed_walk(dir, &lines, 0)
	}
	slice.sort(lines[:])
	text := strings.join(lines[:], "\n")

	sync.mutex_lock(&installed_scan.mutex)
	installed_scan.result = text
	installed_scan.ready = true
	sync.mutex_unlock(&installed_scan.mutex)

	wake := sdl.Event {
		type = .USER,
	}
	_ = sdl.PushEvent(&wake)
	free_all(context.temp_allocator)
}

@(private = "file")
installed_walk :: proc(dir: string, lines: ^[dynamic]string, depth: int) {
	MAX_DEPTH :: 6
	if depth > MAX_DEPTH do return

	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return

	for entry in entries {
		if strings.has_prefix(entry.name, ".") do continue

		if entry.type == .Directory {
			installed_walk(entry.fullpath, lines, depth + 1)
			continue
		}

		extension := strings.to_lower(filepath.ext(entry.name), context.temp_allocator)
		if extension != ".ttf" &&
		   extension != ".otf" &&
		   extension != ".ttc" &&
		   extension != ".otc" {
			continue
		}

		bytes, mapped := installed_map(entry.fullpath)
		if !mapped do continue

		faces := render.font_faces(bytes, context.temp_allocator)
		posix.munmap(raw_data(bytes), c.size_t(len(bytes)))

		for face in faces {
			if face.family == "" ||
			   strings.has_prefix(face.family, ".") ||
			   strings.contains_any(face.family, "\t\n") {
				continue
			}

			italic := 0
			if face.italic do italic = 1

			variable := 0
			if face.variable do variable = 1

			line := fmt.aprintf(
				"%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%s",
				face.family,
				face.index,
				face.weight,
				italic,
				face.width,
				variable,
				int(face.wght[0]),
				int(face.wght[1]),
				entry.fullpath,
				allocator = context.temp_allocator,
			)
			append(lines, line)
		}
	}
}

@(private = "file")
installed_map :: proc(path: string) -> ([]u8, bool) {
	fd := posix.open(strings.clone_to_cstring(path, context.temp_allocator), {})
	if fd < 0 do return nil, false

	defer posix.close(fd)

	stat: posix.stat_t
	if posix.fstat(fd, &stat) != .OK || stat.st_size <= 0 {
		return nil, false
	}

	size := int(stat.st_size)
	address := posix.mmap(nil, c.size_t(size), {.READ}, {.PRIVATE}, fd)
	if address == posix.MAP_FAILED do return nil, false

	return ([^]u8)(address)[:size], true
}

// Takes a finished scan: when the fonts changed, saves the list and redraws text that uses them.
take_installed :: proc() -> bool {
	sync.mutex_lock(&installed_scan.mutex)
	ready := installed_scan.ready
	text := installed_scan.result
	installed_scan.ready = false
	installed_scan.result = ""
	sync.mutex_unlock(&installed_scan.mutex)

	if !ready do return false

	defer delete(text, runtime.heap_allocator())
	installed_scan.done = true

	installed := db.pref_get(INSTALLED_PREF, context.temp_allocator) or_else ""
	if text == installed {
		return false
	}

	old_families := make(map[string]bool, allocator = context.temp_allocator)
	for family in fonts.installed {
		old_families[strings.clone(family, context.temp_allocator)] = true
	}

	db_saved(db.pref_set(INSTALLED_PREF, text), "Can't save installed fonts")
	installed_apply(text)

	for family, faces in fonts.installed {
		if family not_in old_families && len(faces) > 0 {
			if font, found := design.lookup_installed_font(family); found {
				render.font_family_arrived(font.family)
			}
		}
	}
	for family in old_families {
		if family not_in fonts.installed do render.font_family_gone(family)
	}

	return true
}

@(private = "file")
installed_apply :: proc(text: string) {
	context.allocator = runtime.heap_allocator()

	for _, faces in fonts.installed {
		for face in faces {
			delete(face.path)
		}
		delete(faces)
	}
	for family in fonts.installed {
		delete(family)
	}
	clear(&fonts.installed)

	Line :: struct {
		family: string,
		face:   Installed_Face,
		width:  int,
	}
	parsed := make([dynamic]Line, context.temp_allocator)
	has_normal := make(map[string]bool, allocator = context.temp_allocator)
	display_names := make(map[string]string, allocator = context.temp_allocator)

	rest := text
	for line in strings.split_lines_iterator(&rest) {
		columns := strings.split(line, "\t", context.temp_allocator)
		if len(columns) != 9 do continue

		index, _ := strconv.parse_int(columns[1])
		weight, _ := strconv.parse_int(columns[2])
		width, _ := strconv.parse_int(columns[4])
		wght_min, _ := strconv.parse_int(columns[6])
		wght_max, _ := strconv.parse_int(columns[7])
		face := Installed_Face {
			path     = columns[8],
			index    = index,
			weight   = weight,
			italic   = columns[3] == "1",
			variable = columns[5] == "1",
			wght     = {f32(wght_min), f32(wght_max)},
		}
		lower_family := strings.to_lower(columns[0], context.temp_allocator)
		append(&parsed, Line{lower_family, face, width})
		display_names[lower_family] = columns[0]
		if width == INSTALLED_NORMAL_WIDTH do has_normal[lower_family] = true
	}

	for line in parsed {
		if has_normal[line.family] && line.width != INSTALLED_NORMAL_WIDTH {
			continue
		}

		faces, found := &fonts.installed[line.family]
		if !found {
			fonts.installed[strings.clone(line.family)] = make([dynamic]Installed_Face)
			faces = &fonts.installed[line.family]
		}

		duplicate := false
		for face in faces {
			if face.weight == line.face.weight && face.italic == line.face.italic {
				duplicate = true
			}
		}
		if duplicate do continue

		face := line.face
		face.path = strings.clone(face.path)
		append(faces, face)
	}

	list := make([dynamic]design.Font, context.temp_allocator)
	for family, faces in fonts.installed {
		weights := make([dynamic]int, context.temp_allocator)
		italics := make([dynamic]int, context.temp_allocator)
		wght: []f64
		for face in faces {
			face_weights := &weights
			if face.italic do face_weights = &italics

			if face.variable && face.wght[1] > face.wght[0] {
				wght = slice.clone(
					[]f64{f64(face.wght[0]), f64(face.wght[1])},
					context.temp_allocator,
				)
				for step := 100; step <= 900; step += 100 {
					if f32(step) >= face.wght[0] && f32(step) <= face.wght[1] {
						append(face_weights, step)
					}
				}
				continue
			}
			append(face_weights, face.weight)
		}
		slice.sort(weights[:])
		slice.sort(italics[:])
		font := design.Font {
			family   = display_names[family],
			category = "installed",
			weights  = slice.unique(weights[:]),
			italics  = slice.unique(italics[:]),
			wght     = wght,
		}
		append(&list, font)
	}
	design.set_installed_fonts(list[:])

	fonts.installed_hash = i64(hash.fnv64a(transmute([]u8)text))
	fonts.hash = fonts.custom_hash ~ fonts.installed_hash
}

installed_source :: proc(
	family: string,
	weight: i32,
	italic: bool,
) -> (
	key: string,
	synth: bool,
	ok: bool,
) {
	faces, found := fonts.installed[strings.to_lower(family, context.temp_allocator)]
	if !found || len(faces) == 0 {
		return "", false, false
	}

	pool := make([dynamic]int, context.temp_allocator)
	for face in faces {
		if face.italic != italic do continue

		pool_weight := face.weight
		if face.variable do pool_weight = int(weight)

		append(&pool, pool_weight)
	}
	want_italic := italic && len(pool) > 0
	if len(pool) == 0 {
		for face in faces {
			pool_weight := face.weight
			if face.variable do pool_weight = int(weight)

			append(&pool, pool_weight)
		}
	}

	chosen_weight := nearest_weight(pool[:], int(weight))
	for pass in 0 ..< 2 {
		for face in faces {
			face_weight := face.weight
			if face.variable do face_weight = int(weight)

			if face_weight == chosen_weight && (face.italic == want_italic || pass == 1) {
				key = fmt.tprintf("%s%d/%s", INSTALLED_KEY, face.index, face.path)
				return key, italic && !face.italic, true
			}
		}
	}

	return "", false, false
}

installed_bytes :: proc(key: string) -> []u8 {
	rest := key[len(INSTALLED_KEY):]
	slash := strings.index_byte(rest, '/')
	if slash < 0 do return nil

	index, _ := strconv.parse_int(rest[:slash])
	path := rest[slash + 1:]

	bytes, mapped := installed_map(path)
	if !mapped do return nil

	defer posix.munmap(raw_data(bytes), c.size_t(len(bytes)))

	if len(bytes) < 4 || string(bytes[:4]) != "ttcf" {
		return slice.clone(bytes, runtime.heap_allocator())
	}

	return render.collection_font(bytes, index, runtime.heap_allocator())
}

installed_family :: proc(family: string) -> bool {
	return strings.to_lower(family, context.temp_allocator) in fonts.installed
}

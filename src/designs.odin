package designobo

import "app:db"
import "app:design"
import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:log"
import "core:slice"
import "core:strings"

// A project's frames as designs: each frame's row and stored HTML, read into a document when
// first needed. The CLI edits them, and the app turns its canvas edits into the same operations.
// A frame's file id, which its layer ids carry, is its row id.

Design :: struct {
	id, page:      i64,
	name:          string,
	hashed_name:   string,
	name_hash:     u64,
	name_hashed:   bool,
	x, y:          f64,
	position:      i64,
	rev:           i64,
	kind:          string,
	parent:        i64,
	stored:        design.Stored_Frame,
	loaded:        bool,
	doc:           design.Document,
	read:          Read_State,
	err:           string,
	// edited is set when doc changed since it was stored.
	edited:        bool,
	// key is the component_key of key_name, the name it was last worked out for.
	key:           string,
	key_name:      string,
	uses:          [dynamic]i64,
	named:         bool,
	drawn:         Drawn,
	load_in_place: bool,
	card:          Card,
	card_src:      Card_Src,
	card_wait:     bool,
}

// Drawn is what a frame's drawing was made from: the frames it read, and the names_hash then when
// it looked any up by name, else 0.
Drawn :: struct {
	deps:  []i64,
	names: i64,
}

Read_State :: enum {
	Unread,
	Reading,
	Read,
	Broken,
}

Designs :: struct {
	project:             i64,
	frames:              [dynamic]^Design,
	by_id:               map[i64]^Design,
	library:             design.Library,
	// allocator holds the designs and the documents read from them.
	allocator:           runtime.Allocator,
	reading:             [dynamic]^Design,
	deps_recorder:       ^Deps,
	hashed_names:        i64,
	hashed_names_gen:    u64,
	far_cards_requested: bool,
	// The project's theme as saved, and with its unsaved changes (theme_draft_apply).
	theme:               design.Theme,
	theme_edited:        design.Theme,
	theme_id:            i64,
	theme_guidelines:    string,
	theme_saved_rev:     i64,
	theme_rev:           i64,
	placed:              map[i64]bool,
	placed_gen:          u64,
}

THEME_DEP :: 0

// Goes up with every change of which frames a frame places (design_uses).
uses_gen: u64 = 1

// Goes up when a frame is renamed, added or dropped (names_hash).
names_gen: u64 = 1

Deps :: struct {
	files: [dynamic]i64,
	named: bool,
}

deps_add :: proc(files: ^[dynamic]i64, file: i64) {
	if !slice.contains(files[:], file) {
		append(files, file)
	}
}

record_use :: proc(designs: ^Designs, file: i64) {
	if designs.deps_recorder != nil {
		deps_add(&designs.deps_recorder.files, file)
	}

	reading_count := len(designs.reading)
	if reading_count > 0 {
		uses_gen += 1
		reading_design := designs.reading[reading_count - 1]
		deps_add(&reading_design.uses, file)
	}
}

// design_uses are the frames frame places: from its document, which edits keep current, or for
// a frame only peeked at, what reading it recorded.
design_uses :: proc(frame: ^Design, allocator: runtime.Allocator) -> []i64 {
	if frame.read != .Read do return frame.uses[:]

	context.allocator = allocator
	return design.uses(frame.doc)[:]
}

// designs_placed is every file any frame of designs places.
designs_placed :: proc(designs: ^Designs) -> map[i64]bool {
	if designs == nil do return nil

	if designs.placed_gen == uses_gen do return designs.placed

	if designs.placed == nil {
		designs.placed = make(map[i64]bool, allocator = designs.allocator)
	} else {
		clear(&designs.placed)
	}

	for frame in designs.frames {
		for used in design_uses(frame, tick_alloc()) {
			designs.placed[used] = true
		}
	}

	designs.placed_gen = uses_gen
	return designs.placed
}

// design_placed reports whether a frame of designs places file.
design_placed :: proc(designs: ^Designs, file: i64) -> bool {
	if designs == nil do return false

	placed := designs_placed(designs)
	return placed[file]
}

record_named :: proc(designs: ^Designs, key: string) {
	if designs.deps_recorder != nil do designs.deps_recorder.named = true

	reading_count := len(designs.reading)
	if reading_count > 0 {
		designs.reading[reading_count - 1].named = true
	}

	for frame in designs.frames {
		if design_key(designs, frame) == key {
			record_use(designs, frame.id)
		}
	}
}

new_designs :: proc(project: i64) -> ^Designs {
	designs := new(Designs)
	designs.project = project
	designs.allocator = context.allocator
	designs.frames = make([dynamic]^Design)
	designs.by_id = make(map[i64]^Design)

	designs.library = design.Library {
		data = designs,
		component = proc(data: rawptr, file: i64) -> (design.Component, bool) {
			designs := (^Designs)(data)
			record_use(designs, file)

			frame := find_design(designs, file)
			if frame == nil do return {}, false

			too_deep := len(designs.reading) >= design.MAX_READ_DEPTH
			if frame.read == .Unread && too_deep {
				return {}, false
			}
			if !read_design(designs, frame) do return {}, false

			component := design.Component {
				file = file,
				name = frame.name,
				doc  = frame.doc,
			}
			return component, true
		},
		named = proc(data: rawptr, key: string) -> []i64 {
			designs := (^Designs)(data)
			record_named(designs, key)

			match_count := 0
			for frame in designs.frames {
				if is_component(frame) && design_key(designs, frame) == key {
					match_count += 1
				}
			}
			if match_count == 0 do return nil

			matches := make([]i64, match_count)
			match_count = 0
			for frame in designs.frames {
				if is_component(frame) && design_key(designs, frame) == key {
					matches[match_count] = frame.id
					match_count += 1
				}
			}

			return matches
		},
		names = proc(data: rawptr) -> []string {
			designs := (^Designs)(data)
			component_names := make([dynamic]string)
			for frame in designs.frames {
				if is_component(frame) {
					append(&component_names, frame.name)
				}
			}

			return component_names[:]
		},
	}

	return designs
}

is_component :: proc(frame: ^Design) -> bool {
	return frame.read != .Broken && is_design(frame)
}

// placing lists the designs that place frame file, read, for a rename of file to retag.
placing :: proc(designs: ^Designs, file: i64, allocator: runtime.Allocator) -> [dynamic]^Design {
	found := make([dynamic]^Design, allocator)
	of_query := fmt.tprintf(`of="%s"`, design.root_id(file))
	for id in db.frame_list_placing(designs.project, of_query, context.temp_allocator) or_else nil {
		frame := find_design(designs, id)
		if frame == nil || id == file || !is_design(frame) {
			continue
		}

		if read_design(designs, frame) do append(&found, frame)
	}

	return found
}

is_design :: proc(frame: ^Design) -> bool {
	return frame.kind == "" || frame.kind == "design"
}

is_note :: proc(frame: ^Design) -> bool {
	switch frame.kind {
	case "note", "pointer", "disc", "marker", "title":
		return true
	}
	return false
}

is_section :: proc(frame: ^Design) -> bool {
	return frame.kind == "section"
}

design_key :: proc(designs: ^Designs, frame: ^Design) -> string {
	if frame.key_name != frame.name {
		frame.key = design.component_key(frame.name, designs.allocator)
		frame.key_name = frame.name
	}

	return frame.key
}

// load_designs reads the rows of every frame of project; their documents are read when needed.
load_designs :: proc(project: i64) -> ^Designs {
	designs := new_designs(project)

	for row in db.frame_list(project) or_else nil {
		frame := new(Design)
		frame.id = row.id
		frame.page = row.page
		frame.name = row.name
		frame.x = row.x
		frame.y = row.y
		frame.position = row.position
		frame.rev = row.rev
		frame.kind = row.kind
		frame.parent = row.parent
		frame.stored.next_id = row.next_id
		add_design(designs, frame)
	}
	load_theme(designs)

	return designs
}

load_theme :: proc(designs: ^Designs) {
	designs.library.theme = nil
	designs.theme_id = 0
	designs.theme_rev = 0

	project, project_err := db.project_get(designs.project, context.temp_allocator)
	if project_err != nil do return

	theme_id, has_theme := project.theme.?
	if !has_theme do return

	row, err := db.theme_get(theme_id, designs.allocator)
	if err != nil do return

	designs.theme = design.Theme {
		name = row.name,
		vars = make(map[string]design.Theme_Var, designs.allocator),
	}
	for value in db.theme_vars(theme_id, designs.allocator) or_else nil {
		designs.theme.vars[value.name] = {value.light, value.dark}
	}
	designs.theme_id = theme_id
	designs.theme_guidelines = row.guidelines
	designs.theme_saved_rev = row.rev
	theme_draft_apply(designs)
}

// read_design parses frame's stored form, once; the components it places are read first.
read_design :: proc(designs: ^Designs, frame: ^Design) -> bool {
	switch frame.read {
	case .Read:
		return true
	case .Reading:
		frame.err = "it places itself"
		return false
	case .Broken:
		return false
	case .Unread:
	}

	uses_gen += 1
	context.allocator = designs.allocator
	load_stored(frame)

	clear(&frame.uses)
	frame.read = .Reading
	append(&designs.reading, frame)
	doc, err := design.load_stored(frame.stored, &designs.library)
	pop(&designs.reading)

	if err != "" {
		frame.read = .Broken
		frame.err = err
		log.errorf("frame %d %q can't be read: %s", frame.id, short_name(frame.name), err)
		return false
	}

	doc.root.name = frame.name
	frame.doc = doc
	frame.read = .Read

	return true
}

// peek_design is frame's document read into allocator for one use and not kept, unless frame was
// read already; the components it places are read and kept.
peek_design :: proc(
	designs: ^Designs,
	frame: ^Design,
	allocator: runtime.Allocator,
) -> (
	design.Document,
	bool,
) {
	if frame.read != .Unread {
		ok := read_design(designs, frame)
		return frame.doc, ok
	}

	uses_gen += 1
	context.allocator = designs.allocator
	if frame.uses == nil {
		frame.uses = make([dynamic]i64)
	}
	clear(&frame.uses)

	was_loaded := frame.loaded
	original_stored := frame.stored

	frame.read = .Reading
	append(&designs.reading, frame)
	doc: design.Document
	err: string
	{
		context.allocator = allocator
		load_stored(frame)
		doc, err = design.load_stored(frame.stored, &designs.library)
	}
	pop(&designs.reading)

	if !was_loaded {
		frame.loaded = false
		frame.stored = original_stored
	}

	if err != "" {
		frame.read = .Broken
		frame.err = strings.clone(err)
		log.errorf("frame %d %q can't be read: %s", frame.id, short_name(frame.name), err)
		return {}, false
	}

	frame.read = .Unread
	doc.root.name = frame.name

	return doc, true
}

load_stored :: proc(frame: ^Design) {
	if frame.loaded do return

	frame.loaded = true
	frame.stored.html, _ = db.frame_html(frame.id)
}

find_design :: proc(designs: ^Designs, id: i64) -> ^Design {
	if designs == nil do return nil

	return designs.by_id[id]
}

add_design :: proc(designs: ^Designs, frame: ^Design) {
	uses_gen += 1
	names_gen += 1
	append(&designs.frames, frame)
	designs.by_id[frame.id] = frame
}

drop_design :: proc(designs: ^Designs, id: i64) {
	uses_gen += 1
	names_gen += 1
	for frame, i in designs.frames {
		if frame.id == id {
			ordered_remove(&designs.frames, i)
			break
		}
	}

	delete_key(&designs.by_id, id)
}

// designs_of_frame loads the project of frame id.
designs_of_frame :: proc(id: i64) -> (^Designs, ^Design, string) {
	project, _, err := db.frame_place(id)
	if err != nil {
		return nil, nil, fmt.aprintf("no frame %d (ls PROJECT lists them)", id)
	}

	designs := load_designs(project)
	frame := find_design(designs, id)
	if frame == nil || !read_design(designs, frame) {
		reason := "gone"
		if frame != nil do reason = frame.err
		return nil, nil, fmt.aprintf("frame %d can't be read as a design: %s", id, reason)
	}

	return designs, frame, ""
}

// new_design adds a frame to page, its row now and its design (doc, or an empty frame of
// styles) when saved.
new_design :: proc(
	designs: ^Designs,
	page: i64,
	name: string,
	x, y: f64,
	styles: design.Styles = nil,
	doc: Maybe(design.Document) = nil,
	stored: Maybe(design.Stored_Frame) = nil,
	kind := "design",
	parent: i64 = 0,
) -> (
	^Design,
	string,
) {
	name := strings.clone(design.cap_name(name))
	row, db_err := db.frame_insert(page, name, x, y, kind, parent)
	#partial switch db_err {
	case .None:
	case .Foreign_Key:
		return nil, fmt.aprintf("no page %d", page)
	case:
		return nil, fmt.aprintf("can't add the frame: %v", db_err)
	}
	id := row.id

	frame := new(Design)
	frame.id = id
	frame.page = page
	frame.name = name
	frame.x = x
	frame.y = y
	frame.position = row.position
	frame.rev = row.rev
	frame.kind = kind
	frame.parent = parent
	frame.loaded = true

	err: string
	if stored_frame, ok := stored.?; ok {
		frame.stored, err = design.stored_with_file_id(stored_frame, id)
		if err == "" {
			if source_doc, has_doc := doc.?; has_doc {
				frame.doc, err = design.with_file_id(source_doc, id)
				frame.doc.root.name = name
				frame.read = .Read
			}
		}

		if err != "" {
			if delete_err := db.frame_delete(id); delete_err != nil {
				return nil, fmt.aprintf(
					"%s (and can't delete the frame: %s)",
					err,
					cli_db_error(delete_err),
				)
			}
			return nil, err
		}

		add_design(designs, frame)
		return frame, ""
	}

	if source_doc, ok := doc.?; ok {
		frame.doc, err = design.with_file_id(source_doc, id)
	} else {
		frame.doc, _, err = design.new_document(id, name, styles, &designs.library)
	}

	if err != "" {
		if delete_err := db.frame_delete(id); delete_err != nil {
			return nil, fmt.aprintf(
				"%s (and can't delete the frame: %s)",
				err,
				cli_db_error(delete_err),
			)
		}
		return nil, err
	}

	frame.read = .Read
	frame.edited = true
	uses_gen += 1
	add_design(designs, frame)

	return frame, ""
}

// save_designs stores the changed designs and rows, and deletes the frames gone.
// deleted_next are frames the same command deletes after, which may still place gone.
save_designs :: proc(
	designs: ^Designs,
	changed: []^Design,
	gone: []i64 = nil,
	deleted_next: []i64 = nil,
) -> string {
	all_gone := make([dynamic]i64, context.temp_allocator)
	append(&all_gone, ..gone)
	append(&all_gone, ..deleted_next)
	if err := dangling(designs, changed, all_gone[:]); err != "" do return err

	for frame in changed {
		frame.name = design.cap_name(frame.name)
		names_gen += 1
		if !frame.edited do continue

		frame.doc.root.name = frame.name
		stored, err := design.store_frame(frame.doc, &designs.library)
		if err != "" {
			return fmt.aprintf("frame %d %q: %s", frame.id, frame.name, err)
		}

		frame.stored = stored
	}

	for id in gone {
		if db_err := db.frame_delete(id); db_err != nil do return cli_db_error(db_err)
	}

	for frame in changed {
		if err := write_design(frame); err != "" do return err
		frame.edited = false
	}

	if db_err := db.project_touch(designs.project); db_err != nil do return cli_db_error(db_err)
	return ""
}

// write_design puts frame's row and stored form in the database.
write_design :: proc(frame: ^Design) -> string {
	load_stored(frame)

	row := db.Frame {
		id       = frame.id,
		page     = frame.page,
		name     = frame.name,
		x        = frame.x,
		y        = frame.y,
		position = frame.position,
		rev      = frame.rev,
		next_id  = frame.stored.next_id,
		kind     = frame.kind,
		parent   = frame.parent,
	}
	rev, db_err := db.frame_write(row, frame.stored.html)
	if db_err != nil do return cli_db_error(db_err)

	frame.rev = rev
	return ""
}

names_hash :: proc(designs: ^Designs) -> i64 {
	if designs.hashed_names_gen == names_gen do return designs.hashed_names

	names_sum: u64
	for frame in designs.frames {
		same_name_memory := raw_data(frame.name) == raw_data(frame.hashed_name)
		same_name := same_name_memory && len(frame.name) == len(frame.hashed_name)
		if !frame.name_hashed || !same_name {
			id_bytes := transmute([8]u8)frame.id
			key := design_key(designs, frame)
			frame.name_hash = hash.fnv64a(id_bytes[:]) ~ hash.fnv64a(transmute([]u8)key)
			frame.hashed_name = frame.name
			frame.name_hashed = true
		}

		names_sum += frame.name_hash
	}

	hash_value := i64(names_sum | 1)
	designs.hashed_names = hash_value
	designs.hashed_names_gen = names_gen

	return hash_value
}

drawn_deps :: proc(
	designs: ^Designs,
	frame: ^Design,
	recorder: ^Deps,
	allocator := context.allocator,
) -> (
	deps: [][2]i64,
	named: bool,
) {
	files := make([dynamic]i64, context.temp_allocator)
	append(&files, frame.id)
	for id in recorder.files {
		deps_add(&files, id)
	}
	named = recorder.named

	// files grows while we walk it
	for file_id in files {
		dependency := find_design(designs, file_id)
		if dependency == nil do continue

		named ||= dependency.named
		for id in design_uses(dependency, context.temp_allocator) {
			deps_add(&files, id)
		}
	}

	deps = make([][2]i64, len(files), allocator)
	for id, i in files {
		dependency := find_design(designs, id)

		rev: i64 = -1
		if dependency != nil do rev = dependency.rev
		deps[i] = {id, rev}
	}
	if designs.library.theme != nil {
		themed := make([][2]i64, len(deps) + 1, allocator)
		copy(themed, deps)
		themed[len(deps)] = {THEME_DEP, designs.theme_rev}
		deps = themed
	}

	return deps, named
}

deps_current :: proc(designs: ^Designs, deps: [][2]i64) -> bool {
	for dep in deps {
		if dep[0] == THEME_DEP {
			if designs.library.theme == nil || designs.theme_rev != dep[1] {
				return false
			}

			continue
		}

		dependency := find_design(designs, dep[0])

		rev: i64 = -1
		if dependency != nil do rev = dependency.rev
		if rev != dep[1] do return false
	}

	return true
}

// copy_designs copies project from's frames to the pages of project to, by page id; the copies
// place each other where the originals did.
copy_designs :: proc(from, to: i64, pages: map[i64]i64) -> string {
	originals := load_designs(from)
	copies := new_designs(to)
	copied_ids := make(map[i64]i64)

	for original in originals.frames {
		copy_page := pages[original.page]
		copied, err := new_design(
			copies,
			copy_page,
			original.name,
			original.x,
			original.y,
			kind = original.kind,
		)
		if err != "" do return err

		copied.position = original.position
		copied_ids[original.id] = copied.id
	}

	for original, i in originals.frames {
		if original.parent != 0 {
			copies.frames[i].parent = copied_ids[original.parent]
		}
	}

	for original, i in originals.frames {
		copied := copies.frames[i]
		if !read_design(originals, original) {
			load_stored(original)
			copied.stored = {
				html    = design.move_ids(original.stored.html, copied.id, copied_ids),
				next_id = original.stored.next_id,
			}
			copied.edited = false
			continue
		}

		doc, err := design.with_file_id(original.doc, copied.id, copied_ids)
		if err != "" do return err

		copied.doc = doc
	}

	for old_page, new_page in pages {
		for arrow in db.arrow_list(old_page) or_else nil {
			copied_arrow := arrow
			copied_arrow.page = new_page
			copied_arrow.from_frame = copied_ids[arrow.from_frame]
			copied_arrow.to_frame = copied_ids[arrow.to_frame]
			if copied_arrow.from_frame == 0 || copied_arrow.to_frame == 0 {
				continue
			}

			copied_arrow.to_node = renumber_node(
				arrow.to_node,
				arrow.to_frame,
				copied_arrow.to_frame,
			)
			if _, db_err := db.arrow_insert(copied_arrow); db_err != nil do return cli_db_error(db_err)
		}
	}

	project, db_err := db.project_get(from, context.temp_allocator)
	if db_err != nil do return cli_db_error(db_err)

	old_cover := project.cover_frame.? or_else 0
	if cover, ok := copied_ids[old_cover]; ok {
		if cover_err := db.project_set_cover(to, cover); cover_err != nil do return cli_db_error(cover_err)
	}

	return save_designs(copies, copies.frames[:])
}

renumber_node :: proc(node: string, from, to: i64) -> string {
	prefix := fmt.tprintf("%d-", from)
	if !strings.has_prefix(node, prefix) do return node

	return fmt.aprintf("%d-%s", to, node[len(prefix):])
}

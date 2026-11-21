package designobo

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:slice"
import "core:strings"
import "db"
import d "design"

// A project's frames as designs: each frame's row and stored HTML, read into a document when
// first needed. The CLI edits them, and the app turns its canvas edits into the same operations.
// A frame's file id, which its layer ids carry, is its row id.

Design :: struct {
	id, page:  i64,
	name:      string,
	name_for:  string,
	name_sum:  u64,
	name_ok:   bool,
	x, y:      f64,
	position:  i64,
	rev:       i64,
	kind:      string,
	parent:    i64,
	stored:    d.Stored_Frame,
	loaded:    bool,
	doc:       d.Document,
	read:      Read_State,
	err:       string,
	// edited is set when doc changed since it was stored.
	edited:    bool,
	// key is the component_key of key_name, the name it was last worked out for.
	key:       string,
	key_name:  string,
	uses:      [dynamic]i64,
	named:     bool,
	drawn:     []i64,
	sync:      bool,
	card:      Card,
	card_src:  Card_Src,
	card_wait: bool,
}

Read_State :: enum {
	Unread,
	Reading,
	Read,
	Broken,
}

Designs :: struct {
	project:  i64,
	frames:   [dynamic]^Design,
	by_id:    map[i64]^Design,
	lib:      d.Library,
	// alloc holds the designs and the documents read from them.
	alloc:    runtime.Allocator,
	reading:  [dynamic]^Design,
	rec:      ^Deps,
	names:    i64,
	hold:     bool,
	far_done: bool,
}

Deps :: struct {
	files: [dynamic]i64,
	named: bool,
}

deps_add :: proc(files: ^[dynamic]i64, file: i64) {
	if !slice.contains(files[:], file) do append(files, file)
}

record_use :: proc(p: ^Designs, file: i64) {
	if p.rec != nil do deps_add(&p.rec.files, file)
	if n := len(p.reading); n > 0 do deps_add(&p.reading[n - 1].uses, file)
}

record_named :: proc(p: ^Designs, key: string) {
	if p.rec != nil do p.rec.named = true
	if n := len(p.reading); n > 0 do p.reading[n - 1].named = true
	for f in p.frames do if design_key(p, f) == key do record_use(p, f.id)
}

new_designs :: proc(project: i64) -> ^Designs {
	p := new(Designs)
	p.project = project
	p.alloc = context.allocator
	p.frames = make([dynamic]^Design)
	p.by_id = make(map[i64]^Design)

	p.lib = d.Library {
		data = p,
		component = proc(data: rawptr, file: i64) -> (d.Component, bool) {
			p := (^Designs)(data)
			record_use(p, file)
			f := find_design(p, file)
			if f == nil || !read_design(p, f) do return {}, false
			return d.Component{file = file, name = f.name, doc = f.doc}, true
		},
		named = proc(data: rawptr, key: string) -> []i64 {
			p := (^Designs)(data)
			record_named(p, key)
			n := 0
			for f in p.frames do if is_component(f) && design_key(p, f) == key do n += 1
			if n == 0 do return nil
			out := make([]i64, n)
			n = 0
			for f in p.frames do if is_component(f) && design_key(p, f) == key {
				out[n] = f.id
				n += 1
			}
			return out
		},
		names = proc(data: rawptr) -> []string {
			p := (^Designs)(data)
			out := make([dynamic]string)
			for f in p.frames do if is_component(f) do append(&out, f.name)
			return out[:]
		},
	}

	return p
}

is_component :: proc(f: ^Design) -> bool {
	return f.read != .Broken && is_design(f)
}

is_design :: proc(f: ^Design) -> bool {
	return f.kind == "" || f.kind == "design"
}

is_note :: proc(f: ^Design) -> bool {
	return f.kind == "note" || f.kind == "pointer" || f.kind == "disc" || f.kind == "marker" || f.kind == "title"
}

is_section :: proc(f: ^Design) -> bool {
	return f.kind == "section"
}

design_key :: proc(p: ^Designs, f: ^Design) -> string {
	if f.key_name != f.name {
		f.key = d.component_key(f.name, p.alloc)
		f.key_name = f.name
	}
	return f.key
}

// load_designs reads the rows of every frame of project; their documents are read when needed.
load_designs :: proc(project: i64) -> ^Designs {
	p := new_designs(project)
	for row in db.project_frames(project) {
		f := new(Design)
		f.id, f.page, f.name, f.x, f.y, f.position, f.rev =
			row.id, row.page, row.name, row.x, row.y, row.position, row.rev
		f.kind, f.parent = row.kind, row.parent
		f.stored.next_id = row.next_id
		add_design(p, f)
	}

	return p
}

// read_design parses f's stored form, once; the components it places are read first.
read_design :: proc(p: ^Designs, f: ^Design) -> bool {
	switch f.read {
	case .Read:
		return true
	case .Reading:
		f.err = "it places itself"
		return false
	case .Broken:
		return false
	case .Unread:
	}

	context.allocator = p.alloc
	load_stored(f)
	f.read = .Reading
	append(&p.reading, f)
	doc, err := d.load_stored(f.stored, &p.lib)
	pop(&p.reading)
	if err != "" {
		f.read, f.err = .Broken, err
		fmt.eprintfln("designobo: frame %d %q can't be read: %s", f.id, f.name, err)
		return false
	}

	doc.root.name = f.name
	f.doc, f.read = doc, .Read
	return true
}

// peek_design is f's document read into allocator for one use and not kept, unless f was read
// already; the components it places are read and kept.
peek_design :: proc(p: ^Designs, f: ^Design, allocator: runtime.Allocator) -> (d.Document, bool) {
	if f.read != .Unread {
		ok := read_design(p, f)
		return f.doc, ok
	}

	context.allocator = p.alloc
	if f.uses == nil do f.uses = make([dynamic]i64)
	loaded, stored := f.loaded, f.stored
	f.read = .Reading
	append(&p.reading, f)
	doc: d.Document
	err: string
	{
		context.allocator = allocator
		load_stored(f)
		doc, err = d.load_stored(f.stored, &p.lib)
	}
	pop(&p.reading)
	if !loaded do f.loaded, f.stored = false, stored
	if err != "" {
		f.read, f.err = .Broken, strings.clone(err)
		fmt.eprintfln("designobo: frame %d %q can't be read: %s", f.id, f.name, err)
		return {}, false
	}

	f.read = .Unread
	doc.root.name = f.name
	return doc, true
}

#assert(size_of(d.Change_Row) == size_of(db.State_Change))

load_stored :: proc(f: ^Design) {
	if f.loaded do return
	f.loaded = true
	f.stored.html, _ = db.frame_html(f.id)
	f.stored.states = db.frame_states(f.id)
	f.stored.changes = transmute([dynamic]d.Change_Row)db.frame_state_changes(f.id)
}

find_design :: proc(p: ^Designs, id: i64) -> ^Design {
	if p == nil do return nil
	return p.by_id[id]
}

add_design :: proc(p: ^Designs, f: ^Design) {
	append(&p.frames, f)
	p.by_id[f.id] = f
}

drop_design :: proc(p: ^Designs, id: i64) {
	for f, i in p.frames do if f.id == id {
		ordered_remove(&p.frames, i)
		break
	}
	delete_key(&p.by_id, id)
}

// designs_of_frame loads the project of frame id.
designs_of_frame :: proc(id: i64) -> (^Designs, ^Design, string) {
	pid, _, found := db.frame_place(id)

	if !found do return nil, nil, fmt.aprintf("no frame %d (ls PROJECT lists them)", id)
	p := load_designs(pid)
	f := find_design(p, id)
	if f == nil || !read_design(p, f) do return nil, nil, fmt.aprintf("frame %d can't be read as a design: %s", id, f != nil ? f.err : "gone")

	return p, f, ""
}

// new_design adds a frame to page, its row now and its design (doc, or an empty frame of
// styles) when saved.
new_design :: proc(
	p: ^Designs,
	page: i64,
	name: string,
	x, y: f64,
	styles: d.Styles = nil,
	doc: Maybe(d.Document) = nil,
	stored: Maybe(d.Stored_Frame) = nil,
	kind := "design",
	parent: i64 = 0,
) -> (
	^Design,
	string,
) {
	row := db.insert_frame(page, name, x, y, kind, parent)
	id := row.id
	f := new(Design)
	f.id, f.page, f.name, f.x, f.y, f.position, f.rev = id, page, name, x, y, row.position, row.rev
	f.kind, f.parent = kind, parent
	f.loaded = true

	err: string
	if src, ok := stored.?; ok {
		f.stored, err = d.stored_with_file_id(src, id)
		if err == "" {
			if from, has := doc.?; has {
				f.doc, err = d.with_file_id(from, id)
				f.doc.root.name = name
				f.read = .Read
			}
		}

		if err != "" {
			db.delete_frame(id)
			return nil, err
		}

		add_design(p, f)
		return f, ""
	}

	if src, ok := doc.?; ok {
		f.doc, err = d.with_file_id(src, id)
	} else {
		f.doc, _, err = d.new_document(id, name, styles)
	}

	if err != "" {
		db.delete_frame(id)
		return nil, err
	}

	f.read, f.edited = .Read, true
	add_design(p, f)
	return f, ""
}

// save_designs stores the changed designs and rows, and deletes the frames gone.
save_designs :: proc(p: ^Designs, changed: []^Design, gone: []i64 = nil) -> string {
	for f in changed {
		if !f.edited do continue

		f.doc.root.name = f.name
		stored, err := d.store_frame(f.doc, &p.lib)
		if err != "" do return fmt.aprintf("frame %d %q: %s", f.id, f.name, err)
		f.stored = stored
	}

	for id in gone do db.delete_frame(id)

	for f in changed {
		write_design(f, f.edited)
		f.edited = false
	}

	db.project_touch(p.project)
	return ""
}

// write_design puts f's row and stored form in the database.
write_design :: proc(f: ^Design, changed: bool) {
	load_stored(f)
	row := db.Frame{f.id, f.page, f.name, f.x, f.y, f.position, f.rev, f.stored.next_id, f.kind, f.parent}
	rows := transmute([]db.State_Change)f.stored.changes[:]
	f.rev = db.write_frame(row, f.stored.html, f.stored.states[:], rows, changed)
}

hold_names :: proc(p: ^Designs, on: bool) {
	if p == nil do return
	p.hold, p.names = on, 0
}

names_hash :: proc(p: ^Designs) -> i64 {
	if p.hold && p.names != 0 do return p.names
	sum: u64
	for f in p.frames {
		if !f.name_ok || raw_data(f.name) != raw_data(f.name_for) || len(f.name) != len(f.name_for) {
			id := transmute([8]u8)f.id
			f.name_sum = hash.fnv64a(id[:]) ~ hash.fnv64a(transmute([]u8)design_key(p, f))
			f.name_for = f.name
			f.name_ok = true
		}
		sum += f.name_sum
	}
	if p.hold do p.names = i64(sum | 1)
	return i64(sum | 1)
}

view_deps :: proc(
	p: ^Designs,
	f: ^Design,
	rec: ^Deps,
	allocator := context.allocator,
) -> (
	deps: [][2]i64,
	named: bool,
) {
	files := make([dynamic]i64, context.temp_allocator)
	append(&files, f.id)
	for id in rec.files do deps_add(&files, id)
	named = rec.named

	for i := 0; i < len(files); i += 1 {
		g := find_design(p, files[i])
		if g == nil do continue
		named ||= g.named
		for id in g.uses do deps_add(&files, id)
	}

	deps = make([][2]i64, len(files), allocator)
	for id, i in files {
		g := find_design(p, id)
		deps[i] = {id, g != nil ? g.rev : -1}
	}
	return
}

deps_current :: proc(p: ^Designs, deps: [][2]i64) -> bool {
	for dep in deps {
		g := find_design(p, dep[0])
		if (g != nil ? g.rev : -1) != dep[1] do return false
	}
	return true
}

// copy_designs copies project from's frames to the pages of project to, by page id; the copies
// place each other where the originals did.
copy_designs :: proc(from, to: i64, pages: map[i64]i64) -> string {
	src := load_designs(from)
	dst := new_designs(to)
	files := make(map[i64]i64)

	for f in src.frames {
		g, err := new_design(dst, pages[f.page], f.name, f.x, f.y, kind = f.kind)
		if err != "" do return err
		g.position = f.position
		files[f.id] = g.id
	}

	for f, i in src.frames do if f.parent != 0 do dst.frames[i].parent = files[f.parent]

	for f, i in src.frames {
		g := dst.frames[i]
		if !read_design(src, f) {
			load_stored(f)
			g.stored, g.edited = f.stored, false
			continue
		}

		doc, err := d.with_file_id(f.doc, g.id, files)
		if err != "" do return err
		g.doc = doc
	}

	for old, page in pages {
		for a in db.list_arrows(old) {
			b := a
			b.page, b.from_frame, b.to_frame = page, files[a.from_frame], files[a.to_frame]
			if b.from_frame == 0 || b.to_frame == 0 do continue
			b.from_node = renumber_node(a.from_node, a.from_frame, b.from_frame)
			b.to_node = renumber_node(a.to_node, a.to_frame, b.to_frame)
			db.insert_arrow(b)
		}
	}

	return save_designs(dst, dst.frames[:])
}

renumber_node :: proc(node: string, from, to: i64) -> string {
	prefix := fmt.tprintf("%d-", from)
	if !strings.has_prefix(node, prefix) do return node
	return fmt.aprintf("%d-%s", to, node[len(prefix):])
}

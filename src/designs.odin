package designobo

import "base:runtime"
import "core:fmt"
import d "design"

// A project's frames as designs: each frame's row and stored HTML, read into a document when
// first needed. The CLI edits them, and the app turns its canvas edits into the same operations.
// A frame's file id, which its layer ids carry, is its row id.

Design :: struct {
	id, page: i64,
	name:     string,
	x, y:     f64,
	position: i64,
	stored:   d.Stored_Frame,
	doc:      d.Document,
	read:     Read_State,
	err:      string,
	// edited is set when doc changed since it was stored.
	edited:   bool,
	// key is the component_key of key_name, the name it was last worked out for.
	key:      string,
	key_name: string,
}

Read_State :: enum {
	Unread,
	Reading,
	Read,
	Broken,
}

Designs :: struct {
	project: i64,
	frames:  [dynamic]^Design,
	lib:     d.Library,
	// alloc holds the designs and the documents read from them.
	alloc:   runtime.Allocator,
}

new_designs :: proc(project: i64) -> ^Designs {
	p := new(Designs)
	p.project = project
	p.alloc = context.allocator
	p.frames = make([dynamic]^Design)

	p.lib = d.Library {
		data = p,
		component = proc(data: rawptr, file: i64) -> (d.Component, bool) {
			p := (^Designs)(data)
			f := find_design(p, file)
			if f == nil || !read_design(p, f) do return {}, false
			return d.Component{file = file, name = f.name, doc = f.doc}, true
		},
		named = proc(data: rawptr, key: string) -> []i64 {
			p := (^Designs)(data)
			n := 0
			for f in p.frames do if f.read != .Broken && design_key(p, f) == key do n += 1
			if n == 0 do return nil
			out := make([]i64, n)
			n = 0
			for f in p.frames do if f.read != .Broken && design_key(p, f) == key {
				out[n] = f.id
				n += 1
			}
			return out
		},
		names = proc(data: rawptr) -> []string {
			p := (^Designs)(data)
			out := make([dynamic]string)
			for f in p.frames do if f.read != .Broken do append(&out, f.name)
			return out[:]
		},
	}

	return p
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
	by_id := make(map[i64]^Design)

	s := db_prepare(
		`SELECT f.id, f.page, f.name, f.x, f.y, f.position, f.html, f.next_id FROM frames f JOIN pages g ON g.id = f.page WHERE g.project = ? ORDER BY g.position, f.position, f.id`,
		project,
	)
	for sqlite3_step(s) == SQLITE_ROW {
		f := new(Design)
		f.id, f.page, f.name, f.x, f.y, f.position =
			col_int(s, 0), col_int(s, 1), col_text(s, 2), col_f64(s, 3), col_f64(s, 4), col_int(s, 5)
		f.stored.html, f.stored.next_id = col_text(s, 6), int(col_int(s, 7))
		append(&p.frames, f)
		by_id[f.id] = f
	}
	sqlite3_finalize(s)

	s = db_prepare(
		`SELECT st.frame, st.name FROM states st JOIN frames f ON f.id = st.frame JOIN pages g ON g.id = f.page WHERE g.project = ? ORDER BY st.frame, st.position`,
		project,
	)
	for sqlite3_step(s) == SQLITE_ROW do if f, ok := by_id[col_int(s, 0)]; ok do append(&f.stored.states, col_text(s, 1))
	sqlite3_finalize(s)

	s = db_prepare(
		`SELECT c.frame, c.state, c.layer, c.kind, c.key, c.value FROM state_changes c JOIN frames f ON f.id = c.frame JOIN pages g ON g.id = f.page WHERE g.project = ?`,
		project,
	)
	for sqlite3_step(s) == SQLITE_ROW {
		if f, ok := by_id[col_int(s, 0)]; ok do append(&f.stored.changes, d.Change_Row{col_text(s, 1), col_text(s, 2), col_text(s, 3), col_text(s, 4), col_text(s, 5)})
	}
	sqlite3_finalize(s)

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

	f.read = .Reading
	context.allocator = p.alloc
	doc, err := d.load_stored(f.stored, &p.lib)
	if err != "" {
		f.read, f.err = .Broken, err
		fmt.eprintfln("designobo: frame %d %s can't be read: %s", f.id, d.quote(f.name), err)
		return false
	}

	doc.root.name = f.name
	f.doc, f.read = doc, .Read
	return true
}

find_design :: proc(p: ^Designs, id: i64) -> ^Design {
	if p == nil do return nil
	for f in p.frames do if f.id == id do return f
	return nil
}

// designs_of_frame loads the project of frame id.
designs_of_frame :: proc(id: i64) -> (^Designs, ^Design, string) {
	s := db_prepare(`SELECT g.project FROM frames f JOIN pages g ON g.id = f.page WHERE f.id = ?`, id)
	found := sqlite3_step(s) == SQLITE_ROW
	pid := found ? col_int(s, 0) : 0
	sqlite3_finalize(s)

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
) -> (
	^Design,
	string,
) {
	id := db_insert(
		`INSERT INTO frames (page, name, x, y, position, html, next_id, updated_at) VALUES (?, ?, ?, ?, (SELECT coalesce(max(position), -1) + 1 FROM frames WHERE page = ?), '', 1, ?)`,
		page,
		name,
		x,
		y,
		page,
		now_unix(),
	)

	f := new(Design)
	f.id, f.page, f.name, f.x, f.y = id, page, name, x, y
	s := db_prepare(`SELECT position FROM frames WHERE id = ?`, id)
	if sqlite3_step(s) == SQLITE_ROW do f.position = col_int(s, 0)
	sqlite3_finalize(s)

	err: string
	if src, ok := doc.?; ok {
		f.doc, err = d.with_file_id(src, id)
	} else {
		f.doc, _, err = d.new_document(id, name, styles)
	}

	if err != "" {
		delete_frame(id)
		return nil, err
	}

	f.read, f.edited = .Read, true
	append(&p.frames, f)
	return f, ""
}

// save_designs stores the changed designs and rows, and deletes the frames gone.
save_designs :: proc(p: ^Designs, changed: []^Design, gone: []i64 = nil) -> string {
	for f in changed {
		if !f.edited do continue

		f.doc.root.name = f.name
		stored, err := d.store_frame(f.doc, &p.lib)
		if err != "" do return fmt.aprintf("frame %d %s: %s", f.id, d.quote(f.name), err)
		f.stored = stored
	}

	for id in gone do delete_frame(id)

	for f in changed {
		write_design(f)
		f.edited = false
	}

	project_touch(p.project)
	return ""
}

// write_design puts f's row and stored form in the library.
write_design :: proc(f: ^Design) {
	db_exec(
		`INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT (id) DO UPDATE SET page = excluded.page, name = excluded.name, x = excluded.x, y = excluded.y,
			position = excluded.position, html = excluded.html, next_id = excluded.next_id, updated_at = excluded.updated_at`,
		f.id,
		f.page,
		f.name,
		f.x,
		f.y,
		f.position,
		f.stored.html,
		f.stored.next_id,
		now_unix(),
	)

	db_exec(`DELETE FROM states WHERE frame = ?`, f.id)
	for name, i in f.stored.states do db_exec(`INSERT INTO states (frame, name, position) VALUES (?, ?, ?)`, f.id, name, i)
	for r in f.stored.changes do db_exec(`INSERT INTO state_changes (frame, state, layer, kind, key, value) VALUES (?, ?, ?, ?, ?, ?)`, f.id, r.owner, r.layer, r.kind, r.key, r.value)
}

// places reports a document that places one of files, however deep.
places :: proc(p: ^Designs, doc: d.Document, files: map[i64]bool, depth := 0) -> bool {
	if depth > d.MAX_DEPTH || doc.root == nil do return false

	for v in d.all_nodes(doc.root) {
		inst, ok := v.node.(^d.Instance)
		if !ok do continue
		if files[inst.component] do return true
		if c := find_design(p, inst.component); c != nil && read_design(p, c) && places(p, c.doc, files, depth + 1) do return true
	}

	return false
}

// copy_designs copies project from's frames to the pages of project to, by page id; the copies
// place each other where the originals did.
copy_designs :: proc(from, to: i64, pages: map[i64]i64) -> string {
	src := load_designs(from)
	dst := new_designs(to)
	files := make(map[i64]i64)

	for f in src.frames {
		g, err := new_design(dst, pages[f.page], f.name, f.x, f.y)
		if err != "" do return err
		g.position = f.position
		files[f.id] = g.id
	}

	for f, i in src.frames {
		g := dst.frames[i]
		if !read_design(src, f) {
			g.stored, g.edited = f.stored, false
			continue
		}

		doc, err := d.with_file_id(f.doc, g.id, files)
		if err != "" do return err
		g.doc = doc
	}

	return save_designs(dst, dst.frames[:])
}

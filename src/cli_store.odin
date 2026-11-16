package designobo

import "core:fmt"
import d "design"

// The CLI's view of a project: every frame's design document. Frames store doc, what the canvas
// draws, and source, the design document it was made from when that differs (frames placing
// components, or with hidden layers).

// FILE_BASE keeps the ids of frames made or adopted here apart from those imported from the web
// app, whose node ids carry the web's file ids.
FILE_BASE :: 1_000_000

Cli_Frame :: struct {
	id, page: i64,
	name:     string,
	x, y:     f64,
	doc:      d.Document,
	stored:   string,
}

Cli_Project :: struct {
	id:      i64,
	frames:  [dynamic]^Cli_Frame,
	by_file: map[i64]^Cli_Frame,
	lib:     d.Library,
}

load_project :: proc(id: i64) -> ^Cli_Project {
	p := new(Cli_Project)
	p.id = id
	p.lib = d.Library {
		data      = p,
		component = proc(data: rawptr, file: i64) -> (d.Component, bool) {
			p := (^Cli_Project)(data)
			f, ok := p.by_file[file]
			if !ok do return {}, false
			return d.Component{file = file, name = f.name, doc = f.doc}, true
		},
		named     = proc(data: rawptr, key: string) -> []i64 {
			p := (^Cli_Project)(data)
			out := make([dynamic]i64)
			for f in p.frames do if d.component_key(f.name) == key do append(&out, d.doc_file_id(f.doc))
			return out[:]
		},
		names     = proc(data: rawptr) -> []string {
			p := (^Cli_Project)(data)
			out := make([]string, len(p.frames))
			for f, i in p.frames do out[i] = f.name
			return out
		},
	}
	s := db_prepare(`SELECT f.id, f.page, f.name, f.x, f.y, f.doc, coalesce(f.source, '') FROM frames f JOIN pages g ON g.id = f.page WHERE g.project = ? ORDER BY g.position, f.position, f.id`, id)
	defer sqlite3_finalize(s)
	for sqlite3_step(s) == SQLITE_ROW {
		f := new(Cli_Frame)
		f.id, f.page, f.name, f.x, f.y = col_int(s, 0), col_int(s, 1), col_text(s, 2), col_f64(s, 3), col_f64(s, 4)
		raw := col_text(s, 6)
		if raw == "" do raw = col_text(s, 5)
		if err := decode_frame(f, raw); err != "" {
			fmt.eprintfln("designobo: skipping frame %d %s: %s", f.id, d.quote(f.name), err)
			continue
		}
		append(&p.frames, f)
		p.by_file[d.doc_file_id(f.doc)] = f
	}
	return p
}

// decode_frame reads a frame's design document. A drawn document the app flattened (edited
// after expanding components) gets ids of its own.
decode_frame :: proc(f: ^Cli_Frame, raw: string) -> string {
	doc, stored, err := d.load_frame(raw, {})
	if err != "" {
		adopted, ok := adopt(raw, FILE_BASE + f.id)
		if !ok do return err
		if doc, stored, err = d.load_frame(adopted, {}); err != "" do return err
	}
	f.doc, f.stored = doc, stored
	return ""
}

// adopt renumbers every layer of a drawn document into file, dropping what only drawing adds.
adopt :: proc(doc: string, file: i64) -> (string, bool) {
	v, err := d.json_parse(doc)
	root, ok := v.(^d.Json_Object)
	if err != "" || !ok do return "", false
	n := 0
	renumber_json(root, file, &n)
	obj_set(root, "nextId", d.Json(d.Json_Number{fmt.aprintf("%d", n), f64(n)}))
	for k, i in root.keys {
		if k == "states" {
			ordered_remove(&root.keys, i)
			ordered_remove(&root.vals, i)
			break
		}
	}
	w := d.jw_make()
	write_json(&w, root)
	return d.jw_string_of(&w), true
}

renumber_json :: proc(node: ^d.Json_Object, file: i64, n: ^int) {
	obj_set(node, "id", d.node_id(file, n^))
	n^ += 1
	kids, _ := d.json_get(node, "children")
	if arr, ok := kids.(^d.Json_Array); ok {
		for k in arr.items do if m, ok := k.(^d.Json_Object); ok do renumber_json(m, file, n)
	}
}

obj_set :: proc(o: ^d.Json_Object, key: string, v: d.Json) {
	for k, i in o.keys do if k == key {
		o.vals[i] = v
		return
	}
	append(&o.keys, key)
	append(&o.vals, v)
}

write_json :: proc(w: ^d.Json_Writer, v: d.Json) {
	switch x in v {
	case d.Json_Null:
		d.jw_null(w)
	case bool:
		d.jw_bool(w, x)
	case d.Json_Number:
		d.jw_raw(w, x.text)
	case string:
		d.jw_str(w, x)
	case ^d.Json_Array:
		d.jw_open_array(w)
		for item in x.items do write_json(w, item)
		d.jw_close_array(w)
	case ^d.Json_Object:
		d.jw_open(w)
		for k, i in x.keys {
			d.jw_key(w, k)
			write_json(w, x.vals[i])
		}
		d.jw_close(w)
	case:
		d.jw_null(w)
	}
}

project_of_frame :: proc(id: i64) -> (^Cli_Project, ^Cli_Frame, string) {
	s := db_prepare(`SELECT g.project FROM frames f JOIN pages g ON g.id = f.page WHERE f.id = ?`, id)
	found := sqlite3_step(s) == SQLITE_ROW
	pid := found ? col_int(s, 0) : 0
	sqlite3_finalize(s)
	if !found do return nil, nil, fmt.aprintf("no frame %d (ls PROJECT lists them)", id)
	p := load_project(pid)
	for f in p.frames do if f.id == id do return p, f, ""
	return nil, nil, fmt.aprintf("frame %d can't be read as a design", id)
}

// project_save writes f's document back, then draws again every frame of the project that
// places components, since f may be one of them.
project_save :: proc(p: ^Cli_Project, f: ^Cli_Frame) -> string {
	f.doc.root.name = f.name
	encoded, err := d.encode(f.doc)
	if err != "" do return err
	f.stored = encoded
	p.by_file[d.doc_file_id(f.doc)] = f
	db_begin()
	now := now_unix()
	for g in p.frames {
		if g != f && !d.needs_expansion(g.doc, "") do continue
		if err = draw_frame(p, g, now); err != "" {
			db_exec("ROLLBACK")
			return err
		}
	}
	db_exec(`UPDATE projects SET updated_at = ? WHERE id = ?`, now, p.id)
	db_commit()
	return ""
}

draw_frame :: proc(p: ^Cli_Project, f: ^Cli_Frame, now: i64) -> string {
	canvas, err := d.canvas_json(f.stored, f.doc, "", &p.lib)
	if err != "" do return err
	source: any = nil
	if canvas != f.stored do source = f.stored
	db_exec(`UPDATE frames SET name = ?, doc = ?, source = ?, updated_at = ? WHERE id = ?`, f.name, canvas, source, now, f.id)
	db_exec(`DELETE FROM frame_states WHERE frame = ?`, f.id)
	for state, i in d.state_names(f.doc) {
		drawn, serr := d.canvas_json(f.stored, f.doc, state, &p.lib)
		if serr != "" do return serr
		db_exec(`INSERT INTO frame_states (frame, name, position, doc) VALUES (?, ?, ?, ?)`, f.id, state, i, drawn)
	}
	return ""
}

// new_frame adds an empty frame to a page, right of what's there.
new_frame :: proc(page: i64, name: string, x, y: Maybe(f64)) -> (^Cli_Project, ^Cli_Frame, string) {
	s := db_prepare(`SELECT project FROM pages WHERE id = ?`, page)
	found := sqlite3_step(s) == SQLITE_ROW
	pid := found ? col_int(s, 0) : 0
	sqlite3_finalize(s)
	if !found do return nil, nil, fmt.aprintf("no page %d (ls PROJECT lists them)", page)
	right, top: f64
	s = db_prepare(`SELECT coalesce(max(x + coalesce(json_extract(doc, '$.w'), 0)) + 80, 0), coalesce(min(y), 0) FROM frames WHERE page = ?`, page)
	if sqlite3_step(s) == SQLITE_ROW do right, top = col_f64(s, 0), col_f64(s, 1)
	sqlite3_finalize(s)
	if v, ok := x.?; ok do right = v
	if v, ok := y.?; ok do top = v
	id := insert_frame(page, name, right, top, "{}")
	doc, _, err := d.new_document(FILE_BASE + id, name, nil)
	if err != "" do return nil, nil, err
	encoded, eerr := d.encode(doc)
	if eerr != "" do return nil, nil, eerr
	db_exec(`UPDATE frames SET doc = ? WHERE id = ?`, encoded, id)
	p := load_project(pid)
	for f in p.frames do if f.id == id do return p, f, ""
	return nil, nil, fmt.aprintf("frame %d didn't save", id)
}

package designobo

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"

// Fills the library with the test designs in tests/fixtures (exported from the web app's dev
// database): every project with its pages, frames and the images they show.

fixtures_dir :: proc() -> string {
	if d := os.get_env("DESIGNOBO_FIXTURES", context.temp_allocator); d != "" do return d
	return "tests/fixtures"
}

seed :: proc() -> bool {
	dir := fixtures_dir()
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	db_begin()
	defer db_commit()
	images := 0
	if data, err := os.read_entire_file(fmt.tprintf("%s/images.json", dir), context.allocator); err == nil {
		v, ok := json_parse(string(data))
		index, _ := v.(^Json_Object)
		if ok && index != nil {
			for url, i in index.keys {
				sha, _ := index.vals[i].(string)
				bytes, rerr := os.read_entire_file(fmt.tprintf("%s/images/%s", dir, sha), context.allocator)
				if rerr != nil do continue
				db_exec(`INSERT OR IGNORE INTO images (sha, bytes) VALUES (?, ?)`, sha, Blob(bytes))
				db_exec(`INSERT OR REPLACE INTO image_urls (url, sha) VALUES (?, ?)`, url, sha)
				images += 1
			}
		}
	}

	files, err := os.read_all_directory_by_path(fmt.tprintf("%s/projects", dir), context.allocator)
	if err != nil {
		fmt.eprintfln("designobo: no fixtures in %s/projects", dir)
		return false
	}
	slice.sort_by(files, proc(a, b: os.File_Info) -> bool {return a.name < b.name})
	projects, frames := 0, 0
	t := now_unix()
	#reverse for f in files {
		if !strings.has_suffix(f.name, ".json") do continue
		data, rerr := os.read_entire_file(f.fullpath, context.allocator)
		if rerr != nil do continue
		v, ok := json_parse(string(data))
		p, _ := v.(^Json_Object)
		if !ok || p == nil {
			fmt.eprintfln("designobo: %s is not JSON", f.name)
			continue
		}
		// Later files are older, so the first fixture is the most recent project.
		t -= 3600
		project := db_insert(`INSERT INTO projects (name, created_at, updated_at) VALUES (?, ?, ?)`, json_str(p, "name"), t, t)
		projects += 1
		pv, _ := json_get(p, "pages")
		pages, _ := pv.(^Json_Array)
		if pages == nil do continue
		first: i64
		for item, pi in pages.items {
			pg := item.(^Json_Object) or_continue
			page := db_insert(`INSERT INTO pages (project, name, position) VALUES (?, ?, ?)`, project, json_str(pg, "name"), pi)
			if pi == 0 do first = page
			fv, _ := json_get(pg, "frames")
			list, _ := fv.(^Json_Array)
			if list == nil do continue
			for fi, k in list.items {
				fr := fi.(^Json_Object) or_continue
				docv, _ := json_get(fr, "doc")
				x, _ := json_num(fr, "x")
				y, _ := json_num(fr, "y")
				id := db_insert(`INSERT INTO frames (page, name, x, y, position, doc, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)`, page, json_str(fr, "name"), x, y, k, json_string_of(docv), t)
				if src, has := json_get(fr, "source"); has do db_exec(`UPDATE frames SET source = ? WHERE id = ?`, json_string_of(src), id)
				frames += 1
				sv, _ := json_get(fr, "states")
				if states, is := sv.(^Json_Array); is {
					for item, si in states.items {
						st := item.(^Json_Object) or_continue
						sd, _ := json_get(st, "doc")
						db_exec(`INSERT INTO frame_states (frame, name, position, doc) VALUES (?, ?, ?, ?)`, id, json_str(st, "name"), si, json_string_of(sd))
					}
				}
			}
		}
		db_exec(`UPDATE projects SET page = ? WHERE id = ?`, first, project)
	}
	fmt.printfln("designobo: seeded %d projects, %d frames, %d images from %s", projects, frames, images, dir)
	return true
}

library_empty :: proc() -> bool {
	s := db_prepare(`SELECT count(*) FROM projects`)
	defer sqlite3_finalize(s)
	return sqlite3_step(s) == SQLITE_ROW && col_int(s, 0) == 0
}

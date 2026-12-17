package designobo

import "app:db"
import "app:design"
import "core:fmt"
import "core:slice"
import "core:strings"

// Detaching: a frame stops placing a component and holds the layers it drew instead. Deleting a
// frame, or moving it to another project, detaches it in the frames that place it, so no
// instance ever points at nothing.

Detaching :: struct {
	// frames are the frames detached in, in order, and docs what they become.
	frames: [dynamic]^Design,
	docs:   map[i64]design.Document,
	// moved are the layer ids each detach gave, by frame, in order, for arrows into them.
	moved:  map[i64][dynamic]map[string]string,
}

// detach_in detaches the instance instance_id of frame, into what detaching makes of it.
detach_in :: proc(
	designs: ^Designs,
	frame: ^Design,
	instance_id: string,
	detaching: ^Detaching,
) -> string {
	if !read_design(designs, frame) {
		return fmt.aprintf(
			"frame %d %q can't be read (%s); fix or delete it first",
			frame.id,
			short_name(frame.name),
			frame.err,
		)
	}

	doc := detaching.docs[frame.id] or_else frame.doc
	detached, err := design.detach(doc, instance_id, &designs.library)
	if err != "" {
		return fmt.aprintf(
			"frame %d %q: detaching %s: %s",
			frame.id,
			short_name(frame.name),
			instance_id,
			err,
		)
	}

	if frame.id not_in detaching.docs do append(&detaching.frames, frame)
	detaching.docs[frame.id] = detached.doc

	moved := detaching.moved[frame.id]
	append(&moved, detached.ids)
	detaching.moved[frame.id] = moved

	return ""
}

// detached_frames gives the frames what detaching made of them; they are the frames to save.
detached_frames :: proc(detaching: Detaching) -> []^Design {
	for frame in detaching.frames {
		frame.doc = detaching.docs[frame.id]
		uses_gen += 1
		frame.edited = true
	}

	return detaching.frames[:]
}

// users_of are the frames that place one of files and aren't among them.
users_of :: proc(designs: ^Designs, files: []i64) -> ([dynamic]i64, string) {
	users: [dynamic]i64
	placed_by, err := placers(designs.project, files)
	if err != "" do return users, err

	for host, placed in placed_by {
		if !slice.contains(files, host) && len(placed) > 0 do append(&users, host)
	}
	slice.sort(users[:])

	return users, ""
}

// PLACERS_BY_FILE is how many files are looked up a query each; past it, one pass reads every
// instance in the project, as a big one takes a while to search through.
PLACERS_BY_FILE :: 4

// placers are the frames of project that place one of files, each with the ones it places.
placers :: proc(project: i64, files: []i64) -> (map[i64][dynamic]i64, string) {
	found := make(map[i64][dynamic]i64, allocator = context.temp_allocator)
	add :: proc(found: ^map[i64][dynamic]i64, host, file: i64) {
		placed := found[host] or_else make([dynamic]i64, context.temp_allocator)
		if !slice.contains(placed[:], file) do append(&placed, file)
		found[host] = placed
	}

	if len(files) <= PLACERS_BY_FILE {
		for file in files {
			of_query := fmt.tprintf(`of="%s"`, design.root_id(file))
			for host in db.frame_list_placing(project, of_query, context.temp_allocator) or_else nil {
				add(&found, host, file)
			}
		}
		return found, ""
	}

	Pass :: struct {
		files: []i64,
		found: ^map[i64][dynamic]i64,
	}
	pass := Pass{files, &found}
	db_err := db.frame_each_html(project, `of="`, &pass, proc(data: rawptr, host: i64, html: string) {
		pass := (^Pass)(data)
		rest := html
		for {
			at := strings.index(rest, `of="`)
			if at < 0 do break

			rest = rest[at + len(`of="`):]
			end := strings.index_byte(rest, '"')
			if end < 0 do break

			file, _, err := design.parse_node_id(rest[:end])
			if err == "" && slice.contains(pass.files, file) do add(pass.found, host, file)
			rest = rest[end:]
		}
	})
	if db_err != nil do return nil, cli_db_error(db_err)

	return found, ""
}

// detach_users detaches the frames gone in every frame that places them and stays. Detaching one
// can bring out instances of another frame gone, which are detached in turn. No frame changes
// until detached_frames.
detach_users :: proc(designs: ^Designs, gone: []i64, detaching: ^Detaching) -> string {
	users, users_err := users_of(designs, gone)
	if users_err != "" do return users_err

	for id in users {
		frame := find_design(designs, id)
		if frame == nil do continue

		for _ in 0 ..< design.MAX_NODES {
			if !read_design(designs, frame) {
				return detach_in(designs, frame, "", detaching)
			}

			doc := detaching.docs[frame.id] or_else frame.doc
			instance_id, found := placed_instance(doc, gone)
			if !found do break

			if err := detach_in(designs, frame, instance_id, detaching); err != "" {
				return err
			}
		}
	}

	return ""
}

// placed_instance is the first instance in doc of one of files.
placed_instance :: proc(doc: design.Document, files: []i64) -> (string, bool) {
	for visited in design.all_nodes(doc.root) {
		instance, ok := visited.node.(^design.Instance)
		if ok && instance.at != {} && slice.contains(files, instance.component) {
			return instance.id, true
		}
	}

	return "", false
}

// move_detached_arrows points the arrows into detached layers at the layers they became.
move_detached_arrows :: proc(detaching: Detaching) -> string {
	for frame in detaching.frames {
		moves := detaching.moved[frame.id]
		if len(moves) == 0 do continue

		for arrow in db.arrow_list(frame.page, context.temp_allocator) or_else nil {
			if arrow.to_frame != frame.id || arrow.to_node == "" do continue

			moved := arrow
			for ids in moves {
				moved.to_node, _ = design.detached_id(ids, moved.to_node)
			}
			if moved.to_node == arrow.to_node do continue
			if db_err := db.arrow_update(moved); db_err != nil do return cli_db_error(db_err)
		}
	}

	return ""
}

// dangling is the first instance that would point at no frame once gone are deleted and changed
// are written: placed by a frame that stays or written in a changed one.
dangling :: proc(designs: ^Designs, changed: []^Design, gone: []i64) -> string {
	rewritten :: proc(changed: []^Design, id: i64) -> bool {
		for frame in changed {
			if frame.id == id do return frame.edited
		}
		return false
	}

	placed_by, placed_err := placers(designs.project, gone)
	if placed_err != "" do return placed_err

	for host, placed in placed_by {
		if slice.contains(gone, host) || rewritten(changed, host) do continue

		return fmt.aprintf("frame %d still places frame %d, which is deleted", host, placed[0])
	}

	for frame in changed {
		if !frame.edited || slice.contains(gone, frame.id) do continue

		stored: Maybe(string)
		for visited in design.all_nodes(frame.doc.root) {
			instance := visited.node.(^design.Instance) or_continue
			if instance.at == {} do continue

			file := instance.component
			if slice.contains(gone, file) {
				return fmt.aprintf(
					"frame %d still places frame %d, which is deleted",
					frame.id,
					file,
				)
			}
			if find_design(designs, file) != nil do continue

			// One the frame already had is doctor's to report, not a reason to refuse an edit.
			if stored == nil do stored, _ = db.frame_html(frame.id, context.temp_allocator)
			if strings.contains(stored.?, fmt.tprintf(`of="%s"`, design.root_id(file))) do continue

			return fmt.aprintf(
				"frame %d places frame %d, which isn't in the project",
				frame.id,
				file,
			)
		}
	}

	return ""
}

// detached_lines says where detaching detached, a line per frame.
detached_lines :: proc(detaching: Detaching) -> string {
	builder := strings.builder_make()
	for frame in detaching.frames {
		count := len(detaching.moved[frame.id])
		fmt.sbprintf(
			&builder,
			"detached %d instance%s in frame %d %q\n",
			count,
			"" if count == 1 else "s",
			frame.id,
			short_name(frame.name),
		)
	}

	return strings.to_string(builder)
}

print_detached :: proc(detaching: Detaching) {
	fmt.print(detached_lines(detaching))
}

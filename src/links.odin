package designobo

import "app:db"
import "app:design"
import "app:render"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "libs:dui"

// Links in the text of notes: to web pages, and to frames as the references "Copy reference" gives.
// A click opens one unless its text is being edited; there ⌘-click does. Links in screens are part
// of the design and don't open, so a click there still selects.

LINK_SCHEMES := [?]string{"https://", "http://", "mailto:"}

// link_target_of is text as a link's address, when it's one Designobo opens.
link_target_of :: proc(text: string) -> (string, bool) {
	target := strings.trim_space(text)
	if target == "" || len(target) > design.MAX_LINK_BYTES do return "", false
	if strings.contains_any(target, " \t\r\n") do return "", false

	if _, is_reference := reference_parse(target, tick_alloc()); is_reference {
		return target, true
	}

	lower := strings.to_lower(target, tick_alloc())
	for scheme in LINK_SCHEMES {
		if strings.has_prefix(lower, scheme) && len(target) > len(scheme) {
			return target, true
		}
	}

	return "", false
}

// link_frame is the frame a link goes to, 0 when it's to something else.
link_frame :: proc(link: string) -> i64 {
	reference, ok := reference_parse(link, tick_alloc())
	if !ok || len(reference.items) == 0 do return 0

	frame, _ := reference_item_frame(reference.items[0])
	return frame
}

frame_link :: proc(project, page, frame: i64) -> string {
	reference := Reference {
		project = project,
		page    = page,
		items   = {fmt.tprintf("%d", frame)},
	}
	return reference_text(reference)
}

// link_open follows a link of a note.
link_open :: proc(link: string) {
	target, opens := link_target_of(link)
	if !opens {
		toast(tprintf("Can't open %s", link))
		return
	}

	reference, is_reference := reference_parse(target, tick_alloc())
	if !is_reference {
		web_open(target)
		return
	}

	if frame := link_frame(target); frame != 0 {
		// Where it is now: it may have moved since it was linked.
		project, page, err := db.frame_place(frame)
		if err == .No_Rows {
			toast("This link is broken: its frame was deleted")
			return
		}
		if !db_saved(err, "open the link") do return

		reference.project = project
		reference.page = page
	}

	end_text_edit()
	open_reference(reference)
}

@(private = "file")
web_open :: proc(url: string) {
	if dui.scripted(dui_host.ui) || control.enabled {
		toast(tprintf("Opens %s", url))
		return
	}

	open_url(url)
}

// link_at is the link of a note drawn at a point of the canvas, "" for none. id is what is there.
link_at :: proc(mouse: [2]f32, id: string) -> string {
	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil || !is_note(frame) do return ""

	zone, _, picked_id := render.pick(f64(mouse.x), f64(mouse.y), "", {.Deep})
	if zone != .Node || frame_of_node(picked_id) != frame.id do return ""

	run_index := render.text_run_at(picked_id, f64(mouse.x), f64(mouse.y)) or_else -1
	if run_index < 0 || !read_design(app.designs, frame) do return ""

	text, is_text := node_of(frame, picked_id).(^design.Text)
	if !is_text do return ""

	return design.text_link(text, run_index)
}

// --- Broken links, struck through.

@(private = "file")
Links_Checked :: struct {
	page:      i64,
	scene_gen: u64,
}

@(private = "file")
links_checked: Links_Checked

// links_check finds the page's links to deleted frames again when something changed.
links_check :: proc() {
	now_checked := Links_Checked{app.page, render.state.scene_gen}
	if links_checked == now_checked || app.designs == nil || app.change_depth > 0 {
		return
	}
	links_checked = now_checked

	broken, err := db.link_list_broken(app.page, tick_alloc())
	if err != nil do return

	runs := make([dynamic]render.Broken_Run, tick_alloc())
	for link, i in broken {
		if i > 0 && broken[i - 1].frame == link.frame do continue

		frame := find_design(app.designs, link.frame)
		if frame == nil || !is_note(frame) || !read_design(app.designs, frame) {
			continue
		}
		broken_runs_of(frame, broken[i:], &runs)
	}

	render.broken_runs_set(runs[:])
}

// broken_runs_of adds the runs of frame that link to one of its targets, the first rows of broken.
@(private = "file")
broken_runs_of :: proc(
	frame: ^Design,
	broken: []db.Broken_Link,
	runs: ^[dynamic]render.Broken_Run,
) {
	for visited in design.all_nodes(frame.doc.root) {
		text := visited.node.(^design.Text) or_continue

		for span_index in 0 ..< max(len(text.spans), 1) {
			target := link_frame(design.text_link(text, span_index))
			if target == 0 do continue

			gone := slice.contains(broken, db.Broken_Link{frame.id, target})
			if gone do append(runs, render.Broken_Run{text.id, span_index})
		}
	}
}

// --- Making links while a note is edited.

// link_paste makes a link of a pasted address: of the selected text, else of its own.
link_paste :: proc(pasted: string) -> bool {
	if !render.state.text_edit.blocks do return false

	link, is_link := link_target_of(pasted)
	if !is_link do return false

	edit := &render.state.text_edit
	from := min(edit.caret, edit.anchor)
	to := max(edit.caret, edit.anchor)
	if from != to {
		render.text_edit_link_set(from, to, link)
		return true
	}

	label := link
	if frame := link_frame(link); frame != 0 {
		stored, err := db.frame_stored(frame, tick_alloc())
		if err == nil do label = stored.name
	}
	if len(edit.text) + len(label) > design.MAX_TEXT_BYTES do return false

	render.text_edit_link_insert(from, to, label, link)
	return true
}

// link_pick_typed opens the picker once [[ is typed in a note.
link_pick_typed :: proc() {
	edit := &render.state.text_edit
	if !edit.blocks || edit.caret != edit.anchor do return

	before := string(edit.text[:edit.caret])
	if strings.has_suffix(before, "[[") {
		palette_open_link({from = edit.caret - 2, to = edit.caret})
	}
}

// link_pick_selection opens the picker for the selected text, or for the link at the caret.
link_pick_selection :: proc() {
	edit := &render.state.text_edit
	if !edit.blocks do return

	pick := Link_Pick {
		from  = min(edit.caret, edit.anchor),
		to    = max(edit.caret, edit.anchor),
		keeps = edit.caret != edit.anchor,
	}
	link, link_from, link_to := render.text_edit_link_range()
	pick.linked = link != ""
	if pick.linked && !pick.keeps {
		pick.from = link_from
		pick.to = link_to
		pick.keeps = true
	}

	palette_open_link(pick)
}

// link_put links what the picker was opened for: the text it was for, or label in its place.
link_put :: proc(pick: Link_Pick, label, link: string) {
	edit := &render.state.text_edit
	if !edit.active || pick.to > len(edit.text) do return

	if pick.keeps {
		render.text_edit_link_set(pick.from, pick.to, link)
		return
	}

	fits := len(edit.text) + len(label) <= design.MAX_TEXT_BYTES
	if !fits {
		toast("A text holds at most 16 KB")
		return
	}
	render.text_edit_link_insert(pick.from, pick.to, label, link)
}

@(private = "file")
NEW_NOTE_GAP :: 80.0

// note_new_beside makes a note called name right of the edited one, below what is there already,
// and returns the link to it.
note_new_beside :: proc(name: string) -> string {
	edited_id := frame_of_node(string(render.state.text_edit.id[:]))
	box, has_box := frame_rect(edited_id)
	if !has_box do return ""

	size := render.state.text_edit.base.font_size
	x := box[0] + box[2] + NEW_NOTE_GAP
	y := box[1]
	for moved := true; moved; {
		moved = false
		for other in app.frames {
			if is_section(other) do continue

			other_box := frame_rect(other.id) or_continue
			beside := other_box[0] < x + box[2] && other_box[0] + other_box[2] > x
			level := other_box[1] < y + size * 4 && other_box[1] + other_box[3] > y
			if beside && level {
				y = math.round(other_box[1] + other_box[3] + NEW_NOTE_GAP)
				moved = true
			}
		}
	}

	tx_begin()
	made, err := note_new_at(x, y, size, box[2], name, title = true)
	made_id: i64
	if err == "" do made_id = made.id
	tx_commit()

	if err != "" {
		toast(err)
		return ""
	}
	if find_design(app.designs, made_id) == nil do return ""

	adopt_into_sections({frame_key(made_id)})
	return frame_link(app.project.id, app.page, made_id)
}

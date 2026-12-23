package designobo

import "app:design"
import "app:render"
import "core:math"
import "core:strings"
import "libs:dui"

// A note has a width and the size of its text; its height is what the words take. Dragging its left
// or right side wraps the text to a new width, and any other handle makes everything in it bigger
// or smaller.

@(private = "file")
NOTE_MIN_SIZE :: 4

@(private = "file")
NOTE_MAX_SIZE :: 1000

// A note is at least this many letters' size wide.
@(private = "file")
NOTE_MIN_WIDTH :: 2

@(private = "file")
Note_Drag :: struct {
	active:      bool,
	frame:       i64,
	doc:         design.Document, // as it was, like the ones below
	edited:      bool,
	rev:         i64,
	x, y:        f64,
	size, width: f64, // shown now
	mem:         Swap,
}

@(private = "file")
note_drag: Note_Drag

// note_has_shape says whether a frame is made of words that wrap: a disc or a marker isn't.
note_has_shape :: proc(frame: ^Design) -> bool {
	switch frame.kind {
	case "note", "title", "pointer":
		return true
	}
	return false
}

// is_top_layer says whether a layer is right inside its frame.
is_top_layer :: proc(frame: ^Design, id: string) -> bool {
	for child in design.children_of(frame.doc.root) {
		if design.base_of(child).id == id do return true
	}
	return false
}

// note_size is the size of a note's text, 0 for a frame without any. What agents wrote before notes
// were one text has a size for each line; there it's the first one's.
note_size :: proc(doc: design.Document) -> f64 {
	if size := note_body_size(doc); size > 0 do return size

	for visited in design.all_nodes(doc.root) {
		text := visited.node.(^design.Text) or_continue
		return text.font_size
	}

	return 0
}

// note_body_size is the size body text has in a note, 0 if none of its texts says.
note_body_size :: proc(doc: design.Document) -> f64 {
	for visited in design.all_nodes(doc.root) {
		text := visited.node.(^design.Text) or_continue
		if text.lists do return text.font_size
	}

	return 0
}

// note_shaped is the document of a note with its text of a size and as wide as width.
@(private = "file")
note_shaped :: proc(
	frame: ^Design,
	doc: design.Document,
	size, width: f64,
) -> (
	design.Document,
	string,
) {
	shaped := doc
	from := note_size(doc)
	if from > 0 && size != from {
		stored := design.Stored_Frame {
			html    = design.lengths_scaled(doc.source, from, size),
			next_id = doc.next_id,
		}
		scaled, err := design.load_stored(stored, &app.designs.library)
		if err != "" do return doc, err

		scaled.root.name = frame.name
		shaped = scaled
	}

	styles := make(design.Styles)
	styles["width"] = design.css_px(width)
	styles["height"] = "fit-content"
	styled, _, err := design.update_styles(shaped, {shaped.root.id}, styles)
	if err != "" do return doc, err

	return note_texts_freed(styled)
}

// note_texts_freed takes away the width and height a note's texts were given of their own, as
// words wrap in the width of the note.
@(private = "file")
note_texts_freed :: proc(doc: design.Document) -> (design.Document, string) {
	text_ids: [dynamic]string
	for child in design.children_of(doc.root) {
		text := child.(^design.Text) or_continue
		append(&text_ids, text.id)
	}
	if len(text_ids) == 0 do return doc, ""

	styles := make(design.Styles)
	styles["width"] = ""
	styles["height"] = ""
	freed, _, err := design.update_styles(doc, text_ids[:], styles)
	return freed, err
}

// note_shape_set gives a note a size of text and a width, at x and y.
note_shape_set :: proc(frame_id: i64, x, y, size, width: f64) {
	tx_begin()
	if frame := editing(frame_id); frame != nil {
		context.allocator = design_alloc()
		doc, err := note_shaped(frame, frame.doc, size, width)
		if edited(frame, doc, err) {
			frame.x = x
			frame.y = y
		}
	}
	tx_commit()
}

// note_height_free lets a note be as tall as its words again, if a fixed height was left in it or
// in its texts.
note_height_free :: proc(frame: ^Design) {
	if !note_has_shape(frame) do return

	if !frame.doc.hug_h {
		styles := make(design.Styles)
		styles["height"] = "fit-content"
		doc, _, err := design.update_styles(frame.doc, {frame.doc.root.id}, styles)
		if err == "" do frame.doc = doc
	}

	doc, err := note_texts_freed(frame.doc)
	if err == "" do frame.doc = doc
}

// --- Dragging a handle. The canvas draws the note as it would be, and the drop saves it.

// note_drag_start takes a press on a handle of layer id, if it's a note's.
note_drag_start :: proc(id: string) -> bool {
	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil || !note_has_shape(frame) || !read_design(app.designs, frame) {
		return false
	}

	size := note_size(frame.doc)
	if size == 0 do return false

	key := frame_key(frame.id)
	gesture.node = strings.clone(key, gesture_alloc())
	gesture.start_rect, _ = render.node_world_rect(key)

	note_drag.active = true
	note_drag.frame = frame.id
	note_drag.doc = frame.doc
	note_drag.edited = frame.edited
	note_drag.rev = frame.rev
	note_drag.x = frame.x
	note_drag.y = frame.y
	note_drag.size = size
	note_drag.width = gesture.start_rect[2]
	return true
}

// note_drag_step follows the pointer, and says whether the drag is a note's.
note_drag_step :: proc(mouse: [2]f32) -> bool {
	if !note_drag.active do return false

	frame := find_design(app.designs, note_drag.frame)
	if frame == nil {
		note_drag.active = false
		return true
	}

	size, width := note_drag_shape(mouse)
	if size != note_drag.size || width != note_drag.width {
		context.allocator = swap(&note_drag.mem)
		doc, err := note_shaped(frame, note_drag.doc, size, width)
		if err == "" {
			note_drag.size = size
			note_drag.width = width
			frame.doc = doc
			frame.edited = true
			// No kept view is of a note being dragged.
			frame.rev = -1
			draw_frame(frame, detail = true)
		}
	}

	// The side across from the handle stays where it was.
	rect, _ := render.node_world_rect(gesture.node)
	start := gesture.start_rect
	frame.x = note_drag.x
	frame.y = note_drag.y
	if .Left in gesture.edges do frame.x = start[0] + start[2] - note_drag.width
	if .Top in gesture.edges do frame.y = math.round(start[1] + start[3] - rect[3])
	render.move_frame(gesture.node, frame.x, frame.y)
	return true
}

@(private = "file")
note_drag_shape :: proc(mouse: [2]f32) -> (size, width: f64) {
	edges := gesture.edges
	start := gesture.start_rect
	from := note_size(note_drag.doc)
	dx := f64(mouse.x - gesture.start.x) / render.state.camera.zoom
	dy := f64(mouse.y - gesture.start.y) / render.state.camera.zoom
	if .Left in edges do dx = -dx
	if .Top in edges do dy = -dy

	to_sides := edges & {.Left, .Right}
	if edges & {.Top, .Bottom} == {} {
		wanted := start
		wanted[2] = max(start[2] + dx, from * NOTE_MIN_WIDTH)
		if .Left in edges do wanted[0] = start[0] + start[2] - wanted[2]

		snapped := render.snap_rect(gesture.node, wanted, edges, SNAP_PX)
		return from, max(math.round(snapped[2]), from * NOTE_MIN_WIDTH)
	}

	factor := (start[3] + dy) / max(start[3], 1)
	if to_sides != {} do factor = max(factor, (start[2] + dx) / max(start[2], 1))

	size = clamp(math.round(from * factor), NOTE_MIN_SIZE, NOTE_MAX_SIZE)
	return size, min(math.ceil(start[2] * size / from), design.MAX_FRAME_SIDE)
}

// note_drag_end drops the handle: it saves the note as shown, or puts it back if cancelled.
note_drag_end :: proc(cancelled: bool) -> bool {
	if !note_drag.active do return false

	note_drag.active = false
	_ = render.snap_rect(gesture.node, {}, {}, 0)
	frame := find_design(app.designs, note_drag.frame)
	if frame == nil do return true

	x := frame.x
	y := frame.y
	frame.doc = note_drag.doc
	frame.edited = note_drag.edited
	frame.rev = note_drag.rev
	frame.x = note_drag.x
	frame.y = note_drag.y

	same := note_drag.size == note_size(frame.doc) && note_drag.width == gesture.start_rect[2]
	if cancelled || same {
		draw_frame(frame, detail = true)
		return true
	}

	note_shape_set(frame.id, x, y, note_drag.size, note_drag.width)
	return true
}

note_drag_cancelled :: proc() -> bool {
	return note_drag.active && dui.key_pressed(dui_host.ui, .Escape)
}

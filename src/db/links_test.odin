#+test
package db

import "core:fmt"
import "core:testing"

@(test)
test_frame_links_follow_writes_and_deletes :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	project, page, _ := project_create("p")
	target, _ := frame_insert(page, "Target", 0, 0)
	frame_write(target, "<p>Target</p>")
	note, _ := frame_insert(page, "Note", 0, 0, "note")
	html := fmt.tprintf(`<a href="designobo:%d:%d:%d">x</a>`, project, page, target.id)
	frame_write(note, html)

	linking, err := frame_list_linking(target.id, context.temp_allocator)
	testing.expect_value(t, err, Error.None)
	if testing.expect_value(t, len(linking), 1) {
		testing.expect_value(t, linking[0].frame, note.id)
		testing.expect_value(t, linking[0].name, "Note")
	}
	broken, _ := link_list_broken(page, context.temp_allocator)
	testing.expect_value(t, len(broken), 0)

	// Deleted, the link to it is broken; written back, as undo does, it works again.
	frame_delete(target.id)
	broken, _ = link_list_broken(page, context.temp_allocator)
	testing.expect(t, len(broken) == 1 && broken[0] == {note.id, target.id})
	frame_write(target, "<p>Target</p>")
	broken, _ = link_list_broken(page, context.temp_allocator)
	testing.expect_value(t, len(broken), 0)

	frame_write(note, "<p>No link</p>")
	linking, _ = frame_list_linking(target.id, context.temp_allocator)
	testing.expect_value(t, len(linking), 0)

	frame_write(note, html)
	testing.expect_value(t, frame_delete(note.id), Error.None)
	linking, _ = frame_list_linking(target.id, context.temp_allocator)
	testing.expect_value(t, len(linking), 0)
}

@(test)
test_note_list_text :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	_, page, _ := project_create("p")
	note, _ := frame_insert(page, "Note", 0, 0, "note")
	design, _ := frame_insert(page, "Screen", 0, 0)
	frame_write(design, "<p>Hidden</p>")
	html := `<div data-name="a > b"><p>Éste  <span style="x">Bol</span>d &amp; <a href="designobo:::9">Plan</a></p>
<p>Two<br>lines</p></div>`
	frame_write(note, html)

	texts, err := note_list_text(context.temp_allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(texts), 1)
	testing.expect_value(t, texts[note.id], "éste bold & plan two lines")
}

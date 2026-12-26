#+test
package renderer

import "app:design"
import "base:runtime"
import "core:strings"
import "core:testing"

// Bugs known in the renderer. They fail until the bug is fixed. The numbers are tmp/bugs/BUGS.md's.

@(private = "file")
BUG_FONTS := [4][]u8 {
	#load("../../assets/fonts/InterVariable.ttf"),
	#load("../../assets/fonts/InterVariable-Italic.ttf"),
	#load("../../assets/fonts/NotoColorEmoji-COLRv1.ttf"),
	#load("../../assets/fonts/FunnelDisplay-Variable.ttf"),
}

@(private = "file")
renderer_ready :: proc(t: ^testing.T) -> bool {
	@(static) ready: bool
	if ready {
		// A test that crashed took its thread with it.
		threads_init()
		text_edit_stop()
		return true
	}

	host_init(&own_gpu, BUG_FONTS[:], alone = true)
	host.font_resolve = families_resolve
	ready = testing.expect(t, renderer_init(1200, 900, 2))
	return ready
}

// Starts editing the text of a frame that holds only html, laid out, with the caret at its end.
@(private = "file")
edit_text_of :: proc(t: ^testing.T, html: string) -> bool {
	if !renderer_ready(t) do return false

	styles := make(design.Styles)
	styles["width"] = "400px"
	styles["height"] = "300px"
	doc, _, new_err := design.new_document(1, "Frame", styles)
	testing.expect_value(t, new_err, "")

	into := design.Into {
		parent_id = doc.root.id,
	}
	written, result, write_err := design.insert_html(doc, into, html, nil)
	testing.expect_value(t, write_err, "")
	testing.expect_value(t, len(result.warnings), 0)

	root := Frame_Root {
		id = "1-0",
	}
	layout_one(put_frame(written, root))
	if !testing.expect(t, text_edit_begin("1-1")) do return false

	layout_dirty_frames()
	return testing.expect(t, len(state.text_edit.lines) > 0)
}

@(private = "file")
CUT_TEXT ::
	`<p style="margin: 0; width: 200px; font: 20px Inter; white-space: nowrap; ` +
	`overflow: hidden; text-overflow: ellipsis">One line<br>and another</p>`

@(test)
bug_02_delete_to_line_end_past_the_cut :: proc(t: ^testing.T) {
	context.allocator = runtime.heap_allocator()
	if !edit_text_of(t, CUT_TEXT) do return

	edit := &state.text_edit
	text_edit_delete(.Line_Forward)
	testing.expect_value(t, string(edit.text[:]), "One line\nand another")
}

@(test)
bug_02_delete_to_line_start_past_the_cut :: proc(t: ^testing.T) {
	context.allocator = runtime.heap_allocator()
	if !edit_text_of(t, CUT_TEXT) do return

	edit := &state.text_edit
	text_edit_delete(.Line_Back)
	kept := string(edit.text[:])
	testing.expectf(t, strings.has_prefix(kept, "One line"), "deleting a line left %q", kept)
}

// Where no scheduler runs, as in the css test and the CLI, nothing starts the sweep's count over.
@(test)
bug_19_sweep_ends_after_a_slow_step :: proc(t: ^testing.T) {
	context.allocator = runtime.heap_allocator()
	if !renderer_ready(t) do return

	styles := make(design.Styles)
	doc, _, err := design.new_document(1, "Frame", styles)
	testing.expect_value(t, err, "")
	root := Frame_Root {
		id = "1-0",
	}
	layout_one(put_frame(doc, root))

	testing.expect(t, !sched.on)
	sched.spent_by[unit_sweep] = SWEEP_FRAME_MS + 0.1
	defer sched.spent_by[unit_sweep] = 0

	sweep_start()
	frames := 0
	for frames < 1000 {
		frame_begin()
		frames += 1
		if !state.more_frames do break
	}
	testing.expectf(t, frames < 1000, "still asking for more frames after %d", frames)
}

// An empty inline box with margins beside text that has its own colour: the text has spans, none of
// them in a box, so no glyph has metrics of its own while the text still has a box.
@(test)
empty_inline_box_beside_coloured_text_is_laid_out :: proc(t: ^testing.T) {
	context.allocator = runtime.heap_allocator()
	if !renderer_ready(t) do return

	styles := make(design.Styles)
	styles["width"] = "400px"
	styles["height"] = "300px"
	doc, _, new_err := design.new_document(1, "Frame", styles)
	testing.expect_value(t, new_err, "")

	into := design.Into {
		parent_id = doc.root.id,
	}
	html := `<p>big<a style="margin: 0 15px"></a><b style="color: red">trail</b></p>`
	written, _, write_err := design.insert_html(doc, into, html, nil)
	testing.expect_value(t, write_err, "")

	root := Frame_Root {
		id = "1-0",
	}
	slot := put_frame(written, root)
	layout_one(slot)
	testing.expect_value(t, len(state.frames[slot].lines), 1)
}

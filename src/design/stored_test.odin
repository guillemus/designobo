#+test
#+feature dynamic-literals
package design

import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:testing"

// A stored frame stays readable when what its instances name changes: its component renamed,
// another frame named like it, a prop or slot gone, or the component deleted.
@(test)
test_stored_frame_outlives_its_components :: proc(t: ^testing.T) {
	l := new_lib()
	lib_frame(
		t,
		l,
		60,
		"Button",
		nil,
		`<div data-slot="icon" style="display: flex"></div><span data-prop="label">Go</span>`,
	)

	page := lib_frame(
		t,
		l,
		70,
		"Page",
		nil,
		`<Button label="Save"><svg slot="icon" width="10" height="10"></svg></Button>`,
	)

	s, err := store_frame(page, &l.lib)
	ok_or_fail(t, err)

	testing.expectf(
		t,
		strings.contains(s.html, `of="60-0"`),
		"a stored instance isn't pinned to its component:\n%s",
		s.html,
	)

	read :: proc(t: ^testing.T, s: Stored_Frame, l: ^Test_Lib, what: string) -> Document {
		doc, err := load_stored(s, &l.lib)
		testing.expectf(t, err == "", "after %s the frame can't be read: %s", what, err)
		return doc
	}

	button := l.frames[60]
	button.name = "Primary action"
	l.frames[60] = button
	read(t, s, l, "renaming its component")
	lib_frame(t, l, 80, "Primary action", nil, `<p>other</p>`)
	read(t, s, l, "naming another frame like its component")

	bare, _, _ := new_document(60, "Primary action", S("width", "100px", "height", "40px"))
	l.frames[60] = Component {
		file = 60,
		name = "Primary action",
		doc  = bare,
	}
	read(t, s, l, "its component losing its prop and slot")

	delete_key(&l.frames, 60)
	doc := read(t, s, l, "deleting its component")
	again, serr := store_frame(doc, &l.lib)
	ok_or_fail(t, serr)

	testing.expectf(
		t,
		again.html == s.html || strings.contains(again.html, `label="Save"`),
		"a dangling instance lost what it set:\n%s",
		again.html,
	)
}

@(test)
test_stored_with_file_id_matches_with_file_id :: proc(t: ^testing.T) {
	l := new_lib()
	doc := lib_frame(
		t,
		l,
		60,
		"Card",
		nil,
		`<p data-name="Title">id="60-1" <b>Hi</b></p><div data-name="Box" title='a id="60-2"'></div>`,
	)

	s, err := store_frame(doc, &l.lib)
	ok_or_fail(t, err)
	moved, merr := stored_with_file_id(s, 61)
	ok_or_fail(t, merr)

	read, rerr := load_stored(moved, &l.lib)
	ok_or_fail(t, rerr)
	got, gerr := store_frame(read, &l.lib)
	ok_or_fail(t, gerr)

	want_doc, werr := with_file_id(doc, 61)
	ok_or_fail(t, werr)
	want, serr := store_frame(want_doc, &l.lib)
	ok_or_fail(t, serr)

	testing.expectf(
		t,
		got.html == want.html,
		"the moved stored form reads differently:\n%s\nwant:\n%s",
		got.html,
		want.html,
	)
}

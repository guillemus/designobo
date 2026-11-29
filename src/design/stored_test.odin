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
	test_lib := new_lib()
	lib_frame(
		t,
		test_lib,
		60,
		"Button",
		nil,
		`<div data-slot="icon" style="display: flex"></div><span data-prop="label">Go</span>`,
	)

	page := lib_frame(
		t,
		test_lib,
		70,
		"Page",
		nil,
		`<Button label="Save"><svg slot="icon" width="10" height="10"></svg></Button>`,
	)

	stored, err := store_frame(page, &test_lib.lib)
	ok_or_fail(t, err)

	testing.expectf(
		t,
		strings.contains(stored.html, `of="60-0"`),
		"a stored instance isn't pinned to its component:\n%s",
		stored.html,
	)

	read_after :: proc(
		t: ^testing.T,
		stored: Stored_Frame,
		test_lib: ^Test_Lib,
		change: string,
	) -> Document {
		doc, err := load_stored(stored, &test_lib.lib)
		testing.expectf(t, err == "", "after %s the frame can't be read: %s", change, err)
		return doc
	}

	button := test_lib.frames[60]
	button.name = "Primary action"
	test_lib.frames[60] = button
	read_after(t, stored, test_lib, "renaming its component")

	lib_frame(t, test_lib, 80, "Primary action", nil, `<p>other</p>`)
	read_after(t, stored, test_lib, "naming another frame like its component")

	bare_doc, _, _ := new_document(
		60,
		"Primary action",
		styles_of("width", "100px", "height", "40px"),
	)
	test_lib.frames[60] = Component {
		file = 60,
		name = "Primary action",
		doc  = bare_doc,
	}
	read_after(t, stored, test_lib, "its component losing its prop and slot")

	delete_key(&test_lib.frames, 60)
	doc := read_after(t, stored, test_lib, "deleting its component")
	stored_again, store_err := store_frame(doc, &test_lib.lib)
	ok_or_fail(t, store_err)

	kept_what_it_set :=
		stored_again.html == stored.html || strings.contains(stored_again.html, `label="Save"`)
	testing.expectf(
		t,
		kept_what_it_set,
		"a dangling instance lost what it set:\n%s",
		stored_again.html,
	)
}

@(test)
test_stored_with_file_id_matches_with_file_id :: proc(t: ^testing.T) {
	test_lib := new_lib()
	doc := lib_frame(
		t,
		test_lib,
		60,
		"Card",
		nil,
		`<p data-name="Title">id="60-1" <b>Hi</b></p><div data-name="Box" title='a id="60-2"'></div>`,
	)

	stored, err := store_frame(doc, &test_lib.lib)
	ok_or_fail(t, err)
	moved, move_err := stored_with_file_id(stored, 61)
	ok_or_fail(t, move_err)

	read_doc, read_err := load_stored(moved, &test_lib.lib)
	ok_or_fail(t, read_err)
	got, got_err := store_frame(read_doc, &test_lib.lib)
	ok_or_fail(t, got_err)

	want_doc, want_doc_err := with_file_id(doc, 61)
	ok_or_fail(t, want_doc_err)
	want, want_err := store_frame(want_doc, &test_lib.lib)
	ok_or_fail(t, want_err)

	testing.expectf(
		t,
		got.html == want.html,
		"the moved stored form reads differently:\n%s\nwant:\n%s",
		got.html,
		want.html,
	)
}

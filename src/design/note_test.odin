#+test
package design

import "core:strings"
import "core:testing"

@(test)
test_line_marker :: proc(t: ^testing.T) {
	Case :: struct {
		line:    string,
		length:  int,
		ordered: bool,
		number:  int,
	}
	cases := []Case {
		{"•  Milk", 5, false, 0},
		{"  - Milk", 4, false, 0},
		{"12. Milk", 4, true, 12},
		{"3.14 is pi", 0, false, 0},
		{"-5 degrees", 0, false, 0},
		{"2026. A year", 6, true, 2026},
		{"12345678. Too long", 0, false, 0},
		{"•", 0, false, 0},
		{"Milk", 0, false, 0},
		{"", 0, false, 0},
	}

	for test_case in cases {
		marker := line_marker(test_case.line)
		testing.expectf(
			t,
			marker.length == test_case.length &&
			marker.ordered == test_case.ordered &&
			(marker.number == test_case.number || marker.length == 0),
			"%q: %v",
			test_case.line,
			marker,
		)
	}

	item := "  9.  Milk"
	next := line_marker_text(item, line_marker(item), 10)
	testing.expectf(t, next == "  10.  ", "the next number's marker: %q", next)
}

// Text edited on the canvas keeps formatting its whole text shares, which the node also has.
@(test)
test_edit_text_keeps_shared_format :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<p data-name="Bold" data-lists style="font: 400 20px Inter"><b>All bold</b></p>`,
	)

	id := id_named(t, doc, "Bold")
	text := text_named(t, doc, "Bold")
	testing.expect(t, text.lists, "data-lists wasn't read")
	testing.expect(t, text.font_weight == 700, "the shared format isn't the node's")
	testing.expect(t, text_base(text).font_weight == 400, "the base has the shared format")

	formats := text_formats(text)
	testing.expect(t, len(formats) == 1 && formats[0].font_weight == 700, "text_formats")

	span := formats[0]
	span.text = "Still bold"
	next, err := edit_text(doc, id, "All bold", "Still bold", {span}, true)
	ok_or_fail(t, err)

	next = stored_again(t, next)
	out := must_html(t, next, id)
	testing.expectf(t, strings.contains(out, "700") || strings.contains(out, "<b>"), "%s", out)
	testing.expectf(t, strings.contains(out, "data-lists"), "%s", out)
	testing.expect(t, text_named(t, next, "Bold").font_weight == 700, "the format was lost")

	// Part of it made plain again, neighbours of one format joined.
	plain: Span
	plain.text = "Still "
	bold_a := span
	bold_a.text = "bo"
	bold_b := span
	bold_b.text = "ld"
	next, err = edit_text(next, id, "Still bold", "Still bold", {plain, bold_a, bold_b}, true)
	ok_or_fail(t, err)
	edited := text_named(t, stored_again(t, next), "Bold")
	testing.expectf(t, len(edited.spans) == 2, "%v", edited.spans)
	testing.expect(t, edited.font_weight == 400, "the node kept the format of a part")
}

// A link's address survives reading, editing the text around it and writing.
@(test)
test_links_survive_edits :: proc(t: ^testing.T) {
	src := `<p data-name="Line">See <a href="designobo:1:2:3?a=1&amp;b=2" style="color: #4078e8; text-decoration: underline">the plan</a> or <a href="https://x.dev">x</a></p>`
	doc, _ := write_into(t, new_doc(t), "5-0", src)

	id := id_named(t, doc, "Line")
	text := text_named(t, doc, "Line")
	testing.expectf(t, len(text.spans) == 4, "spans: %v", text.spans)
	testing.expect_value(t, text_link(text, 0), "")
	testing.expect_value(t, text_link(text, 1), "designobo:1:2:3?a=1&b=2")
	testing.expect_value(t, text_link(text, 3), "https://x.dev")

	made := link_span(Span{text = "the plan"}, "designobo:1:2:3?a=1&b=2")
	testing.expectf(t, same_format(text.spans[1], made), "%v isn't %v", text.spans[1], made)
	testing.expect(
		t,
		link_span(made, "") == Span{text = "the plan"},
		"a link unlinked keeps its look",
	)

	spans := text_formats(text)
	for &span, i in spans {
		span.text = text.spans[i].text
	}
	spans[0].text = "Read "
	next, err := edit_text(doc, id, plain_text(text), "Read the plan or x", spans, true)
	ok_or_fail(t, err)

	out := must_html(t, stored_again(t, next), id)
	for want in ([]string{`Read <a href="designobo:1:2:3?a=1&amp;b=2" style="color: #4078e8; text-decoration: underline">the plan</a> or `, `<a href="https://x.dev">x</a>`}) {
		testing.expectf(t, strings.contains(out, want), "%s\nhas no %s", out, want)
	}
}

// All of a text can be one link, inside its element or around it.
@(test)
test_whole_text_links :: proc(t: ^testing.T) {
	src := `<p data-name="In"><a href="https://in.dev" style="color: #4078e8">All</a></p><a data-name="Own" href="https://own.dev" style="display: block">Own</a><a href="https://box.dev" style="display: flex"><p data-name="Boxed">Boxed</p></a><a data-name="Empty" href="" style="display: block">Empty</a>`
	doc, _ := write_into(t, new_doc(t), "5-0", src)

	Case :: struct {
		name, link: string,
	}
	cases := []Case {
		{"In", "https://in.dev"},
		{"Own", "https://own.dev"},
		{"Boxed", "https://box.dev"},
		{"Empty", ""},
	}
	for test_case in cases {
		text := text_named(t, doc, test_case.name)
		testing.expectf(t, text_link(text, 0) == test_case.link, "%s", test_case.name)

		// Edited, it's still one link and not one in another.
		spans := text_formats(text)
		spans[0].text = "New"
		next, err := edit_text(doc, text.id, plain_text(text), "New", spans, true)
		ok_or_fail(t, err)
		next = stored_again(t, next)
		edited, _ := tree_find(index_tree(&next), text.id)
		edited_text := edited.node.(^Text)
		testing.expectf(
			t,
			plain_text(edited_text) == "New" && text_link(edited_text, 0) == test_case.link,
			"%s edited: %q %q",
			test_case.name,
			plain_text(edited_text),
			text_link(edited_text, 0),
		)
	}
}

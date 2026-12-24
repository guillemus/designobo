#+test
package design

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// Bugs known in the design engine, each with the smallest input that shows it. They fail until the
// bug is fixed. The numbers are tmp/bugs/BUGS.md's, and the ones called quirk are from quirks.md.

@(private = "file")
BUG_ROOT :: `<div id="5-0" data-name="Test" style="width: 800px; height: 600px">`

@(private = "file")
load_html :: proc(
	t: ^testing.T,
	html: string,
	lib: ^Library = nil,
	loc := #caller_location,
) -> Document {
	source := strings.concatenate({BUG_ROOT, html, "</div>"})
	doc, _, err := load_source(source, 100, lib)
	ok_or_fail(t, err, loc)
	return doc
}

@(test)
bug_04_table_with_another_display :: proc(t: ^testing.T) {
	doc := new_doc(t)
	table :: `<table style="display: block"><tr><td>x</td></tr></table>`

	_, result, err := insert_html(doc, Into{parent_id = doc.root.id}, table, nil)
	testing.expect_value(t, err, "")
	testing.expect(t, len(result.warnings) > 0, "nothing said the table can't be shown so")
}

@(test)
bug_05_detach_table_without_tbody :: proc(t: ^testing.T) {
	test_lib := new_lib()
	lib_frame(
		t,
		test_lib,
		40,
		"Prices",
		nil,
		`<table data-name="list"><tr><td>x</td></tr></table>`,
	)
	screen := lib_frame(t, test_lib, 41, "Screen", nil, `<Prices data-name="prices"/>`)

	detached, err := detach(screen, id_named(t, screen, "prices"), &test_lib.lib)
	ok_or_fail(t, err)
	text_with(t, detached.doc, "x")
}

@(test)
bug_06_detach_lucide_icon :: proc(t: ^testing.T) {
	test_lib := new_lib()
	lib_frame(
		t,
		test_lib,
		40,
		"Next",
		nil,
		`<div data-name="holder"><i data-lucide="arrow-right"></i></div><p>after</p>`,
	)
	screen := lib_frame(t, test_lib, 41, "Screen", nil, `<Next data-name="next"/>`)

	detached, err := detach(screen, id_named(t, screen, "next"), &test_lib.lib)
	ok_or_fail(t, err)
	written := strings.contains(detached.doc.source, `data-lucide="arrow-right"></i></div>`)
	testing.expectf(t, written, "the icon was written as:\n%s", detached.doc.source)
}

// A table shown as anything but a table has the row group the parser adds as a layer, with an id
// but nothing in the source.
@(private = "file")
ADDED_GROUP :: `<table id="5-1" style="display: block"><tr id="5-2"><td id="5-3">x</td></tr></table>`

@(private = "file")
added_group :: proc(t: ^testing.T, doc: Document) -> string {
	table := find_node(doc.root, "5-1").(^Box)
	group := base_of(table.children[0])
	testing.expect_value(t, group.at.start, group.at.end)
	return group.id
}

@(test)
bug_07_style_an_added_row_group :: proc(t: ^testing.T) {
	doc := load_html(t, ADDED_GROUP)
	group := added_group(t, doc)

	_, _, err := update_styles(doc, {group}, styles_of("color", "red"))
	testing.expectf(t, err != "", "%s has no element, yet it took a style", group)
}

@(test)
bug_07_rename_an_added_row_group :: proc(t: ^testing.T) {
	doc := load_html(t, ADDED_GROUP)
	group := added_group(t, doc)

	_, err := rename(doc, group, "Rows")
	testing.expectf(t, err != "", "%s has no element, yet it took a name", group)
}

@(test)
bug_07_duplicate_a_table_with_an_added_row_group :: proc(t: ^testing.T) {
	doc := load_html(t, ADDED_GROUP)

	_, _, err := duplicate_to(doc, doc, "5-1", After_Node{"5-1"})
	testing.expectf(t, strings.contains(err, "go in a table"), "%s", err)
}

@(test)
bug_08_colour_literals_of_text_that_shrinks_lowercased :: proc(t: ^testing.T) {
	// The Kelvin sign is 3 bytes, its lowercase k is 1.
	found := colour_literals(
		"font-family: \u212a\u212a\u212a; color: #ff0000",
		context.temp_allocator,
	)
	testing.expectf(t, slice.equal(found, []string{"#ff0000"}), "found %q", found)
}

@(test)
bug_08_colour_literals_of_text_that_grows_lowercased :: proc(t: ^testing.T) {
	// Ⱥ is 2 bytes, its lowercase ⱥ is 3.
	found := colour_literals("font-family: ȺȺȺ; color: #ff0000", context.temp_allocator)
	testing.expectf(t, slice.equal(found, []string{"#ff0000"}), "found %q", found)
}

@(private = "file")
QUOTED_FONT :: `<p id="5-1" style="font-family: &quot;Inter&quot;; color: #f00">x</p>`

@(test)
bug_11_remove_a_quoted_font :: proc(t: ^testing.T) {
	doc := load_html(t, QUOTED_FONT)
	styled, _ := must_style(t, doc, {"5-1"}, styles_of("font-family", ""))
	testing.expectf(
		t,
		!strings.contains(styled.source, "Inter"),
		"removing the font left:\n%s",
		styled.source,
	)
}

@(test)
bug_11_set_a_color_beside_a_quoted_font :: proc(t: ^testing.T) {
	doc := load_html(t, QUOTED_FONT)
	styled, _ := must_style(t, doc, {"5-1"}, styles_of("color", "#0000ff"))

	text := text_with(t, styled, "x")
	blue := Color{0, 0, 255, 255}
	testing.expectf(
		t,
		text.typography.color == blue && text.typography.font_family == "Inter",
		"the text is %v in %q:\n%s",
		text.typography.color,
		text.typography.font_family,
		styled.source,
	)
}

@(test)
bug_13_two_spellings_of_a_property :: proc(t: ^testing.T) {
	doc := load_html(t, `<div id="5-1" style="border: 1px solid #000">x</div>`)

	styles := styles_of("border-color", "#ff0000", "borderColor", "#0000ff")
	_, _, err := update_styles(doc, {"5-1"}, styles)
	testing.expectf(t, strings.contains(err, "border-color is set twice"), "the error is %q", err)
}

@(test)
bug_15_component_in_an_inline_box :: proc(t: ^testing.T) {
	test_lib := new_lib()
	lib_frame(t, test_lib, 40, "Card", nil, `<p>inside</p>`)
	screen := lib_frame(
		t,
		test_lib,
		41,
		"Screen",
		nil,
		`<p>a <span style="display: inline-block"><Card/></span></p>`,
	)

	expanded := expand_lib(screen, test_lib)
	for visited in all_nodes(expanded.root) {
		instance, is_instance := visited.node.(^Instance)
		if is_instance {
			testing.expectf(t, false, "%s is still an instance once expanded", instance.id)
		}
	}
}

@(test)
bug_17_control_type_outlives_the_parse :: proc(t: ^testing.T) {
	doc := load_html(t, `<input id="5-1" type="checkbox" checked>`)
	free_all(context.temp_allocator)
	_ = strings.repeat("#", 64 * 1024, context.temp_allocator)

	node := find_node(doc.root, "5-1")
	type := node.(^Box).control.type
	testing.expectf(t, type == "checkbox", "the input's type became %q", type)
}

@(test)
bug_18_instances_of_a_field_keep_their_own_color :: proc(t: ^testing.T) {
	test_lib := new_lib()
	lib_frame(t, test_lib, 40, "Field", nil, `<select><option>One</option></select>`)
	component := test_lib.frames[40].doc

	spacing_before := control_spacing(component)
	screen := lib_frame(
		t,
		test_lib,
		41,
		"Screen",
		nil,
		`<div style="letter-spacing: 3px"><Field data-name="wide"/></div><div style="letter-spacing: 9px"><Field data-name="wider"/></div>`,
	)
	expanded := expand_lib(screen, test_lib)

	controls := make([dynamic]^Control)
	for visited in all_nodes(expanded.root) {
		box, is_box := visited.node.(^Box)
		if is_box && box.control != nil do append(&controls, box.control)
	}
	if !testing.expect_value(t, len(controls), 2) do return

	testing.expect(t, controls[0] != controls[1], "both instances draw from one Control")
	testing.expect_value(t, controls[0].typography.letter_spacing, 3)
	testing.expect_value(t, controls[1].typography.letter_spacing, 9)
	testing.expectf(
		t,
		control_spacing(component) == spacing_before,
		"expanding a screen changed its component: %s, was %s",
		control_spacing(component),
		spacing_before,
	)
}

@(private = "file")
control_spacing :: proc(doc: Document) -> string {
	for visited in all_nodes(doc.root) {
		box, is_box := visited.node.(^Box)
		if is_box && box.control != nil {
			return fmt.aprintf("letter-spacing %v", box.control.typography.letter_spacing)
		}
	}
	return "no control"
}

@(test)
quirk_root_styles_apply_in_the_order_written :: proc(t: ^testing.T) {
	source :: `<div id="5-0" data-name="Test" style="width: 800px; height: 600px; border-color: #ff0000; border: 1px solid #0000ff"></div>`
	doc, _, err := load_source(source, 1, nil)
	ok_or_fail(t, err)

	stroke, has_stroke := doc.root.stroke.?
	if !testing.expect(t, has_stroke) do return
	testing.expect_value(t, stroke.color, Color{0, 0, 255, 255})
}

@(test)
quirk_card_and_frame_read_the_same_size :: proc(t: ^testing.T) {
	source :: `<div id="5-0" data-name="Test" data-width="800px" data-height="600px"></div>`
	doc, _, err := load_source(source, 1, nil)
	ok_or_fail(t, err)

	card_w, card_h, _ := frame_card(source)
	testing.expect_value(t, doc.root.w.px, card_w)
	testing.expect_value(t, doc.root.h.px, card_h)
}

@(test)
quirk_auto_flow_row_undoes_column :: proc(t: ^testing.T) {
	grid :: `<div id="5-1" style="display: grid; grid-auto-flow: column; grid-auto-flow: row; grid-template-columns: 1fr 1fr"><p>a</p><p>b</p></div>`
	plain :: `<div id="5-1" style="display: grid; grid-auto-flow: row; grid-template-columns: 1fr 1fr"><p>a</p><p>b</p></div>`
	got := find_node(load_html(t, grid).root, "5-1").(^Box).grid
	want := find_node(load_html(t, plain).root, "5-1").(^Box).grid
	testing.expect_value(t, fmt.tprint(got), fmt.tprint(want))
}

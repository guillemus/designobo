#+test
#+feature dynamic-literals
package design

import "core:fmt"
import "core:reflect"
import "core:slice"
import "core:strings"
import "core:testing"

// Components: frames placed as instances by name, with props and slots.

GREEN :: Color{0, 255, 0, 255}

solid_color :: proc(fill: Fill) -> (Color, bool) {
	solid, ok := fill.(Solid)
	return solid.color, ok
}

expand_lib :: proc(doc: Document, test_lib: ^Test_Lib) -> Document {
	return expand_frame(doc, &test_lib.lib)
}

insert_into :: proc(
	t: ^testing.T,
	doc: Document,
	src: string,
	lib: ^Library = nil,
	loc := #caller_location,
) -> (
	Document,
	Write_Result,
) {
	return write_into(t, doc, doc.root.id, src, lib, loc)
}

must_style :: proc(
	t: ^testing.T,
	doc: Document,
	ids: []string,
	styles: Styles,
	loc := #caller_location,
) -> (
	Document,
	Style_Result,
) {
	styled, result, err := update_styles(doc, ids, styles)
	ok_or_fail(t, err, loc)

	return styled, result
}

@(test)
test_instance_prop_shows_instance :: proc(t: ^testing.T) {
	test_lib := new_lib()
	lib_frame(t, test_lib, 40, "Badge", nil, `<span data-prop="label">New</span>`)
	lib_frame(
		t,
		test_lib,
		41,
		"Project card",
		nil,
		`<p>Title</p><Badge data-prop="private" hidden label="Private"/>`,
	)
	screen := lib_frame(t, test_lib, 42, "Screen", nil, `<ProjectCard private/>`)

	expanded := expand_lib(screen, test_lib)
	text_named(t, expanded, "Private")

	for visited in all_nodes(expanded.root) {
		text, is_text := visited.node.(^Text)
		if is_text && text.text == "true" {
			testing.fail_now(t, "a show/hide prop on an instance became its text")
		}
	}
}

@(test)
test_no_background_is_transparent :: proc(t: ^testing.T) {
	test_lib := new_lib()
	part := lib_frame(
		t,
		test_lib,
		72,
		"Empty note",
		nil,
		`<span data-name="label">Nothing yet</span>`,
	)
	testing.expectf(
		t,
		part.root.fill == nil,
		"a frame with no background has fill %v",
		part.root.fill,
	)

	screen := lib_frame(t, test_lib, 73, "Screen", nil, `<EmptyNote data-name="note"/>`)
	expanded := expand_lib(screen, test_lib)
	note := box_named(t, expanded, "note")
	testing.expectf(
		t,
		note.fill == nil,
		"an instance of a component with no background has fill %v",
		note.fill,
	)
}

@(test)
test_instance_tag_styles_its_root :: proc(t: ^testing.T) {
	test_lib := new_lib()
	lib_frame(
		t,
		test_lib,
		70,
		"Settings row",
		styles_of("background", "#ffffff", "border-bottom", "1px solid #000000"),
		`<span data-name="label">Name</span>`,
	)

	screen := lib_frame(
		t,
		test_lib,
		71,
		"Screen",
		nil,
		`<SettingsRow data-name="row" style="border-bottom: 0; background: #ff0000; width: 200px"/>`,
	)

	expanded := expand_lib(screen, test_lib)
	row := box_named(t, expanded, "row")
	fill, _ := solid_color(row.fill)

	testing.expectf(
		t,
		fill == RED && row.stroke == nil && row.w == fixed(200),
		"row = fill %v stroke %v width %v, want red, no border, 200px",
		row.fill,
		row.stroke,
		row.w,
	)

	html := must_html(t, screen, screen.root.id, &test_lib.lib)
	root_styles_on_tag :=
		strings.contains(html, "background: #ff0000") &&
		strings.contains(html, "border-bottom: 0") &&
		strings.count(html, "#ff0000") == 1
	testing.expectf(
		t,
		root_styles_on_tag,
		"get_html doesn't write the root styles on the tag:\n%s",
		html,
	)

	row_id := id_named(t, screen, "row")
	replacement := fmt.tprintf(`<SettingsRow id="%s" data-name="row"/>`, row_id)
	err: string
	screen, _, err = replace_html(screen, row_id, replacement, &test_lib.lib)
	ok_or_fail(t, err)

	expanded = expand_lib(screen, test_lib)
	replaced_row := box_named(t, expanded, "row")
	fill, _ = solid_color(replaced_row.fill)
	testing.expectf(
		t,
		fill == WHITE,
		"a style removed from the tag still styles the root: %v",
		fill,
	)
}

plain_frame :: proc(
	t: ^testing.T,
	test_lib: ^Test_Lib,
	file: i64,
	name: string,
	src: string,
) -> Document {
	doc, _, err := new_document(file, name, styles_of("width", "400px", "height", "100px"))
	ok_or_fail(t, err)

	doc, _ = insert_into(t, doc, src, &test_lib.lib)
	test_lib.frames[file] = Component {
		file = file,
		name = name,
		doc  = doc,
	}

	return doc
}

@(test)
test_slot_content_inherits_from_the_slot :: proc(t: ^testing.T) {
	test_lib := new_lib()
	plain_frame(t, test_lib, 80, "Icon button", `<div data-slot style="padding: 4px"></div>`)
	plain_frame(
		t,
		test_lib,
		81,
		"Toolbar",
		`<div style="color: #aaaaaa"><div data-slot="actions" style="display: flex"></div></div>`,
	)

	icon :: `<svg data-name="%s" %s width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor"><path d="M4 12h16"/></svg>`
	plain_icon := fmt.tprintf(icon, "plain", "")
	red_icon := fmt.tprintf(icon, "red", `style="color: #ff0000"`)
	screen_src := fmt.tprintf(
		`<Toolbar><IconButton slot="actions">%s%s</IconButton><p slot="actions">Label</p></Toolbar>`,
		plain_icon,
		red_icon,
	)
	screen := plain_frame(t, test_lib, 82, "Screen", screen_src)

	expanded := expand_lib(screen, test_lib)
	want := Color{0xaa, 0xaa, 0xaa, 255}
	plain := node_named(t, expanded, "plain").(^SVG)

	testing.expectf(
		t,
		plain.color == want,
		"the icon in the slot draws in %v, want the toolbar's %v",
		plain.color,
		want,
	)

	red := node_named(t, expanded, "red").(^SVG)
	testing.expectf(t, red.color == RED, "an icon's own color = %v, want red", red.color)

	text := text_with(t, expanded, "Label")
	testing.expectf(t, text.color == want, "text in the slot is %v, want %v", text.color, want)

	plain_frame(t, test_lib, 83, "Badge", `<span>New</span>`)
	placed := plain_frame(
		t,
		test_lib,
		84,
		"Placed",
		`<div style="color: #00ff00; font-size: 12px"><Badge/></div>`,
	)
	expanded_placed := expand_lib(placed, test_lib)
	text = text_with(t, expanded_placed, "New")

	testing.expectf(
		t,
		text.color == GREEN && text.font_size == 12,
		"an instance's text is %v %vpx, want what its place passes down: green, 12px",
		text.color,
		text.font_size,
	)
}

// flex: 2 beside flex: 1 keeps its weight through storage and back to HTML.
@(test)
test_flex_grow_weights :: proc(t: ^testing.T) {
	doc, _ := insert_into(
		t,
		new_doc(t),
		`<div style="display: flex; height: 40px"><div style="flex: 2; background: red"></div><div style="flex: 1; background: blue"></div></div>`,
	)

	back := stored_again(t, doc)
	html := must_html(t, back, back.root.id)
	testing.expectf(
		t,
		strings.contains(html, "flex: 2") && strings.contains(html, "flex: 1"),
		"the HTML lost the weights:\n%s",
		html,
	)
}

// An agent that passes true to a text prop means to show it, and would get the word "true".
@(test)
test_text_prop_true_warns :: proc(t: ^testing.T) {
	badge, _ := insert_into(t, new_doc(t), `<p data-prop="label">New</p>`)

	test_lib := new_lib()
	test_lib.frames[85] = Component {
		file = 85,
		name = "Badge",
		doc  = badge,
	}

	host, _, err := new_document(86, "Host", styles_of("width", "400px", "height", "100px"))
	ok_or_fail(t, err)
	_, result := insert_into(t, host, `<Badge label="true"/>`, &test_lib.lib)

	warned := slice.any_of_proc(result.warnings[:], proc(warning: Warning) -> bool {
		return strings.contains(warning.problem, "the word true")
	})
	testing.expectf(
		t,
		warned,
		"no warning for label=\"true\":\n%s",
		warning_lines(result.warnings[:]),
	)
}

// A border with a style and colour but no width yet keeps them, so a later style can give it a
// width, as CSS does.
@(test)
test_border_width_widens_zero_border :: proc(t: ^testing.T) {
	doc := new_doc(t)
	doc, _ = must_style(t, doc, {doc.root.id}, styles_of("border", "0 solid #ef4444"))
	doc, _ = must_style(t, doc, {doc.root.id}, styles_of("border-width", "2px"))

	stroke, has_stroke := doc.root.stroke.?
	width_is_2px := stroke.width == (Sides{2, 2, 2, 2})
	color_is_red := stroke.color == (Color{0xef, 0x44, 0x44, 255})
	testing.expectf(
		t,
		has_stroke && width_is_2px && color_is_red,
		"the border is %v, want 2px solid #ef4444",
		stroke,
	)
}

// display: none writes a hidden layer, as CSS lays it out without it, and another display shows
// it as it was; update_styles hides with display: none too.
@(test)
test_display_none_hides :: proc(t: ^testing.T) {
	doc, result := insert_into(
		t,
		new_doc(t),
		`<div data-name="Menu" style="display: none; flex-direction: column; gap: 4px; padding: 8px"><p>Edit</p></div><p data-name="Label">Open</p>`,
	)
	expect_warnings(t, result.warnings[:], nil)

	menu := box_named(t, doc, "Menu")
	if !menu.hidden || menu.padding != (Sides{8, 8, 8, 8}) {
		testing.fail_now(
			t,
			fmt.tprintf(
				"menu is hidden=%v padding %v, want a hidden box that keeps its styles",
				menu.hidden,
				menu.padding,
			),
		)
	}

	label_id := id_named(t, doc, "Label")
	shown, _ := must_style(t, doc, {menu.id}, styles_of("display", "flex"))
	shown, _ = must_style(t, shown, {label_id}, styles_of("display", "none"))

	shown_menu := base_of(node_named(t, shown, "Menu"))
	shown_label := base_of(node_named(t, shown, "Label"))
	testing.expect(
		t,
		!shown_menu.hidden && shown_label.hidden,
		"display: flex should show the menu and display: none hide the label",
	)

	layout := box_named(t, shown, "Menu").layout
	testing.expectf(
		t,
		layout == .Column,
		"showing the menu made it layout %v, want the column it was",
		layout,
	)

	html := must_html(t, shown, menu.id)
	menu_is_flex := strings.contains(html, "display: flex") && !strings.contains(html, "hidden")
	testing.expectf(t, menu_is_flex, "the menu reads\n%s", html)
}

// A component's root clips its instances only when written overflow: hidden, as a browser draws
// the same HTML, so a child's shadow, focus ring or badge can sit outside it; its own card still
// clips.
@(test)
test_component_root_clips_only_when_written :: proc(t: ^testing.T) {
	test_lib := new_lib()
	field := lib_frame(
		t,
		test_lib,
		60,
		"Field",
		styles_of("width", "120px", "height", "32px", "position", "relative"),
		`<div data-name="Ring" style="position: absolute; top: -4px; left: -4px; right: -4px; bottom: -4px; border: 2px solid #2563eb"></div>`,
	)

	visible := lib_frame(
		t,
		test_lib,
		61,
		"Visible",
		styles_of("width", "120px", "height", "32px", "overflow", "visible"),
		`<p>x</p>`,
	)
	clipped := lib_frame(
		t,
		test_lib,
		62,
		"Clipped",
		styles_of("width", "120px", "height", "32px", "overflow", "hidden"),
		`<p>x</p>`,
	)
	screen := lib_frame(
		t,
		test_lib,
		63,
		"Screen",
		nil,
		`<Field data-name="a"/><Visible data-name="b"/><Clipped data-name="c"/>`,
	)

	testing.expect(t, !field.root.clip, "a root without overflow clips")
	testing.expect(t, !visible.root.clip, "a root written overflow: visible clips")
	testing.expect(t, clipped.root.clip, "a root written overflow: hidden does not clip")

	field_html := must_html(t, field, field.root.id)
	testing.expectf(
		t,
		!strings.contains(field_html, "overflow"),
		"get_html wrote an overflow the root does not have:\n%s",
		field_html,
	)

	clipped_html := must_html(t, clipped, clipped.root.id)
	testing.expectf(
		t,
		strings.contains(clipped_html, "overflow: hidden"),
		"get_html lost overflow: hidden:\n%s",
		clipped_html,
	)

	testing.expect(
		t,
		!stored_again(t, field).root.clip,
		"a root without overflow clips after storage",
	)
	testing.expect(
		t,
		stored_again(t, clipped).root.clip,
		"overflow: hidden did not survive storage",
	)

	expanded := expand_lib(screen, test_lib)
	testing.expect(t, !box_named(t, expanded, "a").clip, "the field's instance clips its ring")
	testing.expect(t, !box_named(t, expanded, "b").clip, "an overflow: visible instance clips")
	testing.expect(
		t,
		box_named(t, expanded, "c").clip,
		"an overflow: hidden instance stopped clipping",
	)
}

@(test)
test_instance_overflow_visible_unclips :: proc(t: ^testing.T) {
	test_lib := new_lib()
	lib_frame(
		t,
		test_lib,
		64,
		"Clipped",
		styles_of("width", "120px", "height", "32px", "overflow", "hidden"),
		`<p>x</p>`,
	)
	screen := lib_frame(
		t,
		test_lib,
		65,
		"Screen",
		nil,
		`<Clipped data-name="open" style="overflow: visible"/><Clipped data-name="both" style="overflow-x: visible; overflow-y: visible"/><Clipped data-name="half" style="overflow-y: visible"/><div data-name="plain" style="overflow: hidden; overflow: visible"></div>`,
	)

	expanded := expand_lib(screen, test_lib)
	testing.expect(
		t,
		!box_named(t, expanded, "open").clip,
		"overflow: visible on the instance still clips",
	)
	testing.expect(
		t,
		!box_named(t, expanded, "both").clip,
		"overflow-x and overflow-y visible on the instance still clip",
	)
	testing.expect(t, box_named(t, expanded, "half").clip, "overflow-x: hidden stopped clipping")
	testing.expect(
		t,
		!box_named(t, expanded, "plain").clip,
		"a later overflow: visible still clips",
	)
}

// A text with padding is a box around a text; colour and size set on that box reach its text,
// however the text got there and whatever it set itself.
@(test)
test_text_box_takes_text_styles :: proc(t: ^testing.T) {
	doc, _ := insert_into(
		t,
		new_doc(t),
		`<span data-name="Chip" style="padding: 4px 8px; background: #eee; color: #111">New</span><p data-name="Tag" style="color: #222">Old</p>`,
	)

	chip := box_named(t, doc, "Chip")
	chip_id := chip.id
	chip_text := chip.children[0].(^Text)
	doc, _ = must_style(t, doc, {chip_text.id}, styles_of("color", "#333"))

	tag_id := id_named(t, doc, "Tag")
	doc, _ = must_style(t, doc, {tag_id}, styles_of("padding", "2px"))

	for id in ([]string{chip_id, tag_id}) {
		doc, _ = must_style(t, doc, {id}, styles_of("color", "#ff0000", "font-size", "20px"))

		tree := index_tree(&doc)
		found, err := tree_find(tree, id)
		ok_or_fail(t, err)

		text_box := found.node.(^Box)
		text := text_box.children[0].(^Text)
		testing.expectf(
			t,
			color_hex(text.color) == "#ff0000" && text.font_size == 20,
			"the text in %s is %s at %vpx, want #ff0000 at 20px",
			id,
			color_hex(text.color),
			text.font_size,
		)
	}
}

@(test)
test_hug_component :: proc(t: ^testing.T) {
	test_lib := new_lib()
	badge := lib_frame(
		t,
		test_lib,
		30,
		"Badge",
		styles_of("width", "fit-content", "padding", "4px 8px"),
		`<span>New</span>`,
	)

	screen := lib_frame(
		t,
		test_lib,
		31,
		"Screen",
		nil,
		`<Badge data-name="hugs"/><Badge data-name="sized" style="width: 200px"/>`,
	)

	expanded := expand_lib(screen, test_lib)
	hugs := base_of(node_named(t, expanded, "hugs"))
	testing.expectf(
		t,
		hugs.w.mode == .Hug,
		"an instance of a fit-content frame has width %v, want hug",
		hugs.w,
	)

	sized_width := base_of(node_named(t, expanded, "sized")).w
	testing.expectf(
		t,
		sized_width == fixed(200),
		"an instance that sets its width has %v, want 200px",
		sized_width,
	)
	testing.expectf(t, hugs.h == fixed(300), "height = %v, want the frame's 300px", hugs.h)

	html := must_html(t, badge, badge.root.id, &test_lib.lib)
	decoded := stored_again(t, badge, &test_lib.lib)
	testing.expectf(
		t,
		decoded.hug_w && strings.contains(html, "width: fit-content"),
		"the frame doesn't keep fit-content (decoded %v):\n%s",
		decoded.hug_w,
		html,
	)
}

@(test)
test_digit_names_get_an_n_tag :: proc(t: ^testing.T) {
	testing.expect_value(t, component_tag("2 · Check email"), "N2CheckEmail")
	testing.expect_value(t, component_tag("Check email"), "CheckEmail")
	testing.expect_value(
		t,
		component_key("N2CheckEmail", context.temp_allocator),
		component_key("2 · Check email", context.temp_allocator),
	)
	testing.expect_value(t, component_key("Nav", context.temp_allocator), "nav")
}

@(test)
test_detach_keeps_absolute_layers_in_place :: proc(t: ^testing.T) {
	test_lib := new_lib()
	lib_frame(
		t,
		test_lib,
		80,
		"Stack",
		nil,
		`<div data-name="Dot" style="position: absolute; left: 0; top: 0; width: 8px; height: 8px"></div>`,
	)
	lib_frame(t, test_lib, 81, "Card", nil, `<div data-name="Body" data-slot="body"></div>`)
	screen := lib_frame(
		t,
		test_lib,
		82,
		"Screen",
		nil,
		`<Stack data-name="stack"/><Card><div slot="body" data-name="Pin" style="position: absolute; left: 0; top: 0; width: 8px; height: 8px"></div></Card>`,
	)

	for name in ([?]string{"stack", "Card"}) {
		instance := base_of(node_named(t, screen, name))
		detached, err := detach(screen, instance.id, &test_lib.lib)
		ok_or_fail(t, err)
		screen = stored_again(t, detached.doc, &test_lib.lib)
	}

	testing.expect_value(t, len(box_named(t, screen, "stack").children), 1)
	testing.expect_value(t, box_named(t, screen, "stack").positioning, Positioning.Relative)
	testing.expect_value(t, len(box_named(t, screen, "Body").children), 1)
	testing.expect_value(t, box_named(t, screen, "Body").positioning, Positioning.Relative)
}

@(test)
test_detach_keeps_a_column_without_display :: proc(t: ^testing.T) {
	test_lib := new_lib()
	lib_frame(t, test_lib, 85, "Stack", nil, `<p>a</p><p>b</p>`)
	stored := `<div id="85-0" data-name="Stack" style="width: 90px; height: 60px; gap: 8px"><p id="85-1">a</p><p id="85-2">b</p></div>`
	stack, _, load_err := load_source(stored, 3, &test_lib.lib, false)
	ok_or_fail(t, load_err)
	component := test_lib.frames[85]
	component.doc = stack
	test_lib.frames[85] = component
	screen := lib_frame(t, test_lib, 86, "Screen", nil, `<Stack data-name="stack"/>`)
	placed := expand_lib(screen, test_lib).root.children[0].(^Box)

	detached, err := detach(screen, id_named(t, screen, "stack"), &test_lib.lib)
	ok_or_fail(t, err)
	box := box_named(t, detached.doc, "stack")
	testing.expect_value(t, box.gap, 8)
	testing.expect_value(t, box.gap, placed.gap)
	testing.expect_value(t, box.layout, placed.layout)
	testing.expect_value(t, len(box.children), len(placed.children))
}

@(test)
test_detach_keeps_icons :: proc(t: ^testing.T) {
	test_lib := new_lib()
	lib_frame(
		t,
		test_lib,
		83,
		"Next",
		nil,
		`<div data-name="holder"><i data-lucide="arrow-right"></i></div><p>after</p>`,
	)
	screen := lib_frame(t, test_lib, 84, "Screen", nil, `<Next data-name="next"/>`)

	detached, err := detach(screen, id_named(t, screen, "next"), &test_lib.lib)
	ok_or_fail(t, err)

	source := detached.doc.source
	testing.expectf(
		t,
		strings.contains(source, `data-lucide="arrow-right"></i></div>`),
		"%s",
		source,
	)
	testing.expectf(t, strings.contains(source, `after</p>`), "%s", source)
}

@(test)
test_components_placed_alike_stay_apart :: proc(t: ^testing.T) {
	test_lib := new_lib()
	lib_frame(
		t,
		test_lib,
		40,
		"Tag",
		nil,
		`<div data-name="Row" style="display: flex; min-width: 128px"><p data-name="Label" data-prop="label">Tag</p></div>`,
	)
	screen := lib_frame(
		t,
		test_lib,
		41,
		"Screen",
		nil,
		`<Tag label="One"/><Tag label="Two"/><Tag/><div style="width: 90px"><Tag label="Four"/></div>`,
	)
	expanded := expand_lib(screen, test_lib)

	labels: [dynamic]string
	ids: map[string]bool
	for visited in all_nodes(expanded.root) {
		base := base_of(visited.node)
		testing.expectf(t, base.id not_in ids, "two layers are %s", base.id)
		ids[base.id] = true

		if text, is_text := visited.node.(^Text); is_text do append(&labels, text.text)
	}
	testing.expect_value(t, strings.join(labels[:], " "), "One Two Tag Four")
}

@(test)
test_placed_component_keeps_its_direction :: proc(t: ^testing.T) {
	test_lib := new_lib()
	lib_frame(t, test_lib, 40, "Row", nil, `<p>a</p><p>b</p>`)
	stored := `<div id="40-0" data-name="Row" style="display: flex; width: 90px; height: 20px"><p id="40-1">a</p><p id="40-2">b</p></div>`
	row, _, err := load_source(stored, 3, &test_lib.lib, false)
	ok_or_fail(t, err)
	component := test_lib.frames[40]
	component.doc = row
	test_lib.frames[40] = component
	testing.expect_value(t, row.root.layout, Layout.Row)
	lib_frame(t, test_lib, 42, "Stack", nil, `<p>a</p><p>b</p>`)
	screen := lib_frame(t, test_lib, 41, "Screen", nil, `<Row/><Stack/>`)

	children := expand_lib(screen, test_lib).root.children
	testing.expect_value(t, children[0].(^Box).layout, Layout.Row)
	testing.expect_value(t, children[1].(^Box).layout, Layout.Column)
}

// placed_and_detached expands host and detaches its layer name in it, failing if two layers share an id.
@(private = "file")
placed_and_detached :: proc(
	t: ^testing.T,
	host: Document,
	name: string,
	library: ^Test_Lib,
	same_layers := true,
	loc := #caller_location,
) -> [2]Document {
	placed := expand_lib(host, library)
	detached, err := detach(host, id_named(t, host, name, loc), &library.lib)
	ok_or_fail(t, err, loc)

	documents := [2]Document {
		placed,
		expand_lib(stored_again(t, detached.doc, &library.lib), library),
	}
	for doc in documents {
		ids: map[string]bool
		for visited in all_nodes(doc.root) {
			id := base_of(visited.node).id
			testing.expectf(t, id not_in ids, "two layers are %s", id, loc = loc)
			ids[id] = true
		}
	}

	if !same_layers do return documents

	placed_layers := layers_of(documents[0])
	detached_layers := layers_of(documents[1])
	testing.expectf(
		t,
		placed_layers == detached_layers,
		"placed:\n%sdetached:\n%s",
		placed_layers,
		detached_layers,
		loc = loc,
	)

	return documents
}

// layers_of writes a document's layers in order, nested, with what places and shows each.
@(private = "file")
layers_of :: proc(doc: Document) -> string {
	builder := strings.builder_make()
	for visited in all_nodes(doc.root) {
		base := base_of(visited.node)
		table := Table_Part.None
		cell: Cell
		if box, is_box := visited.node.(^Box); is_box {
			table = box.table
			cell = box.cell
		}
		fmt.sbprintfln(
			&builder,
			"%s%v %s %v %v %v size %v %v at %v %v %v %v z %v hidden %v",
			strings.repeat("  ", visited.depth + 1),
			reflect.union_variant_typeid(visited.node),
			base.name,
			table,
			cell,
			base.positioning,
			base.w,
			base.h,
			base.x,
			base.y,
			base.right,
			base.bottom,
			base.z,
			base.hidden,
		)
	}

	return strings.to_string(builder)
}

// parent_of is the name of the layer that holds the one called name.
@(private = "file")
parent_of :: proc(doc: Document, name: string) -> string {
	for visited in all_nodes(doc.root) {
		for child in children_of(visited.node) {
			if base_of(child).name == name do return base_of(visited.node).name
		}
	}

	return ""
}

HUGS :: "width: fit-content; height: fit-content; "

// lib_source adds a frame to the library as its source has it, line breaks included.
@(private = "file")
lib_source :: proc(
	t: ^testing.T,
	library: ^Test_Lib,
	file: i64,
	name, style, content: string,
	loc := #caller_location,
) {
	// Every element has an id, as in the frames the app stores.
	written := strings.builder_make()
	next := 1
	rest := content
	for {
		start := strings.index_byte(rest, '<')
		if start < 0 do break

		tag := rest[start:]
		if tag[1] == '/' || strings.contains(tag[:strings.index_byte(tag, '>')], " id=") {
			strings.write_string(&written, rest[:start + 1])
			rest = rest[start + 1:]
			continue
		}

		name_end := start + strings.index_any(tag, " >/")
		fmt.sbprintf(&written, `%s id="%d-%d"`, rest[:name_end], file, next)
		rest = rest[name_end:]
		next += 1
	}
	strings.write_string(&written, rest)
	source := fmt.tprintf(
		`<div id="%d-0" data-name="%s" style="%s">%s</div>`,
		file,
		name,
		style,
		strings.to_string(written),
	)
	doc, _, err := load_source(source, 50, &library.lib, false)
	ok_or_fail(t, err, loc)
	library.frames[file] = Component {
		file = file,
		name = name,
		doc  = doc,
	}
}

@(test)
test_placed_component_isolates_only_when_written :: proc(t: ^testing.T) {
	UNDER :: `<div data-name="under" style="position: absolute; z-index: -1; width: 9px; height: 9px"></div>`
	Case :: struct {
		root, tag: string,
		isolates:  bool,
	}
	cases := []Case {
		{"", "", false},
		{"isolation: isolate", "", true},
		{"", "isolation: isolate", true},
		{"isolation: isolate", "isolation: auto", false},
	}
	for item in cases {
		library := new_lib()
		lib_source(t, library, 90, "Card", strings.concatenate({HUGS, item.root}), UNDER)
		tag := fmt.tprintf(`<Card data-name="card" style="%s"/>`, item.tag)
		host := lib_frame(t, library, 91, "Screen", nil, tag)

		for doc in placed_and_detached(t, host, "card", library) {
			card := box_named(t, doc, "card")
			testing.expect_value(t, card.isolate, item.isolates)
			testing.expect_value(t, card.positioning, Positioning.Relative)
			testing.expect_value(t, base_of(node_named(t, doc, "under")).z, Maybe(int)(-1))
		}
	}
}

@(test)
test_placed_component_keeps_spaces_between_inline_children :: proc(t: ^testing.T) {
	PIECE :: `<div style="display: inline-block; width: 9px; height: 9px"></div>`
	PIECES :: "\n\t" + PIECE + "\n\t" + PIECE + "\n"
	Case :: struct {
		root, tag, want: string,
	}
	spaced :: OBJECT_STRING + " " + OBJECT_STRING
	joined :: OBJECT_STRING + OBJECT_STRING
	cases := []Case {
		{"display: block", "", spaced},
		{"", "display: block", spaced},
		{"display: block", "white-space: nowrap", spaced},
		// The breaks are only the source's layout, so they don't show where white space does.
		{"display: block; white-space: pre", "", joined},
		{"display: block", "white-space: pre-line", joined},
		{"display: block; white-space: pre", "white-space: normal", spaced},
	}
	for item in cases {
		library := new_lib()
		lib_source(t, library, 90, "Tags", strings.concatenate({HUGS, item.root}), PIECES)
		tag := fmt.tprintf(`<Tags data-name="tags" style="%s"/>`, item.tag)
		host := lib_frame(t, library, 91, "Screen", nil, tag)

		// Placed, its line of text is in the component's box, and detached it is the box.
		for doc, i in placed_and_detached(t, host, "tags", library, same_layers = false) {
			texts := 0
			for visited in all_nodes(node_named(t, doc, "tags")) {
				text := visited.node.(^Text) or_continue
				texts += 1
				testing.expectf(
					t,
					plain_text(text) == item.want,
					"%v, detached %v: %q",
					item,
					i == 1,
					plain_text(text),
				)
			}
			testing.expect_value(t, texts, 1)
		}
	}
}

@(test)
test_placed_component_is_a_table_part :: proc(t: ^testing.T) {
	Case :: struct {
		// display is written on the root or on the tag, and content is the component's.
		display, content: string,
		host:             string,
		part:             Table_Part,
		rows, cells:      int,
	}
	CELL :: `<div data-name="cell" style="display: table-cell">Left</div>`
	ROW :: `<div data-name="row" style="display: table-row">` + CELL + `</div>`
	cases := []Case {
		{
			"table-cell",
			"Left",
			`<div data-name="table" style="display: table"><div style="display: table-row">%s<div style="display: table-cell">Right</div></div></div>`,
			.Cell,
			1,
			2,
		},
		{
			"table-cell",
			"Left",
			`<div data-name="table" style="display: table">%s</div>`,
			.Cell,
			1,
			1,
		},
		{
			"table-cell",
			"Left",
			`<table data-name="table"><tr>%s<td>Right</td></tr></table>`,
			.Cell,
			1,
			2,
		},
		{
			"table-row",
			CELL + CELL,
			`<div data-name="table" style="display: table"><div style="display: table-row-group">%s</div></div>`,
			.Row,
			1,
			2,
		},
		{
			"table-row",
			"Left",
			`<div data-name="table" style="display: table">%s</div>`,
			.Row,
			1,
			1,
		},
		{
			"table-row-group",
			ROW + ROW,
			`<div data-name="table" style="display: table">%s</div>`,
			.None,
			2,
			1,
		},
	}
	for item in cases {
		for on_root in ([]bool{false, true}) {
			library := new_lib()
			display := fmt.tprintf("display: %s; background: #ff0000", item.display)
			root, tag := HUGS, display
			if on_root {
				root = strings.concatenate({HUGS, display})
				tag = ""
			}
			lib_source(t, library, 90, "Part", root, item.content)
			placed_tag := fmt.tprintf(`<Part data-name="part" style="%s"/>`, tag)
			page, _ := strings.replace_all(item.host, "%s", placed_tag)
			host := lib_frame(t, library, 91, "Screen", nil, page)
			_, is_instance := node_named(t, host, "part").(^Instance)
			testing.expect(t, is_instance)

			for doc in placed_and_detached(t, host, "part", library) {
				table := box_named(t, doc, "table")
				testing.expect_value(t, len(table.children), item.rows)
				for child in table.children {
					row := child.(^Box)
					testing.expect_value(t, row.table, Table_Part.Row)
					testing.expect_value(t, len(row.children), item.cells)
					for cell in row.children {
						testing.expect_value(t, cell.(^Box).table, Table_Part.Cell)
					}
					if item.part == .None do testing.expect(t, row.fill != nil)
				}
				text_with(t, doc, "Left")
				if item.part == .None do continue

				part := box_named(t, doc, "part")
				testing.expect_value(t, part.table, item.part)
				testing.expect(t, part.fill != nil)
			}
		}
	}
}

@(test)
test_placed_table_cell_keeps_its_alignment :: proc(t: ^testing.T) {
	library := new_lib()
	lib_source(t, library, 90, "Cell", HUGS + "display: table-cell", "Left")
	lib_source(t, library, 92, "Top", HUGS + "display: table-cell; vertical-align: top", "Top")
	host := lib_frame(
		t,
		library,
		91,
		"Screen",
		nil,
		`<div style="display: table"><div style="display: table-row"><Top data-name="top"/></div><div style="display: table-row"><Cell data-name="base"/></div></div>`,
	)
	for name in ([]string{"top", "base"}) {
		for doc in placed_and_detached(t, host, name, library) {
			testing.expect_value(t, box_named(t, doc, "top").cell.valign, Valign.Top)
			testing.expect_value(t, box_named(t, doc, "base").cell.valign, Valign.Baseline)
		}
	}
}

@(test)
test_placed_table_row_shows_its_group :: proc(t: ^testing.T) {
	library := new_lib()
	lib_source(t, library, 90, "Line", HUGS + "display: table-row", "Left")
	host := lib_frame(
		t,
		library,
		91,
		"Screen",
		nil,
		`<div style="display: table"><div style="display: table-row-group; background: #fde68a"><Line data-name="line"/><Line data-name="own" style="background: #bbf7d0"/></div></div>`,
	)
	for doc in placed_and_detached(t, host, "line", library) {
		line, line_ok := box_named(t, doc, "line").fill.(Solid)
		testing.expect(t, line_ok && line.color == Color{0xfd, 0xe6, 0x8a, 255})
		own, own_ok := box_named(t, doc, "own").fill.(Solid)
		testing.expect(t, own_ok && own.color == Color{0xbb, 0xf7, 0xd0, 255})
	}
}

@(test)
test_placed_table_parts_take_the_alignment_around_them :: proc(t: ^testing.T) {
	// Only these pass it down: vertical-align isn't inherited, so a plain row's stays its own.
	ROW :: `<div style="display: table-cell; vertical-align: %s; display: table-row">`
	GROUP :: `<div style="display: table-cell; vertical-align: %s; display: table-row-group">`
	PLAIN :: `<div style="display: table-row; vertical-align: %s">`
	Case :: struct {
		around, part, content: string,
		passes:                bool,
	}
	CELL :: `<div data-name="cell" style="display: table-cell">a</div>`
	cases := []Case {
		{ROW, "table-cell", "a", true},
		{GROUP, "table-row", CELL, true},
		{PLAIN, "table-cell", "a", false},
	}
	for item in cases {
		library := new_lib()
		root := fmt.tprintf("%sdisplay: %s", HUGS, item.part)
		lib_source(t, library, 90, "Part", root, item.content)
		// The same component under each alignment, and with its own.
		page := strings.builder_make()
		strings.write_string(&page, `<div style="display: table">`)
		wants := [3]Valign{.Bottom, .Top, .Middle}
		for align in ([3]string{"bottom", "top", "middle"}) {
			around, _ := strings.replace_all(item.around, "%s", align)
			fmt.sbprintf(&page, `%s<Part data-name="%s"/>`, around, align)
			if item.part == "table-cell" {
				fmt.sbprintf(
					&page,
					`<Part data-name="own-%s" style="vertical-align: top"/>`,
					align,
				)
			}
			strings.write_string(&page, "</div>")
		}
		strings.write_string(&page, "</div>")
		host := lib_frame(t, library, 91, "Screen", nil, strings.to_string(page))

		for align, i in ([3]string{"bottom", "top", "middle"}) {
			want := Valign.Baseline
			if item.passes do want = wants[i]
			for doc in placed_and_detached(t, host, align, library) {
				part := box_named(t, doc, align)
				if item.part == "table-row" do part = part.children[0].(^Box)
				testing.expect_value(t, part.cell.valign, want)
				if item.part != "table-cell" do continue

				own := box_named(t, doc, strings.concatenate({"own-", align}))
				testing.expect_value(t, own.cell.valign, Valign.Top)
			}
		}
	}
}

@(test)
test_placed_table_caption :: proc(t: ^testing.T) {
	library := new_lib()
	lib_source(t, library, 90, "Title", HUGS + "display: table-caption", "Prices")
	host := lib_frame(
		t,
		library,
		91,
		"Screen",
		nil,
		`<table data-name="table"><Title data-name="title"/><tr><td>1</td></tr></table>`,
	)
	for doc in placed_and_detached(t, host, "title", library) {
		caption := box_named(t, doc, "table").children[0].(^Box)
		testing.expect_value(t, caption.name, "title")
		testing.expect_value(t, caption.table, Table_Part.Caption)
	}
}

@(test)
test_placed_table_parts_nest_and_hide :: proc(t: ^testing.T) {
	library := new_lib()
	lib_source(
		t,
		library,
		90,
		"Cell",
		HUGS + "display: table-cell",
		`<p data-prop="label">Cell</p><div data-name="pin" style="position: absolute; inset: 0"></div>`,
	)
	lib_source(
		t,
		library,
		92,
		"Line",
		HUGS + "display: table-row",
		`<Cell label="One"/><Cell label="Two"/>`,
	)
	host := lib_frame(
		t,
		library,
		91,
		"Screen",
		nil,
		`<div data-name="table" style="display: table"><Line data-name="line"/><Line hidden data-name="gone"/></div>`,
	)
	labels := [2]string{"One", "Two"}
	for doc in placed_and_detached(t, host, "line", library) {
		table := box_named(t, doc, "table")
		testing.expect_value(t, len(table.children), 1)
		line := box_named(t, doc, "line")
		testing.expect_value(t, len(line.children), 2)
		for child, i in line.children {
			cell := child.(^Box)
			testing.expect_value(t, cell.table, Table_Part.Cell)
			testing.expect_value(t, cell.positioning, Positioning.Relative)
			testing.expect_value(t, len(cell.children), 2)
			testing.expect_value(t, plain_text(cell.children[0].(^Text)), labels[i])
		}
	}
}

@(test)
test_missing_component_keeps_its_table_part :: proc(t: ^testing.T) {
	library := new_lib()
	lib_source(t, library, 90, "Gone", HUGS, "x")
	host := lib_frame(
		t,
		library,
		91,
		"Screen",
		nil,
		`<table data-name="table"><Gone data-name="caption" style="display: table-caption"/><tr data-name="line"><Gone data-name="cell" style="display: table-cell"/></tr><Gone data-name="row" style="display: table-row"/><Gone data-name="group" style="display: table-row-group"/></table>`,
	)
	stored, store_err := store_frame(host, &library.lib)
	ok_or_fail(t, store_err)
	delete_key(&library.frames, 90)

	// Gone once the host was read, and before.
	reloaded, load_err := load_stored(stored, &library.lib)
	ok_or_fail(t, load_err)
	for doc in ([]Document{host, reloaded}) {
		expanded := expand_lib(doc, library)
		table := box_named(t, expanded, "table")
		testing.expect_value(t, len(table.children), 4)

		caption := table.children[0].(^Box)
		testing.expect_value(t, caption.table, Table_Part.Caption)
		testing.expect_value(t, caption.id, id_named(t, doc, "caption"))

		cell := box_named(t, expanded, "line").children[0].(^Box)
		testing.expect_value(t, cell.table, Table_Part.Cell)
		testing.expect_value(t, cell.id, id_named(t, doc, "cell"))

		for name, i in ([2]string{"row", "group"}) {
			row := table.children[2 + i].(^Box)
			testing.expect_value(t, row.table, Table_Part.Row)
			testing.expect_value(t, row.id, id_named(t, doc, name))
			testing.expect_value(t, len(row.children), 1)
			testing.expect_value(t, row.children[0].(^Box).table, Table_Part.Cell)
		}
	}
}

@(test)
test_placed_component_keeps_absolute_layers_where_css_does :: proc(t: ^testing.T) {
	PIN :: `<div data-name="pin" style="position: absolute; inset: 10%"></div>`
	CELL :: `<div style="display: table-cell">a<div>` + PIN + `</div></div>`
	ROW :: `<div style="display: table-row">` + CELL + `</div>`
	SMALL :: `<div data-name="small" style="width: 50px; height: 20px">%s</div>`
	TABLE :: `<div data-name="small" style="display: table">%s</div>`
	Case :: struct {
		display, content, host, parent: string,
	}
	cases := []Case {
		{"contents", PIN, SMALL, "big"},
		{"contents", `<p>a</p><div>` + PIN + `</div><p>b</p>`, SMALL, "big"},
		{"contents", PIN, `<div data-name="small" style="position: relative">%s</div>`, "small"},
		{"contents", `<Inner/>`, SMALL, "big"},
		{
			"contents",
			`<div>` + PIN + `</div><Inner/><Dot style="position: absolute; inset: 0"/>`,
			SMALL,
			"big",
		},
		{"block", `<div><Inner/></div>`, SMALL, "part"},
		{"block", `<div>` + PIN + `</div>`, SMALL, "part"},
		{"table", ROW, SMALL, "big"},
		{"table-row-group", ROW, TABLE, "big"},
		{"table-row", CELL, TABLE, "big"},
		{"table-row", `<div style="display: table-cell"><Inner/></div>`, TABLE, "big"},
		{"table-cell", PIN, TABLE, "part"},
		{"table-cell", `<div>` + PIN + `</div>`, TABLE, "part"},
	}
	BIG :: `<div data-name="big" style="position: relative; width: %dpx; height: 120px"><p>before</p>%s<p>after</p></div>`
	for item in cases {
		for on_root in ([]bool{false, true}) {
			library := new_lib()
			lib_source(t, library, 88, "Dot", HUGS, "")
			lib_source(
				t,
				library,
				89,
				"Inner",
				HUGS + "display: contents",
				`<div>` + PIN + `</div>`,
			)
			root, tag := HUGS, fmt.tprintf("display: %s", item.display)
			if on_root {
				root = strings.concatenate({HUGS, tag})
				tag = ""
			}
			lib_source(t, library, 90, "Part", root, item.content)
			placed := fmt.tprintf(`<Part data-name="part" style="%s"/>`, tag)
			page, _ := strings.replace_all(item.host, "%s", placed)

			// Placed in two sizes of box, what one was read for isn't the other's.
			other := fmt.tprintf(BIG, 300, page)
			other, _ = strings.replace_all(other, `"part"`, `"other"`)
			page = strings.concatenate({other, fmt.tprintf(BIG, 200, page)})
			host := lib_frame(t, library, 91, "Screen", nil, page)
			for doc in placed_and_detached(t, host, "part", library) {
				last := ""
				at: Maybe(f64)
				for visited in all_nodes(doc.root) {
					for child in children_of(visited.node) {
						if base_of(child).name != "pin" do continue

						last = base_of(visited.node).name
						at = base_of(child).x
					}
				}
				testing.expect_value(t, last, item.parent)
				if item.parent == "big" do testing.expect_value(t, at, Maybe(f64)(20))
			}
			placed_and_detached(t, host, "other", library)
		}
	}
}

@(test)
test_hidden_layers_hide_what_they_place_outside :: proc(t: ^testing.T) {
	PIN :: `<div data-name="pin" style="position: absolute; inset: 0"></div>`
	contents := []string {
		`<div data-prop="show"><div>` + PIN + `</div></div>`,
		`<div data-prop="show" hidden><div>` + PIN + `</div></div>`,
		`<Inner data-prop="show"/>`,
		`<Inner data-prop="show" hidden/>`,
		`<div data-prop="show"><Inner/></div>`,
	}
	for content, i in contents {
		starts_hidden := i == 1 || i == 3
		for display in ([]string{"contents", "block"}) {
			library := new_lib()
			lib_source(
				t,
				library,
				89,
				"Inner",
				HUGS + "display: contents",
				`<div>` + PIN + `</div>`,
			)
			lib_source(t, library, 90, "Part", HUGS, content)
			for show in ([]string{"", `show="true"`, `show="false"`}) {
				page := fmt.tprintf(
					`<div style="position: relative"><div><Part data-name="part" style="display: %s" %s/></div></div>`,
					display,
					show,
				)
				host := lib_frame(t, library, 91, "Screen", nil, page)
				shown := show != `show="false"` && !(starts_hidden && show == "")
				placed := expand_frame(host, &library.lib)
				detached, err := detach(host, id_named(t, host, "part"), &library.lib)
				ok_or_fail(t, err)
				for doc, i in ([]Document{placed, expand_frame(detached.doc, &library.lib)}) {
					testing.expectf(
						t,
						(parent_of(doc, "pin") != "") == shown,
						"%s %s %s, detached %v: pin in %q",
						content,
						display,
						show,
						i == 1,
						parent_of(doc, "pin"),
					)
				}
			}
		}
	}
}

@(test)
test_layers_placed_outside_need_every_switch :: proc(t: ^testing.T) {
	Case :: struct {
		outer, inner, own: string,
		props:             string,
		shown:             bool,
	}
	cases := []Case {
		{`data-prop="a"`, `data-prop="b"`, ``, ``, true},
		{`data-prop="a"`, `data-prop="b"`, ``, `a="false"`, false},
		{`data-prop="a"`, `data-prop="b"`, ``, `b="false"`, false},
		{`data-prop="a" hidden`, `data-prop="b" hidden`, ``, `a="true"`, false},
		{`data-prop="a" hidden`, `data-prop="b" hidden`, ``, `a="true" b="true"`, true},
		{`data-prop="a" hidden`, `hidden`, ``, `a="true"`, false},
		{`data-prop="a" hidden`, ``, `hidden`, `a="true"`, false},
		{`data-prop="a"`, ``, `data-prop="c"`, `a="false" c="true"`, false},
		{`data-prop="a" hidden`, ``, `data-prop="c"`, `c="true"`, false},
		{`data-prop="a" hidden`, ``, `data-prop="c" hidden`, `a="true"`, false},
		{`data-prop="a" hidden`, ``, `data-prop="c" hidden`, `a="true" c="true"`, true},
	}
	for item in cases {
		library := new_lib()
		content := fmt.tprintf(
			`<div %s><div %s><div data-name="pin" %s style="position: absolute; inset: 0"></div></div></div>`,
			item.outer,
			item.inner,
			item.own,
		)
		lib_source(t, library, 90, "Part", HUGS, content)
		page := fmt.tprintf(`<Part data-name="part" %s/>`, item.props)
		host := lib_frame(t, library, 91, "Screen", nil, page)
		for doc, i in placed_and_detached(t, host, "part", library, same_layers = false) {
			testing.expectf(
				t,
				(parent_of(doc, "pin") != "") == item.shown,
				"%v, detached %v: pin in %q",
				item,
				i == 1,
				parent_of(doc, "pin"),
			)
		}
	}
}

@(test)
test_slot_content_places_absolute_layers_the_same_detached :: proc(t: ^testing.T) {
	PIN :: `<div data-name="pin" style="position: absolute; inset: 0"></div>`
	for slot in ([]string{"", "position: relative", "display: flex"}) {
		for content in ([]string{PIN, `<div>` + PIN + `</div>`, `<Inner/>`, `<div><Inner/></div>`}) {
			library := new_lib()
			lib_source(
				t,
				library,
				89,
				"Inner",
				HUGS + "display: contents",
				`<div>` + PIN + `</div>`,
			)
			box := fmt.tprintf(`<div data-slot="body" data-name="body" style="%s"></div>`, slot)
			lib_source(t, library, 90, "Part", HUGS, box)
			page := fmt.tprintf(
				`<div style="position: relative"><Part data-name="part"><div slot="body">%s</div></Part></div>`,
				content,
			)
			host := lib_frame(t, library, 91, "Screen", nil, page)
			placed_and_detached(t, host, "part", library)
		}
	}
}

@(test)
test_props_show_row_groups_and_contents :: proc(t: ^testing.T) {
	ROWS :: `<div style="display: table-row"><div style="display: table-cell">Optional</div></div>`
	Case :: struct {
		inner, content, outer: string,
	}
	cases := []Case {
		{
			"display: table-row-group",
			ROWS,
			`<div style="display: table"><Rows data-prop="showRows" %s/>` + ROWS + `</div>`,
		},
		{"display: contents", `<p>Optional</p>`, `<Rows data-prop="showRows" %s/><p>Optional</p>`},
		{
			"display: contents",
			`<p>Optional</p>`,
			`<div><Rows data-prop="showRows" %s/></div><p>Optional</p>`,
		},
	}
	for item in cases {
		for attr in ([]string{"", "hidden"}) {
			library := new_lib()
			lib_source(
				t,
				library,
				89,
				"Rows",
				strings.concatenate({HUGS, item.inner}),
				item.content,
			)
			outer, _ := strings.replace_all(item.outer, "%s", attr)
			lib_source(t, library, 90, "Card", HUGS, outer)
			for show in ([]string{"", `showRows="true"`, `showRows="false"`}) {
				page := fmt.tprintf(`<Card data-name="card" %s/>`, show)
				host := lib_frame(t, library, 91, "Screen", nil, page)
				want := 1
				if show == `showRows="true"` || (show == "" && attr == "") do want = 2

				placed := expand_frame(host, &library.lib)
				detached, err := detach(host, id_named(t, host, "card"), &library.lib)
				ok_or_fail(t, err)
				again := expand_frame(stored_again(t, detached.doc, &library.lib), &library.lib)
				for doc, i in ([]Document{placed, again}) {
					texts := 0
					for visited in all_nodes(doc.root) {
						if _, is_text := visited.node.(^Text); is_text do texts += 1
					}
					testing.expectf(
						t,
						texts == want,
						"%v %s %s, detached %v: %d of %d shown",
						item,
						attr,
						show,
						i == 1,
						texts,
						want,
					)
				}
			}
		}
	}
}

@(test)
test_layers_placed_outside_stay_hidden_with_what_holds_them :: proc(t: ^testing.T) {
	Case :: struct {
		outer, inner, props: string,
		shown:               bool,
	}
	cases := []Case {
		{`data-prop="a"`, `data-prop="b"`, `a="false" b="true"`, false},
		{`data-prop="a"`, `data-prop="b"`, `a="true" b="true"`, true},
		{`data-prop="a"`, `data-prop="b"`, `a="true" b="false"`, false},
		{`data-prop="a" hidden`, `data-prop="b"`, `b="true"`, false},
		{`data-prop="a" hidden`, `data-prop="b" hidden`, `a="true" b="true"`, true},
		{`data-prop="a" hidden`, `data-prop="b" hidden`, `a="true"`, false},
		{`hidden`, `data-prop="b"`, `b="true"`, false},
	}
	for item in cases {
		library := new_lib()
		lib_source(t, library, 89, "Inner", HUGS, `<p>Inner</p>`)
		content := fmt.tprintf(
			`<div %s><Inner data-name="pin" %s style="position: absolute; inset: 0"/></div><p>After</p>`,
			item.outer,
			item.inner,
		)
		lib_source(t, library, 90, "Part", HUGS, content)
		page := fmt.tprintf(`<Part data-name="part" %s/>`, item.props)
		host := lib_frame(t, library, 91, "Screen", nil, page)
		for doc, i in placed_and_detached(t, host, "part", library, same_layers = false) {
			testing.expectf(
				t,
				(parent_of(doc, "pin") != "") == item.shown,
				"%v, detached %v: pin in %q",
				item,
				i == 1,
				parent_of(doc, "pin"),
			)
		}
	}
}

@(test)
test_text_props_say_false_outside_their_parent :: proc(t: ^testing.T) {
	LABEL :: `<p data-name="label" data-prop="label" %s style="position: absolute; inset: 0">Text</p>`
	BOXED :: `<div data-name="label" data-prop="label" %s style="position: absolute; inset: 0; padding: 4px"><p>Text</p></div>`
	Case :: struct {
		outer, own, props: string,
		shown:             bool,
	}
	cases := []Case {
		{``, ``, `label="false"`, true},
		{``, `hidden`, `label="false"`, true},
		{`data-prop="show"`, ``, `label="false"`, true},
		{`data-prop="show"`, ``, `label="false" show="true"`, true},
		{`data-prop="show"`, ``, `label="false" show="false"`, false},
		{`data-prop="show" hidden`, ``, `label="false"`, false},
		{`data-prop="show" hidden`, `hidden`, `label="false" show="true"`, true},
		{`hidden`, ``, `label="false"`, false},
	}
	for label in ([]string{LABEL, BOXED}) {
		for item in cases {
			library := new_lib()
			written, _ := strings.replace_all(label, "%s", item.own)
			content := fmt.tprintf(`<div %s>%s</div><p>After</p>`, item.outer, written)
			lib_source(t, library, 90, "Part", HUGS, content)
			page := fmt.tprintf(`<Part data-name="part" %s/>`, item.props)
			host := lib_frame(t, library, 91, "Screen", nil, page)
			for doc, i in placed_and_detached(t, host, "part", library) {
				shown := false
				for visited in all_nodes(doc.root) {
					text := visited.node.(^Text) or_continue
					shown ||= plain_text(text) == "false"
				}
				testing.expectf(t, shown == item.shown, "%v, detached %v", item, i == 1)
			}
		}
	}
}

@(test)
test_filled_slots_drop_what_their_own_content_places_outside :: proc(t: ^testing.T) {
	PIN :: `<div data-name="pin" style="position: absolute; inset: 0"></div>`
	fallbacks := []string {
		PIN,
		`<div>` + PIN + `</div>`,
		`<Inner/>`,
		`<div><Inner/></div>`,
		`<div data-slot="other"><Inner/></div>`,
		`<Dot data-name="pin" style="position: absolute; inset: 0"/>`,
		`<div style="display: table"><div style="display: table-row"><div style="display: table-cell">` +
		PIN +
		`</div></div></div>`,
	}
	for fallback in fallbacks {
		for display in ([]string{"block", "contents"}) {
			// The slot is the component's own or that of an instance in it.
			for nested in ([]bool{false, true}) {
				for fill in ([]string{"", `<p>Filled</p>`, `<div data-name="new" style="position: absolute; inset: 0"></div>`}) {
					library := new_lib()
					lib_source(t, library, 87, "Dot", HUGS, "")
					lib_source(
						t,
						library,
						88,
						"Inner",
						HUGS + "display: contents",
						`<div>` + PIN + `</div>`,
					)
					body := fmt.tprintf(
						`<p>Before</p><div><div data-slot="body" data-name="body">%s</div></div>`,
						fallback,
					)
					lib_source(t, library, 89, "Holder", HUGS, body)
					slot := "body"
					if nested {
						body = fmt.tprintf(`<div><Holder style="display: %s"/></div>`, display)
						slot = "90-2/body"
					}
					lib_source(t, library, 90, "Part", HUGS, body)

					content := fill
					if fill != "" do content = fmt.tprintf(`<div slot="%s">%s</div>`, slot, fill)
					page := fmt.tprintf(
						`<div style="position: relative"><Part data-name="part" style="display: %s">%s</Part></div>`,
						display,
						content,
					)
					// Only stored frames fill the slots of an instance in the component.
					lib_source(t, library, 91, "Screen", "width: 400px; height: 300px", page)
					host := library.frames[91].doc
					for doc, i in placed_and_detached(t, host, "part", library) {
						if strings.contains(fill, "new") {
							testing.expect_value(t, parent_of(doc, "new"), "body")
						}
						testing.expectf(
							t,
							(parent_of(doc, "pin") != "") == (fill == ""),
							"%s in %s, nested %v, filled with %q, detached %v: pin in %q",
							fallback,
							display,
							nested,
							fill,
							i == 1,
							parent_of(doc, "pin"),
						)
					}
				}
			}
		}
	}

	// Slots inside atomic inline boxes sit under a Text node rather than a Box.
	for fill in ([]string{"", `<p>Filled</p>`}) {
		library := new_lib()
		atom :=
			`<div style="display: block">Before ` +
			`<span data-name="atom" style="display: inline-flex; position: relative">` +
			`<div data-slot="body" data-name="body">` +
			PIN +
			`</div></span> After</div>`
		lib_source(t, library, 90, "InlineHolder", HUGS, atom)
		content := fill
		if fill != "" do content = fmt.tprintf(`<div slot="body">%s</div>`, fill)
		page := fmt.tprintf(`<InlineHolder data-name="part">%s</InlineHolder>`, content)
		lib_source(t, library, 91, "Screen", "width: 400px; height: 300px", page)
		host := library.frames[91].doc
		for doc, i in placed_and_detached(t, host, "part", library) {
			want := "atom" if fill == "" else ""
			testing.expectf(
				t,
				parent_of(doc, "pin") == want,
				"inline-flex slot filled with %q, detached %v: pin in %q, want %q",
				fill,
				i == 1,
				parent_of(doc, "pin"),
				want,
			)
		}
	}
}

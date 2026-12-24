#+test
#+feature dynamic-literals
package design

import "core:fmt"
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

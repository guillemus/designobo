#+test
#+feature dynamic-literals
package design

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

// Run with UPDATE_GOLDEN=1 to rewrite the golden scene files in testdata.
TESTDATA :: #directory + "/testdata/"

// Fixture is a design written the way an agent writes one: inline-style HTML into a new frame.
Fixture :: struct {
	name:     string,
	file_id:  i64,
	styles:   Styles,
	warnings: []string,
}

FIXTURES: []Fixture

@(init)
init_fixtures :: proc "contextless" () {
	context = runtime.default_context()
	list := []Fixture {
		{
			"landing",
			101,
			styles_of("width", "1440px", "height", "1000px", "backgroundColor", "#0b1020"),
			nil,
		},
		{
			"mobile",
			102,
			styles_of(
				"width",
				"390px",
				"height",
				"844px",
				"background",
				"#f3f4f6",
				"position",
				"relative",
			),
			string_list("SF Pro Text is not a Google Font", "classes are not supported"),
		},
		{"pricing", 103, styles_of("width", "1440px", "height", "900px"), nil},
		{"stacking", 104, styles_of("width", "800px", "height", "900px"), nil},
		{"numbers", 105, styles_of("width", "1200px", "height", "900px"), nil},
		{
			"transforms",
			106,
			styles_of("width", "800px", "height", "780px", "background", "#f8fafc"),
			nil,
		},
		{
			"rotate",
			107,
			styles_of("width", "800px", "height", "760px", "background", "#f8fafc"),
			nil,
		},
		{
			"grid",
			108,
			styles_of("width", "1200px", "height", "880px", "background", "#ffffff"),
			nil,
		},
		{"negative-z", 109, styles_of("width", "400px", "height", "360px"), nil},
		{"paint", 110, styles_of("width", "700px", "height", "300px"), nil},
	}
	FIXTURES = slice.clone(list)
}

fixtures :: proc() -> []Fixture {
	return FIXTURES
}

build_fixture :: proc(t: ^testing.T, fixture: Fixture, loc := #caller_location) -> Document {
	path := strings.concatenate({TESTDATA, fixture.name, ".html"})
	html, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.fail_now(t, fmt.tprint(read_err), loc)
	}

	doc, warnings, err := new_document(fixture.file_id, fixture.name, fixture.styles)
	ok_or_fail(t, err, loc)
	if len(warnings) > 0 {
		testing.fail_now(t, fmt.tprintf("frame styles warned: %v", warnings), loc)
	}

	result: Write_Result
	into := Into {
		parent_id = root_id(fixture.file_id),
	}
	doc, result, err = insert_html(doc, into, strings.trim_space(string(html)), nil)
	ok_or_fail(t, err, loc)
	expect_warnings(t, result.warnings[:], fixture.warnings, loc)

	return doc
}

// replace_ids replaces each quoted "N-M" id in text with what rename returns for it.
replace_ids :: proc(
	text: string,
	data: rawptr,
	rename: proc(id: string, data: rawptr) -> string,
) -> string {
	builder := strings.builder_make()
	i := 0

	for i < len(text) {
		if text[i] == '"' {
			file_end := i + 1
			for file_end < len(text) && text[file_end] >= '0' && text[file_end] <= '9' {
				file_end += 1
			}

			has_file := file_end > i + 1 && file_end < len(text) && text[file_end] == '-'
			if has_file {
				number_end := file_end + 1
				for number_end < len(text) && text[number_end] >= '0' && text[number_end] <= '9' {
					number_end += 1
				}

				has_number :=
					number_end > file_end + 1 && number_end < len(text) && text[number_end] == '"'
				if has_number {
					strings.write_string(&builder, rename(text[i:number_end + 1], data))
					i = number_end + 1
					continue
				}
			}
		}

		strings.write_byte(&builder, text[i])
		i += 1
	}

	return strings.to_string(builder)
}

// canonical is a document with ids numbered in tree order, to compare structure.
canonical :: proc(t: ^testing.T, doc: Document) -> string {
	Seen :: struct {
		count: int,
		seen:  map[string]string,
	}

	seen: Seen
	out := replace_ids(must_store(t, doc), &seen, proc(id: string, data: rawptr) -> string {
		state := (^Seen)(data)
		if renamed, ok := state.seen[id]; ok {
			return renamed
		}

		state.count += 1
		state.seen[id] = fmt.aprintf(`"n%d"`, state.count)
		return state.seen[id]
	})

	if key_start := strings.index(out, `,"nextId":`); key_start >= 0 {
		value_end := key_start + len(`,"nextId":`)
		for value_end < len(out) && out[value_end] >= '0' && out[value_end] <= '9' {
			value_end += 1
		}
		out = strings.concatenate({out[:key_start], out[value_end:]})
	}

	return out
}

@(test)
test_html_round_trip :: proc(t: ^testing.T) {
	for fixture in fixtures() {
		doc := build_fixture(t, fixture)

		// What an agent reads, written into a fresh frame, is the same design, byte for byte.
		root_span := doc.root.at
		inner := strings.trim_space(doc.source[root_span.open_end:root_span.close_start])
		fresh, _, err := new_document(fixture.file_id + 100, fixture.name, fixture.styles)
		ok_or_fail(t, err)
		again, result, insert_err := insert_html(
			fresh,
			Into{parent_id = fresh.root.id},
			inner,
			nil,
		)
		ok_or_fail(t, insert_err)
		expect_warnings(t, result.warnings[:], fixture.warnings)

		got := canonical(t, again)
		want := canonical(t, doc)
		testing.expectf(
			t,
			got == want,
			"%s: round trip changed the design\n got: %s\nwant: %s",
			fixture.name,
			got,
			want,
		)

		// Writing a node's own HTML back in its place changes nothing, ids included.
		stored_before := must_store(t, doc)
		for child in doc.root.children {
			id := base_of(child).id
			own_html := must_html(t, doc, id)
			replaced, _, replace_err := replace_html(doc, id, own_html, nil)
			if replace_err != "" {
				testing.fail_now(t, fmt.tprintf("replace %s: %s", id, replace_err))
			}

			stored_after := must_store(t, replaced)
			if stored_before != stored_after {
				first_change := 0
				shorter := min(len(stored_before), len(stored_after))
				for first_change < shorter &&
				    stored_before[first_change] == stored_after[first_change] {
					first_change += 1
				}

				context_start := max(first_change - 80, 0)
				before_excerpt := stored_before[context_start:min(
					first_change + 120,
					len(stored_before),
				)]
				after_excerpt := stored_after[context_start:min(
					first_change + 120,
					len(stored_after),
				)]
				testing.expectf(
					t,
					false,
					"%s: replacing %s with its own HTML changed the document at %d:\n%s\n---\n%s",
					fixture.name,
					id,
					first_change,
					before_excerpt,
					after_excerpt,
				)
			}
		}
	}
}

RED :: Color{255, 0, 0, 255}

@(test)
test_inheritance :: proc(t: ^testing.T) {
	Case :: struct {
		name, html: string,
		check:      proc(t: ^testing.T, typo: Typography) -> bool,
	}

	cases := []Case {
		{
			"colour and font flow through boxes",
			`<div style="color: red; font-family: Lora, serif; font-size: 20px; font-weight: 500"><div><p>T</p></div></div>`,
			proc(t: ^testing.T, typography: Typography) -> bool {
				return(
					typography.color == RED &&
					typography.font_family == "Lora" &&
					typography.font_size == 20 &&
					typography.font_weight == 500 \
				)
			},
		},
		{
			"em compounds and rem uses the root size",
			`<div style="font-size: 20px"><div style="font-size: 1.5em"><p style="letter-spacing: 0.1em">T</p></div><p style="font-size: 2rem">R</p></div>`,
			proc(t: ^testing.T, typography: Typography) -> bool {
				return typography.font_size == 30 && typography.letter_spacing == 3
			},
		},
		{
			"a px line height inherits as a length",
			`<div style="line-height: 24px"><p style="font-size: 12px">T</p></div>`,
			proc(t: ^testing.T, typography: Typography) -> bool {
				return typography.line_height == 2
			},
		},
		{
			"a unitless line height inherits as a multiple",
			`<div style="line-height: 1.5"><p style="font-size: 12px">T</p></div>`,
			proc(t: ^testing.T, typography: Typography) -> bool {
				return typography.line_height == 1.5
			},
		},
		{
			"em letter spacing resolves where it is declared",
			`<div style="font-size: 10px; letter-spacing: 0.1em"><p style="font-size: 20px">T</p></div>`,
			proc(t: ^testing.T, typography: Typography) -> bool {
				return typography.letter_spacing == 1
			},
		},
		{
			"text-align and decoration flow down and decorations cannot be removed",
			`<div style="text-align: center; text-decoration: underline"><p style="text-decoration: none">T</p></div>`,
			proc(t: ^testing.T, typography: Typography) -> bool {
				return(
					typography.text_align == .Center &&
					typography.decoration == (Decoration{lines = {.Underline}}) \
				)
			},
		},
		{
			"heading defaults are kept, margins are not",
			`<h1 style="margin: 0">T</h1>`,
			proc(t: ^testing.T, typography: Typography) -> bool {
				return typography.font_size == 32 && typography.font_weight == 700
			},
		},
	}

	for test_case in cases {
		doc, result := write_into(t, new_doc(t), "5-0", test_case.html)
		testing.expectf(
			t,
			len(result.warnings) == 0,
			"%s warned:\n%s",
			test_case.name,
			warning_lines(result.warnings[:]),
		)

		typography := text_named(t, doc, "T").typography
		testing.expectf(
			t,
			test_case.check(t, typography),
			"%s: got %+v",
			test_case.name,
			typography,
		)
	}
}

@(test)
test_inherit_from_existing_parent :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="Card" style="color: #ffffff; font-family: 'DM Sans'; background: #111; padding: 16px"></div>`,
	)

	card := id_named(t, doc, "Card")
	doc, _ = write_into(
		t,
		doc,
		card,
		`<p>Inside</p><p style="color: #ff0000">Own colour</p><svg width="16" height="16" viewBox="0 0 16 16"><path d="M0 0h16v16z" fill="currentColor"/></svg>`,
	)

	inside := text_named(t, doc, "Inside")

	testing.expectf(
		t,
		inside.color == WHITE && inside.font_family == "DM Sans",
		"text written into the card got %+v",
		inside.typography,
	)

	testing.expectf(
		t,
		node_named(t, doc, "svg").(^SVG).color == WHITE,
		"svg currentColor is not the inherited white",
	)

	// Changing the card's colour changes what inherited it, not what declared its own.
	out, _, err := update_styles(doc, {card}, styles_of("color", "#00ff00"))
	ok_or_fail(t, err)
	green := Color{0, 255, 0, 255}
	testing.expect(
		t,
		text_named(t, out, "Inside").color == green,
		"inherited text is not green after the update",
	)
	testing.expect(
		t,
		text_named(t, out, "Own colour").color == RED,
		"text with its own colour changed",
	)
	testing.expect(
		t,
		node_named(t, out, "svg").(^SVG).color == green,
		"svg is not green after the update",
	)
}

@(test)
test_rich_text :: proc(t: ^testing.T) {
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<p data-name="T" style="color: #333">
		Read   the <b>docs</b>, <em style="color: #0000ff">now</em><br>
		or <code>later</code> <a style="text-decoration: underline">here</a>
	</p>`,
	)

	testing.expectf(t, len(result.warnings) == 0, "warned:\n%s", warning_lines(result.warnings[:]))
	text := text_named(t, doc, "T")
	testing.expectf(
		t,
		plain_text(text) == "Read the docs, now\nor later here",
		"text %q (white space collapsed like CSS)",
		plain_text(text),
	)

	want := []Span {
		{text = "Read the "},
		{text = "docs", font_weight = 700},
		{text = ", "},
		{text = "now", italic = true, color = Color{0, 0, 255, 255}},
		{text = "\nor "},
		{text = "later", font_family = "Roboto Mono"},
		{text = " "},
		{text = "here", decoration = Decoration{lines = {.Underline}}},
	}

	if len(text.spans) != len(want) {
		testing.fail_now(t, fmt.tprintf("spans %+v", text.spans))
	}
	for want_span, i in want {
		testing.expectf(
			t,
			text.spans[i] == want_span,
			"span %d is %+v, want %+v",
			i,
			text.spans[i],
			want_span,
		)
	}

	// Formatting that covers all of a text is the text's own style.
	doc, _ = write_into(t, doc, "5-0", `<p data-name="B"><strong>All bold</strong></p>`)
	bold := text_named(t, doc, "B")
	testing.expectf(t, len(bold.spans) == 0 && bold.font_weight == 700, "got %+v", bold^)
}

@(test)
test_layout_mapping :: proc(t: ^testing.T) {
	Case :: struct {
		name, html: string,
		check:      proc(box: ^Box) -> bool,
	}

	cases := []Case {
		{
			"a block is a stretching column",
			`<div data-name="F"><div></div></div>`,
			proc(box: ^Box) -> bool {
				return box.layout == .Column && box.align == .Stretch && box.w.mode == .Hug
			},
		},
		{
			"flex row",
			`<div data-name="F" style="display: flex; gap: 16px; align-items: center; justify-content: space-evenly; flex-wrap: wrap"></div>`,
			proc(box: ^Box) -> bool {
				return(
					box.layout == .Row &&
					box.gap == 16 &&
					box.align == .Center &&
					box.justify == .Space_Evenly &&
					box.wrap \
				)
			},
		},
		{
			"padding takes 1 to 4 values",
			`<div data-name="F" style="padding: 1px 2px 3px"></div>`,
			proc(box: ^Box) -> bool {
				return box.padding == (Sides{1, 2, 3, 2})
			},
		},
		{
			"a longhand after a shorthand wins",
			`<div data-name="F" style="padding: 10px; padding-left: 4px"></div>`,
			proc(box: ^Box) -> bool {
				return box.padding == (Sides{10, 10, 10, 4})
			},
		},
		{
			"borders are strokes that also pad",
			`<div data-name="F" style="border: 2px solid red; padding: 8px"></div>`,
			proc(box: ^Box) -> bool {
				stroke, _ := box.stroke.?
				return(
					stroke.width == (Sides{2, 2, 2, 2}) &&
					stroke.color == RED &&
					box.padding == (Sides{10, 10, 10, 10}) \
				)
			},
		},
		{
			"one side border",
			`<div data-name="F" style="border-bottom: 1px solid #eee"></div>`,
			proc(box: ^Box) -> bool {
				stroke, _ := box.stroke.?
				return stroke.width == (Sides{0, 0, 1, 0})
			},
		},
		{
			"dashed borders on a baseline row",
			`<div data-name="F" style="display: flex; align-items: baseline; border: 1px dashed #ccc"><p style="align-self: baseline">a</p></div>`,
			proc(box: ^Box) -> bool {
				stroke, _ := box.stroke.?
				child_align, _ := base_of(box.children[0]).align_self.?
				return(
					stroke.style == .Dashed &&
					box.align == .Baseline &&
					child_align == .Baseline \
				)
			},
		},
		{
			"radius shorthand and percentages of a fixed box",
			`<div data-name="F" style="width: 40px; height: 40px; border-radius: 50% 4px"></div>`,
			proc(box: ^Box) -> bool {
				pct := box.radius_pct == (Corners{50, 0, 50, 0})
				return pct && box.radius == (Corners{0, 4, 0, 4})
			},
		},
		{
			"a corner with no height is square, and its two radii keep their own percentages",
			`<div data-name="F" style="border-radius: 10% 10% 8% 5px / 0 5px 20% 10%"></div>`,
			proc(box: ^Box) -> bool {
				across := box.radius == (Corners{0, 0, 0, 5})
				across &&= box.radius_pct == (Corners{0, 10, 8, 0})
				down := box.radius_y == (Corners{0, 5, 0, 0})
				down &&= box.radius_pct_y == (Corners{0, 0, 20, 10})
				return across && down
			},
		},
		{
			"start is a side of the box, flex-start of a line that runs backwards",
			`<div data-name="F" style="display: flex; flex-flow: row-reverse wrap-reverse; justify-content: start; align-items: end; align-content: start"><p style="align-self: start">a</p><p style="align-self: flex-start">b</p></div>`,
			proc(box: ^Box) -> bool {
				first, _ := base_of(box.children[0]).align_self.?
				second, _ := base_of(box.children[1]).align_self.?
				content, _ := box.grid.align_content.?
				return(
					box.justify == .End &&
					box.align == .Start &&
					content == .End &&
					first == .End &&
					second == .Start \
				)
			},
		},
		{
			"flex-start follows a line that runs backwards",
			`<div data-name="F" style="display: flex; flex-direction: column-reverse; justify-content: flex-end; align-items: start"></div>`,
			proc(box: ^Box) -> bool {
				return box.justify == .End && box.align == .Start
			},
		},
		{
			"background shorthand with a gradient",
			`<div data-name="F" style="background: linear-gradient(to bottom, red, blue 80%)"></div>`,
			proc(box: ^Box) -> bool {
				gradient, ok := box.fill.(Gradient)
				return(
					ok &&
					gradient.angle == 180 &&
					len(gradient.stops) == 2 &&
					gradient.stops[1].pos == 0.8 \
				)
			},
		},
		{
			"radial and conic gradients",
			`<div data-name="F" style="background: radial-gradient(circle 40px at 20% top, red 0, blue 30px), conic-gradient(from 90deg at center, red, blue 0.5turn), #fff"></div>`,
			proc(box: ^Box) -> bool {
				radial, radial_ok := box.fill.(Gradient)
				conic, conic_ok := box.layers[0].(Gradient)
				return(
					radial_ok &&
					conic_ok &&
					radial.kind == .Radial &&
					radial.circle &&
					radial.extent == .Sized &&
					radial.radius[0] == Length{40, false} &&
					radial.at == [2]Length{{20, true}, {0, true}} &&
					radial.stops[1] == Stop{color = {0, 0, 255, 255}, pos = 30, px = true} &&
					conic.kind == .Conic &&
					conic.angle == 90 &&
					conic.stops[1].pos == 0.5 &&
					box.under == WHITE \
				)
			},
		},
		{
			"background layers keep their size, position and repeat",
			`<div data-name="F" style="background-image: radial-gradient(#000 1px, transparent 1px), linear-gradient(red, blue); background-size: 16px 16px, auto; background-position: 4px 50%; background-repeat: repeat, no-repeat"></div>`,
			proc(box: ^Box) -> bool {
				dots, dots_ok := box.fill.(Gradient)
				under, under_ok := box.layers[0].(Gradient)
				return(
					dots_ok &&
					under_ok &&
					dots.tile.sized &&
					dots.tile.size == [2]f64{16, 16} &&
					dots.tile.position == [2]Length{{4, false}, {50, true}} &&
					dots.tile.repeat == [2]bool{true, true} &&
					!under.tile.sized &&
					under.tile.position == [2]Length{{4, false}, {50, true}} &&
					under.tile.repeat == [2]bool{false, false} \
				)
			},
		},
		{
			"lucide icons by name",
			`<div data-name="F" style="display: flex"><i data-lucide="search"></i><i data-lucide="check" size="16" stroke-width="3" style="color: red"></i></div>`,
			proc(box: ^Box) -> bool {
				search, search_ok := box.children[0].(^SVG)
				check, check_ok := box.children[1].(^SVG)
				return(
					search_ok &&
					check_ok &&
					search.name == "search" &&
					search.w.px == 24 &&
					strings.contains(search.markup, `<circle cx="11" cy="11" r="8">`) &&
					check.w.px == 16 &&
					check.h.px == 16 &&
					strings.contains(check.markup, `stroke-width="3"`) &&
					check.color == Color{255, 0, 0, 255} \
				)
			},
		},
		{
			"background shorthand with an image",
			`<div data-name="F" style="background: url('https://x.test/a.png') center / contain no-repeat"></div>`,
			proc(box: ^Box) -> bool {
				image, ok := box.fill.(Image_Fill)
				return(
					ok &&
					image ==
						(Image_Fill {
									src = "https://x.test/a.png",
									fit = .Contain,
									position = POSITION_CENTER,
								}) \
				)
			},
		},
		{
			"box-shadow lists",
			`<div data-name="F" style="box-shadow: 0 1px 2px rgba(0,0,0,.1), 0 8px 24px -4px #0003"></div>`,
			proc(box: ^Box) -> bool {
				return(
					len(box.shadows) == 2 &&
					box.shadows[0] == (Shadow{y = 1, blur = 2, color = {0, 0, 0, 26}}) &&
					box.shadows[1] ==
						(Shadow{y = 8, blur = 24, spread = -4, color = {0, 0, 0, 51}}) \
				)
			},
		},
		{
			"absolute with inset",
			`<div style="position: relative; border: 1px solid #000"><div data-name="F" style="position: absolute; inset: 0 8px auto auto"></div></div>`,
			proc(box: ^Box) -> bool {
				return(
					box.positioning == .Absolute &&
					box.y == 1.0 &&
					box.right == 9.0 &&
					box.x == nil \
				)
			},
		},
	}

	for test_case in cases {
		doc, result := write_into(t, new_doc(t), "5-0", test_case.html)
		testing.expectf(
			t,
			len(result.warnings) == 0,
			"%s warned:\n%s",
			test_case.name,
			warning_lines(result.warnings[:]),
		)

		box := box_named(t, doc, "F")
		testing.expectf(t, test_case.check(box), "%s: got %+v", test_case.name, box^)
	}
}

@(test)
test_sizes :: proc(t: ^testing.T) {
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div style="display: flex; padding: 0 100px">
		<div data-name="Grow" style="flex: 1"></div>
		<div data-name="Basis" style="flex: 0 0 120px"></div>
		<div data-name="Hug" style="width: fit-content"></div>
		<div data-name="Half" style="width: 50%; height: 10px"></div>
		<div data-name="Tall" style="height: 100%"></div>
	</div>
	<img data-name="Cover" src="https://x.test/c.jpg" style="width: 100%; aspect-ratio: 16 / 9; object-fit: cover">
	<svg data-name="Icon" viewBox="0 0 32 16" height="8"><path d="M0 0h1"/></svg>`,
	)

	testing.expectf(t, len(result.warnings) == 0, "warned:\n%s", warning_lines(result.warnings[:]))
	sizes := map[string][2]Size {
		"Grow"  = {SIZE_FILL, SIZE_HUG},
		"Basis" = {SIZE_HUG, SIZE_HUG},
		"Hug"   = {SIZE_HUG, SIZE_HUG},
		"Half"  = {{mode = .Percent, percent = 50}, fixed(10)},
		"Tall"  = {SIZE_HUG, {mode = .Percent, percent = 100}},
		"Cover" = {fixed(800), fixed(450)},
		"Icon"  = {SIZE_HUG, fixed(8)},
	}

	for name, want in sizes {
		node_base := base_of(node_named(t, doc, name))
		testing.expectf(
			t,
			node_base.w == want[0] && node_base.h == want[1],
			"%s is %v×%v, want %v×%v",
			name,
			node_base.w,
			node_base.h,
			want[0],
			want[1],
		)
	}
}

@(test)
test_colors :: proc(t: ^testing.T) {
	cases := map[string]Color {
		"red"                                       = {255, 0, 0, 255},
		"RebeccaPurple"                             = {102, 51, 153, 255},
		"transparent"                               = {},
		"#0f08"                                     = {0, 255, 0, 136},
		"#1a2b3c"                                   = {26, 43, 60, 255},
		"rgb(10 20 30 / 50%)"                       = {10, 20, 30, 128},
		"rgba(10, 20, 30, .5)"                      = {10, 20, 30, 128},
		"rgb(100%, 0%, 0%)"                         = {255, 0, 0, 255},
		"hsl(120 100% 25%)"                         = {0, 128, 0, 255},
		"hsla(120deg, 100%, 25%, 0.5)"              = {0, 128, 0, 128},
		"hwb(0 0% 0%)"                              = {255, 0, 0, 255},
		"oklch(0.628 0.2577 29.23)"                 = {255, 0, 0, 255},
		"oklch(62.8% 0.2577 29.23 / 1)"             = {255, 0, 0, 255},
		"oklab(1 0 0)"                              = {255, 255, 255, 255},
		"color-mix(in srgb, red, blue)"             = {128, 0, 128, 255},
		"color-mix(in srgb, red 25%, transparent)"  = {255, 0, 0, 64},
		"color-mix(in oklab, white 20%, black 30%)" = {72, 72, 72, 128},
		"rgb(from #ff0000 r g b / 50%)"             = {255, 0, 0, 128},
		"rgb(from red b g r)"                       = {0, 0, 255, 255},
		"hsl(from red calc(h + 120) s l)"           = {0, 255, 0, 255},
		"lab(100% 0 0)"                             = {255, 255, 255, 255},
		"color(srgb 1 0 0 / 0.5)"                   = {255, 0, 0, 128},
	}

	for value, want in cases {
		got, ok := parse_color(value)
		testing.expectf(t, ok && got == want, "%s is %v (ok %v), want %v", value, got, ok, want)
	}

	for bad in ([]string{"redd", "#12", "rgb(1, 2)", "hsl(x 1% 1%)", "color-mix(red, blue)", "color-mix(in srgb, red 0%, blue 0%)", "rgb(from red r g)", "rgb(from red calc(r + q) g b)"}) {
		_, ok := parse_color(bad)
		testing.expectf(t, !ok, "%s parsed as a colour", bad)
	}
}

@(test)
test_font_shorthand :: proc(t: ^testing.T) {
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<p data-name="T" style="font: italic 600 18px/1.4 'Playfair Display', serif">T</p>`,
	)

	testing.expectf(t, len(result.warnings) == 0, "warned:\n%s", warning_lines(result.warnings[:]))
	typography := text_named(t, doc, "T").typography

	testing.expectf(
		t,
		typography.italic &&
		typography.font_weight == 600 &&
		typography.font_size == 18 &&
		typography.line_height == 1.4 &&
		typography.font_family == "Playfair Display",
		"got %+v",
		typography,
	)
}

@(test)
test_warnings :: proc(t: ^testing.T) {
	Case :: struct {
		html: string,
		want: []string,
	}

	cases := []Case {
		{`<div class="card">x</div>`, {"classes are not supported"}},
		{`<style>.a{}</style><div>x</div>`, {"<style> is not supported"}},
		{
			`<div style="transform: translate(-50%, -50%) matrix3d(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)">x</div>`,
			{"matrix3d() is not supported"},
		},
		{`<div style="foo-bar: 1">x</div>`, {"foo-bar: 1 — property is not supported"}},
		{
			`<div style="position: relative; top: min(10px, 5%)">x</div>`,
			{"min(), max() and clamp() take a percentage only in a width or height"},
		},
		{`<div style="color: var(--fg)">x</div>`, {"this project has no theme"}},
		{
			`<p style="font-family: 'Comic Sans MS', cursive">x</p>`,
			{"Comic Sans MS is not a Google Font"},
		},
		{`<p style="font-family: Inter; font-weight: 950">x</p>`, {"Inter has no weight 950"}},
		{
			`<p>Status: <span style="background: #fee; padding: 5%">late</span></p>`,
			{"placed on their own line", "sits beside elements"},
		},
		{`<img alt="x"><div>x</div>`, {"<img> needs a src"}},
		{`<video src="demo.mp4"></video><div>x</div>`, {"<video> needs the path of a video file"}},
		{`<i data-lucide="no-such-icon"></i><div>x</div>`, {"no lucide icon has that name"}},
		{`<div style="filter: blur(4px) glow(2)">x</div>`, {"use up to 8 of blur()"}},
		{`<div style="clip-path: path('M0 0')">x</div>`, {"use inset(), circle()"}},
		{`<div style="mix-blend-mode: dodge">x</div>`, {"use multiply, screen"}},
		{`<div style="mask-image: url(a.png)">x</div>`, {"masks take a gradient"}},
		{`<p style="text-shadow: inset 0 1px 2px #000">x</p>`, {"write up to 4 shadows"}},
		{`<img src="photo.png" width="10" height="10">`, {"images need an absolute path or URL"}},
		{`<input type="range"><div>x</div>`, {"this input type is not supported"}},
		{`<div style="top: 10px">x</div>`, {"offsets only move positioned nodes"}},
		{
			`<p style="padding: 0; gap: 4px">x</p>`,
			{"gap: 4px — text nodes have no box to paint or lay out"},
		},
		{
			`<div style="background: linear-gradient(in hsl, red, blue)">x</div>`,
			{"gradients mix colours in srgb, srgb-linear, oklab or oklch"},
		},
	}

	for test_case in cases {
		_, result := write_into(t, new_doc(t), "5-0", test_case.html)
		expect_warnings(t, result.warnings[:], test_case.want)
	}
}

@(test)
test_inline_boxes :: proc(t: ^testing.T) {
	src := `<p data-name="P" style="font-size: 16px">Run <code style="font-size: 13px; padding: 2px 6px; background: #eee; border-radius: 4px">npm <b>install</b></code>, then <a href="https://a.com" style="margin: 0 4px; border-bottom: 1px solid #00f">read <span style="background: #ff0; font-size: 16px">this</span></a></p>`
	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(t, result.warnings[:], nil)

	check :: proc(t: ^testing.T, text: ^Text) {
		testing.expect_value(t, plain_text(text), "Run npm install, then read this")
		testing.expect_value(t, len(text.boxes), 3)
		if len(text.boxes) != 3 || len(text.spans) != 6 do testing.fail_now(t, "wrong runs")

		testing.expect_value(t, text.boxes[0].padding, Sides{2, 6, 2, 6})
		testing.expect_value(t, text.boxes[0].radius, Corners{4, 4, 4, 4})
		testing.expect_value(t, text.boxes[1].padding, Sides{0, 0, 1, 0})
		testing.expect_value(t, text.boxes[1].margin_left, 4)
		testing.expect_value(t, text.boxes[2].parent, 2)
		boxes: [6]int
		for span, i in text.spans do boxes[i] = span.box
		testing.expect_value(t, boxes, [6]int{0, 1, 1, 0, 2, 3})
		testing.expect_value(t, text.spans[2].font_weight.? or_else 0, 700)
		testing.expect_value(t, text.spans[5].font_size.? or_else 16, 16)
		testing.expect_value(t, text.spans[5].link, "https://a.com")
	}
	text := text_named(t, doc, "P")
	check(t, text)

	written := strings.concatenate(
		{`<p data-name="Q" style="font-size: 16px">`, rich_text(text), "</p>"},
	)
	again, _ := write_into(t, new_doc(t), "5-0", written)
	check(t, text_named(t, again, "Q"))

	// Alone, an element with a box is a layer.
	lone, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<p><span data-name="Lone" style="padding: 4px">x</span></p>`,
	)
	testing.expect_value(t, box_named(t, lone, "Lone").padding, Sides{4, 4, 4, 4})
}

@(test)
test_no_nodes :: proc(t: ^testing.T) {
	_, result, err := insert_html(
		new_doc(t),
		Into{parent_id = "5-0"},
		`<style>.a{}</style><!-- nothing -->`,
		nil,
	)
	if !has_err(err, ERR_NO_NODES) {
		testing.fail_now(t, fmt.tprintf("got %q, want ERR_NO_NODES", err))
	}
	expect_warnings(t, result.warnings[:], {"<style> is not supported"})
}

@(test)
test_new_document :: proc(t: ^testing.T) {
	doc, _, err := new_document(9, "  Home   screen ", nil)
	ok_or_fail(t, err)

	testing.expectf(
		t,
		doc.root.id == "9-0" &&
		doc.root.name == "Home screen" &&
		frame_size(doc) == (Dimensions{1440, 900}),
		"got %s %q %v",
		doc.root.id,
		doc.root.name,
		frame_size(doc),
	)

	warnings: [dynamic]Warning
	doc, warnings, err = new_document(
		9,
		"Phone",
		styles_of("width", "390px", "height", "fit-content", "padding", "16px"),
	)
	ok_or_fail(t, err)

	testing.expectf(
		t,
		frame_size(doc) == (Dimensions{390, 900}) &&
		doc.root.padding == (Sides{16, 16, 16, 16}) &&
		doc.hug_h,
		"got %v padding %v hugs height %v",
		frame_size(doc),
		doc.root.padding,
		doc.hug_h,
	)
	expect_warnings(t, warnings[:], nil)

	_, _, err = new_document(0, "x", nil)
	testing.expectf(t, has_err(err, ERR_INVALID_NODE_ID), "file id 0: got %q", err)
}

@(test)
test_node_ids :: proc(t: ^testing.T) {
	id, err := file_id_of("42-7")
	testing.expectf(t, err == "" && id == 42, "file_id_of(42-7) = %d, %q", id, err)

	for bad in ([]string{"42", "x-1", "42-", "0-1", "42-01", "42--1"}) {
		_, err = file_id_of(bad)
		testing.expectf(
			t,
			has_err(err, ERR_INVALID_NODE_ID),
			"file_id_of(%q) = %q, want ERR_INVALID_NODE_ID",
			bad,
			err,
		)
	}

	fixture := fixtures()[1]
	moved, move_err := with_file_id(build_fixture(t, fixture), 555)
	ok_or_fail(t, move_err)

	testing.expect(
		t,
		moved.root.id == "555-0" && canonical(t, moved) == canonical(t, build_fixture(t, fixture)),
		"with_file_id changed more than the ids",
	)
}

// Ids are what agents hold on to between calls, so edits must keep them.
@(test)
test_ids_stable_under_edits :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="List" style="display: flex; flex-direction: column">
		<p data-name="A">A</p><p data-name="B">B</p><div data-name="Box" style="padding: 4px"><p data-name="C">C</p></div></div>`,
	)

	ids := make(map[string]string)
	for name in ([]string{"List", "A", "B", "Box", "C"}) {
		ids[name] = id_named(t, doc, name)
	}
	first_new_id := doc.next_id

	err: string
	doc, _, err = update_styles(
		doc,
		{ids["List"], ids["Box"]},
		styles_of("display", "flex", "flexDirection", "row", "gap", "8px"),
	)
	ok_or_fail(t, err)
	doc, _, err = set_text(doc, ids["A"], "Alpha")
	ok_or_fail(t, err)
	doc, err = move(doc, ids["C"], Into{parent_id = ids["List"], index = 0})
	ok_or_fail(t, err)
	doc, err = rename(doc, ids["B"], "Beta")
	ok_or_fail(t, err)
	doc, _, err = delete_nodes(doc, {ids["Box"]})
	ok_or_fail(t, err)

	result: Write_Result
	doc, result = write_into(t, doc, ids["List"], `<p>New</p>`)

	for name, id in ids {
		if name == "Box" do continue

		_, locate_err := locate(doc, id)
		testing.expectf(t, locate_err == "", "%s lost its id %s: %s", name, id, locate_err)
	}

	testing.expectf(
		t,
		result.ids[0] == node_id(5, first_new_id),
		"new node got %s, want the next unused id %s (deleted ids are never reused)",
		result.ids[0],
		node_id(5, first_new_id),
	)

	testing.expect(t, plain_text(text_named(t, doc, "Alpha")) == "Alpha")
}

@(test)
test_insert_positions :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<p>A</p><p>C</p>`)
	a := base_of(doc.root.children[0]).id
	c := base_of(doc.root.children[1]).id

	Case :: struct {
		target: Target,
		want:   string,
	}
	cases := []Case {
		{Into{parent_id = "5-0"}, "A C X"},
		{Into{parent_id = "5-0", index = 0}, "X A C"},
		{Into{parent_id = "5-0", index = 99}, "A C X"},
		{Before_Node{c}, "A X C"},
		{After_Node{a}, "A X C"},
	}

	for test_case in cases {
		out, _, err := insert_html(doc, test_case.target, `<p>X</p>`, nil)
		ok_or_fail(t, err)

		names := make([dynamic]string)
		for child in out.root.children {
			append(&names, plain_text(child.(^Text)))
		}
		got := strings.join(names[:], " ")
		testing.expectf(
			t,
			got == test_case.want,
			"%v: got %s, want %s",
			test_case.target,
			got,
			test_case.want,
		)
	}

	Err_Case :: struct {
		target: Target,
		want:   string,
	}
	errs := []Err_Case {
		{Into{parent_id = "5-99"}, ERR_UNKNOWN_NODE},
		{Into{parent_id = "6-0"}, ERR_UNKNOWN_NODE},
		{Into{parent_id = a}, ERR_NOT_BOX},
		{Before_Node{"5-0"}, ERR_ROOT},
		{Into{parent_id = "header"}, ERR_INVALID_NODE_ID},
	}

	for test_case in errs {
		_, _, err := insert_html(doc, test_case.target, `<p>X</p>`, nil)
		testing.expectf(
			t,
			has_err(err, test_case.want),
			"%v: got %q, want %q",
			test_case.target,
			err,
			test_case.want,
		)
	}
}

@(test)
test_replace_html :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="Card" style="padding: 8px"><p data-name="Title">Old</p><p data-name="Body">Body</p></div>`,
	)
	card := id_named(t, doc, "Card")
	title := id_named(t, doc, "Title")

	// One new root keeps the replaced id; an element naming a replaced node keeps that node's id.
	out, result, err := replace_html(
		doc,
		card,
		strings.concatenate(
			{
				`<section data-name="Card 2" style="padding: 24px"><p id="`,
				title,
				`">New</p><p>Extra</p></section>`,
			},
		),
		nil,
	)
	ok_or_fail(t, err)
	testing.expectf(
		t,
		len(result.ids) == 1 && result.ids[0] == card,
		"ids %v, want [%s]",
		result.ids,
		card,
	)

	got := text_named(t, out, "Title")
	testing.expectf(
		t,
		got.id == title && plain_text(got) == "New",
		"title is %s %q",
		got.id,
		plain_text(got),
	)

	_, locate_err := locate(out, id_named(t, doc, "Body"))
	testing.expectf(
		t,
		has_err(locate_err, ERR_UNKNOWN_NODE),
		"the replaced body still exists: %q",
		locate_err,
	)

	// Two roots get new ids; the replaced id is gone.
	_, result, err = replace_html(doc, card, `<p>One</p><p>Two</p>`, nil)
	ok_or_fail(t, err)
	testing.expectf(
		t,
		len(result.ids) == 2 && result.ids[0] != card && result.ids[1] != card,
		"ids %v",
		result.ids,
	)

	_, _, err = replace_html(doc, "5-0", `<p>x</p>`, nil)
	testing.expectf(t, has_err(err, ERR_ROOT), "replacing the root: %q", err)

	// An id that is still in use elsewhere is not taken over.
	_, result, err = insert_html(
		doc,
		Into{parent_id = "5-0"},
		strings.concatenate({`<p id="`, title, `">Copy</p>`}),
		nil,
	)
	ok_or_fail(t, err)
	testing.expectf(t, result.ids[0] != title, "insert reused the live id %s", title)
	expect_warnings(t, result.warnings[:], {"that node is already in the frame"})
}

@(test)
test_update_styles :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="Row" style="display: flex; gap: 8px; padding: 12px 16px; background: #eee; border-radius: 8px">
		<div data-name="Grow" style="flex: 1"></div>
		<p data-name="Label" style="color: #333">Hello <b style="color: #f00">world</b></p>
	</div>`,
	)
	row := id_named(t, doc, "Row")
	label := id_named(t, doc, "Label")
	grow := id_named(t, doc, "Grow")

	out, result, err := update_styles(
		doc,
		{row},
		styles_of(
			"paddingLeft",
			"40px",
			"padding",
			"4px",
			"backgroundColor",
			"",
			"border-radius",
			"",
			"flexDirection",
			"column",
		),
	)
	ok_or_fail(t, err)

	row_box := box_named(t, out, "Row")
	testing.expectf(
		t,
		row_box.padding == (Sides{4, 4, 4, 40}) &&
		row_box.fill == nil &&
		row_box.radius == (Corners{}) &&
		row_box.layout == .Column &&
		row_box.gap == 8,
		"got padding %v fill %v radius %v layout %v gap %v",
		row_box.padding,
		row_box.fill,
		row_box.radius,
		row_box.layout,
		row_box.gap,
	)

	testing.expectf(
		t,
		len(result.warnings) == 0 && result.resized == nil,
		"warnings %v resized %v",
		result.warnings,
		result.resized,
	)

	// A side refines the colour set on all of them, whatever order the map gives.
	bordered, _, border_err := update_styles(
		doc,
		{row},
		styles_of(
			"border-bottom",
			"2px solid #0f6cbd",
			"border-color",
			"#d1d1d1",
			"border",
			"1px solid #000",
		),
	)
	ok_or_fail(t, border_err)

	stroke, _ := box_named(t, bordered, "Row").stroke.?
	testing.expectf(
		t,
		stroke.width == (Sides{1, 1, 2, 1}) &&
		stroke_side_color(stroke, 2) == (Color{0x0f, 0x6c, 0xbd, 255}) &&
		stroke_side_color(stroke, 0) == (Color{0xd1, 0xd1, 0xd1, 255}),
		"got stroke %+v",
		stroke,
	)

	// flex: 1 now grows the height, as CSS would in a column.
	grow_base := base_of(node_named(t, out, "Grow"))
	testing.expectf(
		t,
		grow_base.w == SIZE_HUG && grow_base.h == SIZE_FILL,
		"%s is %v×%v after the row became a column",
		grow,
		grow_base.w,
		grow_base.h,
	)

	// Text styles on a text apply to all of it, spans included.
	out, _, err = update_styles(doc, {label}, styles_of("color", "blue", "fontSize", "20px"))
	ok_or_fail(t, err)
	text := text_named(t, out, "Label")
	testing.expectf(
		t,
		text.color == (Color{0, 0, 255, 255}) &&
		text.font_size == 20 &&
		text.spans[1].color != nil,
		"got %+v spans %+v",
		text.typography,
		text.spans,
	)

	_, result, err = update_styles(doc, {label}, styles_of("gap", "4px"))
	ok_or_fail(t, err)
	expect_warnings(t, result.warnings[:], {"gap: 4px — text nodes have no box"})

	// A fill or padding makes the text a box around it, as write_html does, keeping its id.
	out, _, err = update_styles(
		doc,
		{label},
		styles_of("backgroundColor", "red", "padding", "4px 8px"),
	)
	ok_or_fail(t, err)

	wrapped, is_box := node_named(t, out, "Label").(^Box)
	wrapped_ok :=
		is_box &&
		wrapped.id == label &&
		wrapped.padding == (Sides{4, 8, 4, 8}) &&
		len(wrapped.children) == 1
	if !wrapped_ok {
		testing.fail_now(t, fmt.tprintf("got %v", node_named(t, out, "Label")))
	}
	inner, inner_is_text := wrapped.children[0].(^Text)
	testing.expectf(
		t,
		inner_is_text && plain_text(inner) == "Hello world",
		"inside: %v",
		wrapped.children[0],
	)

	out, result, err = update_styles(doc, {"5-0"}, styles_of("width", "1024px", "height", "768px"))
	ok_or_fail(t, err)
	size, resized := result.resized.?
	testing.expectf(
		t,
		resized && size == (Dimensions{1024, 768}) && frame_size(out) == size,
		"resized %v, size %v",
		result.resized,
		frame_size(out),
	)

	_, _, err = update_styles(doc, {"5-404"}, styles_of("color", "red"))
	testing.expectf(t, has_err(err, ERR_UNKNOWN_NODE), "unknown node: %q", err)
}

@(test)
test_set_text :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<p data-name="T" style="font-weight: 500">Old</p><button data-name="Button" style="padding: 8px 12px; background: #000; color: #fff">Go</button><hr data-name="Line">`,
	)

	id := id_named(t, doc, "T")
	out, warnings, err := set_text(doc, id, "Line one\nline <b>two</b>")
	if err != "" || len(warnings) > 0 {
		testing.fail_now(t, fmt.tprintf("%s %v", err, warnings))
	}

	text := text_named(t, out, "T")
	testing.expectf(
		t,
		plain_text(text) == "Line one\nline two" &&
		text.spans[1].font_weight == 700 &&
		text.font_weight == 500,
		"got %q %+v",
		plain_text(text),
		text.spans,
	)

	// A box around one text is that text's layer.
	button := box_named(t, doc, "Button")
	out, _, err = set_text(doc, button.id, "Stop")
	ok_or_fail(t, err)
	inner := box_named(t, out, "Button").children[0].(^Text)
	testing.expectf(
		t,
		plain_text(inner) == "Stop",
		"set_text on a button box: %q",
		plain_text(inner),
	)

	_, _, err = set_text(doc, id_named(t, doc, "Line"), "x")
	testing.expectf(t, has_err(err, ERR_NOT_TEXT), "set_text on a rect: %q", err)
}

// text-transform stays a property of the text: set_text, get_html and the stored scene keep it.
@(test)
test_text_transform_survives_edits :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<span data-name="Label" style="text-transform: uppercase">Next up</span>`,
	)

	id := id_named(t, doc, "Label")
	err: string
	doc, _, err = set_text(doc, id, "Later <b>today</b>")
	ok_or_fail(t, err)
	doc = stored_again(t, doc)
	out := must_html(t, doc, id)

	testing.expectf(
		t,
		strings.contains(out, "text-transform: uppercase") &&
		strings.contains(out, `>Later <b>today</b>`),
		"get_html lost the transform: %s",
		out,
	)

	doc, _, err = update_styles(doc, {id}, styles_of("text-transform", "none"))
	ok_or_fail(t, err)
	text := text_named(t, doc, "Label")
	testing.expectf(
		t,
		text.transform == .None && plain_text(text) == "Later today",
		"text-transform: none left %q %v",
		plain_text(text),
		text.transform,
	)
}

// word-break, overflow-wrap and text-wrap inherit, survive storing and write back.
@(test)
test_text_wrap :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="Card" style="width: 200px; overflow-wrap: anywhere; text-wrap: balance"><p data-name="Title" style="word-break: break-all">A title</p><p data-name="Line" style="text-wrap: nowrap">One line</p></div>`,
	)
	doc = stored_again(t, doc)

	title := text_named(t, doc, "Title")
	want := Text_Wrap{.Break_All, .Anywhere, .Balance}
	testing.expectf(t, title.typography.wrap == want, "title wrap %v", title.typography.wrap)
	testing.expectf(t, text_named(t, doc, "Line").no_wrap, "text-wrap: nowrap kept wrapping")

	out := must_html(t, doc, id_named(t, doc, "Card"))
	for decl in ([]string{"overflow-wrap: anywhere", "text-wrap: balance", "word-break: break-all"}) {
		testing.expectf(t, strings.contains(out, decl), "get_html lost %s: %s", decl, out)
	}
}

// Parts of a text keep their own font size, and sup and sub raise or lower their baseline as
// Chrome does: by a third of the parent's size plus 1px, or a fifth plus 1px.
@(test)
test_span_sizes :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<p data-name="Line" style="font-size: 18px">Price <span style="font-size: 30px">$5</span> x<sup>2</sup> H<sub>2</sub></p>`,
	)
	doc = stored_again(t, doc)

	line := text_named(t, doc, "Line")
	testing.expectf(t, len(line.spans) == 6, "spans: %v", line.spans)
	if len(line.spans) != 6 do return

	testing.expect(t, line.font_size == 18)
	testing.expect(t, (line.spans[1].font_size.? or_else 0) == 30)
	testing.expect(t, (line.spans[3].font_size.? or_else 0) == 15)
	testing.expect(t, (line.spans[3].shift.? or_else 0) == 7)
	testing.expect(t, (line.spans[5].shift.? or_else 0) == -4.6)
}

// filter, backdrop-filter, mix-blend-mode, clip-path, mask-image, background-clip: text and
// text-shadow parse into the model, survive storing and write back.
@(test)
test_effects :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="Card" style="width: 200px; text-shadow: 0 1px 2px #000; filter: blur(2px) drop-shadow(0 4px 8px rgba(0, 0, 0, 0.5)) grayscale(50%); backdrop-filter: blur(10px); mix-blend-mode: multiply; clip-path: polygon(0 0, 100% 0, 50% 100%); mask-image: linear-gradient(#000, transparent)"><h1 data-name="Title" style="background: linear-gradient(90deg, red, blue); background-clip: text; color: transparent">Hi</h1><p data-name="Line">There</p></div>`,
	)
	doc = stored_again(t, doc)

	card := box_named(t, doc, "Card")
	effects := card.effects
	testing.expect(t, len(effects.filter) == 3 && effects.filter[1].kind == .Drop_Shadow)
	testing.expect(t, effects.filter[1].shadow.blur == 8 && effects.filter[2].amount == 0.5)
	testing.expect(t, len(effects.backdrop) == 1 && effects.backdrop[0].amount == 10)
	testing.expect(t, effects.blend == .Multiply)
	clip, has_clip := effects.clip.?
	testing.expect(t, has_clip && clip.kind == .Polygon && len(clip.points) == 3)
	_, is_gradient := effects.mask.(Gradient)
	testing.expect(t, is_gradient)

	line := text_named(t, doc, "Line")
	testing.expectf(t, line.typography.shadows.count == 1, "text-shadow did not inherit")

	out := must_html(t, doc, id_named(t, doc, "Card"))
	for decl in ([]string{"filter: blur(2px)", "background-clip: text", "mix-blend-mode: multiply"}) {
		testing.expectf(t, strings.contains(out, decl), "get_html lost %s: %s", decl, out)
	}

	clip_css := clip_path_css(clip)
	testing.expectf(
		t,
		clip_css == "polygon(0 0, 100% 0, 50% 100%)",
		"clip-path wrote %s",
		clip_css,
	)
	filters := filters_css(effects.filter[:])
	testing.expectf(
		t,
		filters == "blur(2px) drop-shadow(0 4px 8px rgba(0, 0, 0, 0.502)) grayscale(0.5)",
		"filter wrote %s",
		filters,
	)
}

// An absolute element whose parent has no position moves to the positioned ancestor a browser
// places it against; without insets on both axes it stays, as its static position matters.
@(test)
test_absolute_containing_block :: proc(t: ^testing.T) {
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="Outer" style="position: relative; width: 240px; height: 160px; padding: 20px"><div data-name="Inner" style="width: 120px; height: 80px"><span data-name="Corner" style="position: absolute; right: 8px; bottom: 8px">x</span></div></div>`,
	)
	expect_warnings(t, result.warnings[:], nil)
	outer := box_named(t, doc, "Outer")
	testing.expectf(t, len(outer.children) == 2, "Outer children %v", outer.children)

	_, result = write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="Outer" style="position: relative; width: 240px; height: 160px"><div data-name="Inner" style="width: 120px; height: 80px"><span data-name="Corner" style="position: absolute; right: 8px">x</span></div></div>`,
	)
	expect_warnings(t, result.warnings[:], {"its parent has no position"})

	doc, result = write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="Card" style="position: relative; width: 200px; height: 100px"><span data-name="Badge" style="position: absolute; top: 8px; right: 8px">New</span></div>`,
	)

	card := box_named(t, doc, "Card")
	badge := base_of(node_named(t, doc, "Badge"))
	testing.expectf(
		t,
		len(result.warnings) == 0 &&
		len(card.children) == 1 &&
		badge.positioning == .Absolute &&
		badge.right == 8.0,
		"warnings %v children %v",
		result.warnings,
		card.children,
	)
	testing.expect(t, strings.contains(must_html(t, doc, card.id), "position: relative"))
}

@(test)
test_rename_and_delete :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="Box" style="padding: 4px"><p data-name="In">In</p></div><p data-name="Out">Out</p>`,
	)

	box := id_named(t, doc, "Box")
	out, err := rename(doc, box, "  Hero card ")
	testing.expectf(t, err == "" && id_named(t, out, "Hero card") == box, "rename: %q", err)
	_, err = rename(doc, box, "  ")
	testing.expect(t, err != "", "an empty name was accepted")

	removed: [dynamic]string
	out, removed, err = delete_nodes(doc, {box, id_named(t, doc, "In")})
	ok_or_fail(t, err)

	testing.expectf(
		t,
		len(removed) == 2 && len(out.root.children) == 1,
		"removed %v, children %d",
		removed,
		len(out.root.children),
	)

	_, _, err = delete_nodes(doc, {"5-0"})
	testing.expectf(t, has_err(err, ERR_ROOT), "delete root: %q", err)
	_, _, err = delete_nodes(doc, {"5-77"})
	testing.expectf(t, has_err(err, ERR_UNKNOWN_NODE), "delete unknown: %q", err)
}

@(test)
test_duplicate_and_move :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="Card" style="padding: 8px"><p data-name="Title">Title</p></div><div data-name="Other"></div>`,
	)
	card := id_named(t, doc, "Card")
	other := id_named(t, doc, "Other")
	title := id_named(t, doc, "Title")

	out, copied, err := duplicate(doc, card, nil)
	ok_or_fail(t, err)
	testing.expectf(
		t,
		out.root.children[1].(^Box).id == copied.id &&
		copied.ids[card] == copied.id &&
		copied.ids[title] != title,
		"copy %+v",
		copied,
	)

	// Across frames the copy is numbered by the destination.
	other_frame, _, _ := new_document(8, "Other board", nil)
	other_frame, copied, err = duplicate_to(doc, other_frame, card, Into{parent_id = "8-0"})
	ok_or_fail(t, err)
	testing.expectf(
		t,
		copied.id == "8-1" && copied.ids[title] == "8-2" && len(other_frame.root.children) == 1,
		"copy %+v",
		copied,
	)

	out, err = move(doc, card, Into{parent_id = other})
	ok_or_fail(t, err)
	moved := box_named(t, out, "Other")
	testing.expectf(
		t,
		len(moved.children) == 1 && base_of(moved.children[0]).id == card,
		"move into other: %v",
		ids_of(moved.children[:]),
	)

	out, err = move(doc, other, Before_Node{card})
	testing.expectf(t, err == "" && base_of(out.root.children[0]).id == other, "reorder: %q", err)

	Move_Case :: struct {
		id:     string,
		target: Target,
		want:   string,
	}

	move_cases := []Move_Case {
		{card, Into{parent_id = card}, ERR_INVALID_MOVE},
		{"5-0", Into{parent_id = card}, ERR_ROOT},
		{card, Into{parent_id = title}, ERR_NOT_BOX},
		{card, After_Node{card}, ERR_INVALID_MOVE},
	}
	for test_case in move_cases {
		_, move_err := move(doc, test_case.id, test_case.target)
		testing.expectf(
			t,
			has_err(move_err, test_case.want),
			"move %s to %v: %q, want %q",
			test_case.id,
			test_case.target,
			move_err,
			test_case.want,
		)
	}

	nested, _ := write_into(t, doc, card, `<div data-name="Inner"></div>`)
	_, err = move(nested, card, Into{parent_id = id_named(t, nested, "Inner")})
	testing.expectf(t, has_err(err, ERR_INVALID_MOVE), "move into own descendant: %q", err)

	moved_from, moved_into, moved_across, move_err := move_to(
		doc,
		other_frame,
		title,
		Into{parent_id = "8-0", index = 0},
	)
	ok_or_fail(t, move_err)
	_, locate_err := locate(moved_from, title)

	testing.expectf(
		t,
		has_err(locate_err, ERR_UNKNOWN_NODE) &&
		base_of(moved_into.root.children[0]).id == moved_across.id &&
		moved_across.ids[title] == moved_across.id,
		"move across: %q %+v",
		locate_err,
		moved_across,
	)

	_, _, _, move_err = move_to(doc, doc, title, Into{parent_id = "5-0"})
	testing.expectf(
		t,
		has_err(move_err, ERR_INVALID_MOVE),
		"move_to within one frame: %q",
		move_err,
	)
}

@(test)
test_queries :: proc(t: ^testing.T) {
	doc := build_fixture(t, fixtures()[1])
	summary, err := tree_summary(doc, doc.root.id, 1, nil)
	ok_or_fail(t, err)

	want := `box 102-0 "mobile" 390×844
  box 102-1 "Status bar" ?×54 (2 children)
  box 102-6 "header" (2 children)
  box 102-9 "Tasks" (2 children)
  box 102-18 "Tab bar" ?×84 (2 children)
`

	got := summary_string(summary)
	testing.expectf(t, got == want, "summary:\n%s\nwant:\n%s", got, want)

	location, locate_err := locate(doc, "102-14")
	ok_or_fail(t, locate_err)

	path := make([dynamic]string)
	for ancestor in location.ancestors {
		append(&path, ancestor.name)
	}
	path_text := strings.join(path[:], " > ")
	testing.expectf(
		t,
		path_text == "mobile > Tasks > Task > Box" && location.index == 1,
		"ancestors %s index %d",
		path_text,
		location.index,
	)

	faces := fonts(build_fixture(t, fixtures()[2]))
	testing.expectf(
		t,
		len(faces) == 4 &&
		faces[0] == (Font_Face{family = "Inter", weight = 400}) &&
		faces[3] == (Font_Face{family = "Roboto Mono", weight = 400}),
		"fonts %+v",
		faces,
	)

	urls := image_urls(build_fixture(t, fixtures()[2]))
	testing.expectf(
		t,
		len(urls) == 1 && urls[0] == "https://images.designobo.com/noise.png",
		"images %v",
		urls,
	)
}

@(test)
test_limits :: proc(t: ^testing.T) {
	doc := new_doc(t)
	into := Into {
		parent_id = "5-0",
	}

	deep := strings.concatenate(
		{strings.repeat("<div>", MAX_DEPTH + 1), "x", strings.repeat("</div>", MAX_DEPTH + 1)},
	)
	_, _, err := insert_html(doc, into, deep, nil)
	testing.expectf(t, has_err(err, ERR_LIMIT), "deep: %q", err)
	very_deep := strings.concatenate({strings.repeat("<b>", 100_000), "x"})
	_, _, err = insert_html(doc, into, very_deep, nil)
	testing.expectf(t, has_err(err, ERR_LIMIT), "very deep: %q", err)
	deep_calc := strings.concatenate(
		{strings.repeat("(", 100_000), "1", strings.repeat(")", 100_000)},
	)
	_, ok := eval_math(deep_calc, {})
	testing.expect(t, !ok, "very deep calc")
	_, _, err = insert_html(doc, into, strings.repeat(`<div></div>`, MAX_NODES), nil)
	testing.expectf(t, has_err(err, ERR_LIMIT), "many nodes: %q", err)

	_, _, err = insert_html(
		doc,
		into,
		strings.concatenate(
			{
				`<svg width="10" height="10"><path d="`,
				strings.repeat("M0 0L1 1", MAX_SVG_BYTES / 8),
				`"/></svg>`,
			},
		),
		nil,
	)
	testing.expectf(t, has_err(err, ERR_LIMIT), "big svg: %q", err)

	_, _, err = insert_html(
		doc,
		into,
		strings.concatenate({"<p>", strings.repeat("a", MAX_TEXT_BYTES + 1), "</p>"}),
		nil,
	)
	testing.expectf(t, has_err(err, ERR_LIMIT), "big text: %q", err)

	_, _, err = insert_html(doc, into, strings.repeat(" ", MAX_HTML_BYTES + 1), nil)
	testing.expectf(t, has_err(err, ERR_LIMIT), "big html: %q", err)
}

@(test)
test_text_ellipsis :: proc(t: ^testing.T) {
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<p data-name="One" style="white-space: nowrap; overflow: hidden; text-overflow: ellipsis">A long line</p><p data-name="Clamp" style="display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2">Two lines</p>`,
	)

	expect_warnings(t, result.warnings[:], nil)
	one := text_named(t, doc, "One")
	testing.expectf(
		t,
		one.max_lines == 1 && !one.no_wrap,
		"nowrap + overflow + ellipsis: max_lines %d, no_wrap %v",
		one.max_lines,
		one.no_wrap,
	)

	testing.expect(t, text_named(t, doc, "Clamp").max_lines == 2, "line clamp")
	html := must_html(t, doc, "5-0")
	testing.expectf(
		t,
		strings.contains(html, "white-space: nowrap; overflow: hidden; text-overflow: ellipsis"),
		"get_html lost the ellipsis:\n%s",
		html,
	)

	// text-overflow does nothing without nowrap and overflow on the same element, or on a box.
	_, result = write_into(
		t,
		new_doc(t),
		"5-0",
		`<p style="text-overflow: ellipsis">Wraps</p><div style="white-space: nowrap; overflow: hidden; text-overflow: ellipsis; display: flex"><p>Child</p></div>`,
	)
	expect_warnings(t, result.warnings[:], {"truncates nothing", "not the children of a box"})
}

@(test)
test_text_name_follows_text :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<p data-name="Old">Old</p><p data-name="Chosen">Old</p>`,
	)
	derived := id_named(t, doc, "Old")
	chosen := id_named(t, doc, "Chosen")

	out, _, err := set_text(doc, derived, "New words")
	ok_or_fail(t, err)
	testing.expect(
		t,
		text_named(t, out, "New words").id == derived,
		"name did not follow set_text",
	)

	out, _, err = set_text(out, chosen, "New words too")
	ok_or_fail(t, err)
	testing.expect(t, id_named(t, out, "Chosen") == chosen, "a chosen name changed")

	// get_html writes the old name back as data-name; replacing with new text still renames.
	old_html := must_html(t, doc, derived)
	new_html, _ := strings.replace(old_html, ">Old<", ">Replaced<", 1)
	out, _, err = replace_html(doc, derived, new_html, nil)
	ok_or_fail(t, err)
	testing.expect(t, text_named(t, out, "Replaced").id == derived, "replace did not rename")
}

@(test)
test_empty_text_stays_text :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<p data-name="T" style="font-size: 20px; font-weight: 600">Hi</p><p data-name="Nbsp">&nbsp;</p>`,
	)

	id := id_named(t, doc, "T")
	_, is_text := node_named(t, doc, "Nbsp").(^Text)
	testing.expect(t, is_text, "<p>&nbsp;</p> is not a text")

	for content in ([]string{"", "   "}) {
		out, _, err := set_text(doc, id, content)
		ok_or_fail(t, err)
		out, _, err = replace_html(out, id, must_html(t, out, id), nil)
		ok_or_fail(t, err)

		got, ok := node_named(t, out, "T").(^Text)
		testing.expectf(
			t,
			ok && got.font_size == 20 && got.font_weight == 600,
			"set_text %q then replace gave %v",
			content,
			node_named(t, out, "T"),
		)
	}
}

@(test)
test_numbers_out_of_range :: proc(t: ^testing.T) {
	styles := []string {
		"width: 1e308px",
		"width: 1e300px",
		"font-size: 1e12px",
		"font-size: 5000px",
		"aspect-ratio: 1e-300",
		"line-height: 1e9",
		"color: rgb(nan, 0, 0)",
		"width: 1e5rem",
	}
	for style in styles {
		html := strings.concatenate({`<div style="`, style, `">x</div>`})
		doc, result := write_into(t, new_doc(t), "5-0", html)
		testing.expectf(t, len(result.warnings) > 0, "%s: no warning", style)
		err := validate(doc)
		testing.expectf(t, err == "", "%s: %s", style, err)
	}
}

@(test)
test_inherited_only_follows_parent :: proc(t: ^testing.T) {
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="Card" style="color: #333333"><p data-name="Inherits">a</p><p data-name="Explicit" style="color: #333333">b</p></div>`,
	)

	card := id_named(t, doc, "Card")
	out, _, err := update_styles(doc, {card}, styles_of("color", "#ff0000"))
	ok_or_fail(t, err)
	testing.expect(t, text_named(t, out, "Inherits").color == RED, "inheriting text is not red")

	testing.expect(
		t,
		text_named(t, out, "Explicit").color != RED,
		"a colour written on the text changed with its parent",
	)

	// The explicitness survives storage and get_html.
	html := must_html(t, stored_again(t, out), card)
	testing.expectf(
		t,
		strings.contains(html, `data-name="Explicit" style="color: #333333"`),
		"get_html dropped the explicit colour:\n%s",
		html,
	)
}

@(test)
test_whole_text_size :: proc(t: ^testing.T) {
	_, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div style="padding: 8px; background: #eee"><span style="font-size: 15px">All of it</span></div>`,
	)
	expect_warnings(t, result.warnings[:], nil)
}

// The renderer draws svg markup with resvg: only what it draws like a browser gets through.
@(test)
test_svg_markup_allowed_list :: proc(t: ^testing.T) {
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<svg width="24" height="24" viewBox="0 0 24 24"
		xmlns:xlink="http://www.w3.org/1999/xlink" onclick="x()">
		<style>path { fill: red }</style><title>Icon</title>
		<defs><linearGradient id="g"><stop offset="0" stop-color="rgba(255, 0, 0, 50%)"/></linearGradient></defs>
		<path d="M0 0h24" style="fill: hsl(120, 100%, 50%); stroke: url(#g) blue; width: 9px" onload="x()"/>
		<use xlink:href="#g" href2="y"/><textPath>Hi</textPath><image href="a.png"/>
	</svg>`,
	)

	want := `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24"><defs><linearGradient id="g"><stop offset="0" stop-color="#ff000080"></stop></linearGradient></defs><path d="M0 0h24" fill="#00ff00" stroke="url(#g) #0000ff"></path><use href="#g"></use></svg>`
	got := node_named(t, doc, "svg").(^SVG).markup
	testing.expectf(t, got == want, "markup\n got %s\nwant %s", got, want)

	expect_warnings(
		t,
		result.warnings[:],
		{"<style> is not supported", "<textPath> is not supported", "<image> is not supported"},
	)
}

// svg text stays in the markup and inherits the page's font; svg_text reads it for the renderer.
@(test)
test_svg_text :: proc(t: ^testing.T) {
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div style="font-family: Roboto; font-size: 10px; color: #333333">
		<svg width="200" height="100" viewBox="0 0 100 50">
		<g transform="translate(10 5) scale(2)" fill="#ff0000" font-weight="bold">
			<text x="5" y="10" text-anchor="middle" dominant-baseline="central">
				Total <tspan fill="#0000ff" dx="2">42</tspan>
			</text>
		</g>
		<text x="1" y="40" font-size="1.5em" transform="rotate(45)" style="fill: currentColor">Tilted</text>
		<text fill="none">Hidden</text>
	</svg></div>`,
	)

	markup := node_named(t, doc, "svg").(^SVG).markup
	testing.expectf(
		t,
		strings.contains(markup, `font-family="Roboto"`),
		"no inherited family: %s",
		markup,
	)
	testing.expectf(
		t,
		strings.contains(markup, `<tspan fill="#0000ff" dx="2">42</tspan>`),
		"tspan lost: %s",
		markup,
	)

	text := svg_text(markup)
	testing.expect_value(t, text.view, [4]f64{0, 0, 100, 50})
	testing.expect_value(t, len(text.labels), 3)
	if len(text.labels) != 3 do return

	total, number, tilted := text.labels[0], text.labels[1], text.labels[2]
	testing.expect_value(t, total.text, "Total ")
	testing.expect_value(t, total.x, 20)
	testing.expect_value(t, total.y, 25)
	testing.expect_value(t, total.size, 20)
	testing.expect_value(t, total.weight, 700)
	testing.expect_value(t, total.family, "Roboto")
	testing.expect_value(t, total.anchor, Svg_Anchor.Middle)
	testing.expect_value(t, total.baseline, Svg_Baseline.Central)
	testing.expect(t, total.color == Color{255, 0, 0, 255}, "total is not red")

	testing.expect_value(t, number.text, "42")
	testing.expect(t, number.follows, "the tspan does not follow on the line")
	testing.expect_value(t, number.x, 4)
	testing.expect(t, number.color == Color{0, 0, 255, 255}, "tspan is not blue")

	testing.expect_value(t, tilted.size, 15)
	testing.expect(t, tilted.color == nil, "currentColor is not kept")
	testing.expect(t, tilted.skewed, "rotation is not flagged")

	expect_warnings(t, result.warnings[:], {"svg text is drawn without rotation or skew"})
}

@(test)
test_malformed_html_is_rejected :: proc(t: ^testing.T) {
	cases := [][2]string {
		{
			"<div><span>x</div>",
			"line 1, col 13: </div> comes while <span> (line 1, col 6) is still open",
		},
		{"<div>\n  <p>x", "line 2, col 3: <p> is never closed"},
		{"<p>a<div>b</div></p>", "line 1, col 5: <div> can't go in <p>"},
		{"<div/>", "<div/> does not close itself"},
		{"</div>", "</div> closes nothing"},
		{"<br></br>", "</br> closes nothing"},
		{`<div id="a" id="b"></div>`, "sets id twice"},
		{"<a><a>x</a></a>", "<a> can't go in <a>"},
	}
	for test_case in cases {
		html := test_case[0]
		want := test_case[1]
		_, err := parse_fragment(html)
		testing.expectf(t, strings.contains(err, want), "%q: got %q, want %q", html, err, want)
	}

	valid := []string {
		`<div><img src="x"><br/><svg><path d="M0 0"/></svg></div>`,
		"<!-- note --><p>a <b>b</b></p>",
	}
	for html in valid {
		_, err := parse_fragment(html)
		testing.expectf(t, err == "", "%q: %s", html, err)
	}
}

// A <video> is an image of its poster that keeps the path of its file.
@(test)
test_video :: proc(t: ^testing.T) {
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="F" style="display: flex">
		<video data-name="V" src="/a &amp; b.mp4" poster="/p.png" controls style="width: 320px; aspect-ratio: 16 / 9; border-radius: 8px"></video>
		<video data-name="S" style="aspect-ratio: 640 / 360; width: 320px"><source src="/s.mov"></video>
	</div>`,
	)
	testing.expectf(t, len(result.warnings) == 0, "warned:\n%s", warning_lines(result.warnings[:]))

	video := node_named(t, doc, "V").(^Image)
	testing.expect_value(t, video.video, "/a & b.mp4")
	testing.expect_value(t, video.src, "/p.png")
	testing.expect_value(t, video.fit, Fit.Contain)
	testing.expect_value(t, video.h, fixed(180))
	testing.expect_value(t, type_of(video), "video")
	testing.expect_value(t, node_named(t, doc, "S").(^Image).video, "/s.mov")
	testing.expect_value(t, node_named(t, doc, "S").(^Image).src, STILL_PREFIX + "/s.mov")
	testing.expect_value(t, node_named(t, doc, "S").(^Image).h, fixed(180))

	unsourced := doc
	unsourced.source = ""
	html := must_html(t, unsourced, base_of(node_named(t, doc, "F")).id)
	again, _ := write_into(t, new_doc(t), "5-0", html)
	copied := node_named(t, again, "V").(^Image)
	testing.expectf(
		t,
		copied.video == video.video && copied.src == video.src && copied.h == video.h,
		"round trip: %s",
		html,
	)
	testing.expectf(t, strings.count(html, "poster") == 1, "a still is in the html: %s", html)
	testing.expectf(
		t,
		node_named(t, again, "S").(^Image).video == "/s.mov",
		"round trip: %s",
		html,
	)
}

// Inline-blocks, images and svgs in a block sit on its text's lines as its children, and survive
// being written back without a source and edits of the text around them.
@(test)
test_inline_atoms :: proc(t: ^testing.T) {
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="P" style="width: 300px">Click <img data-name="I" src="/a.png" style="width: 16px; height: 16px; vertical-align: middle"> or <span data-name="B" style="display: inline-block; padding: 2px 6px; background: #eee">badge</span></div>`,
	)
	testing.expectf(t, len(result.warnings) == 0, "warnings: %v", result.warnings)

	text := text_named(t, doc, "P")
	testing.expectf(t, plain_text(text) == "Click ￼ or ￼", "text %q", plain_text(text))
	testing.expectf(t, len(text.children) == 2, "%d atoms", len(text.children))
	image := node_named(t, doc, "I").(^Image)
	testing.expect(t, image.valign.align == .Middle)
	testing.expect(t, box_named(t, doc, "B").inline_block)

	// Written out without a source, it reads back the same.
	unsourced := doc
	unsourced.source = ""
	html := must_html(t, unsourced, text.id)
	again, _ := write_into(t, new_doc(t), "5-0", html)
	again_text := text_named(t, again, "P")
	testing.expectf(
		t,
		plain_text(again_text) == plain_text(text) && len(again_text.children) == 2,
		"round trip: %s",
		html,
	)
	testing.expect(t, box_named(t, again, "B").inline_block)
	testing.expect(t, node_named(t, again, "I").(^Image).valign.align == .Middle)

	// Editing the words keeps the atoms; removing one of their characters is refused.
	edited, err := edit_text(doc, text.id, plain_text(text), "Tap ￼ or ￼ now", nil, false)
	ok_or_fail(t, err)
	edited_text := text_named(t, edited, "P")
	testing.expectf(t, len(edited_text.children) == 2, "edited: %q", plain_text(edited_text))
	_, err = edit_text(doc, text.id, plain_text(text), "Tap or ￼", nil, false)
	testing.expectf(t, err != "", "dropping an atom's character was accepted")

	// A lone image in a block gets a line, as in CSS.
	lone, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="D" style="background: #eee"><img data-name="L" src="/a.png" style="width: 40px; height: 40px"></div>`,
	)
	holder := box_named(t, lone, "D")
	_, on_line := holder.children[0].(^Text)
	testing.expect(t, on_line)
}

// What newer CSS says survives being written back without its source, and reads without a warning.
@(test)
test_modern_css_round_trip :: proc(t: ^testing.T) {
	STYLES :: []string {
		`background: linear-gradient(#fff, #fff) padding-box, linear-gradient(135deg, #7c3aed, #f97316) border-box; border: 4px solid transparent`,
		`background: linear-gradient(90deg, #1d4ed8, 25%, #f472b6)`,
		`background-image: linear-gradient(90deg, #ef4444, #facc15); background-origin: content-box; padding: 8px`,
		`clip-path: path("M0 0H90V90H0Z M20 20h50v50h-50z")`,
		`clip-path: rect(10px 80px 70px 5px round 10px)`,
		`clip-path: xywh(10% 20px 60px 50% round 8px)`,
		`mask: linear-gradient(#000, #000) center / 50px 40px no-repeat`,
		`display: block; text-box: trim-both cap alphabetic`,
		`-webkit-text-stroke: 2px #ef4444`,
		`font-variation-settings: "wght" 650`,
		`font-variant: tabular-nums`,
	}
	for style in STYLES {
		quoted, _ := strings.replace_all(style, `"`, "'")
		markup := fmt.tprintf(
			`<div data-name="D" style="width: 120px; height: 90px; %s"><p>Some</p><p>words</p></div>`,
			quoted,
		)
		doc, result := write_into(t, new_doc(t), "5-0", markup)
		testing.expectf(t, len(result.warnings) == 0, "%s warns: %v", style, result.warnings)

		unsourced := doc
		unsourced.source = ""
		html := must_html(t, unsourced, box_named(t, doc, "D").id)
		again, again_result := write_into(t, new_doc(t), "5-0", html)
		testing.expectf(
			t,
			len(again_result.warnings) == 0,
			"%s warns: %v",
			html,
			again_result.warnings,
		)

		again.source = ""
		html_again := must_html(t, again, box_named(t, again, "D").id)
		testing.expectf(t, html == html_again, "%s became\n%s", html, html_again)

		plain_doc, _ := write_into(
			t,
			new_doc(t),
			"5-0",
			`<div data-name="D" style="width: 120px; height: 90px"><p>Some</p><p>words</p></div>`,
		)
		plain_doc.source = ""
		plain := must_html(t, plain_doc, box_named(t, plain_doc, "D").id)
		testing.expectf(t, html != plain, "%s isn't written", style)
	}
}

@(test)
test_svg_file :: proc(t: ^testing.T) {
	FILE :: `<?xml version="1.0"?>
<!-- <svg> made by an app -->
<svg xmlns="http://www.w3.org/2000/svg" xmlns:x="urn:x" viewBox="0 0 48 24" x:version="1">
<x:view/><script>alert(1)</script><style>.a { fill: red }</style>
<image href="file:///etc/passwd"/><path id="p" class="a" d="M0 0h9v9z"/><use x:href="#p" href="http://a.com/#p"/></svg>`

	markup, size, ok := svg_file_markup(transmute([]u8)string(FILE))
	testing.expect(t, ok)
	testing.expectf(t, size == {48, 24}, "size %v", size)
	testing.expectf(t, strings.has_prefix(markup, "<svg "), "starts with %q", markup)
	for kept in ([]string{`width="48"`, `height="24"`, `class="a"`, ".a { fill: red }"}) {
		testing.expectf(t, strings.contains(markup, kept), "lost %s: %s", kept, markup)
	}
	for dropped in ([]string{"script", "<image", "x:", "a.com"}) {
		testing.expectf(t, !strings.contains(markup, dropped), "kept %s: %s", dropped, markup)
	}

	_, _, is_svg := svg_file_markup(transmute([]u8)string("<html><svg></svg></html>"))
	testing.expect(t, !is_svg)
}

@(test)
test_svg_file_href :: proc(t: ^testing.T) {
	for attrs in ([]string{`href="#new" xlink:href="#old"`, `xlink:href="#old" href="#new"`, `xlink:href="#new"`}) {
		source := fmt.aprintf(`<svg><use %s/></svg>`, attrs)
		markup, _, ok := svg_file_markup(transmute([]u8)source)
		testing.expectf(
			t,
			ok && strings.count(markup, "href=") == 1 && strings.contains(markup, ` href="#new"`),
			"%s: %s",
			attrs,
			markup,
		)
	}
	source := `<svg><use xlink:href="#old" href="external.svg"/></svg>`
	markup, _, ok := svg_file_markup(transmute([]u8)source)
	testing.expectf(t, ok && !strings.contains(markup, "href="), "%s", markup)
}

// CSS numbers are decimal: hex, digit separators, inf and nan aren't numbers.
@(test)
test_css_number_is_decimal :: proc(t: ^testing.T) {
	for s in ([]string{"0x10", "0X1p4", "0b101", "0o17", "1_000", "inf", "nan", "1e", ""}) {
		_, ok := css_number(s)
		testing.expectf(t, !ok, "%q read as a number", s)
	}

	Read :: struct {
		s:    string,
		want: f64,
	}
	for read in ([]Read{{"16", 16}, {" -2.5 ", -2.5}, {"+.5", 0.5}, {"1e3", 1000}, {"2E-1", 0.2}}) {
		got, ok := css_number(read.s)
		testing.expectf(t, ok && got == read.want, "%q read as %v, %v", read.s, got, ok)
	}
}

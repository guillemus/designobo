#+test
#+feature dynamic-literals
package design

import "core:fmt"
import "base:runtime"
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
		{"landing", 101, S("width", "1440px", "height", "1000px", "backgroundColor", "#0b1020"), nil},
		{"mobile", 102, S("width", 390, "height", 844, "background", "#f3f4f6", "position", "relative"), strs("SF Pro Text is not a Google Font", "classes are not supported")},
		{"pricing", 103, S("width", "1440px", "height", "900px"), strs("nodes have one fill; the colour under the image or gradient was dropped")},
		{"stacking", 104, S("width", "800px", "height", "900px"), nil},
		{"numbers", 105, S("width", "1200px", "height", "900px"), nil},
		{"transforms", 106, S("width", "800px", "height", "780px", "background", "#f8fafc"), nil},
		{"rotate", 107, S("width", "800px", "height", "760px", "background", "#f8fafc"), nil},
		{"grid", 108, S("width", "1200px", "height", "880px", "background", "#ffffff"), nil},
		{"negative-z", 109, S("width", "400px", "height", "360px"), nil},
		{"paint", 110, S("width", "700px", "height", "300px"), nil},
	}
	FIXTURES = slice.clone(list)
}

fixtures :: proc() -> []Fixture {return FIXTURES}

build_fixture :: proc(t: ^testing.T, f: Fixture, loc := #caller_location) -> Document {
	src, rerr := os.read_entire_file(concat(TESTDATA, f.name, ".html"), context.allocator)
	if rerr != nil do testing.fail_now(t, fmt.tprint(rerr), loc)
	doc, warnings, err := new_document(f.file_id, f.name, f.styles)
	ok_or_fail(t, err, loc)
	if len(warnings) > 0 do testing.fail_now(t, fmt.tprintf("frame styles warned: %v", warnings), loc)
	result: Write_Result
	doc, result, err = insert_html(doc, Into{parent_id = root_id(f.file_id)}, string(src), nil)
	ok_or_fail(t, err, loc)
	expect_warnings(t, result.warnings[:], f.warnings, loc)
	return doc
}

// The golden scenes are full renderer scenes, so they can be loaded in the renderer by hand.
@(test)
test_golden_scenes :: proc(t: ^testing.T) {
	update := os.get_env("UPDATE_GOLDEN", context.allocator) != ""
	for f in fixtures() {
		doc := build_fixture(t, f)
		w := jw_make()
		jw_open(&w)
		jw_key(&w, "background")
		jw_str(&w, color_hex(Color{229, 231, 235, 255}))
		jw_key(&w, "frames")
		jw_open_array(&w)
		write_document(&w, doc, Placement_XY{0, 0})
		jw_close_array(&w)
		jw_close(&w)
		got := concat(json_indent(jw_string_of(&w)), "\n")
		path := concat(TESTDATA, f.name, ".scene.json")
		if update do _ = os.write_entire_file(path, transmute([]u8)got)
		want, err := os.read_entire_file(path, context.allocator)
		if err != nil {
			testing.expectf(t, false, "%s: %v (run with UPDATE_GOLDEN=1)", path, err)
			continue
		}
		testing.expectf(t, got == string(want), "%s changed; review the diff and run with UPDATE_GOLDEN=1", path)
	}
}

// replace_ids replaces each quoted "N-M" id in s with what rename returns for it.
replace_ids :: proc(s: string, data: rawptr, rename: proc(id: string, data: rawptr) -> string) -> string {
	b := strings.builder_make()
	i := 0
	for i < len(s) {
		if s[i] == '"' {
			j := i + 1
			for j < len(s) && s[j] >= '0' && s[j] <= '9' do j += 1
			if j > i + 1 && j < len(s) && s[j] == '-' {
				k := j + 1
				for k < len(s) && s[k] >= '0' && s[k] <= '9' do k += 1
				if k > j + 1 && k < len(s) && s[k] == '"' {
					strings.write_string(&b, rename(s[i:k + 1], data))
					i = k + 1
					continue
				}
			}
		}
		strings.write_byte(&b, s[i])
		i += 1
	}
	return strings.to_string(b)
}

// canonical is a document with ids numbered in tree order, to compare structure.
canonical :: proc(t: ^testing.T, doc: Document) -> string {
	Seen :: struct {
		n:    int,
		seen: map[string]string,
	}
	seen: Seen
	out := replace_ids(must_encode(t, doc), &seen, proc(id: string, data: rawptr) -> string {
		s := (^Seen)(data)
		if renamed, ok := s.seen[id]; ok do return renamed
		s.n += 1
		s.seen[id] = fmt.aprintf(`"n%d"`, s.n)
		return s.seen[id]
	})
	if i := strings.index(out, `,"nextId":`); i >= 0 {
		j := i + len(`,"nextId":`)
		for j < len(out) && out[j] >= '0' && out[j] <= '9' do j += 1
		out = concat(out[:i], out[j:])
	}
	return out
}

blank_ids :: proc(s: string) -> string {
	return replace_ids(s, nil, proc(_: string, _: rawptr) -> string {return `""`})
}

@(test)
test_html_round_trip :: proc(t: ^testing.T) {
	for f in fixtures() {
		doc := build_fixture(t, f)

		// What an agent reads, written into a fresh frame, is the same design.
		src := strings.builder_make()
		for child in doc.root.children do strings.write_string(&src, must_html(t, doc, base_of(child).id))
		fresh, _, err := new_document(f.file_id + 100, f.name, f.styles)
		ok_or_fail(t, err)
		again, result, ierr := insert_html(fresh, Into{parent_id = fresh.root.id}, strings.to_string(src), nil)
		ok_or_fail(t, ierr)
		testing.expectf(t, len(result.warnings) == 0, "%s: the HTML we write is outside the subset:\n%s", f.name, warning_lines(result.warnings[:]))
		got, want := canonical(t, again), canonical(t, doc)
		testing.expectf(t, got == want, "%s: round trip changed the design\n got: %s\nwant: %s", f.name, got, want)

		first, second := must_html(t, doc, doc.root.id), must_html(t, again, again.root.id)
		testing.expectf(t, blank_ids(first) == blank_ids(second), "%s: HTML is not stable:\n%s\n---\n%s", f.name, first, second)

		// Writing a node's own HTML back in its place changes nothing, ids included.
		a := must_encode(t, doc)
		for child in doc.root.children {
			id := base_of(child).id
			h := must_html(t, doc, id)
			replaced, res, rerr := replace_html(doc, id, h, nil)
			if rerr != "" {
				testing.fail_now(t, fmt.tprintf("replace %s: %s", id, rerr))
			}
			testing.expectf(t, len(res.warnings) == 0, "replace %s warned:\n%s", id, warning_lines(res.warnings[:]))
			testing.expectf(t, a == must_encode(t, replaced), "%s: replacing %s with its own HTML changed the document\n%s", f.name, id, h)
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
		{"colour and font flow through boxes", `<div style="color: red; font-family: Lora, serif; font-size: 20px; font-weight: 500"><div><p>T</p></div></div>`, proc(t: ^testing.T, ty: Typography) -> bool {
				return ty.color == RED && ty.font_family == "Lora" && ty.font_size == 20 && ty.font_weight == 500
			}},
		{"em compounds and rem uses the root size", `<div style="font-size: 20px"><div style="font-size: 1.5em"><p style="letter-spacing: 0.1em">T</p></div><p style="font-size: 2rem">R</p></div>`, proc(t: ^testing.T, ty: Typography) -> bool {
				return ty.font_size == 30 && ty.letter_spacing == 3
			}},
		{"a px line height inherits as a length", `<div style="line-height: 24px"><p style="font-size: 12px">T</p></div>`, proc(t: ^testing.T, ty: Typography) -> bool {
				return ty.line_height == 2
			}},
		{"a unitless line height inherits as a multiple", `<div style="line-height: 1.5"><p style="font-size: 12px">T</p></div>`, proc(t: ^testing.T, ty: Typography) -> bool {
				return ty.line_height == 1.5
			}},
		{"em letter spacing resolves where it is declared", `<div style="font-size: 10px; letter-spacing: 0.1em"><p style="font-size: 20px">T</p></div>`, proc(t: ^testing.T, ty: Typography) -> bool {
				return ty.letter_spacing == 1
			}},
		{"text-align and decoration flow down and decorations cannot be removed", `<div style="text-align: center; text-decoration: underline"><p style="text-decoration: none">T</p></div>`, proc(t: ^testing.T, ty: Typography) -> bool {
				return ty.text_align == .Center && ty.decoration == (Decoration{lines = {.Underline}})
			}},
		{"heading defaults are kept, margins are not", `<h1 style="margin: 0">T</h1>`, proc(t: ^testing.T, ty: Typography) -> bool {
				return ty.font_size == 32 && ty.font_weight == 700
			}},
	}
	for c in cases {
		doc, result := write_into(t, new_doc(t), "5-0", c.html)
		testing.expectf(t, len(result.warnings) == 0, "%s warned:\n%s", c.name, warning_lines(result.warnings[:]))
		ty := text_named(t, doc, "T").typography
		testing.expectf(t, c.check(t, ty), "%s: got %+v", c.name, ty)
	}
}

@(test)
test_inherit_from_existing_parent :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<div data-name="Card" style="color: #ffffff; font-family: 'DM Sans'; background: #111; padding: 16px"></div>`)
	card := id_named(t, doc, "Card")
	doc, _ = write_into(t, doc, card, `<p>Inside</p><p style="color: #ff0000">Own colour</p><svg width="16" height="16" viewBox="0 0 16 16"><path d="M0 0h16v16z" fill="currentColor"/></svg>`)
	inside := text_named(t, doc, "Inside")
	testing.expectf(t, inside.color == WHITE && inside.font_family == "DM Sans", "text written into the card got %+v", inside.typography)
	testing.expectf(t, node_named(t, doc, "svg").(^SVG).color == WHITE, "svg currentColor is not the inherited white")

	// Changing the card's colour changes what inherited it, not what declared its own.
	out, _, err := update_styles(doc, {card}, S("color", "#00ff00"), true)
	ok_or_fail(t, err)
	green := Color{0, 255, 0, 255}
	testing.expect(t, text_named(t, out, "Inside").color == green, "inherited text is not green after the update")
	testing.expect(t, text_named(t, out, "Own colour").color == RED, "text with its own colour changed")
	testing.expect(t, node_named(t, out, "svg").(^SVG).color == green, "svg is not green after the update")
}

@(test)
test_rich_text :: proc(t: ^testing.T) {
	doc, result := write_into(t, new_doc(t), "5-0", `<p data-name="T" style="color: #333">
		Read   the <b>docs</b>, <em style="color: #0000ff">now</em><br>
		or <code>later</code> <a style="text-decoration: underline">here</a>
	</p>`)
	testing.expectf(t, len(result.warnings) == 0, "warned:\n%s", warning_lines(result.warnings[:]))
	text := text_named(t, doc, "T")
	testing.expectf(t, plain_text(text) == "Read the docs, now\nor later here", "text %q (white space collapsed like CSS)", plain_text(text))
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
	if len(text.spans) != len(want) do testing.fail_now(t, fmt.tprintf("spans %+v", text.spans))
	for w, i in want do testing.expectf(t, text.spans[i] == w, "span %d is %+v, want %+v", i, text.spans[i], w)

	// Formatting that covers all of a text is the text's own style.
	doc, _ = write_into(t, doc, "5-0", `<p data-name="B"><strong>All bold</strong></p>`)
	bold := text_named(t, doc, "B")
	testing.expectf(t, len(bold.spans) == 0 && bold.font_weight == 700, "got %+v", bold^)
}

@(test)
test_layout_mapping :: proc(t: ^testing.T) {
	Case :: struct {
		name, html: string,
		check:      proc(f: ^Box) -> bool,
	}
	cases := []Case {
		{"a block is a stretching column", `<div data-name="F"><div></div></div>`, proc(f: ^Box) -> bool {
				return f.layout == .Column && f.align == .Stretch && f.w.mode == .Hug
			}},
		{"flex row", `<div data-name="F" style="display: flex; gap: 16px; align-items: center; justify-content: space-evenly; flex-wrap: wrap"></div>`, proc(f: ^Box) -> bool {
				return f.layout == .Row && f.gap == 16 && f.align == .Center && f.justify == .Space_Evenly && f.wrap
			}},
		{"padding takes 1 to 4 values", `<div data-name="F" style="padding: 1px 2px 3px"></div>`, proc(f: ^Box) -> bool {
				return f.padding == (Sides{1, 2, 3, 2})
			}},
		{"a longhand after a shorthand wins", `<div data-name="F" style="padding: 10px; padding-left: 4px"></div>`, proc(f: ^Box) -> bool {
				return f.padding == (Sides{10, 10, 10, 4})
			}},
		{"borders are strokes that also pad", `<div data-name="F" style="border: 2px solid red; padding: 8px"></div>`, proc(f: ^Box) -> bool {
				s, _ := f.stroke.?
				return s.width == (Sides{2, 2, 2, 2}) && s.color == RED && f.padding == (Sides{10, 10, 10, 10})
			}},
		{"one side border", `<div data-name="F" style="border-bottom: 1px solid #eee"></div>`, proc(f: ^Box) -> bool {
				s, _ := f.stroke.?
				return s.width == (Sides{0, 0, 1, 0})
			}},
		{"dashed borders on a baseline row", `<div data-name="F" style="display: flex; align-items: baseline; border: 1px dashed #ccc"><p style="align-self: baseline">a</p></div>`, proc(f: ^Box) -> bool {
				s, _ := f.stroke.?
				self, _ := base_of(f.children[0]).align_self.?
				return s.style == .Dashed && f.align == .Baseline && self == .Baseline
			}},
		{"radius shorthand and percentages of a fixed box", `<div data-name="F" style="width: 40px; height: 40px; border-radius: 50% 4px"></div>`, proc(f: ^Box) -> bool {
				return f.radius == (Corners{20, 4, 20, 4})
			}},
		{"background shorthand with a gradient", `<div data-name="F" style="background: linear-gradient(to bottom, red, blue 80%)"></div>`, proc(f: ^Box) -> bool {
				g, ok := f.fill.(Linear_Gradient)
				return ok && g.angle == 180 && len(g.stops) == 2 && g.stops[1].pos == 0.8
			}},
		{"background shorthand with an image", `<div data-name="F" style="background: url('https://x.test/a.png') center / contain no-repeat"></div>`, proc(f: ^Box) -> bool {
				img, ok := f.fill.(Image_Fill)
				return ok && img == (Image_Fill{src = "https://x.test/a.png", fit = .Contain, position = POSITION_CENTER})
			}},
		{"box-shadow lists", `<div data-name="F" style="box-shadow: 0 1px 2px rgba(0,0,0,.1), 0 8px 24px -4px #0003"></div>`, proc(f: ^Box) -> bool {
				return len(f.shadows) == 2 && f.shadows[0] == (Shadow{y = 1, blur = 2, color = {0, 0, 0, 26}}) && f.shadows[1] == (Shadow{y = 8, blur = 24, spread = -4, color = {0, 0, 0, 51}})
			}},
		{"absolute with inset", `<div style="position: relative; border: 1px solid #000"><div data-name="F" style="position: absolute; inset: 0 8px auto auto"></div></div>`, proc(f: ^Box) -> bool {
				return f.absolute && f.y == 1.0 && f.right == 9.0 && f.x == nil
			}},
	}
	for c in cases {
		doc, result := write_into(t, new_doc(t), "5-0", c.html)
		testing.expectf(t, len(result.warnings) == 0, "%s warned:\n%s", c.name, warning_lines(result.warnings[:]))
		f := box_named(t, doc, "F")
		testing.expectf(t, c.check(f), "%s: got %+v", c.name, f^)
	}
}

@(test)
test_sizes :: proc(t: ^testing.T) {
	doc, result := write_into(t, new_doc(t), "5-0", `<div style="display: flex; padding: 0 100px">
		<div data-name="Grow" style="flex: 1"></div>
		<div data-name="Basis" style="flex: 0 0 120px"></div>
		<div data-name="Hug" style="width: fit-content"></div>
		<div data-name="Half" style="width: 50%; height: 10px"></div>
		<div data-name="Tall" style="height: 100%"></div>
	</div>
	<img data-name="Cover" src="https://x.test/c.jpg" style="width: 100%; aspect-ratio: 16 / 9; object-fit: cover">
	<svg data-name="Icon" viewBox="0 0 32 16" height="8"><path d="M0 0h1"/></svg>`)
	testing.expectf(t, len(result.warnings) == 0, "warned:\n%s", warning_lines(result.warnings[:]))
	sizes := map[string][2]Size {
		"Grow"  = {SIZE_FILL, SIZE_HUG},
		"Basis" = {fixed(120), SIZE_HUG},
		"Hug"   = {SIZE_HUG, SIZE_HUG},
		"Half"  = {{mode = .Percent, percent = 50}, fixed(10)},
		"Tall"  = {SIZE_HUG, SIZE_FILL},
		"Cover" = {SIZE_FILL, fixed(450)},
		"Icon"  = {fixed(16), fixed(8)},
	}
	for name, want in sizes {
		b := base_of(node_named(t, doc, name))
		testing.expectf(t, b.w == want[0] && b.h == want[1], "%s is %v×%v, want %v×%v", name, b.w, b.h, want[0], want[1])
	}
}

@(test)
test_colors :: proc(t: ^testing.T) {
	cases := map[string]Color {
		"red"                           = {255, 0, 0, 255},
		"RebeccaPurple"                 = {102, 51, 153, 255},
		"transparent"                   = {},
		"#0f08"                         = {0, 255, 0, 136},
		"#1a2b3c"                       = {26, 43, 60, 255},
		"rgb(10 20 30 / 50%)"           = {10, 20, 30, 128},
		"rgba(10, 20, 30, .5)"          = {10, 20, 30, 128},
		"rgb(100%, 0%, 0%)"             = {255, 0, 0, 255},
		"hsl(120 100% 25%)"             = {0, 128, 0, 255},
		"hsla(120deg, 100%, 25%, 0.5)"  = {0, 128, 0, 128},
		"hwb(0 0% 0%)"                  = {255, 0, 0, 255},
		"oklch(0.628 0.2577 29.23)"     = {255, 0, 0, 255},
		"oklch(62.8% 0.2577 29.23 / 1)" = {255, 0, 0, 255},
		"oklab(1 0 0)"                  = {255, 255, 255, 255},
	}
	for value, want in cases {
		got, ok := parse_color(value)
		testing.expectf(t, ok && got == want, "%s is %v (ok %v), want %v", value, got, ok, want)
	}
	for bad in ([]string{"redd", "#12", "rgb(1, 2)", "hsl(x 1% 1%)"}) {
		_, ok := parse_color(bad)
		testing.expectf(t, !ok, "%s parsed as a colour", bad)
	}
}

@(test)
test_font_shorthand :: proc(t: ^testing.T) {
	doc, result := write_into(t, new_doc(t), "5-0", `<p data-name="T" style="font: italic 600 18px/1.4 'Playfair Display', serif">T</p>`)
	testing.expectf(t, len(result.warnings) == 0, "warned:\n%s", warning_lines(result.warnings[:]))
	ty := text_named(t, doc, "T").typography
	testing.expectf(t, ty.italic && ty.font_weight == 600 && ty.font_size == 18 && ty.line_height == 1.4 && ty.font_family == "Playfair Display", "got %+v", ty)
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
		{`<div style="display: grid; grid-template-areas: 'a b'"><p style="grid-area: a">x</p></div>`, {"named grid areas are not supported", "named grid areas are not supported"}},
		{`<div style="transform: translate(-50%, -50%) rotateX(4deg)">x</div>`, {"3D transforms are not supported"}},
		{`<div style="transform: matrix(1, 0, 0, 1, 4, 0)">x</div>`, {"matrix() is not supported"}},
		{`<div style="foo-bar: 1">x</div>`, {"foo-bar: 1 — property is not supported"}},
		{`<div style="width: calc(100% - 10px)">x</div>`, {"calc(), min(), max() and clamp() take px, rem, vw, vh and numbers"}},
		{`<div style="color: var(--fg)">x</div>`, {"the frame has no theme"}},
		{`<p style="font-family: 'Comic Sans MS', cursive">x</p>`, {"Comic Sans MS is not a Google Font"}},
		{`<p style="font-family: Inter; font-weight: 950">x</p>`, {"Inter has no weight 950"}},
		{`<p>Price <span style="font-size: 24px">$5</span></p>`, {"parts of a text can only differ"}},
		{`<p>Status: <span style="background: #fee; padding: 2px 6px">late</span></p>`, {"placed on their own line"}},
		{`<img alt="x"><div>x</div>`, {"<img> needs a src"}},
		{`<img src="photo.png" width="10" height="10">`, {"images need an absolute URL"}},
		{`<input placeholder="Email"><div>x</div>`, {"form controls are not supported"}},
		{`<div style="position: fixed; top: 0">x</div>`, {"fixed positioning is treated as absolute"}},
		{`<div style="top: 10px">x</div>`, {"offsets only move absolutely positioned nodes"}},
		{`<div style="display: flex; align-self: flex-start"><svg viewBox="0 0 10 10" style="width: 50%"><path d="M0 0h1"/></svg></div>`, {"percentages on images and svgs need a parent with a fixed size"}},
		{`<p style="padding: 0; gap: 4px">x</p>`, {"gap: 4px — text nodes have no box to paint or lay out"}},
		{`<div style="background: radial-gradient(red, blue)">x</div>`, {"only linear-gradient() is supported"}},
		{`<div style="border: 1px double #ccc">x</div>`, {"only solid, dashed and dotted borders are supported"}},
	}
	for c in cases {
		_, result := write_into(t, new_doc(t), "5-0", c.html)
		expect_warnings(t, result.warnings[:], c.want)
	}
}

@(test)
test_no_nodes :: proc(t: ^testing.T) {
	_, result, err := insert_html(new_doc(t), Into{parent_id = "5-0"}, `<style>.a{}</style><!-- nothing -->`, nil)
	if !has_err(err, ERR_NO_NODES) do testing.fail_now(t, fmt.tprintf("got %q, want ERR_NO_NODES", err))
	expect_warnings(t, result.warnings[:], {"<style> is not supported"})
}

@(test)
test_new_document :: proc(t: ^testing.T) {
	doc, _, err := new_document(9, "  Home   screen ", nil)
	ok_or_fail(t, err)
	testing.expectf(t, doc.root.id == "9-0" && doc.root.name == "Home screen" && frame_size(doc) == (Dimensions{1440, 900}), "got %s %q %v", doc.root.id, doc.root.name, frame_size(doc))

	warnings: [dynamic]Warning
	doc, warnings, err = new_document(9, "Phone", S("width", "390px", "height", "fit-content", "padding", 16))
	ok_or_fail(t, err)
	testing.expectf(t, frame_size(doc) == (Dimensions{390, 900}) && doc.root.padding == (Sides{16, 16, 16, 16}) && doc.hug_h, "got %v padding %v hugs height %v", frame_size(doc), doc.root.padding, doc.hug_h)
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
		testing.expectf(t, has_err(err, ERR_INVALID_NODE_ID), "file_id_of(%q) = %q, want ERR_INVALID_NODE_ID", bad, err)
	}
	f := fixtures()[1]
	moved, merr := with_file_id(build_fixture(t, f), 555)
	ok_or_fail(t, merr)
	testing.expect(t, moved.root.id == "555-0" && canonical(t, moved) == canonical(t, build_fixture(t, f)), "with_file_id changed more than the ids")
}

// Ids are what agents hold on to between calls, so edits must keep them.
@(test)
test_ids_stable_under_edits :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<div data-name="List" style="display: flex; flex-direction: column">
		<p data-name="A">A</p><p data-name="B">B</p><div data-name="Box" style="padding: 4px"><p data-name="C">C</p></div></div>`)
	ids := make(map[string]string)
	for name in ([]string{"List", "A", "B", "Box", "C"}) do ids[name] = id_named(t, doc, name)
	next := doc.next_id

	err: string
	doc, _, err = update_styles(doc, {ids["List"], ids["Box"]}, S("display", "flex", "flexDirection", "row", "gap", 8), true)
	ok_or_fail(t, err)
	doc, _, err = set_text(doc, ids["A"], "Alpha", true)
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
		_, lerr := locate(doc, id)
		testing.expectf(t, lerr == "", "%s lost its id %s: %s", name, id, lerr)
	}
	testing.expectf(t, result.ids[0] == node_id(5, next), "new node got %s, want the next unused id %s (deleted ids are never reused)", result.ids[0], node_id(5, next))
	testing.expect(t, plain_text(text_named(t, doc, "Alpha")) == "Alpha")
}

@(test)
test_insert_positions :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<p>A</p><p>C</p>`)
	a, c := base_of(doc.root.children[0]).id, base_of(doc.root.children[1]).id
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
	for tt in cases {
		out, _, err := insert_html(doc, tt.target, `<p>X</p>`, nil)
		ok_or_fail(t, err)
		names := make([dynamic]string)
		for child in out.root.children do append(&names, plain_text(child.(^Text)))
		got := strings.join(names[:], " ")
		testing.expectf(t, got == tt.want, "%v: got %s, want %s", tt.target, got, tt.want)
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
	for tt in errs {
		_, _, err := insert_html(doc, tt.target, `<p>X</p>`, nil)
		testing.expectf(t, has_err(err, tt.want), "%v: got %q, want %q", tt.target, err, tt.want)
	}
}

@(test)
test_replace_html :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<div data-name="Card" style="padding: 8px"><p data-name="Title">Old</p><p data-name="Body">Body</p></div>`)
	card, title := id_named(t, doc, "Card"), id_named(t, doc, "Title")

	// One new root keeps the replaced id; an element naming a replaced node keeps that node's id.
	out, result, err := replace_html(doc, card, concat(`<section data-name="Card 2" style="padding: 24px"><p id="`, title, `">New</p><p>Extra</p></section>`), nil)
	ok_or_fail(t, err)
	testing.expectf(t, len(result.ids) == 1 && result.ids[0] == card, "ids %v, want [%s]", result.ids, card)
	got := text_named(t, out, "Title")
	testing.expectf(t, got.id == title && plain_text(got) == "New", "title is %s %q", got.id, plain_text(got))
	_, lerr := locate(out, id_named(t, doc, "Body"))
	testing.expectf(t, has_err(lerr, ERR_UNKNOWN_NODE), "the replaced body still exists: %q", lerr)

	// Two roots get new ids; the replaced id is gone.
	_, result, err = replace_html(doc, card, `<p>One</p><p>Two</p>`, nil)
	ok_or_fail(t, err)
	testing.expectf(t, len(result.ids) == 2 && result.ids[0] != card && result.ids[1] != card, "ids %v", result.ids)

	_, _, err = replace_html(doc, "5-0", `<p>x</p>`, nil)
	testing.expectf(t, has_err(err, ERR_ROOT), "replacing the root: %q", err)

	// An id that is still in use elsewhere is not taken over.
	_, result, err = insert_html(doc, Into{parent_id = "5-0"}, concat(`<p id="`, title, `">Copy</p>`), nil)
	ok_or_fail(t, err)
	testing.expectf(t, result.ids[0] != title, "insert reused the live id %s", title)
	expect_warnings(t, result.warnings[:], {"that node is already in the frame"})
}

@(test)
test_update_styles :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<div data-name="Row" style="display: flex; gap: 8px; padding: 12px 16px; background: #eee; border-radius: 8px">
		<div data-name="Grow" style="flex: 1"></div>
		<p data-name="Label" style="color: #333">Hello <b style="color: #f00">world</b></p>
	</div>`)
	row, label, grow := id_named(t, doc, "Row"), id_named(t, doc, "Label"), id_named(t, doc, "Grow")

	out, result, err := update_styles(doc, {row}, S("paddingLeft", 40, "padding", "4px", "backgroundColor", nil, "border-radius", "", "flexDirection", "column"), true)
	ok_or_fail(t, err)
	f := box_named(t, out, "Row")
	testing.expectf(t, f.padding == (Sides{4, 4, 4, 40}) && f.fill == nil && f.radius == (Corners{}) && f.layout == .Column && f.gap == 8, "got padding %v fill %v radius %v layout %v gap %v", f.padding, f.fill, f.radius, f.layout, f.gap)
	testing.expectf(t, len(result.warnings) == 0 && result.resized == nil, "warnings %v resized %v", result.warnings, result.resized)

	// A side refines the colour set on all of them, whatever order the map gives.
	out2, _, err2 := update_styles(doc, {row}, S("border-bottom", "2px solid #0f6cbd", "border-color", "#d1d1d1", "border", "1px solid #000"), true)
	ok_or_fail(t, err2)
	s, _ := box_named(t, out2, "Row").stroke.?
	testing.expectf(t, s.width == (Sides{1, 1, 2, 1}) && stroke_side_color(s, 2) == (Color{0x0f, 0x6c, 0xbd, 255}) && stroke_side_color(s, 0) == (Color{0xd1, 0xd1, 0xd1, 255}), "got stroke %+v", s)

	// flex: 1 now grows the height, as CSS would in a column.
	b := base_of(node_named(t, out, "Grow"))
	testing.expectf(t, b.w == SIZE_HUG && b.h == SIZE_FILL, "%s is %v×%v after the row became a column", grow, b.w, b.h)

	// Text styles on a text apply to all of it, spans included.
	out, _, err = update_styles(doc, {label}, S("color", "blue", "fontSize", 20), true)
	ok_or_fail(t, err)
	text := text_named(t, out, "Label")
	testing.expectf(t, text.color == (Color{0, 0, 255, 255}) && text.font_size == 20 && text.spans[1].color == nil, "got %+v spans %+v", text.typography, text.spans)

	_, result, err = update_styles(doc, {label}, S("gap", 4), true)
	ok_or_fail(t, err)
	expect_warnings(t, result.warnings[:], {"gap: 4px — text nodes have no box"})

	// A fill or padding makes the text a box around it, as write_html does, keeping its id.
	out, _, err = update_styles(doc, {label}, S("backgroundColor", "red", "padding", "4px 8px"), true)
	ok_or_fail(t, err)
	wrapped, ok := node_named(t, out, "Label").(^Box)
	if !ok || wrapped.id != label || wrapped.padding != (Sides{4, 8, 4, 8}) || len(wrapped.children) != 1 {
		testing.fail_now(t, fmt.tprintf("got %v", node_named(t, out, "Label")))
	}
	inner, iok := wrapped.children[0].(^Text)
	testing.expectf(t, iok && plain_text(inner) == "Hello world", "inside: %v", wrapped.children[0])

	out, result, err = update_styles(doc, {"5-0"}, S("width", "1024px", "height", 768), true)
	ok_or_fail(t, err)
	size, sok := result.resized.?
	testing.expectf(t, sok && size == (Dimensions{1024, 768}) && frame_size(out) == size, "resized %v, size %v", result.resized, frame_size(out))

	_, _, err = update_styles(doc, {"5-404"}, S("color", "red"), true)
	testing.expectf(t, has_err(err, ERR_UNKNOWN_NODE), "unknown node: %q", err)
	_, _, err = update_styles(doc, {row}, S("padding", []int{1}), true)
	testing.expect(t, err != "", "a list value was accepted")
}

@(test)
test_set_text :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<p data-name="T" style="font-weight: 500">Old</p><button data-name="Button" style="padding: 8px 12px; background: #000; color: #fff">Go</button><hr data-name="Line">`)
	id := id_named(t, doc, "T")
	out, warnings, err := set_text(doc, id, "Line one\nline <b>two</b>", true)
	if err != "" || len(warnings) > 0 do testing.fail_now(t, fmt.tprintf("%s %v", err, warnings))
	text := text_named(t, out, "T")
	testing.expectf(t, plain_text(text) == "Line one\nline two" && text.spans[1].font_weight == 700 && text.font_weight == 500, "got %q %+v", plain_text(text), text.spans)

	// A box around one text is that text's layer.
	button := box_named(t, doc, "Button")
	out, _, err = set_text(doc, button.id, "Stop", true)
	ok_or_fail(t, err)
	inner := box_named(t, out, "Button").children[0].(^Text)
	testing.expectf(t, plain_text(inner) == "Stop", "set_text on a button box: %q", plain_text(inner))
	_, _, err = set_text(doc, id_named(t, doc, "Line"), "x", true)
	testing.expectf(t, has_err(err, ERR_NOT_TEXT), "set_text on a rect: %q", err)
}

// text-transform stays a property of the text: set_text, get_html and the stored scene keep it.
@(test)
test_text_transform_survives_edits :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<span data-name="Label" style="text-transform: uppercase">Next up</span>`)
	id := id_named(t, doc, "Label")
	err: string
	doc, _, err = set_text(doc, id, "Later <b>today</b>", true)
	ok_or_fail(t, err)
	encoded := must_encode(t, doc)
	testing.expectf(t, strings.contains(encoded, `"text":"LATER "`) && strings.contains(encoded, `"source":"Later "`), "scene does not draw the transformed text: %s", encoded)

	doc = must_decode(t, encoded)
	out := must_html(t, doc, id)
	testing.expectf(t, strings.contains(out, "text-transform: uppercase") && strings.contains(out, `>Later <span style="font-weight: 700">today</span>`), "get_html lost the transform: %s", out)

	doc, _, err = update_styles(doc, {id}, S("text-transform", "none"), true)
	ok_or_fail(t, err)
	text := text_named(t, doc, "Label")
	testing.expectf(t, text.transform == .None && plain_text(text) == "Later today", "text-transform: none left %q %v", plain_text(text), text.transform)
}

// An absolute element is placed against its nearest positioned ancestor, like CSS, and get_html
// marks the boxes absolute children are placed against.
@(test)
test_absolute_containing_block :: proc(t: ^testing.T) {
	doc, result := write_into(t, new_doc(t), "5-0", `<div data-name="Outer" style="position: relative; width: 240px; height: 160px; padding: 20px"><div data-name="Inner" style="width: 120px; height: 80px"><span data-name="Corner" style="position: absolute; right: 8px; bottom: 8px">x</span></div></div>`)
	testing.expectf(t, len(result.warnings) == 0, "warnings %v", result.warnings)
	outer := box_named(t, doc, "Outer")
	corner := base_of(node_named(t, doc, "Corner"))
	testing.expectf(t, len(outer.children) == 2 && base_of(outer.children[1]).name == "Corner" && corner.right == 8.0, "corner is not placed against Outer: %v", outer.children)
	testing.expect(t, strings.contains(must_html(t, doc, outer.id), "position: relative"))

	// Without a positioned ancestor, it is placed against its parent box.
	doc, result = write_into(t, new_doc(t), "5-0", `<div data-name="Card" style="width: 200px; height: 100px"><span data-name="Badge" style="position: absolute; top: 8px; right: 8px">New</span></div>`)
	card := box_named(t, doc, "Card")
	testing.expectf(t, len(result.warnings) == 0 && len(card.children) == 1 && base_of(card.children[0]).name == "Badge", "warnings %v children %v", result.warnings, card.children)
}

@(test)
test_rename_and_delete :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<div data-name="Box" style="padding: 4px"><p data-name="In">In</p></div><p data-name="Out">Out</p>`)
	box := id_named(t, doc, "Box")
	out, err := rename(doc, box, "  Hero card ")
	testing.expectf(t, err == "" && id_named(t, out, "Hero card") == box, "rename: %q", err)
	_, err = rename(doc, box, "  ")
	testing.expect(t, err != "", "an empty name was accepted")

	removed: [dynamic]string
	out, removed, err = delete_nodes(doc, {box, id_named(t, doc, "In")})
	ok_or_fail(t, err)
	testing.expectf(t, len(removed) == 2 && len(out.root.children) == 1, "removed %v, children %d", removed, len(out.root.children))
	_, _, err = delete_nodes(doc, {"5-0"})
	testing.expectf(t, has_err(err, ERR_ROOT), "delete root: %q", err)
	_, _, err = delete_nodes(doc, {"5-77"})
	testing.expectf(t, has_err(err, ERR_UNKNOWN_NODE), "delete unknown: %q", err)
}

@(test)
test_duplicate_and_move :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<div data-name="Card" style="padding: 8px"><p data-name="Title">Title</p></div><div data-name="Other"></div>`)
	card, other, title := id_named(t, doc, "Card"), id_named(t, doc, "Other"), id_named(t, doc, "Title")

	out, copied, err := duplicate(doc, card, nil)
	ok_or_fail(t, err)
	testing.expectf(t, out.root.children[1].(^Box).id == copied.id && copied.ids[card] == copied.id && copied.ids[title] != title, "copy %+v", copied)

	// Across frames the copy is numbered by the destination.
	dst, _, _ := new_document(8, "Other board", nil)
	dst, copied, err = duplicate_to(doc, dst, card, Into{parent_id = "8-0"})
	ok_or_fail(t, err)
	testing.expectf(t, copied.id == "8-1" && copied.ids[title] == "8-2" && len(dst.root.children) == 1, "copy %+v", copied)

	out, err = move(doc, card, Into{parent_id = other})
	ok_or_fail(t, err)
	moved := box_named(t, out, "Other")
	testing.expectf(t, len(moved.children) == 1 && base_of(moved.children[0]).id == card, "move into other: %v", ids_of(moved.children[:]))
	out, err = move(doc, other, Before_Node{card})
	testing.expectf(t, err == "" && base_of(out.root.children[0]).id == other, "reorder: %q", err)

	Move_Case :: struct {
		id:     string,
		target: Target,
		want:   string,
	}
	for tt in ([]Move_Case{{card, Into{parent_id = card}, ERR_INVALID_MOVE}, {"5-0", Into{parent_id = card}, ERR_ROOT}, {card, Into{parent_id = title}, ERR_NOT_BOX}, {card, After_Node{card}, ERR_INVALID_MOVE}}) {
		_, merr := move(doc, tt.id, tt.target)
		testing.expectf(t, has_err(merr, tt.want), "move %s to %v: %q, want %q", tt.id, tt.target, merr, tt.want)
	}
	nested, _ := write_into(t, doc, card, `<div data-name="Inner"></div>`)
	_, err = move(nested, card, Into{parent_id = id_named(t, nested, "Inner")})
	testing.expectf(t, has_err(err, ERR_INVALID_MOVE), "move into own descendant: %q", err)

	src, dst2, moved2, merr := move_to(doc, dst, title, Into{parent_id = "8-0", index = 0})
	ok_or_fail(t, merr)
	_, lerr := locate(src, title)
	testing.expectf(t, has_err(lerr, ERR_UNKNOWN_NODE) && base_of(dst2.root.children[0]).id == moved2.id && moved2.ids[title] == moved2.id, "move across: %q %+v", lerr, moved2)
	_, _, _, merr = move_to(doc, doc, title, Into{parent_id = "5-0"})
	testing.expectf(t, has_err(merr, ERR_INVALID_MOVE), "move_to within one frame: %q", merr)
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

	loc, lerr := locate(doc, "102-14")
	ok_or_fail(t, lerr)
	path := make([dynamic]string)
	for a in loc.ancestors do append(&path, a.name)
	p := strings.join(path[:], " > ")
	testing.expectf(t, p == "mobile > Tasks > Task > Box" && loc.index == 1, "ancestors %s index %d", p, loc.index)

	faces := fonts(build_fixture(t, fixtures()[2]))
	testing.expectf(t, len(faces) == 4 && faces[0] == (Font_Face{family = "Inter", weight = 400}) && faces[3] == (Font_Face{family = "Roboto Mono", weight = 400}), "fonts %+v", faces)
	urls := image_urls(build_fixture(t, fixtures()[2]))
	testing.expectf(t, len(urls) == 1 && urls[0] == "https://images.designobo.com/noise.png", "images %v", urls)
}

@(test)
test_decode :: proc(t: ^testing.T) {
	data := must_encode(t, build_fixture(t, fixtures()[2]))
	testing.expect(t, must_encode(t, must_decode(t, data)) == data, "decode then encode changed the document")

	replace1 :: proc(s, old, new: string) -> string {
		out, _ := strings.replace(s, old, new, 1)
		return out
	}
	i := strings.index(data, `"nextId":`)
	j := i + len(`"nextId":`)
	for data[j] >= '0' && data[j] <= '9' do j += 1
	broken := map[string]string {
		"an unknown field"         = replace1(data, `"name":"pricing"`, `"name":"pricing","blur":3`),
		"a field of another kind"  = replace1(data, `"type":"text"`, `"type":"text","src":"x"`),
		"an id from another frame" = replace1(data, `"103-1"`, `"104-1"`),
		"an id past nextId"        = concat(data[:i], `"nextId":3`, data[j:]),
		"a repeated id"            = replace1(data, `"103-2"`, `"103-1"`),
	}
	for name, input in broken {
		_, err := decode(input)
		testing.expectf(t, has_err(err, ERR_INVALID), "%s: %q", name, err)
	}
}

@(test)
test_limits :: proc(t: ^testing.T) {
	doc := new_doc(t)
	into := Into{parent_id = "5-0"}
	deep := concat(strings.repeat("<div>", MAX_DEPTH + 1), "x", strings.repeat("</div>", MAX_DEPTH + 1))
	_, _, err := insert_html(doc, into, deep, nil)
	testing.expectf(t, has_err(err, ERR_LIMIT), "deep: %q", err)
	_, _, err = insert_html(doc, into, strings.repeat(`<div></div>`, MAX_NODES), nil)
	testing.expectf(t, has_err(err, ERR_LIMIT), "many nodes: %q", err)
	_, _, err = insert_html(doc, into, concat(`<svg width="10" height="10"><path d="`, strings.repeat("M0 0L1 1", MAX_SVG_BYTES / 8), `"/></svg>`), nil)
	testing.expectf(t, has_err(err, ERR_LIMIT), "big svg: %q", err)
	_, _, err = insert_html(doc, into, concat("<p>", strings.repeat("a", MAX_TEXT_BYTES + 1), "</p>"), nil)
	testing.expectf(t, has_err(err, ERR_LIMIT), "big text: %q", err)
	_, _, err = insert_html(doc, into, strings.repeat(" ", MAX_HTML_BYTES + 1), nil)
	testing.expectf(t, has_err(err, ERR_LIMIT), "big html: %q", err)

	// Writes that each fit can still fill the file.
	chunk := strings.repeat(concat("<p>", strings.repeat("word ", MAX_TEXT_BYTES / 6), "</p>"), 30)
	for _ in 0 ..< MAX_DOCUMENT_BYTES / len(chunk) + 1 {
		doc, _, err = insert_html(doc, into, chunk, nil)
		if err != "" do break
	}
	testing.expectf(t, has_err(err, ERR_LIMIT) && strings.contains(err, "KiB"), "full document: %q", err)
}

@(test)
test_text_ellipsis :: proc(t: ^testing.T) {
	doc, result := write_into(t, new_doc(t), "5-0", `<p data-name="One" style="white-space: nowrap; overflow: hidden; text-overflow: ellipsis">A long line</p><p data-name="Clamp" style="-webkit-line-clamp: 2">Two lines</p>`)
	expect_warnings(t, result.warnings[:], nil)
	one := text_named(t, doc, "One")
	testing.expectf(t, one.max_lines == 1 && !one.no_wrap, "nowrap + overflow + ellipsis: max_lines %d, no_wrap %v", one.max_lines, one.no_wrap)
	testing.expect(t, text_named(t, doc, "Clamp").max_lines == 2, "line clamp")
	h := must_html(t, doc, "5-0")
	testing.expectf(t, strings.contains(h, "white-space: nowrap; overflow: hidden; text-overflow: ellipsis"), "get_html lost the ellipsis:\n%s", h)

	// text-overflow does nothing without nowrap and overflow on the same element, or on a box.
	_, result = write_into(t, new_doc(t), "5-0", `<p style="text-overflow: ellipsis">Wraps</p><div style="white-space: nowrap; overflow: hidden; text-overflow: ellipsis; display: flex"><p>Child</p></div>`)
	expect_warnings(t, result.warnings[:], {"truncates nothing", "not the children of a box"})
}

@(test)
test_text_name_follows_text :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<p data-name="Old">Old</p><p data-name="Chosen">Old</p>`)
	auto, chosen := id_named(t, doc, "Old"), id_named(t, doc, "Chosen")
	out, _, err := set_text(doc, auto, "New words", true)
	ok_or_fail(t, err)
	testing.expect(t, text_named(t, out, "New words").id == auto, "name did not follow set_text")
	out, _, err = set_text(out, chosen, "New words too", true)
	ok_or_fail(t, err)
	testing.expect(t, id_named(t, out, "Chosen") == chosen, "a chosen name changed")

	// get_html writes the old name back as data-name; replacing with new text still renames.
	h, _ := strings.replace(must_html(t, doc, auto), ">Old<", ">Replaced<", 1)
	out, _, err = replace_html(doc, auto, h, nil)
	ok_or_fail(t, err)
	testing.expect(t, text_named(t, out, "Replaced").id == auto, "replace did not rename")
}

@(test)
test_empty_text_stays_text :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<p data-name="T" style="font-size: 20px; font-weight: 600">Hi</p><p data-name="Nbsp">&nbsp;</p>`)
	id := id_named(t, doc, "T")
	_, is_text := node_named(t, doc, "Nbsp").(^Text)
	testing.expect(t, is_text, "<p>&nbsp;</p> is not a text")
	for content in ([]string{"", "   "}) {
		out, _, err := set_text(doc, id, content, true)
		ok_or_fail(t, err)
		out, _, err = replace_html(out, id, must_html(t, out, id), nil)
		ok_or_fail(t, err)
		got, ok := node_named(t, out, "T").(^Text)
		testing.expectf(t, ok && got.font_size == 20 && got.font_weight == 600, "set_text %q then replace gave %v", content, node_named(t, out, "T"))
	}
}

@(test)
test_numbers_out_of_range :: proc(t: ^testing.T) {
	for style in ([]string{"width: 1e308px", "width: 1e300px", "font-size: 1e12px", "font-size: 5000px", "aspect-ratio: 1e-300", "line-height: 1e9", "color: rgb(nan, 0, 0)", "width: 1e5rem"}) {
		doc, result := write_into(t, new_doc(t), "5-0", concat(`<div style="`, style, `">x</div>`))
		testing.expectf(t, len(result.warnings) > 0, "%s: no warning", style)
		_, err := encode(doc)
		testing.expectf(t, err == "", "%s: %s", style, err)
	}
}

@(test)
test_inherited_only_follows_parent :: proc(t: ^testing.T) {
	doc, _ := write_into(t, new_doc(t), "5-0", `<div data-name="Card" style="color: #333333"><p data-name="Inherits">a</p><p data-name="Explicit" style="color: #333333">b</p></div>`)
	card := id_named(t, doc, "Card")
	out, _, err := update_styles(doc, {card}, S("color", "#ff0000"), true)
	ok_or_fail(t, err)
	testing.expect(t, text_named(t, out, "Inherits").color == RED, "inheriting text is not red")
	testing.expect(t, text_named(t, out, "Explicit").color != RED, "a colour written on the text changed with its parent")

	// The explicitness survives storage and get_html.
	h := must_html(t, must_decode(t, must_encode(t, out)), card)
	testing.expectf(t, strings.contains(h, `data-name="Explicit" style="color: #333333"`), "get_html dropped the explicit colour:\n%s", h)
}

@(test)
test_whole_text_size :: proc(t: ^testing.T) {
	_, result := write_into(t, new_doc(t), "5-0", `<div style="padding: 8px; background: #eee"><span style="font-size: 15px">All of it</span></div>`)
	expect_warnings(t, result.warnings[:], nil)
}

// The renderer draws svg markup with resvg: only what it draws like a browser gets through.
@(test)
test_svg_markup_allowed_list :: proc(t: ^testing.T) {
	doc, result := write_into(t, new_doc(t), "5-0", `<svg width="24" height="24" viewBox="0 0 24 24"
		xmlns:xlink="http://www.w3.org/1999/xlink" onclick="x()">
		<style>path { fill: red }</style><title>Icon</title>
		<defs><linearGradient id="g"><stop offset="0" stop-color="rgba(255, 0, 0, 50%)"/></linearGradient></defs>
		<path d="M0 0h24" style="fill: hsl(120, 100%, 50%); stroke: url(#g) blue; width: 9px" onload="x()"/>
		<use xlink:href="#g" href2="y"/><text x="1">Hi</text><image href="a.png"/>
	</svg>`)
	want := `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24"><defs><linearGradient id="g"><stop offset="0" stop-color="#ff000080"></stop></linearGradient></defs><path d="M0 0h24" fill="#00ff00" stroke="url(#g) #0000ff"></path><use href="#g"></use></svg>`
	got := node_named(t, doc, "svg").(^SVG).markup
	testing.expectf(t, got == want, "markup\n got %s\nwant %s", got, want)
	expect_warnings(t, result.warnings[:], {"<style> is not supported", "<text> is not supported", "<image> is not supported"})
}

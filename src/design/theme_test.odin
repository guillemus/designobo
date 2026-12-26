#+test
#+feature dynamic-literals
package design

import "core:strings"
import "core:testing"

VIOLET :: Color{0x7c, 0x3a, 0xed, 255}
LILAC :: Color{0xa7, 0x8b, 0xfa, 255}

acme_lib :: proc() -> ^Test_Lib {
	test_lib := new_lib()
	theme := new(Theme)
	theme.name = "Acme"
	theme.vars = map[string]Theme_Var {
		"primary" = {light = "#7c3aed", dark = "#a78bfa"},
		"radius" = {light = "10px"},
		"ring" = {light = "var(--primary)"},
		"font-sans" = {light = "Inter, sans-serif"},
		"shadow-sm" = {light = "0 1px 3px #7c3aed"},
	}
	test_lib.theme = theme

	return test_lib
}

fill_of :: proc(t: ^testing.T, doc: Document, name: string, loc := #caller_location) -> Color {
	color, ok := solid_color(box_named(t, doc, name, loc).fill)
	testing.expectf(t, ok, "%s has no solid fill", name, loc = loc)
	return color
}

@(test)
test_theme_vars :: proc(t: ^testing.T) {
	test_lib := acme_lib()
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="A" style="width: 40px; height: 40px; background: var(--primary); border-radius: calc(var(--radius) - 4px); box-shadow: var(--shadow-sm)"></div>
<div data-name="B" style="width: 40px; height: 40px; background: var(--ring); border: 1px solid var(--primary)"></div>
<p data-name="C" style="font-family: var(--font-sans)">x</p>`,
		&test_lib.lib,
	)
	expect_warnings(t, result.warnings[:], {})

	a := box_named(t, doc, "A")
	testing.expectf(t, fill_of(t, doc, "A") == VIOLET, "fill %v", a.fill)
	testing.expectf(t, a.radius[0] == 6, "radius %v", a.radius)
	testing.expectf(
		t,
		len(a.shadows) == 1 && a.shadows[0].color == VIOLET,
		"shadows %v",
		a.shadows,
	)

	b := box_named(t, doc, "B")
	stroke, has_stroke := b.stroke.?
	testing.expectf(t, fill_of(t, doc, "B") == VIOLET, "nested var %v", b.fill)
	testing.expectf(t, has_stroke && stroke.color == VIOLET, "stroke %v", b.stroke)

	family := text_named(t, doc, "C").typography.font_family
	testing.expectf(t, family == "Inter", "family %q", family)

	testing.expectf(t, must_store(t, doc) != "", "stored")
	again := stored_again(t, doc, &test_lib.lib)
	testing.expectf(t, fill_of(t, again, "A") == VIOLET, "reloaded fill")
}

@(test)
test_theme_svg :: proc(t: ^testing.T) {
	test_lib := acme_lib()
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<svg width="24" height="24" viewBox="0 0 24 24" color="var(--primary)" fill="var(--ring)" style="stroke: var(--primary)">
		<path d="M0 0h24" fill="var(--nope, #00ff00)"/>
		<path d="M0 0h24" style="stroke: var(--primary)"/>
	</svg>`,
		&test_lib.lib,
	)
	expect_warnings(t, result.warnings[:], {})

	svg := node_named(t, doc, "svg").(^SVG)
	want := `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="#7c3aed" stroke="#7c3aed" width="24" height="24"><path d="M0 0h24" fill="#00ff00"></path><path d="M0 0h24" stroke="#7c3aed"></path></svg>`
	testing.expectf(t, svg.markup == want, "markup\n got %s\nwant %s", svg.markup, want)
	testing.expectf(t, svg.color == VIOLET, "color %v", svg.color)

	_, unknown := write_into(
		t,
		new_doc(t),
		"5-0",
		`<svg width="24" height="24"><path d="M0 0h24" stroke="var(--nope)"/></svg>`,
		&test_lib.lib,
	)
	expect_warnings(t, unknown.warnings[:], {"--nope is not in the theme Acme"})

	source := `<div id="5-0" data-name="Night" data-mode="dark" style="width: 400px; height: 300px"><svg id="5-1" width="24" height="24"><path d="M0 0h24" stroke="var(--primary)"/></svg></div>`
	night, _, err := load_source(source, 2, &test_lib.lib)
	ok_or_fail(t, err)
	dark_markup := node_named(t, night, "svg").(^SVG).markup
	testing.expectf(
		t,
		strings.contains(dark_markup, `stroke="#a78bfa"`),
		"dark stroke: %s",
		dark_markup,
	)
}

@(test)
test_theme_warnings :: proc(t: ^testing.T) {
	test_lib := acme_lib()
	_, unknown := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div style="background: var(--nope)"><p>x</p></div>`,
		&test_lib.lib,
	)
	expect_warnings(t, unknown.warnings[:], {"--nope is not in the theme Acme"})

	_, fallback := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div style="background: var(--nope, #111111)"><p>x</p></div>`,
		&test_lib.lib,
	)
	expect_warnings(t, fallback.warnings[:], {})

	_, themeless := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div style="background: var(--primary)"><p>x</p></div>`,
	)
	expect_warnings(t, themeless.warnings[:], {"this project has no theme"})
}

@(test)
test_theme_dark :: proc(t: ^testing.T) {
	test_lib := acme_lib()
	source := `<div id="5-0" data-name="Night" data-mode="dark" style="width: 400px; height: 300px"><div id="5-1" data-name="A" style="width: 40px; height: 40px; background: var(--primary)"></div></div>`
	doc, warnings, err := load_source(source, 2, &test_lib.lib)
	ok_or_fail(t, err)
	expect_warnings(t, warnings[:], {})
	testing.expect(t, doc.dark, "data-mode dark")
	testing.expectf(t, fill_of(t, doc, "A") == LILAC, "dark fill %v", box_named(t, doc, "A").fill)
}

@(test)
test_theme_component_takes_host_mode :: proc(t: ^testing.T) {
	test_lib := acme_lib()
	lib_frame(
		t,
		test_lib,
		40,
		"Chip",
		nil,
		`<div data-name="Dot" style="width: 8px; height: 8px; background: var(--primary)"></div>`,
	)
	source := `<div id="41-0" data-name="Night" data-mode="dark" style="width: 400px; height: 300px"><Chip id="41-1" of="40-0"/></div>`
	host, warnings, err := load_source(source, 2, &test_lib.lib)
	ok_or_fail(t, err)
	expect_warnings(t, warnings[:], {})

	expanded := expand_lib(host, test_lib)
	testing.expectf(
		t,
		fill_of(t, expanded, "Dot") == LILAC,
		"instance fill %v",
		box_named(t, expanded, "Dot").fill,
	)
}

@(test)
test_theme_css :: proc(t: ^testing.T) {
	css := `/* tokens */
@layer base {
:root {
  --radius: 0.625rem;
  --primary: oklch(0.205 0 0);
  --shadow-sm: 0 1px 3px 0px hsl(0 0% 0% / 0.10), 0 1px 2px -1px hsl(0 0% 0% / 0.10);
}
.dark {
  --primary: oklch(0.922 0 0);
}
@theme inline {
  --color-primary: var(--primary);
}
}`
	vars, err := theme_from_css(css)
	ok_or_fail(t, err)
	testing.expectf(t, len(vars) == 3, "got %v", vars)
	testing.expectf(
		t,
		vars["primary"] == Theme_Var{"oklch(0.205 0 0)", "oklch(0.922 0 0)"},
		"primary %v",
		vars["primary"],
	)
	testing.expectf(t, vars["radius"].dark == "", "radius %v", vars["radius"])

	theme := Theme {
		name = "T",
		vars = vars,
	}
	again, again_err := theme_from_css(theme_css(&theme))
	ok_or_fail(t, again_err)
	for name, value in vars {
		testing.expectf(t, again[name] == value, "%s: %v != %v", name, again[name], value)
	}

	_, empty_err := theme_from_css(`.card { color: red }`)
	testing.expect(t, empty_err != "", "no variables")
	_, dark_only := theme_from_css(`.dark { --x: red }`)
	testing.expect(t, dark_only != "", "dark only")
}

@(test)
test_set_mode :: proc(t: ^testing.T) {
	test_lib := acme_lib()
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="A" style="width: 4px; height: 4px; background: var(--primary)"></div>`,
		&test_lib.lib,
	)
	dark, err := set_mode(doc, true)
	ok_or_fail(t, err)
	testing.expectf(
		t,
		dark.dark && fill_of(t, dark, "A") == LILAC,
		"dark %v",
		box_named(t, dark, "A").fill,
	)

	light, light_err := set_mode(dark, false)
	ok_or_fail(t, light_err)
	testing.expectf(t, !light.dark && fill_of(t, light, "A") == VIOLET, "light")
	testing.expectf(
		t,
		light.source == doc.source,
		"light source\n%s\n%s",
		light.source,
		doc.source,
	)
}

@(test)
test_style_token :: proc(t: ^testing.T) {
	test_lib := acme_lib()
	doc, _ := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="A" style="width: 4px; height: 4px; background: var(--primary); border: 1px solid var(--ring)"></div><div data-name="B" style="background: #fff; width: 4px; height: 4px"></div>`,
		&test_lib.lib,
	)
	a := id_named(t, doc, "A")
	testing.expect_value(t, style_token(doc, a, "background", "background-color"), "primary")
	testing.expect_value(t, style_token(doc, a, "border", "border-color"), "ring")
	testing.expect_value(t, style_token(doc, id_named(t, doc, "B"), "background"), "")
}

@(test)
test_theme_derived_radii :: proc(t: ^testing.T) {
	test_lib := acme_lib()
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="A" style="width: 40px; height: 40px; border-radius: var(--radius-md)"></div>
<div data-name="B" style="width: 40px; height: 40px; border-radius: var(--radius-xl)"></div>`,
		&test_lib.lib,
	)
	expect_warnings(t, result.warnings[:], {})
	testing.expectf(
		t,
		box_named(t, doc, "A").radius[0] == 8,
		"md %v",
		box_named(t, doc, "A").radius,
	)
	testing.expectf(
		t,
		box_named(t, doc, "B").radius[0] == 14,
		"xl %v",
		box_named(t, doc, "B").radius,
	)
}

@(test)
test_theme_font_is_default :: proc(t: ^testing.T) {
	test_lib := acme_lib()
	test_lib.theme.vars["font-sans"] = {
		light = "'DM Sans', sans-serif",
	}
	doc, _ := write_into(t, new_doc(t), "5-0", `<p data-name="C">x</p>`, &test_lib.lib)
	family := text_named(t, doc, "C").typography.font_family
	testing.expectf(t, family == "DM Sans", "family %q", family)
}

@(test)
test_colour_literals :: proc(t: ^testing.T) {
	found := colour_literals(
		"color: #FFF; background: rgb(1, 2, 3); border: 1px solid var(--border); fill: rgba(0,0,0,var(--a)); x: #12; y: oklch(0.5 0.1 20)",
		context.temp_allocator,
	)
	want := []string{"#FFF", "rgb(1, 2, 3)", "oklch(0.5 0.1 20)"}
	testing.expectf(t, len(found) == len(want), "found %v", found)
	for value, i in want {
		if i < len(found) {
			testing.expectf(t, found[i] == value, "found %v", found)
		}
	}

	styles := style_attrs(`<div style="a: 1"><p style='b: 2'>x</p></div>`, context.temp_allocator)
	testing.expectf(
		t,
		len(styles) == 2 && styles[0] == "a: 1" && styles[1] == "b: 2",
		"styles %v",
		styles,
	)
}

@(test)
test_style_decls_background :: proc(t: ^testing.T) {
	doc, result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<div data-name="A" style="width: 40px; background-image: url(a.png); background: linear-gradient(#f00, #00f); color: red; background-size: 50% 50%"></div>
<div data-name="B" style="width: 40px"></div>`,
	)
	expect_warnings(t, result.warnings[:], {})

	decls := style_decls(doc, box_named(t, doc, "A").id, "background")
	want := []Decl{{"background", "linear-gradient(#f00, #00f)"}, {"background-size", "50% 50%"}}
	testing.expectf(t, len(decls) == len(want), "decls %v", decls)
	for decl, i in decls {
		if i < len(want) do testing.expectf(t, decl == want[i], "decl %d %v", i, decl)
	}

	none := style_decls(doc, box_named(t, doc, "B").id, "background")
	testing.expectf(t, len(none) == 0, "a box without a background declares %v", none)
}

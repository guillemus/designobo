#+test
#+feature dynamic-literals
package design

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// Components: frames placed as instances by name, with props, slots and states.

GREEN :: Color{0, 255, 0, 255}

solid_color :: proc(f: Fill) -> (Color, bool) {
	s, ok := f.(Solid)
	return s.color, ok
}

expand_lib :: proc(doc: Document, l: ^Test_Lib) -> Document {
	return expand_doc(doc, &l.lib)
}

must_state :: proc(t: ^testing.T, doc: Document, state: string, loc := #caller_location) -> Document {
	out, err := state_document(doc, state)
	ok_or_fail(t, err, loc)
	return out
}

insert_into :: proc(t: ^testing.T, doc: Document, src: string, lib: ^Library = nil, loc := #caller_location) -> (Document, Write_Result) {
	return write_into(t, doc, doc.root.id, src, lib, loc)
}

must_style :: proc(t: ^testing.T, doc: Document, ids: []string, styles: Styles, loc := #caller_location) -> (Document, Style_Result) {
	out, res, err := update_styles(doc, ids, styles, true)
	ok_or_fail(t, err, loc)
	return out, res
}

@(test)
test_instance_prop_shows_instance :: proc(t: ^testing.T) {
	l := new_lib()
	lib_frame(t, l, 40, "Badge", nil, `<span data-prop="label">New</span>`)
	lib_frame(t, l, 41, "Project card", nil, `<p>Title</p><Badge data-prop="private" hidden label="Private"/>`)
	screen := lib_frame(t, l, 42, "Screen", nil, `<ProjectCard private/>`)

	expanded := expand_lib(screen, l)
	text_named(t, expanded, "Private")
	for v in all_nodes(expanded.root) {
		if text, ok := v.node.(^Text); ok && text.text == "true" do testing.fail_now(t, "a show/hide prop on an instance became its text")
	}
}

@(test)
test_state_sizes_instances :: proc(t: ^testing.T) {
	l := new_lib()
	button := lib_frame(t, l, 50, "Button", S("width", "fit-content", "height", "32px", "padding", "0 12px"), `<span data-prop="label">Go</span>`)
	button = edit_in_state(t, button, "size=sm", &l.lib, Edit_Op{styles = S("height", "24px")})
	l.frames[50] = Component{file = 50, name = "Button", doc = button}
	screen := lib_frame(t, l, 51, "Screen", nil,
		`<Button data-name="sm" size="sm"/><Button data-name="tall" size="sm" style="height: 40px"/><Button data-name="md"/>`)

	expanded := expand_lib(screen, l)
	Want :: struct {
		name: string,
		h:    f64,
	}
	for w in ([]Want{{"sm", 24}, {"tall", 40}, {"md", 32}}) {
		h := base_of(node_named(t, expanded, w.name)).h
		testing.expectf(t, h == fixed(w.h), "%s's height = %v, want %v", w.name, h, w.h)
	}
	testing.expect(t, base_of(node_named(t, expanded, "sm")).w.mode == .Hug, "sm should keep hugging")
	testing.expect(t, expand_state(button, "size=sm", &l.lib).root.h == fixed(24), "the state's card should be 24px tall")
	testing.expect(t, must_state(t, button, "size=sm").root.h == fixed(24), "the frame edited in its state should be 24px tall")
}

@(test)
test_state_sets_nested_instance :: proc(t: ^testing.T) {
	l := new_lib()
	lib_frame(t, l, 60, "Button", S("background", "#ffffff"), `<span data-prop="label">Go</span>`,
		State_Styles{"variant=primary" = {"Button" = S("background", "#ff0000")}})
	card := lib_frame(t, l, 61, "Plan card", nil, `<p>Pro</p><Button data-name="cta" label="Choose plan"/>`)
	cta := id_named(t, card, "cta")
	card = edit_in_state(t, card, "featured", &l.lib, Edit_Op{id = cta, replace = `<Button data-name="cta" variant="primary" label="Choose plan"/>`})
	l.frames[61] = Component{file = 61, name = "Plan card", doc = card}
	summary, err := tree_summary(card, state_id(cta, "featured"), 0, &l.lib)
	ok_or_fail(t, err)
	testing.expectf(t, strings.contains(summary.instance, "variant: primary"), "get_tree describes the featured state's button as %s", summary.instance)

	screen := lib_frame(t, l, 62, "Screen", nil, `<PlanCard data-name="featured" state="featured"/>` +
		`<PlanCard data-name="plain"/><PlanCard data-name="outer" state="featured" set="cta.variant=default"/>`)
	expanded := expand_lib(screen, l)
	fill :: proc(t: ^testing.T, doc: Document, name: string) -> Color {
		for v in all_nodes(node_named(t, doc, name)) {
			if b, ok := v.node.(^Box); ok && b.name == "cta" {
				c, _ := solid_color(b.fill)
				return c
			}
		}
		return {}
	}
	testing.expectf(t, fill(t, expanded, "featured") == RED, "the featured card's button is %v, want primary red", fill(t, expanded, "featured"))
	testing.expectf(t, fill(t, expanded, "plain") == WHITE, "the default card's button is %v, want white", fill(t, expanded, "plain"))
	testing.expectf(t, fill(t, expanded, "outer") == WHITE, "a screen's set should win over the state, got %v", fill(t, expanded, "outer"))

	in_state := must_state(t, card, "featured")
	h := must_html(t, in_state, in_state.root.id, &l.lib)
	testing.expectf(t, strings.contains(h, `variant="primary"`), "get_html in the state doesn't show the button's variant:\n%s", h)
}

@(test)
test_instance_tag_styles_its_root :: proc(t: ^testing.T) {
	l := new_lib()
	lib_frame(t, l, 70, "Settings row", S("background", "#ffffff", "border-bottom", "1px solid #000000"), `<span data-name="label">Name</span>`)
	screen := lib_frame(t, l, 71, "Screen", nil,
		`<SettingsRow data-name="row" style="border-bottom: 0; background: var(--muted, #ff0000); width: 200px"/>`)

	row := box_named(t, expand_lib(screen, l), "row")
	fill, _ := solid_color(row.fill)
	testing.expectf(t, fill == RED && row.stroke == nil && row.w == fixed(200),
		"row = fill %v stroke %v width %v, want red, no border, 200px", row.fill, row.stroke, row.w)
	h := must_html(t, screen, screen.root.id, &l.lib)
	testing.expectf(t, strings.contains(h, "background: var(--muted, #ff0000)") && strings.contains(h, "border-bottom: 0") &&
		strings.count(h, "#ff0000") == 1, "get_html doesn't write the root overrides on the tag:\n%s", h)

	id := id_named(t, screen, "row")
	label := derived_id(id, id_named(t, l.frames[70].doc, "label"))
	err: string
	screen, err = override_layer(screen, label, Change{css = map[string]string{"color" = "#00ff00"}}, &l.lib)
	ok_or_fail(t, err)
	screen, _, err = replace_html(screen, id, fmt.tprintf(`<SettingsRow id="%s" data-name="row"/>`, id), &l.lib)
	ok_or_fail(t, err)
	expanded := expand_lib(screen, l)
	fill, _ = solid_color(box_named(t, expanded, "row").fill)
	testing.expectf(t, fill == WHITE, "a style removed from the tag still overrides the root: %v", fill)
	text := text_with(t, expanded, "Name")
	testing.expectf(t, text.color == GREEN, "rewriting the tag lost the label's override: %v", text.color)
}

themed_frame :: proc(t: ^testing.T, l: ^Test_Lib, file: i64, name: string, theme: Theme, src: string) -> Document {
	doc, _, err := new_document(file, name, S("width", "400px", "height", "100px"))
	ok_or_fail(t, err)
	doc = themed(doc, theme)
	doc, _ = insert_into(t, doc, src, &l.lib)
	l.frames[file] = Component{file = file, name = name, doc = doc}
	return doc
}

@(test)
test_slot_content_inherits_from_the_slot :: proc(t: ^testing.T) {
	light := new_theme(map[string]string{"--muted-foreground" = "#777777"})
	dark := new_theme(map[string]string{"--muted-foreground" = "#aaaaaa"})
	l := new_lib()
	themed_frame(t, l, 80, "Icon button", light, `<div data-slot style="padding: 4px"></div>`)
	themed_frame(t, l, 81, "Toolbar", light, `<div style="color: var(--muted-foreground)"><div data-slot="actions" style="display: flex"></div></div>`)
	icon :: `<svg data-name="%s" %s width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor"><path d="M4 12h16"/></svg>`
	screen := themed_frame(t, l, 82, "Screen", dark, fmt.tprintf(`<Toolbar><IconButton slot="actions">%s%s</IconButton><p slot="actions">Label</p></Toolbar>`,
		fmt.tprintf(icon, "plain", ""), fmt.tprintf(icon, "red", `style="color: #ff0000"`)))

	expanded := expand_lib(screen, l)
	want := Color{0xaa, 0xaa, 0xaa, 255}
	plain := node_named(t, expanded, "plain").(^SVG)
	testing.expectf(t, plain.color == want, "the icon in the slot draws in %v, want the toolbar's dark muted foreground %v", plain.color, want)
	red := node_named(t, expanded, "red").(^SVG)
	testing.expectf(t, red.color == RED, "an icon's own color = %v, want red", red.color)
	text := text_with(t, expanded, "Label")
	testing.expectf(t, text.color == want, "text in the slot is %v, want %v", text.color, want)

	themed_frame(t, l, 83, "Badge", light, `<span>New</span>`)
	placed := themed_frame(t, l, 84, "Placed", light, `<div style="color: #00ff00; font-size: 12px"><Badge/></div>`)
	text = text_with(t, expand_lib(placed, l), "New")
	testing.expectf(t, text.color == GREEN && text.font_size == 12,
		"an instance's text is %v %vpx, want what its place passes down: green, 12px", text.color, text.font_size)
}

@(test)
test_theme_vars_on_shorthands_dont_warn :: proc(t: ^testing.T) {
	theme := new_theme(map[string]string{"--border" = "#e5e5e5", "--muted" = "#f5f5f5", "--ring" = "#a1a1a1"})
	doc := themed(new_doc(t), theme)
	written: Write_Result
	doc, written = insert_into(t, doc, `<div data-name="card" style="border: 1px solid var(--border); ` +
		`background: var(--muted); border-bottom: 2px solid var(--border)">x</div>` +
		`<div data-name="ring" style="outline: 2px solid var(--ring); box-shadow: 0 1px 2px var(--ring)">y</div>`)
	expect_warnings(t, written.warnings[:], nil)
	id := id_named(t, doc, "card")
	styled: Style_Result
	doc, styled = must_style(t, doc, {id, id_named(t, doc, "ring")}, S("padding", "8px"))
	expect_warnings(t, styled.warnings[:], nil)
	h := must_html(t, doc, id)
	testing.expectf(t, strings.contains(h, "var(--border)") && strings.contains(h, "var(--muted)"), "the var references are lost:\n%s", h)
	_, styled = must_style(t, doc, {id}, S("border-top", "1px solid #e5e5e5"))
	testing.expectf(t, len(styled.warnings) == 1, "a literal theme colour should still warn, got %q", warning_lines(styled.warnings[:]))
}

@(test)
test_untyped_text_follows_the_theme :: proc(t: ^testing.T) {
	serif := new_theme(map[string]string{"--font-sans" = `"Lora", serif`, "--foreground" = "#111111"})
	mono := new_theme(map[string]string{"--font-sans" = "var(--font-mono)", "--font-mono" = "Space Mono", "--foreground" = "oklch(0.5 0 0)"})
	doc, _, err := new_themed_document(85, "Card", S("width", "400px", "height", "100px"), serif)
	ok_or_fail(t, err)
	doc, _ = insert_into(t, doc, `<p>Plain</p><p style="font-family: Inter; color: #ff0000">Own</p>`)
	dark := Color{0x11, 0x11, 0x11, 255}
	text := text_with(t, doc, "Plain")
	testing.expectf(t, text.font_family == "Lora" && text.color == dark, "untyped text is %s %v, want the theme's Lora #111111", text.font_family, text.color)

	switched := themed(must_decode(t, must_encode(t, doc)), mono)
	text = text_with(t, switched, "Plain")
	testing.expectf(t, text.font_family == "Space Mono" && text.color != dark,
		"after switching themes untyped text is %s %v, want Space Mono in the new foreground", text.font_family, text.color)
	text = text_with(t, switched, "Own")
	testing.expectf(t, text.font_family == "Inter" && text.color == RED, "text with its own font is %s %v, want Inter red", text.font_family, text.color)
	markup := must_html(t, switched, switched.root.id)
	testing.expectf(t, !strings.contains(markup, "Space Mono"), "get_html writes the theme's defaults onto layers:\n%s", markup)

	text = text_with(t, themed(switched, {}), "Plain")
	testing.expectf(t, text.font_family == "Inter" && text.color == BLACK, "without a theme untyped text is %s %v, want Inter black", text.font_family, text.color)

	l := new_lib()
	l.frames[85] = Component{file = 85, name = "Card", doc = doc}
	host: Document
	host, _, err = new_themed_document(86, "Host", S("width", "400px", "height", "100px"), mono)
	ok_or_fail(t, err)
	host, _ = insert_into(t, host, `<Card/>`, &l.lib)
	text = text_with(t, expand_lib(host, l), "Plain")
	testing.expectf(t, text.font_family == "Space Mono", "a placed component's untyped text is %s, want its host's theme font", text.font_family)
}

// A state stores its CSS as a diff from the default, so a literal border over a theme var reads as
// {border: ..., border-color: ""}: replaying the removal after the border must not drop its colour.
@(test)
test_state_border_over_theme_var :: proc(t: ^testing.T) {
	doc := themed(new_doc(t), new_theme(map[string]string{"--primary" = "#0972d3"}))
	doc, _ = must_style(t, doc, {doc.root.id}, S("border", "2px solid var(--primary)"))
	doc = edit_in_state(t, doc, "variant=warning", nil, Edit_Op{styles = S("border-color", "#855900")})

	in_state := must_state(t, doc, "variant=warning")
	h := must_html(t, in_state, in_state.root.id)
	testing.expectf(t, strings.contains(h, "#855900"), "the state's border lost its colour:\n%s", h)
	h = must_html(t, doc, doc.root.id)
	testing.expectf(t, strings.contains(h, "var(--primary)"), "the default lost its theme border:\n%s", h)
}

// A state that swaps an icon or a picture keeps the layer and changes what it draws.
@(test)
test_state_swaps_icon_and_image :: proc(t: ^testing.T) {
	doc, res := insert_into(t, new_doc(t), `<svg width="16" height="16" viewBox="0 0 16 16"><circle cx="8" cy="8" r="8"/></svg>` +
		`<img src="https://example.com/a.png" style="width: 32px; height: 32px">`)
	doc = edit_in_state(t, doc, "status=success", nil,
		Edit_Op{id = res.ids[0], replace = `<svg width="16" height="16" viewBox="0 0 16 16"><path d="M2 8l4 4 8-8"/></svg>`},
		Edit_Op{id = res.ids[1], replace = `<img src="https://example.com/b.png" style="width: 32px; height: 32px">`})

	in_state := must_state(t, doc, "status=success")
	h := must_html(t, in_state, in_state.root.id)
	testing.expectf(t, strings.contains(h, "M2 8l4 4 8-8") && !strings.contains(h, "circle"), "the state kept the default icon:\n%s", h)
	testing.expectf(t, strings.contains(h, "b.png"), "the state kept the default picture:\n%s", h)
	h = must_html(t, doc, doc.root.id)
	testing.expectf(t, strings.contains(h, "circle") && strings.contains(h, "a.png"), "the default changed:\n%s", h)
}

// flex: 2 beside flex: 1 keeps its weight through storage and back to HTML.
@(test)
test_flex_grow_weights :: proc(t: ^testing.T) {
	doc, _ := insert_into(t, new_doc(t),
		`<div style="display: flex; height: 40px"><div style="flex: 2; background: red"></div><div style="flex: 1; background: blue"></div></div>`)
	data := must_encode(t, doc)
	testing.expectf(t, strings.contains(data, `"grow":2`), "the scene lost the weight:\n%s", data)
	back := must_decode(t, data)
	h := must_html(t, back, back.root.id)
	testing.expectf(t, strings.contains(h, "flex: 2") && strings.contains(h, "flex: 1"), "the HTML lost the weights:\n%s", h)
}

// An agent that passes true to a text prop means to show it, and would get the word "true".
@(test)
test_text_prop_true_warns :: proc(t: ^testing.T) {
	badge, _ := insert_into(t, new_doc(t), `<p data-prop="label">New</p>`)
	l := new_lib()
	l.frames[85] = Component{file = 85, name = "Badge", doc = badge}
	host, _, err := new_document(86, "Host", S("width", "400px", "height", "100px"))
	ok_or_fail(t, err)
	_, res := insert_into(t, host, `<Badge label="true"/>`, &l.lib)
	warned := slice.any_of_proc(res.warnings[:], proc(w: Warning) -> bool {return strings.contains(w.problem, "the word true")})
	testing.expectf(t, warned, "no warning for label=\"true\":\n%s", warning_lines(res.warnings[:]))
}

// A border with a style and colour but no width yet keeps them, so a state can give it a width,
// as CSS does.
@(test)
test_state_widens_zero_border :: proc(t: ^testing.T) {
	doc := new_doc(t)
	doc, _ = must_style(t, doc, {doc.root.id}, S("border", "0 solid #ef4444"))
	doc = edit_in_state(t, doc, "active", nil, Edit_Op{styles = S("border-width", "2px")})
	stroke, ok := must_state(t, doc, "active").root.stroke.?
	testing.expectf(t, ok && stroke.width == (Sides{2, 2, 2, 2}) && stroke.color == (Color{0xef, 0x44, 0x44, 255}),
		"the state's border is %v, want 2px solid #ef4444", stroke)
}

// display: none writes a hidden layer, as CSS lays it out without it, and a state shows it as it
// was with any other display; update_styles hides with display: none too.
@(test)
test_display_none_hides :: proc(t: ^testing.T) {
	doc, res := insert_into(t, new_doc(t),
		`<div data-name="Menu" style="display: none; flex-direction: column; gap: 4px; padding: 8px"><p>Edit</p></div><p data-name="Label">Open</p>`)
	expect_warnings(t, res.warnings[:], nil)
	menu := box_named(t, doc, "Menu")
	if !menu.hidden || menu.padding != (Sides{8, 8, 8, 8}) {
		testing.fail_now(t, fmt.tprintf("menu is hidden=%v padding %v, want a hidden box that keeps its styles", menu.hidden, menu.padding))
	}

	label := id_named(t, doc, "Label")
	doc = edit_in_state(t, doc, "open", nil, Edit_Op{id = menu.id, styles = S("display", "flex")}, Edit_Op{id = label, styles = S("display", "none")})
	open := must_state(t, doc, "open")
	testing.expect(t, !base_of(node_named(t, open, "Menu")).hidden && base_of(node_named(t, open, "Label")).hidden,
		"the open state should show the menu and hide the label")
	layout := box_named(t, open, "Menu").layout
	testing.expectf(t, layout == .Column, "showing the menu made it layout %v, want the column it was", layout)
	testing.expect(t, base_of(node_named(t, doc, "Menu")).hidden && !base_of(node_named(t, doc, "Label")).hidden, "the default changed")
	h := must_html(t, open, menu.id)
	testing.expectf(t, strings.contains(h, "display: flex") && !strings.contains(h, "hidden"), "the open state's menu reads\n%s", h)
}

// A component's root clips its instances as overflow: hidden would, unless written overflow:
// visible, so a focus ring or badge can sit outside it; its own card still clips.
@(test)
test_component_root_overflow_visible :: proc(t: ^testing.T) {
	l := new_lib()
	field := lib_frame(t, l, 60, "Field", S("width", "120px", "height", "32px", "overflow", "visible", "position", "relative"),
		`<div data-name="Ring" style="position: absolute; top: -4px; left: -4px; right: -4px; bottom: -4px; border: 2px solid #2563eb"></div>`)
	lib_frame(t, l, 61, "Clipped", S("width", "120px", "height", "32px"), `<p>x</p>`)
	screen := lib_frame(t, l, 62, "Screen", nil, `<Field data-name="a"/><Clipped data-name="b"/>`)

	if field.root.clip do testing.fail_now(t, "the field's root clips despite overflow: visible")
	h := must_html(t, field, field.root.id)
	testing.expectf(t, strings.contains(h, "overflow: visible"), "get_html lost overflow: visible:\n%s", h)
	testing.expect(t, !must_decode(t, must_encode(t, field)).root.clip, "overflow: visible did not survive storage")

	expanded := expand_lib(screen, l)
	testing.expect(t, !box_named(t, expanded, "a").clip, "the field's instance clips its ring")
	testing.expect(t, box_named(t, expanded, "b").clip, "a component without overflow: visible stopped clipping")
}

// A fit-content frame grows with what a state shows: its state cards and a frame with hidden
// layers reach the renderer as hug, not as the size stored when it was last measured.
@(test)
test_fit_content_state_grows :: proc(t: ^testing.T) {
	doc, _, err := new_document(9, "Select", S("width", "240px", "height", "fit-content", "padding", 8))
	ok_or_fail(t, err)
	doc, _ = insert_into(t, doc, `<p>Choose</p><div data-name="Menu" style="display: none; height: 160px"></div>`)
	doc = edit_in_state(t, doc, "open", nil, Edit_Op{id = id_named(t, doc, "Menu"), styles = S("display", "flex")})
	for state in ([]string{"", "open"}) {
		out, jerr := expanded_json(expand_state(doc, state, nil))
		ok_or_fail(t, jerr)
		testing.expectf(t, strings.contains(out, `"h":"hug"`), "state %q reaches the renderer as\n%s", state, out)
	}
}

// A text with padding is a box around a text; colour and size set on that box reach its text,
// however the text got there and whatever it set itself.
@(test)
test_text_box_takes_text_styles :: proc(t: ^testing.T) {
	doc, _ := insert_into(t, new_doc(t),
		`<span data-name="Chip" style="padding: 4px 8px; background: #eee; color: #111">New</span><p data-name="Tag" style="color: #222">Old</p>`)
	chip := box_named(t, doc, "Chip")
	chip_id := chip.id
	doc, _ = must_style(t, doc, {chip.children[0].(^Text).id}, S("color", "#333"))
	tag := id_named(t, doc, "Tag")
	doc, _ = must_style(t, doc, {tag}, S("padding", "2px"))
	for id in ([]string{chip_id, tag}) {
		doc, _ = must_style(t, doc, {id}, S("color", "#ff0000", "font-size", "20px"))
		found, err := tree_find(index_tree(&doc), id)
		ok_or_fail(t, err)
		text := found.node.(^Box).children[0].(^Text)
		testing.expectf(t, color_hex(text.color) == "#ff0000" && text.font_size == 20,
			"the text in %s is %s at %vpx, want #ff0000 at 20px", id, color_hex(text.color), text.font_size)
	}
}

// Design systems size things by number (size=24), so an axis value may be one.
@(test)
test_numeric_state_value :: proc(t: ^testing.T) {
	l := new_lib()
	lib_frame(t, l, 70, "Avatar", S("width", "32px", "height", "32px"), `<span data-prop="initials">AB</span>`,
		State_Styles{"size=24" = {"Avatar" = S("width", "24px", "height", "24px")}})
	screen := lib_frame(t, l, 71, "Screen", nil, `<Avatar data-name="small" size="24"/>`)
	h := base_of(node_named(t, expand_lib(screen, l), "small")).h
	testing.expectf(t, h == fixed(24), "the size=24 avatar is %v tall, want 24px", h)
	err := parse_layer_id(state_id(id_named(t, screen, "small"), "size=24"))
	testing.expect(t, err == "", err)
}

@(test)
test_nested_settings :: proc(t: ^testing.T) {
	l := new_lib()
	lib_frame(t, l, 10, "Nav item", nil, `<div data-name="row" style="display: flex; padding: 4px"><span data-prop="label">Item</span><span>›</span></div>`,
		State_Styles{"active" = {"row" = S("background", "#ff0000")}})
	lib_frame(t, l, 11, "App shell", nil, `<nav data-name="sidebar"><NavItem data-name="home" label="Home"/>` +
		`<NavItem data-name="billing" label="Billing"/></nav>`)
	screen := lib_frame(t, l, 12, "Screen", nil, `<AppShell set="billing.state=active; billing.label=Plans"/>`)

	expanded := expand_lib(screen, l)
	row := children_of(node_named(t, expanded, "billing"))[0].(^Box)
	fill, _ := solid_color(row.fill)
	testing.expectf(t, fill == RED, "billing's row fill = %v, want red from its active state", row.fill)
	text_named(t, expanded, "Plans")
	home := children_of(node_named(t, expanded, "home"))[0].(^Box)
	testing.expectf(t, home.fill == nil, "home's row fill = %v, want none", home.fill)

	h := must_html(t, screen, screen.root.id, &l.lib)
	testing.expectf(t, strings.contains(h, `set="billing.state=active; billing.label=Plans"`), "get_html doesn't write the settings back:\n%s", h)

	_, _, err := insert_html(screen, Into{parent_id = screen.root.id}, `<AppShell set="billng.state=active"/>`, &l.lib)
	testing.expectf(t, strings.contains(err, "home, billing"), "a wrong path should list the nested instances, got %q", err)
}

@(test)
test_state_axes :: proc(t: ^testing.T) {
	l := new_lib()
	lib_frame(t, l, 10, "Button", nil, `<div data-name="body" data-prop="label" style="padding: 8px; background: #ffffff">Go</div>`,
		State_Styles {
			"variant=destructive" = {"body" = S("background", "#ff0000")},
			"size=sm" = {"body" = S("padding", "2px")},
			"hover" = {"body" = S("background", "#00ff00")},
		})
	want :: "Button(state: default|hover, size: default|sm, variant: default|destructive, label)"
	got := signature_string(signature_of(l.frames[10].doc), "Button")
	testing.expectf(t, got == want, "signature = %s, want %s", got, want)

	screen := lib_frame(t, l, 12, "Screen", nil, `<Button data-name="b" size="sm" variant="destructive"/>`)
	inst, _ := instance_of(screen, id_named(t, screen, "b"))
	testing.expectf(t, inst != nil && inst.state == "size=sm variant=destructive", "instance state = %q, want the picks in the component's order", inst.state)
	body := children_of(node_named(t, expand_lib(screen, l), "b"))[0].(^Box)
	fill, _ := solid_color(body.fill)
	testing.expectf(t, fill == RED && body.padding == (Sides{2, 2, 2, 2}), "body = fill %v padding %v, want destructive's red and sm's 2px", body.fill, body.padding)

	h := must_html(t, screen, screen.root.id, &l.lib)
	testing.expectf(t, strings.contains(h, `size="sm" variant="destructive"`), "get_html doesn't write the axes back:\n%s", h)

	lines := state_collisions(l.frames[10].doc, "hover")
	testing.expectf(t, len(lines) == 1 && strings.contains(lines[0], "background"), "collisions = %q, want hover and variant=destructive on background", lines)
}

@(test)
test_slot_paths :: proc(t: ^testing.T) {
	l := new_lib()
	lib_frame(t, l, 20, "Sidebar", nil, `<div data-slot="footer"><p>Default footer</p></div>`)
	lib_frame(t, l, 21, "Shell", nil, `<Sidebar data-name="sidebar"/>`)
	empty := lib_frame(t, l, 22, "Empty", nil, `<Shell/>`)
	screen := lib_frame(t, l, 23, "Screen", nil, `<Shell><p slot="sidebar/footer">Credits</p></Shell>`)

	text_named(t, expand_lib(empty, l), "Default footer")
	expanded := expand_lib(screen, l)
	credits := text_named(t, expanded, "Credits")
	testing.expectf(t, !is_derived_id(credits.id), "slot content has id %s, want the screen's own", credits.id)
	for v in all_nodes(expanded.root) {
		testing.expect(t, base_of(v.node).name != "Default footer", "the filled slot still draws its default content")
	}

	h := must_html(t, screen, screen.root.id, &l.lib)
	testing.expectf(t, strings.contains(h, `slot="sidebar/footer"`), "get_html doesn't write the slot path back:\n%s", h)
}

@(test)
test_hug_component :: proc(t: ^testing.T) {
	l := new_lib()
	badge := lib_frame(t, l, 30, "Badge", S("width", "fit-content", "padding", "4px 8px"), `<span>New</span>`)
	screen := lib_frame(t, l, 31, "Screen", nil, `<Badge data-name="hugs"/><Badge data-name="sized" style="width: 200px"/>`)

	expanded := expand_lib(screen, l)
	hugs := base_of(node_named(t, expanded, "hugs"))
	testing.expectf(t, hugs.w.mode == .Hug, "an instance of a fit-content frame has width %v, want hug", hugs.w)
	sized := base_of(node_named(t, expanded, "sized")).w
	testing.expectf(t, sized == fixed(200), "an instance that sets its width has %v, want 200px", sized)
	testing.expectf(t, hugs.h == fixed(300), "height = %v, want the frame's 300px", hugs.h)

	h := must_html(t, badge, badge.root.id, &l.lib)
	decoded := must_decode(t, must_encode(t, badge))
	testing.expectf(t, decoded.hug_w && strings.contains(h, "width: fit-content"), "the frame doesn't keep fit-content (decoded %v):\n%s", decoded.hug_w, h)
}

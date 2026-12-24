#+test
package design

import "core:strings"
import "core:testing"

// A later px row-gap wins over an earlier percentage one, as in CSS.
@(test)
test_later_px_gap_wins :: proc(t: ^testing.T) {
	src := `<div data-name="col" style="display: flex; flex-direction: column; width: 400px; height: 400px; row-gap: 5%; row-gap: 10px"><p>a</p><p>b</p></div>`
	doc, _ := write_into(t, new_doc(t), "5-0", src)
	col := box_named(t, doc, "col")
	testing.expectf(t, col.gap == 10, "the gap is %v, want the later 10px", col.gap)
}

// The width an item starts from is written back as it was given.
@(test)
test_min_content_basis_round_trips :: proc(t: ^testing.T) {
	src := `<div data-name="row" style="display: flex; width: 400px"><p style="flex-basis: min-content">a</p><p style="flex: 1 1 min-content">b</p><p style="flex-basis: content">c</p></div>`
	doc, _ := write_into(t, new_doc(t), "5-0", src)
	row := box_named(t, doc, "row")
	want := []string {
		"flex-basis: min-content; ",
		"flex: 1 1 min-content; ",
		"flex-basis: content; ",
	}
	for child, i in row.children {
		decls := css_of(child, box_context(row, {}))
		written := style_attr(decls[:])
		testing.expectf(t, strings.has_prefix(written, want[i]), "%q became %q", want[i], written)
	}
}

// A control in a component is set in the family its place passes down, like the component's text,
// but in its own weight, which browsers reset in controls.
@(test)
test_control_in_component_inherits_from_its_place :: proc(t: ^testing.T) {
	test_lib := new_lib()
	plain_frame(
		t,
		test_lib,
		90,
		"Field",
		`<div><select data-name="pick"><option>One</option></select><span>Label</span></div>`,
	)
	placed := plain_frame(
		t,
		test_lib,
		91,
		"Placed",
		`<div style="font-family: Lora, serif; font-weight: 700"><Field/></div>`,
	)
	expanded := expand_lib(placed, test_lib)

	text := text_with(t, expanded, "Label")
	testing.expectf(
		t,
		text.font_family == "Lora" && text.font_weight == 700,
		"the component's text is %v %v, want Lora 700",
		text.font_family,
		text.font_weight,
	)

	pick := box_named(t, expanded, "pick")
	if pick.control == nil do testing.fail_now(t, "pick is not a control")
	typography := pick.control.typography
	testing.expectf(
		t,
		typography.font_family == "Lora" && typography.font_weight == 400,
		"the component's select is %v %v, want its place's family in its own weight: Lora 400",
		typography.font_family,
		typography.font_weight,
	)
}

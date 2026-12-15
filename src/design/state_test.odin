#+test
package design

import "core:testing"

// A later px row-gap wins over an earlier percentage one, as in CSS.
@(test)
test_later_px_gap_wins :: proc(t: ^testing.T) {
	src := `<div data-name="col" style="display: flex; flex-direction: column; width: 400px; height: 400px; row-gap: 5%; row-gap: 10px"><p>a</p><p>b</p></div>`
	doc, _ := write_into(t, new_doc(t), "5-0", src)
	col := box_named(t, doc, "col")
	testing.expectf(t, col.gap == 10, "the gap is %v, want the later 10px", col.gap)
}

// A control in a component is set in the font its place passes down, like the component's text.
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
		typography.font_family == "Lora" && typography.font_weight == 700,
		"the component's select is %v %v, want what its place passes down: Lora 700",
		typography.font_family,
		typography.font_weight,
	)
}

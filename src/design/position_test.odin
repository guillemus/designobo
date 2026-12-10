#+test
package design

import "core:strings"
import "core:testing"

// write_back writes doc's node named name as a frame without its source would, and parses it again.
write_back :: proc(
	t: ^testing.T,
	doc: Document,
	name: string,
	loc := #caller_location,
) -> Document {
	doc := doc
	doc.source = ""
	html, err := write_html(doc, node_named(t, doc, name, loc).(^Box).id, nil, false)
	ok_or_fail(t, err, loc)

	again, result := write_into(t, new_doc(t), "5-0", html, nil, loc)
	expect_warnings(t, result.warnings[:], {}, loc)
	return again
}

// What a frame without its source writes back keeps positions, calc() sizes, border styles,
// list markers and 3D transforms.
@(test)
test_first_load_css_round_trips :: proc(t: ^testing.T) {
	src := `<div data-name="Page" style="display: flex; flex-direction: column; width: 400px">
	  <div data-name="Bar" style="position: sticky; top: 8px; height: 20px"></div>
	  <div data-name="Toast" style="position: fixed; right: 4px; bottom: 6px; width: 20px; height: 20px"></div>
	  <div data-name="Nudged" style="position: relative; left: 3px; width: calc(100% - 40px); height: 20px"></div>
	  <div data-name="Limited" style="min-width: calc(50% - 10px); max-width: calc(100% + 8px); height: 20px"></div>
	  <div data-name="Edged" style="border-top: 2px solid red; border-bottom: 2px dashed red; height: 20px"></div>
	  <div data-name="Stage" style="perspective: 600px; perspective-origin: left top; height: 40px">
	    <div data-name="Tilt" style="height: 20px; backface-visibility: hidden; transform: perspective(300px) rotateY(35deg) translateZ(10px) rotate3d(1, 1, 0, 20deg) scaleZ(2)"></div>
	  </div>
	  <ol style="padding-left: 24px"><li data-name="Item" value="4" style="list-style-type: upper-roman">Four</li></ol>
	</div>`

	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(t, result.warnings[:], {})
	again := write_back(t, doc, "Page")

	bar := base_of(node_named(t, again, "Bar"))
	testing.expect(t, bar.positioning == .Sticky && bar.y.? == 8)

	toast := base_of(node_named(t, again, "Toast"))
	testing.expect(t, toast.positioning == .Fixed && out_of_flow(toast.positioning))
	testing.expect(t, toast.right.? == 4 && toast.bottom.? == 6)

	nudged := base_of(node_named(t, again, "Nudged"))
	testing.expect(t, nudged.positioning == .Relative && nudged.x.? == 3)
	testing.expect_value(t, nudged.w, Size{mode = .Percent, percent = 100, offset = -40})

	limited := base_of(node_named(t, again, "Limited"))
	testing.expect(t, limited.min_w_pct == 0.5 && limited.min_w_offset == -10)
	testing.expect(t, limited.max_w_pct == 1 && limited.max_w_offset == 8)

	stroke := box_named(t, again, "Edged").stroke.?
	styles := stroke.side_styles.?
	testing.expect(t, styles[0] == .Solid && styles[2] == .Dashed)

	stage := base_of(node_named(t, again, "Stage"))
	testing.expect_value(t, stage.perspective, 600)
	testing.expect_value(t, stage.perspective_origin.?, Origin{{0, true}, {0, true}})

	tilt := base_of(node_named(t, again, "Tilt"))
	testing.expect(t, tilt.backface_hidden)
	kinds: [dynamic]Transform_Kind
	for function in tilt.transforms do append(&kinds, function.kind)
	want := []Transform_Kind{.Perspective, .Rotate_Y, .Translate_Z, .Rotate_3D, .Scale_Z}
	testing.expectf(t, slice_equal(kinds[:], want), "kinds %v, want %v", kinds, want)
	if len(kinds) == len(want) {
		turn := tilt.transforms[3]
		testing.expect(t, abs(turn.x.value - 0.7071) < 1e-3 && abs(turn.y.value - 0.7071) < 1e-3)
		testing.expect(t, turn.z == 0 && turn.angle == 20)
		testing.expect_value(t, tilt.transforms[4].x.value, 2)
	}

	item := base_of(node_named(t, again, "Item"))
	testing.expect(t, item.marker != nil && item.marker.number == 4)
	testing.expect_value(t, marker_text(item.marker^), "IV. ")
}

slice_equal :: proc(a, b: []Transform_Kind) -> bool {
	if len(a) != len(b) do return false
	for kind, i in a {
		if kind != b[i] do return false
	}
	return true
}

// 3D functions read as their own kinds, depth included; ones with no effect are dropped.
@(test)
test_3d_transform_functions :: proc(t: ^testing.T) {
	src := `<div data-name="A" style="transform: translate3d(4px, 0, 12px) scale3d(2, 2, 3) rotateZ(10deg) rotate3d(0, 1, 0, 30deg) perspective(0)"></div>
	<div data-name="B" style="transform: translate3d(0, 0, 0) rotateX(0) scaleZ(1) rotate3d(0, 0, 0, 40deg)"></div>
	<div data-name="C" style="translate: 0 0 5px; rotate: x 30deg; scale: 1 1 2"></div>`

	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(t, result.warnings[:], {})

	a := base_of(node_named(t, doc, "A")).transforms
	a_kinds: [dynamic]Transform_Kind
	for function in a do append(&a_kinds, function.kind)
	a_want := []Transform_Kind {
		.Translate,
		.Translate_Z,
		.Scale,
		.Scale_Z,
		.Rotate,
		.Rotate_Y,
		.Perspective,
	}
	testing.expectf(t, slice_equal(a_kinds[:], a_want), "kinds %v, want %v", a_kinds, a_want)
	if len(a) == len(a_want) {
		testing.expect(t, a[0].x.value == 4 && a[1].x.value == 12 && a[3].x.value == 3)
		testing.expect(t, a[4].x.value == 10 && a[5].x.value == 30 && a[6].x.value == 1)
	}

	testing.expect_value(t, len(base_of(node_named(t, doc, "B")).transforms), 0)

	c: [dynamic]Transform_Kind
	for function in base_of(node_named(t, doc, "C")).transforms do append(&c, function.kind)
	c_want := []Transform_Kind{.Translate_Z, .Rotate_X, .Scale, .Scale_Z}
	testing.expectf(t, slice_equal(c[:], c_want), "kinds %v, want %v", c, c_want)
}

// A list written back as a div would end at its first nested <li>.
@(test)
test_nested_lists_round_trip :: proc(t: ^testing.T) {
	src := `<div data-name="Page" style="display: flex; flex-direction: column">
	  <ul data-name="Outer" style="padding-left: 20px">
	    <li data-name="Parent">
	      <p data-name="Label">Parent</p>
	      <ol data-name="Inner" style="padding-left: 20px">
	        <li data-name="Child one">One</li>
	        <li data-name="Child two">Two</li>
	      </ol>
	    </li>
	    <li data-name="Sibling">Sibling</li>
	  </ul>
	</div>`

	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(t, result.warnings[:], {})
	again := write_back(t, doc, "Page")

	outer := box_named(t, again, "Outer")
	testing.expect_value(t, len(outer.children), 2)

	parent := box_named(t, again, "Parent")
	testing.expect(t, parent.marker != nil && parent.marker.kind == .Disc)
	testing.expect_value(t, len(parent.children), 2)

	inner := box_named(t, again, "Inner")
	testing.expect_value(t, len(inner.children), 2)
	two := base_of(node_named(t, again, "Child two"))
	testing.expect(t, two.marker != nil && two.marker.kind == .Decimal && two.marker.number == 2)
}

// Items count as CSS counts list items: hidden ones and other displays don't, a reversed list
// counts down, and type attributes pick the style.
@(test)
test_list_numbering :: proc(t: ^testing.T) {
	src := `<ol style="padding-left: 20px">
	  <li data-name="a1">One</li>
	  <li style="display: none">Hidden</li>
	  <li style="display: block">Block</li>
	  <li data-name="a2" style="list-style: none">No marker</li>
	  <li data-name="a3">Three</li>
	</ol>
	<ol reversed type="i" style="padding-left: 20px">
	  <li data-name="r1">Three</li>
	  <li style="display: none">Hidden</li>
	  <li data-name="r2">Two</li>
	  <li data-name="r3" type="A">One</li>
	</ol>
	<menu style="padding-left: 20px"><li data-name="m1">Menu</li></menu>
	<ol start="-3" style="padding-left: 20px; list-style-type: decimal-leading-zero"><li data-name="z1">Minus</li></ol>`

	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(t, result.warnings[:], {})

	marker_of :: proc(t: ^testing.T, doc: Document, name: string) -> ^Marker {
		marker := base_of(node_named(t, doc, name)).marker
		if marker == nil do testing.fail_now(t, name)
		return marker
	}

	testing.expect_value(t, marker_of(t, doc, "a1").number, 1)
	testing.expect(t, base_of(node_named(t, doc, "a2")).marker == nil)
	testing.expect_value(t, marker_of(t, doc, "a3").number, 3)

	testing.expect_value(t, marker_text(marker_of(t, doc, "r1")^), "iii. ")
	testing.expect_value(t, marker_text(marker_of(t, doc, "r2")^), "ii. ")
	testing.expect_value(t, marker_text(marker_of(t, doc, "r3")^), "A. ")

	testing.expect_value(t, marker_of(t, doc, "m1").kind, Marker_Kind.Disc)
	testing.expect_value(t, marker_text(marker_of(t, doc, "z1")^), "-3. ")
}

// list-style takes its longhands' initial values for what it leaves out.
@(test)
test_list_style_shorthand :: proc(t: ^testing.T) {
	src := `<ol style="padding-left: 20px">
	  <li data-name="square" style="list-style: square none">A</li>
	  <li data-name="reset" style="list-style: outside">B</li>
	  <li data-name="none" style="list-style: none">C</li>
	</ol>`

	doc, result := write_into(t, new_doc(t), "5-0", src)
	expect_warnings(t, result.warnings[:], {})

	testing.expect_value(t, base_of(node_named(t, doc, "square")).marker.kind, Marker_Kind.Square)
	testing.expect_value(t, base_of(node_named(t, doc, "reset")).marker.kind, Marker_Kind.Disc)
	testing.expect(t, base_of(node_named(t, doc, "none")).marker == nil)

	inside, inside_result := write_into(
		t,
		new_doc(t),
		"5-0",
		`<ul style="padding-left: 20px"><li data-name="i" style="list-style: square inside">A</li></ul>`,
	)
	expect_warnings(t, inside_result.warnings[:], {"markers are drawn outside the item"})
	testing.expect_value(t, base_of(node_named(t, inside, "i")).marker.kind, Marker_Kind.Square)
}

@(test)
test_list_and_3d_warnings :: proc(t: ^testing.T) {
	cases := []struct {
		html: string,
		want: []string,
	} {
		{`<ul><li>No padding</li></ul>`, {"the markers hang outside the list's box"}},
		{
			`<ul style="padding-left: 20px"><li style="-webkit-line-clamp: 2">Clamped</li></ul>`,
			{"browsers clamp only a display: -webkit-box"},
		},
		{
			`<ul style="padding-left: 20px"><li style="list-style-type: outside">A</li></ul>`,
			{"unsupported value"},
		},
		{
			`<ul style="padding-left: 20px; list-style-image: url(a.png)"><li>A</li></ul>`,
			{"list-style-image is not supported"},
		},
		{
			`<p>Up <span style="position: relative; top: -2px">a bit</span></p>`,
			{"has no effect on inline text", "has no effect on inline text"},
		},
		{`<div style="transform-style: preserve-3d">x</div>`, {"children are flattened"}},
		{`<div style="transform-style: flat; perspective: none">x</div>`, {}},
		{`<div style="position: relative; right: 4px">x</div>`, {}},
	}

	for test_case in cases {
		_, result := write_into(t, new_doc(t), "5-0", test_case.html)
		expect_warnings(t, result.warnings[:], test_case.want)
	}
}

// A frame root moved by offsets, relative ones included, warns: its place is on the canvas.
@(test)
test_root_offsets_warn :: proc(t: ^testing.T) {
	styles := styles_of(
		"width",
		"800px",
		"height",
		"600px",
		"position",
		"relative",
		"right",
		"10px",
	)
	_, warnings, err := new_document(5, "Test", styles)
	ok_or_fail(t, err)
	expect_warnings(t, warnings[:], {"a frame's position is its place on the canvas"})
}

// A fixed element's percentages are of the frame, unless a later position wins.
@(test)
test_fixed_percent_base :: proc(t: ^testing.T) {
	src := `<div style="width: 200px">
	  <div data-name="fixed" style="position: fixed; width: 50%; height: 10px"></div>
	  <div data-name="absolute" style="position: fixed; position: absolute; width: 50%; height: 10px"></div>
	</div>`

	doc, _ := write_into(t, new_doc(t), "5-0", src)
	html, err := write_html(doc, doc.root.id, nil, false)
	ok_or_fail(t, err)

	fixed := base_of(node_named(t, doc, "fixed"))
	absolute := base_of(node_named(t, doc, "absolute"))
	testing.expect_value(t, fixed.positioning, Positioning.Fixed)
	testing.expect_value(t, absolute.positioning, Positioning.Absolute)
	testing.expect(t, strings.contains(html, "position: absolute"))
}

// A component's list markers take the text style its instance passes down.
@(test)
test_instance_markers_follow_text_style :: proc(t: ^testing.T) {
	test_lib := new_lib()
	plain_frame(t, test_lib, 90, "Steps", `<ol style="padding-left: 20px"><li>One</li></ol>`)
	placed := plain_frame(
		t,
		test_lib,
		91,
		"Placed",
		`<div style="color: #00ff00; font-size: 12px"><Steps/></div>`,
	)
	expanded := expand_lib(placed, test_lib)
	item := text_with(t, expanded, "One")

	testing.expect(t, item.marker != nil)
	if item.marker == nil do return
	testing.expectf(
		t,
		item.marker.typography.color == GREEN && item.marker.typography.font_size == 12,
		"the marker is %v %vpx, want green, 12px",
		item.marker.typography.color,
		item.marker.typography.font_size,
	)
}

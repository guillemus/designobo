#+test
package design

import "core:slice"
import "core:strings"
import "core:testing"

top_parts :: proc(value: string, separator: rune) -> []string {
	parts: [dynamic]string
	rest := value
	for part in next_top(&rest, separator) {
		append(&parts, part)
	}

	return parts[:]
}

expect_parts :: proc(
	t: ^testing.T,
	value: string,
	separator: rune,
	want: ..string,
	loc := #caller_location,
) {
	got := top_parts(value, separator)
	testing.expectf(
		t,
		slice.equal(got, want),
		"next_top(%q, %q) = %q, want %q",
		value,
		separator,
		got,
		want,
		loc = loc,
	)
}

@(test)
test_next_top :: proc(t: ^testing.T) {
	expect_parts(t, "a: 1; b: 2", ';', "a: 1", "b: 2")
	expect_parts(t, ";; a ;  ; b;", ';', "a", "b")
	expect_parts(t, "", ';')
	expect_parts(t, `content: "a;b"; x: 1`, ';', `content: "a;b"`, "x: 1")
	expect_parts(t, `a: 'x"y;z'; b`, ';', `a: 'x"y;z'`, "b")
	expect_parts(t, "background: url(a;b); c: d", ';', "background: url(a;b)", "c: d")
	expect_parts(t, "f(g(;)); x", ';', "f(g(;))", "x")
	expect_parts(t, "a) ; b", ';', "a)", "b")
	expect_parts(t, `a: "x; b: 2`, ';', `a: "x; b: 2`)
	expect_parts(t, "a(; b", ';', "a(; b")
	expect_parts(t, "rgb(1, 2, 3), red", ',', "rgb(1, 2, 3)", "red")
	expect_parts(
		t,
		"1px\tsolid\nred\fblue\rgreen  x",
		' ',
		"1px",
		"solid",
		"red",
		"blue",
		"green",
		"x",
	)
	expect_parts(t, "a\vb c", ' ', "a\vb", "c")
	expect_parts(t, "url(a b) 'c d' e", ' ', "url(a b)", "'c d'", "e")
	expect_parts(t, `font-family: "Ünï; x"; a: ü`, ';', `font-family: "Ünï; x"`, "a: ü")
	expect_parts(t, "  a  ;b", ';', "a", "b")

	for pad_length in 0 ..< 40 {
		pad := strings.repeat("x", pad_length, context.temp_allocator)
		if pad_length == 0 {
			expect_parts(t, ";y", ';', "y")
		} else {
			semicolon_split := strings.concatenate({pad, ";y"}, context.temp_allocator)
			expect_parts(t, semicolon_split, ';', pad, "y")

			space_split := strings.concatenate({pad, " y"}, context.temp_allocator)
			expect_parts(t, space_split, ' ', pad, "y")
		}

		quoted := strings.concatenate({`"`, pad, `;"`, pad, ";z"}, context.temp_allocator)
		quoted_part := strings.concatenate({`"`, pad, `;"`, pad}, context.temp_allocator)
		expect_parts(t, quoted, ';', quoted_part, "z")

		nested := strings.concatenate({"(", pad, ";)", pad, ";z"}, context.temp_allocator)
		nested_part := strings.concatenate({"(", pad, ";)", pad}, context.temp_allocator)
		expect_parts(t, nested, ';', nested_part, "z")
	}
}

@(test)
test_tag_close :: proc(t: ^testing.T) {
	testing.expect_value(t, tag_close(`<a href="x>y">`, 2), 13)
	testing.expect_value(t, tag_close(`<a x='>' y=">">`, 2), 14)
	testing.expect_value(t, tag_close(`<a x="<">`, 2), 8)
	testing.expect_value(t, tag_close(`<a <b>`, 2), -1)
	testing.expect_value(t, tag_close(`<a x="y>`, 2), -1)
	testing.expect_value(t, tag_close(`<a x=y`, 2), -1)
	testing.expect_value(t, tag_close(`<a>`, 3), -1)

	for pad_length in 0 ..< 40 {
		pad := strings.repeat(" ", pad_length, context.temp_allocator)

		closed := strings.concatenate({pad, ">"}, context.temp_allocator)
		testing.expect_value(t, tag_close(closed, 0), pad_length)

		reopened := strings.concatenate({pad, "<>"}, context.temp_allocator)
		testing.expect_value(t, tag_close(reopened, 0), -1)

		quoted := strings.concatenate({`"`, pad, `>"`, pad, ">"}, context.temp_allocator)
		testing.expect_value(t, tag_close(quoted, 0), len(quoted) - 1)
	}
}

@(test)
test_box_prop_of :: proc(t: ^testing.T) {
	for name, prop in BOX_PROP_NAMES {
		if prop == .None {
			continue
		}

		testing.expect_value(t, box_prop_of(name), prop)
	}

	for name in ([]string{"", "color", "padding", "border-top-width", "displays", "Display", "widt"}) {
		testing.expect_value(t, box_prop_of(name), Box_Prop.None)
	}
}

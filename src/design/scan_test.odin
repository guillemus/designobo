#+test
package design

import "core:slice"
import "core:strings"
import "core:testing"

top_parts :: proc(s: string, sep: rune) -> []string {
	out: [dynamic]string
	rest := s
	for part in next_top(&rest, sep) do append(&out, part)
	return out[:]
}

expect_parts :: proc(t: ^testing.T, s: string, sep: rune, want: ..string, loc := #caller_location) {
	got := top_parts(s, sep)
	testing.expectf(t, slice.equal(got, want), "next_top(%q, %q) = %q, want %q", s, sep, got, want, loc = loc)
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
	expect_parts(t, "1px\tsolid\nred\fblue\rgreen  x", ' ', "1px", "solid", "red", "blue", "green", "x")
	expect_parts(t, "a\vb c", ' ', "a\vb", "c")
	expect_parts(t, "url(a b) 'c d' e", ' ', "url(a b)", "'c d'", "e")
	expect_parts(t, `font-family: "Ünï; x"; a: ü`, ';', `font-family: "Ünï; x"`, "a: ü")
	expect_parts(t, "  a  ;b", ';', "a", "b")

	for n in 0 ..< 40 {
		pad := strings.repeat("x", n, context.temp_allocator)
		if n == 0 {
			expect_parts(t, ";y", ';', "y")
		} else {
			expect_parts(t, strings.concatenate({pad, ";y"}, context.temp_allocator), ';', pad, "y")
			expect_parts(t, strings.concatenate({pad, " y"}, context.temp_allocator), ' ', pad, "y")
		}
		quoted := strings.concatenate({`"`, pad, `;"`, pad, ";z"}, context.temp_allocator)
		expect_parts(t, quoted, ';', strings.concatenate({`"`, pad, `;"`, pad}, context.temp_allocator), "z")
		nested := strings.concatenate({"(", pad, ";)", pad, ";z"}, context.temp_allocator)
		expect_parts(t, nested, ';', strings.concatenate({"(", pad, ";)", pad}, context.temp_allocator), "z")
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

	for n in 0 ..< 40 {
		pad := strings.repeat(" ", n, context.temp_allocator)
		testing.expect_value(t, tag_close(strings.concatenate({pad, ">"}, context.temp_allocator), 0), n)
		testing.expect_value(t, tag_close(strings.concatenate({pad, "<>"}, context.temp_allocator), 0), -1)
		s := strings.concatenate({`"`, pad, `>"`, pad, ">"}, context.temp_allocator)
		testing.expect_value(t, tag_close(s, 0), len(s) - 1)
	}
}

@(test)
test_box_prop_of :: proc(t: ^testing.T) {
	for name, k in BOX_PROP_NAMES {
		if k == .None do continue
		testing.expect_value(t, box_prop_of(name), k)
	}
	for name in ([]string{"", "color", "padding", "border-top-width", "displays", "Display", "widt"}) {
		testing.expect_value(t, box_prop_of(name), Box_Prop.None)
	}
}

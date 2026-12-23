#+test
package design

import "core:fmt"
import "core:strings"
import "core:testing"

// A thread with a memo reads what one without does, whatever it read before.
@(test)
test_memo_reads_the_same :: proc(t: ^testing.T) {
	icon := `<svg viewBox="0 0 24 24" width="%d" height="16"><path d="M1 1h9" fill="Red"/></svg>`
	sources := [?]string {
		`<div id="7-0" data-name="A"><p id="7-1" style="color: red; font-size: 20px">One</p></div>`,
		`<div id="7-0" data-name="B" style="color: blue; font-size: 10px"><p id="7-1" style="font-size: 2em">One</p><p id="7-2" style="font-size: 2em">Two</p></div>`,
		strings.concatenate(
			{
				`<div id="7-0" data-name="C">`,
				fmt.aprintf(icon, 16),
				fmt.aprintf(icon, 20),
				`<svg width="9" height="9"><defs><linearGradient id="a"/></defs><rect fill="url(#a)" width="9" height="9"/></svg>`,
				`<svg width="9" height="9"><text>Hi</text></svg></div>`,
			},
		),
		`<div id="7-0" data-name="D"><ol><li>One</li><li type="a">Two</li></ol><div style="display: grid; grid-template-columns: 1fr 2fr; box-shadow: 0 1px 2px red"><b style="width: 50%">x</b></div></div>`,
	}

	plain: [len(sources)]string
	for source, i in sources {
		plain[i] = read_as_text(t, source)
	}

	memo_open()
	defer memo_close()
	for _ in 0 ..< 3 {
		for source, i in sources {
			testing.expect_value(t, read_as_text(t, source), plain[i])
		}
	}
	memo_reset(true)
	testing.expect_value(t, read_as_text(t, sources[2]), plain[2])
}

// The same icon takes the theme's light colors on one screen and its dark ones on the next.
@(test)
test_memo_keeps_themed_svgs_apart :: proc(t: ^testing.T) {
	test_lib := new_lib()
	theme := Theme {
		name = "acme",
	}
	theme.vars["ink"] = {
		light = "#111111",
		dark  = "#eeeeee",
	}
	test_lib.lib.theme = &theme

	source := `<div id="7-0" data-name="A"><svg id="7-1" width="9" height="9"><path d="M1 1h9" stroke="var(--ink)"/></svg></div>`

	memo_open()
	defer memo_close()
	for dark in ([]bool{false, true, false}) {
		doc, _, err := load_source(source, 40, &test_lib.lib, dark)
		testing.expect_value(t, err, "")

		svg, is_svg := doc.root.children[0].(^SVG)
		testing.expect(t, is_svg)
		ink := "#eeeeee" if dark else "#111111"
		testing.expectf(t, strings.contains(svg.markup, ink), "dark %v: %s", dark, svg.markup)
	}
}

@(private = "file")
read_as_text :: proc(t: ^testing.T, source: string) -> string {
	doc, _, err := load_source(source, 40, nil)
	testing.expect_value(t, err, "")

	text := strings.builder_make()
	for visited in all_nodes(doc.root) {
		switch layer in visited.node {
		case ^Box:
			box := layer^
			box.children = nil
			fmt.sbprintln(&text, box)
		case ^Instance:
		case ^Rect:
			fmt.sbprintln(&text, layer^)
		case ^Text:
			fmt.sbprintln(&text, layer^)
		case ^Image:
			fmt.sbprintln(&text, layer^)
		case ^SVG:
			fmt.sbprintln(&text, layer^)
		}
	}

	return strings.to_string(text)
}

package design

import "core:testing"

@(test)
test_lengths_scaled :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	html := `<div style="width: 560px; gap: 0px; border: 2px solid #123456"><p style="font: 400 20px/1.5 Inter; color: #7b7d82">20px <span style="font-size: 48px">Big</span></p></div>`
	want := `<div style="width: 1680px; gap: 0px; border: 6px solid #123456"><p style="font: 400 60px/1.5 Inter; color: #7b7d82">20px <span style="font-size: 144px">Big</span></p></div>`

	testing.expect_value(t, lengths_scaled(html, 20, 60), want)
	testing.expect_value(
		t,
		lengths_scaled(want, 60, 20),
		`<div style="width: 560px; gap: 0px; border: 2px solid #123456"><p style="font: 400 20px/1.5 Inter; color: #7b7d82">20px <span style="font-size: 48px">Big</span></p></div>`,
	)
	testing.expect_value(
		t,
		lengths_scaled(`<p style="letter-spacing: -0.5px; margin: 3px 10.5px">`, 20, 30),
		`<p style="letter-spacing: -0.8px; margin: 4.5px 16px">`,
	)

	// Every heading stays one at every size.
	for size in 4 ..= 200 {
		for level in 1 ..= HEADING_LEVELS {
			testing.expect_value(
				t,
				heading_level(heading_size(level, f64(size)), f64(size)),
				level,
			)
		}
	}
}

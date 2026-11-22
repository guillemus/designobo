package renderer

import "core:math/rand"
import "core:testing"

@(private = "file")
gapped :: proc(rect: Rect, horizontal: bool, gaps: []Rect) -> []Rect {
	if state.batch.instances == nil {
		batch_init(&state.batch, context.allocator)
	}
	batch_begin(&state.batch)

	if label_gaps == nil {
		label_gaps = make([dynamic]Rect, context.allocator)
	}
	clear(&label_gaps)
	append(&label_gaps, ..gaps)

	fill_gapped(rect, horizontal, {})

	drawn := make([]Rect, len(state.batch.instances), context.temp_allocator)
	for instance, i in state.batch.instances {
		drawn[i] = Rect{instance.rect.x, instance.rect.y, instance.rect.z, instance.rect.w}
	}
	return drawn
}

@(test)
line_without_gaps_draws_whole :: proc(t: ^testing.T) {
	drawn := gapped({10, 20, 100, 2}, true, {})

	testing.expect_value(t, len(drawn), 1)
	testing.expect_value(t, drawn[0], Rect{10, 20, 100, 2})
}

@(test)
line_missing_gap_draws_whole :: proc(t: ^testing.T) {
	drawn := gapped({10, 20, 100, 2}, true, {{40, 50, 20, 10}})

	testing.expect_value(t, len(drawn), 1)
	testing.expect_value(t, drawn[0], Rect{10, 20, 100, 2})
}

@(test)
horizontal_line_skips_gap :: proc(t: ^testing.T) {
	drawn := gapped({10, 20, 100, 2}, true, {{40, 15, 20, 10}})

	testing.expect_value(t, len(drawn), 2)
	testing.expect_value(t, drawn[0], Rect{10, 20, 30, 2})
	testing.expect_value(t, drawn[1], Rect{60, 20, 50, 2})
}

@(test)
vertical_line_skips_gap :: proc(t: ^testing.T) {
	drawn := gapped({20, 10, 2, 100}, false, {{15, 40, 10, 20}})

	testing.expect_value(t, len(drawn), 2)
	testing.expect_value(t, drawn[0], Rect{20, 10, 2, 30})
	testing.expect_value(t, drawn[1], Rect{20, 60, 2, 50})
}

@(test)
line_skips_two_gaps :: proc(t: ^testing.T) {
	drawn := gapped({0, 20, 100, 2}, true, {{60, 15, 10, 10}, {20, 15, 10, 10}})

	testing.expect_value(t, len(drawn), 3)
	testing.expect_value(t, drawn[0], Rect{0, 20, 20, 2})
	testing.expect_value(t, drawn[1], Rect{30, 20, 30, 2})
	testing.expect_value(t, drawn[2], Rect{70, 20, 30, 2})
}

@(test)
gap_covering_line_draws_nothing :: proc(t: ^testing.T) {
	drawn := gapped({10, 20, 100, 2}, true, {{0, 0, 200, 50}})

	testing.expect_value(t, len(drawn), 0)
}

@(test)
left_piece_rounding_into_gap_stops :: proc(t: ^testing.T) {
	line_x: f32 = -1449.494
	gap_x: f32 = 1009.56647
	left_w := gap_x - line_x
	testing.expect(t, line_x + left_w > gap_x)

	drawn := gapped({line_x, 20, 3000, 2}, true, {{gap_x, 15, 20, 10}})

	testing.expect_value(t, len(drawn), 2)
}

@(test)
random_lines_stop_and_stay_out_of_gaps :: proc(t: ^testing.T) {
	gaps: [4]Rect
	for _ in 0 ..< 20_000 {
		horizontal := rand.float32() < 0.5
		for &gap in gaps {
			gap = {
				rand.float32_range(-3000, 3000),
				rand.float32_range(-3000, 3000),
				rand.float32_range(1, 400),
				rand.float32_range(1, 400),
			}
		}
		start := rand.float32_range(-4000, 4000)
		length := rand.float32_range(1, 6000)
		across := rand.float32_range(-3000, 3000)
		line := Rect{start, across, length, 3} if horizontal else Rect{across, start, 3, length}

		for piece in gapped(line, horizontal, gaps[:]) {
			testing.expect(t, piece.w > 0 && piece.h > 0)
			testing.expect(t, piece.x >= line.x && piece.x + piece.w <= line.x + line.w + 0.01)
			testing.expect(t, piece.y >= line.y && piece.y + piece.h <= line.y + line.h + 0.01)
			for gap in gaps {
				overlap_x := min(piece.x + piece.w, gap.x + gap.w) - max(piece.x, gap.x)
				overlap_y := min(piece.y + piece.h, gap.y + gap.h) - max(piece.y, gap.y)
				testing.expect(t, overlap_x <= 0.01 || overlap_y <= 0.01)
			}
		}
		free_all(context.temp_allocator)
	}
}

package ui

import "core:testing"

@(private = "file")
frame_at :: proc(w, h: f32) {
	plat.w, plat.h = w, h
	begin()
}

@(private = "file")
at :: proc(name: string) -> Rect {
	a, _ := rect_of(id(name))
	return a
}

@(test)
row_fixed_children_with_padding_and_gap :: proc(t: ^testing.T) {
	frame_at(800, 600)
	if open({name = "row", dir = .Row, padding = {x = 10, y = 5}, gap = 4}) {
		box({name = "a", width = fixed(20), height = fixed(10)})
		box({name = "b", width = fixed(30), height = fixed(16)})
	}
	end()

	testing.expect_value(t, at("row"), Rect{0, 0, 74, 26})
	testing.expect_value(t, at("a"), Rect{10, 5, 20, 10})
	testing.expect_value(t, at("b"), Rect{34, 5, 30, 16})
}

@(test)
grow_shares_what_is_left :: proc(t: ^testing.T) {
	frame_at(800, 600)
	if open({name = "row", dir = .Row, width = fixed(300), height = fixed(40), gap = 10}) {
		box({name = "a", width = fixed(50)})
		box({name = "b", width = grow(), height = grow()})
		box({name = "c", width = grow()})
	}
	end()

	testing.expect_value(t, at("b"), Rect{60, 0, 115, 40})
	testing.expect_value(t, at("c"), Rect{185, 0, 115, 0})
}

@(test)
grow_fills_the_smallest_first :: proc(t: ^testing.T) {
	frame_at(800, 600)
	if open({name = "row", dir = .Row, width = fixed(200), height = fixed(10)}) {
		if open({name = "a", width = grow()}) do box({width = fixed(120)})
		box({name = "b", width = grow()})
	}
	end()

	testing.expect_value(t, at("a").w, 120)
	testing.expect_value(t, at("b").w, 80)
}

@(test)
fit_shrinks_down_to_its_minimum :: proc(t: ^testing.T) {
	frame_at(800, 600)
	if open({name = "row", dir = .Row, width = fixed(100), height = fixed(10)}) {
		if open({name = "a", width = fit()}) do box({width = grow(30), height = fixed(4)})
		box({name = "b", width = fixed(60)})
		box({name = "c", width = grow(30, 200), height = fixed(4)})
	}
	end()

	testing.expect_value(t, at("b").w, 60)
	testing.expect(t, at("a").w >= 30 && at("c").w >= 30, "fit and grow keep their minimums")
}

@(test)
percent_of_the_parent :: proc(t: ^testing.T) {
	frame_at(800, 600)
	if open({name = "row", dir = .Row, width = fixed(400), height = fixed(20), padding = {x = 10}}) {
		box({name = "half", width = percent(0.5), height = grow()})
	}
	end()

	testing.expect_value(t, at("half"), Rect{10, 0, 190, 20})
}

@(test)
column_fits_its_children :: proc(t: ^testing.T) {
	frame_at(800, 600)
	if open({name = "col", padding = all(8), gap = 6}) {
		box({name = "a", width = fixed(40), height = fixed(10)})
		box({name = "b", width = fixed(60), height = fixed(20)})
	}
	end()

	testing.expect_value(t, at("col"), Rect{0, 0, 76, 52})
	testing.expect_value(t, at("b"), Rect{8, 24, 60, 20})
}

@(test)
justify_and_align_center :: proc(t: ^testing.T) {
	frame_at(800, 600)
	if open({name = "row", dir = .Row, width = fixed(100), height = fixed(50), justify = .Center, align = .Center}) {
		box({name = "a", width = fixed(20), height = fixed(10)})
	}
	end()

	testing.expect_value(t, at("a"), Rect{40, 20, 20, 10})
}

@(test)
justify_end_in_a_column :: proc(t: ^testing.T) {
	frame_at(800, 600)
	if open({name = "col", width = fixed(100), height = fixed(100), justify = .End, align = .End}) {
		box({name = "a", width = fixed(20), height = fixed(10)})
	}
	end()

	testing.expect_value(t, at("a"), Rect{80, 90, 20, 10})
}

@(test)
wrapping_rows :: proc(t: ^testing.T) {
	frame_at(800, 600)
	if open({name = "row", dir = .Row, wrap = true, width = fixed(100), gap = 10, line_gap = 5}) {
		box({name = "a", width = fixed(40), height = fixed(10)})
		box({name = "b", width = fixed(40), height = fixed(10)})
		box({name = "c", width = fixed(40), height = fixed(10)})
	}
	end()

	testing.expect_value(t, at("b"), Rect{50, 0, 40, 10})
	testing.expect_value(t, at("c"), Rect{0, 15, 40, 10})
	testing.expect_value(t, at("row").h, 25)
}

@(test)
float_on_the_parent_corner :: proc(t: ^testing.T) {
	frame_at(800, 600)
	if open({name = "box", width = fixed(100), height = fixed(50), padding = all(4)}) {
		box(
			{
				name = "f",
				width = fixed(10),
				height = fixed(10),
				float = {to = .Parent, on = .Top_Right, self = .Top_Right, offset = {6, -6}},
			},
		)
		box({name = "a", width = fixed(20), height = fixed(20)})
	}
	end()

	testing.expect_value(t, at("f"), Rect{96, -6, 10, 10})
	testing.expect_value(t, at("a"), Rect{4, 4, 20, 20})
}

@(test)
float_centered_on_the_window :: proc(t: ^testing.T) {
	frame_at(800, 600)
	box({name = "m", width = fixed(200), height = fixed(100), float = {to = .Window, on = .Center, self = .Center}})
	end()

	testing.expect_value(t, at("m"), Rect{300, 250, 200, 100})
}

@(test)
offset_moves_without_relayout :: proc(t: ^testing.T) {
	frame_at(800, 600)
	if open({name = "col", gap = 4}) {
		box({name = "a", width = fixed(10), height = fixed(10), offset = {5, 7}})
		box({name = "b", width = fixed(10), height = fixed(10)})
	}
	end()

	testing.expect_value(t, at("a"), Rect{5, 7, 10, 10})
	testing.expect_value(t, at("b"), Rect{0, 14, 10, 10})
}

@(private = "file")
four_ids :: proc() -> (ids: [4]u64) {
	frame_at(800, 600)
	for i in 0 ..< 3 {
		ids[i] = enter({width = fixed(1), height = fixed(1)})
		leave()
	}
	ids[3] = enter({width = fixed(1), height = fixed(1)})
	leave()
	end()
	return
}

@(test)
ids_differ_per_call_site_and_occurrence :: proc(t: ^testing.T) {
	ids := four_ids()
	for i in 0 ..< 4 do for j in i + 1 ..< 4 do testing.expect(t, ids[i] != ids[j], "every element gets its own id")
	testing.expect_value(t, four_ids(), ids)
}

@(private = "file")
keyed_ids :: proc(keys: [2]int) -> (ids: [2]u64) {
	frame_at(800, 600)
	for k, i in keys {
		ids[i] = enter({key = k, width = fixed(1), height = fixed(1)})
		leave()
	}
	end()
	return
}

@(test)
keys_keep_ids_when_items_move :: proc(t: ^testing.T) {
	first := keyed_ids({7, 9})
	second := keyed_ids({9, 7})
	testing.expect_value(t, second[0], first[1])
	testing.expect_value(t, second[1], first[0])
}

@(test)
drag_areas_are_rebuilt_every_frame :: proc(t: ^testing.T) {
	for _ in 0 ..< 20 {
		frame_at(800, 600)
		if open({dir = .Row, width = fixed(300), height = fixed(40), drag_window = true}) {
			if open({width = fixed(30), height = fixed(30)}) do clickable()
		}
		end()
	}

	drags, controls := 0, 0
	for d in plat.drag do if d.w > 0 do drags += 1
	for d in plat.no_drag do if d.w > 0 do controls += 1
	testing.expect_value(t, drags, 1)
	testing.expect_value(t, controls, 1)
	testing.expect_value(t, plat.no_drag[0], Rect{0, 0, 30, 30})
}

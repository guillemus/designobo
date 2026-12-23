package designobo

import "core:fmt"
import "core:image"
import "core:slice"

LOOK_MIN_W :: 40
LOOK_MIN_H :: 24
LOOK_SIZE_SLACK :: 2
LOOK_PIXEL_DIFF :: 40
LOOK_EDGE_DIFF :: 24
LOOK_SAME_SHARE :: 0.05

Pictured :: struct {
	id:         i64,
	x, y, w, h: int,
	name:       string,
}

Look :: struct {
	w, h:  int,
	blur:  [][3]i32,
	edges: []bool,
}

look_at :: proc(picture: ^image.Image, frame: Pictured) -> Look {
	pixels := picture.pixels[:]
	channels := picture.channels
	look := Look {
		w     = frame.w,
		h     = frame.h,
		blur  = make([][3]i32, frame.w * frame.h),
		edges = make([]bool, frame.w * frame.h),
	}

	raw :: proc(pixels: []u8, picture: ^image.Image, channels, x, y: int) -> [3]i32 {
		at := (y * picture.width + x) * channels
		return {i32(pixels[at]), i32(pixels[at + 1]), i32(pixels[at + 2])}
	}

	for y in 1 ..< frame.h - 1 {
		for x in 1 ..< frame.w - 1 {
			sum: [3]i32
			for dy in -1 ..= 1 {
				for dx in -1 ..= 1 {
					sum += raw(pixels, picture, channels, frame.x + x + dx, frame.y + y + dy)
				}
			}
			look.blur[y * frame.w + x] = sum / 9

			here := raw(pixels, picture, channels, frame.x + x, frame.y + y)
			right := raw(pixels, picture, channels, frame.x + x + 1, frame.y + y)
			below := raw(pixels, picture, channels, frame.x + x, frame.y + y + 1)
			look.edges[y * frame.w + x] =
				far(here, right, LOOK_EDGE_DIFF) || far(here, below, LOOK_EDGE_DIFF)
		}
	}

	return look
}

far :: proc(a, b: [3]i32, limit: i32) -> bool {
	return abs(a[0] - b[0]) > limit || abs(a[1] - b[1]) > limit || abs(a[2] - b[2]) > limit
}

// Pairs of frames too alike to tell apart in the board's picture, as indexes into frames.
look_alikes :: proc(picture: ^image.Image, frames: []Pictured) -> [][2]int {
	pairs := make([dynamic][2]int)
	looks := make([]Look, len(frames))
	for frame, i in frames {
		on_screen :=
			frame.x >= 0 &&
			frame.y >= 0 &&
			frame.x + frame.w <= picture.width &&
			frame.y + frame.h <= picture.height
		big_enough := frame.w >= LOOK_MIN_W && frame.h >= LOOK_MIN_H
		if on_screen && big_enough && picture.channels >= 3 {
			looks[i] = look_at(picture, frame)
		}
	}

	for first, i in frames {
		for second, j in frames {
			if j <= i || looks[i].w == 0 || looks[j].w == 0 {
				continue
			}

			same_size :=
				abs(first.w - second.w) <= LOOK_SIZE_SLACK &&
				abs(first.h - second.h) <= LOOK_SIZE_SLACK
			if !same_size do continue

			first_look := looks[i]
			second_look := looks[j]
			w := min(first_look.w, second_look.w)
			h := min(first_look.h, second_look.h)
			differing := 0
			detail := 0
			for y in 2 ..< h - 2 {
				for x in 2 ..< w - 2 {
					first_idx := y * first_look.w + x
					second_idx := y * second_look.w + x
					if first_look.edges[first_idx] || second_look.edges[second_idx] {
						detail += 1
					}

					close := false
					here := first_look.blur[first_idx]
					near: for dy in -1 ..= 1 {
						for dx in -1 ..= 1 {
							near_idx := (y + dy) * second_look.w + x + dx
							if !far(here, second_look.blur[near_idx], LOOK_PIXEL_DIFF) {
								close = true
								break near
							}
						}
					}

					if !close do differing += 1
				}
			}

			share := f64(differing) / f64(max(detail, 1))
			if share < LOOK_SAME_SHARE {
				append(&pairs, [2]int{i, j})
			}
		}
	}

	return pairs[:]
}

// Frames that draw the same at full size. Whole screens in a flow often differ only in a detail
// that is lost zoomed out, which is fine: the picture of the board only says which to compare.
duplicate_issues :: proc(
	designs: ^Designs,
	frames: []Pictured,
	pairs: [][2]int,
) -> (
	[]string,
	string,
) {
	found := make([dynamic]string)
	drawn := make(map[i64]Picture)
	for pair in pairs {
		for frame_idx in pair {
			id := frames[frame_idx].id
			if id in drawn do continue

			picture, picture_err := frame_picture(designs, find_design(designs, id), nil, 1, {})
			if picture_err != "" {
				return nil, fmt.aprintf("can't draw frame %d: %s", id, picture_err)
			}
			drawn[id] = picture
		}

		first := frames[pair[0]]
		second := frames[pair[1]]
		first_picture := drawn[first.id]
		second_picture := drawn[second.id]
		if first_picture.w != second_picture.w || first_picture.h != second_picture.h {
			continue
		}
		if !slice.equal(first_picture.pixels, second_picture.pixels) do continue

		issue := fmt.aprintf(
			"frame %d %q and frame %d %q show exactly the same thing: delete one, or show in it what it's there for",
			first.id,
			first.name,
			second.id,
			second.name,
		)
		append(&found, issue)
	}

	return found[:], ""
}

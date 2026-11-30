package designobo

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:strconv"
import "core:strings"

LOOK_MIN_W :: 40
LOOK_MIN_H :: 24
LOOK_SIZE_SLACK :: 2
LOOK_PIXEL_DIFF :: 40
LOOK_EDGE_DIFF :: 24
LOOK_SAME_SHARE :: 0.05

Pictured :: struct {
	id:         i64,
	x, y, w, h: int,
	world_w:    f64,
	world_h:    f64,
	name:       string,
}

read_pictured :: proc(rects_path: string) -> []Pictured {
	pictured := make([dynamic]Pictured)
	data, err := os.read_entire_file(rects_path, context.allocator)
	if err != nil do return pictured[:]

	for line in strings.split_lines(string(data)) {
		fields := strings.fields(line)
		if len(fields) < 8 do continue

		frame := Pictured {
			name = strings.join(fields[7:], " "),
		}
		frame.id, _ = strconv.parse_i64(fields[0])
		frame.x, _ = strconv.parse_int(fields[1])
		frame.y, _ = strconv.parse_int(fields[2])
		frame.w, _ = strconv.parse_int(fields[3])
		frame.h, _ = strconv.parse_int(fields[4])
		frame.world_w, _ = strconv.parse_f64(fields[5])
		frame.world_h, _ = strconv.parse_f64(fields[6])
		append(&pictured, frame)
	}

	return pictured[:]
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

look_alike_issues :: proc(png_path, rects_path: string) -> []string {
	issues := make([dynamic]string)
	picture, err := png.load_from_file(png_path)
	if err != nil do return issues[:]

	defer image.destroy(picture)

	frames := read_pictured(rects_path)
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
			min_x := w
			min_y := h
			max_x := -1
			max_y := -1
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

					if !close {
						differing += 1
						min_x = min(min_x, x)
						min_y = min(min_y, y)
						max_x = max(max_x, x)
						max_y = max(max_y, y)
					}
				}
			}

			share := f64(differing) / f64(max(detail, 1))
			if share >= LOOK_SAME_SHARE do continue

			what := "nothing differs"
			if max_x >= 0 {
				scale_x := first.world_w / f64(w)
				scale_y := first.world_h / f64(h)
				crop_x := int(f64(min_x) * scale_x)
				crop_y := int(f64(min_y) * scale_y)
				crop_w := int(f64(max_x - min_x + 1) * scale_x)
				crop_h := int(f64(max_y - min_y + 1) * scale_y)
				what = fmt.aprintf(
					"only %d,%d,%d,%d of them differs",
					crop_x,
					crop_y,
					crop_w,
					crop_h,
				)
			}

			append(
				&issues,
				fmt.aprintf(
					"frame %d %q and frame %d %q look the same with the whole page on screen (%s): show only the part that changes, with new-view -crop, so the step reads at a glance",
					first.id,
					first.name,
					second.id,
					second.name,
					what,
				),
			)
		}
	}

	return issues[:]
}

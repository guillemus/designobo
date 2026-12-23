package renderer

import "core:math"
import "libs:dui"

// The blurred text shadows of a live screen, each drawn and blurred once into a cell of one texture
// per screen, and one quad each in the live recording. Without this every shadow is three passes on
// every frame, and as many breaks in the scene's own.
//
// The cells are drawn at the zoom the screen is recorded at, where they are the same px the passes
// draw, up to the scale past which a blur is smooth enough to stretch. A shadow without a cell is
// drawn as always (draw_text_shadows).

// Blurred by less than this many device px a shadow looks as it does sharp.
SHADOW_SHARP_SIGMA :: 0.3
SHADOW_MAX_AREA :: 4 << 20
SHADOW_CELL_GAP :: 2
SHADOW_SHEET_W :: 2048
// While zooming, cells are stretched up to this and shrunk to its inverse before they're drawn again.
SHADOW_ZOOM_REUSE :: 2
// How far off its place in the px grid, in px, a cell still looks the same.
SHADOW_OFFSET_SLACK :: 0.05

Shadow_Cell :: struct {
	node:      i32,
	shadow:    i32, // in frame.shadows
	x, y:      i32, // in the texture
	w, h:      i32,
	// The text's own transform when drawn, and the px of it the cell holds.
	transform: Xform,
	rect:      [4]f32,
}

Shadow_Bake :: struct {
	seen:       bool,
	version:    u64,
	gen:        u32,
	edits:      u32,
	loads:      u64,
	incomplete: bool,
	retry:      bool,
	// The frame's transform the cells were drawn at, its offset a fraction of a px.
	scale:      f32,
	offset:     [2]f32,
	// Every blurred shadow has a cell smooth enough to stretch.
	smooth:     bool,
	texture:    dui.Texture,
	w, h:       i32,
	cells:      [dynamic]Shadow_Cell,
	// The cells drawn so far: a frame draws only as many as it has room for (BAKE_FRAME_AREA).
	drawn:      int,
	// Per shadow of the frame, 1 + its cell, 0 without one drawn.
	cell_of:    [dynamic]i32,
}

shadow_bake_free :: proc(bake: ^Shadow_Bake) {
	dui.texture_destroy(host.gpu, bake.texture)
	delete(bake.cells)
	delete(bake.cell_of)
	bake^ = {}
}

shadow_bake_bytes :: proc(bake: ^Shadow_Bake) -> int {
	if bake.texture == 0 do return 0
	return int(bake.w) * int(bake.h) * 4
}

@(private = "file")
shadow_bake_clear :: proc(bake: ^Shadow_Bake) {
	clear(&bake.cells)
	clear(&bake.cell_of)
	bake.drawn = 0
}

// Brings the cells up to date for a recording of the frame at frame_transform, those in cover first.
shadow_bake_update :: proc(
	frame: ^Frame,
	bake: ^Shadow_Bake,
	frame_transform: Xform,
	cover: Rect,
) {
	same_screen :=
		bake.seen &&
		bake.version == frame.version &&
		bake.gen == frame.gen &&
		bake.edits == frame.edits
	if !same_screen {
		// A screen being dragged or typed in changes on every frame: it gets its cells once it held
		// still for one.
		shadow_bake_clear(bake)
		bake.seen = true
		bake.version = frame.version
		bake.gen = frame.gen
		bake.edits = frame.edits
		bake.retry = shadows_blurred(frame)
		bake.incomplete = bake.retry
		if bake.retry {
			state.more_frames = true
		} else {
			shadow_texture_free(bake)
		}
		return
	}

	offset := [2]f32 {
		frame_transform.offset_x - math.floor(frame_transform.offset_x),
		frame_transform.offset_y - math.floor(frame_transform.offset_y),
	}
	fits := shadow_cells_fit(bake, frame_transform.scale, offset)
	loaded := bake.incomplete && bake.loads != state.loads
	if fits && !bake.retry && !loaded do return

	if state.bakes.area >= BAKE_FRAME_AREA {
		bake.incomplete = true
		bake.retry = true
		state.more_frames = true
		return
	}

	goes_on := fits && !loaded && bake.drawn > 0 && bake.drawn < len(bake.cells)
	if !goes_on {
		shadow_bake_clear(bake)
		bake.scale = frame_transform.scale
		bake.offset = offset
		bake.loads = state.loads

		w, h := shadow_cells_place(frame, bake, frame_transform, cover)
		if len(bake.cells) == 0 || !shadow_texture_fit(bake, w, h) {
			shadow_bake_clear(bake)
			shadow_texture_free(bake)
			bake.incomplete = frame.text_pending
			bake.retry = false
			return
		}
	}

	bake.incomplete = frame.text_pending
	bake.retry = false
	shadow_cells_draw(frame, bake)
}

@(private = "file")
shadow_texture_free :: proc(bake: ^Shadow_Bake) {
	dui.texture_destroy(host.gpu, bake.texture)
	bake.texture = 0
	bake.w = 0
	bake.h = 0
}

@(private = "file")
shadow_cells_fit :: proc(bake: ^Shadow_Bake, scale: f32, offset: [2]f32) -> bool {
	if bake.scale == 0 do return false

	ratio := scale / bake.scale
	if bake.smooth && ratio >= 1.0 / SHADOW_ZOOM_REUSE do return true
	if state.zooming do return ratio <= SHADOW_ZOOM_REUSE && ratio >= 1.0 / SHADOW_ZOOM_REUSE

	same_place := offset_near(offset.x, bake.offset.x) && offset_near(offset.y, bake.offset.y)
	return abs(ratio - 1) < 1e-4 && same_place
}

// Whether two fractions of a px are close, where 0.99 is next to 0.
@(private = "file")
offset_near :: proc(a, b: f32) -> bool {
	apart := abs(a - b)
	return min(apart, 1 - apart) < SHADOW_OFFSET_SLACK
}

@(private = "file")
shadows_blurred :: proc(frame: ^Frame) -> bool {
	for text_info in frame.texts {
		for shadow in frame.shadows[text_info.shadow_first:][:text_info.shadow_count] {
			if shadow.blur > 0 do return true
		}
	}
	return false
}

// Gives the shadows worth it a cell, in rows; returns the size of the texture they take.
@(private = "file")
shadow_cells_place :: proc(
	frame: ^Frame,
	bake: ^Shadow_Bake,
	view_transform: Xform,
	cover: Rect,
) -> (
	w, h: i32,
) {
	// Inside a warp a text is drawn in a space of its own.
	if len(frame.warps) > 0 do return 0, 0

	if bake.cells == nil {
		bake.cells = make([dynamic]Shadow_Cell, 0, 16, state.allocator)
		bake.cell_of = make([dynamic]i32, 0, 16, state.allocator)
	}
	resize(&bake.cell_of, len(frame.shadows))
	bake.smooth = true

	sheet: Shadow_Sheet
	for in_cover in ([2]bool{true, false}) {
		for &node, node_idx in frame.nodes {
			if node.kind != .Text || node.cut || node.opacity <= 0.002 do continue

			text_info := text_of(frame, &node)
			if text_info.shadow_count == 0 do continue

			covered := rect_overlaps(xform_rect(view_transform, node.bounds), cover)
			if covered != in_cover do continue

			if !xform_plain(node.xform) || node.xform.scale != node.xform.scale_y {
				bake.smooth = false
				continue
			}

			for shadow, i in frame.shadows[text_info.shadow_first:][:text_info.shadow_count] {
				if shadow.blur <= 0 do continue

				sigma := shadow.blur * 0.5 * node.xform.scale
				scale := min(bake.scale, BAKE_MIN_SIGMA / sigma)
				if scale == bake.scale do bake.smooth = false
				if sigma * scale < SHADOW_SHARP_SIGMA do continue

				offset: [2]f32
				if scale == bake.scale do offset = bake.offset
				frame_transform := Xform{offset.x, offset.y, scale, scale, 0, 0}
				transform := xform_mul(frame_transform, node.xform)
				box := xform_rect(transform, node.box)
				lines := shadow_lines(frame, text_info, box, shadow, transform.scale)
				rect := rect_whole_px(rect_expand(lines, 3 * sigma * scale))
				cell := Shadow_Cell {
					node      = i32(node_idx),
					shadow    = i32(text_info.shadow_first) + i32(i),
					w         = i32(rect[2]),
					h         = i32(rect[3]),
					transform = transform,
					rect      = rect,
				}
				if cell.w <= 0 || cell.h <= 0 do continue

				if shadow_sheet_place(&sheet, &cell) {
					append(&bake.cells, cell)
				} else {
					bake.smooth = false
				}
			}
		}
	}
	return sheet.w, sheet.h
}

@(private = "file")
Shadow_Sheet :: struct {
	w, h:  i32,
	x, y:  i32, // where the next cell goes
	row_h: i32,
}

// Puts a cell in the sheet's last row, or a new one. False when it doesn't fit.
@(private = "file")
shadow_sheet_place :: proc(sheet: ^Shadow_Sheet, cell: ^Shadow_Cell) -> bool {
	next := sheet^
	if next.x > 0 && next.x + cell.w > SHADOW_SHEET_W {
		next.x = 0
		next.y += next.row_h + SHADOW_CELL_GAP
		next.row_h = 0
	}
	cell.x = next.x
	cell.y = next.y

	next.w = max(next.w, cell.x + cell.w)
	next.h = max(next.h, cell.y + cell.h)
	next.x += cell.w + SHADOW_CELL_GAP
	next.row_h = max(next.row_h, cell.h)
	too_big := next.w > SHADOW_SHEET_W || next.h > BAKE_MAX_SIDE
	if too_big || next.w * next.h > SHADOW_MAX_AREA do return false

	sheet^ = next
	return true
}

@(private = "file")
shadow_texture_fit :: proc(bake: ^Shadow_Bake, w, h: i32) -> bool {
	fits := bake.texture != 0 && bake.w >= w && bake.h >= h && bake.w * bake.h <= 4 * w * h
	if fits {
		gpu_texture_bump(bake.texture)
		return true
	}

	shadow_texture_free(bake)
	bake.texture = dui.target_create(host.gpu, int(w), int(h))
	if bake.texture == 0 do return false

	bake.w = w
	bake.h = h
	return true
}

// Draws the cells left while the frame has room, and asks for another frame for the rest.
@(private = "file")
shadow_cells_draw :: proc(frame: ^Frame, bake: ^Shadow_Bake) {
	free_depth := state.free_depth
	state.free_depth = 0
	recording := bake_recording_begin()

	unclipped := Clip_Frame {
		clip       = NO_CLIP,
		clip_xform = MAT2_IDENTITY,
		outer      = NO_CLIP,
	}
	first := bake.drawn
	for cell, i in bake.cells[first:] {
		if state.bakes.area >= BAKE_FRAME_AREA do break

		bake.drawn = first + i + 1
		state.bakes.area += f32(cell.w) * f32(cell.h)
		node := &frame.nodes[cell.node]
		box := xform_rect(cell.transform, node.box)

		state.batch.space = DEVICE_SPACE
		blurred, blurred_scale := shadow_passes(
			frame,
			node,
			cell.transform,
			box,
			frame.shadows[cell.shadow],
			unclipped,
			cell.rect,
			clip_rect(cell.rect),
		)
		if blurred == 0 do continue

		instance := layer_instance(blurred, cell.rect, {}, 0, 0, blurred_scale)
		instance.rect.x = f32(cell.x)
		instance.rect.y = f32(cell.y)
		batch_push(&state.batch, instance)
		bake.cell_of[cell.shadow] = i32(first + i + 1)
	}

	retry, waits, _ := bake_recording_end(recording)
	state.free_depth = free_depth
	bake_queue(state.bakes.scratch.commands[:], bake.texture, keep = first > 0)

	// Cells drawn with stretched glyphs are all drawn again: a cell can't be cleared alone.
	if retry do bake.drawn = 0
	bake.retry = retry || bake.drawn < len(bake.cells)
	bake.incomplete ||= bake.retry || waits
	if bake.retry do state.more_frames = true
}

// Draws a shadow from its cell in the live recording being made, for a text at transform. False when
// it has none.
shadow_cell_push :: proc(
	shadow_idx: int,
	transform: Xform,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	cull: Rect,
) -> bool {
	if state.baked == nil || batch_rotated(&state.batch) do return false

	bake := &state.baked.shadows
	if shadow_idx >= len(bake.cell_of) do return false

	cell_id := bake.cell_of[shadow_idx]
	if cell_id == 0 do return false

	cell := bake.cells[cell_id - 1]
	drawn := cell.transform
	ratio := transform.scale / drawn.scale
	rect := [4]f32 {
		transform.offset_x + (cell.rect[0] - drawn.offset_x) * ratio,
		transform.offset_y + (cell.rect[1] - drawn.offset_y) * ratio,
		cell.rect[2] * ratio,
		cell.rect[3] * ratio,
	}
	if abs(ratio - 1) < 1e-4 {
		rect = {math.round(rect[0]), math.round(rect[1]), cell.rect[2], cell.rect[3]}
	}
	if !rect_overlaps(clip_rect(rect), cull) do return true

	instance := layer_instance(bake.texture, rect, {}, 0, 0)
	instance.uv = {f32(cell.x), f32(cell.y), f32(cell.x + cell.w), f32(cell.y + cell.h)}
	instance.params.w = opacity
	instance.clip = clip_frame.clip
	instance.clip_radii = clip_frame.radii
	instance.clip_radii_y = clip_frame.radii_y
	batch_push(&state.batch, instance)
	return true
}

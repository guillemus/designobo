package renderer

import "app:applog"
import design "app:design"
import "app:prof"
import "base:runtime"
import "core:math"
import "core:strings"
import "libs:dui"

Image :: dui.Cached_Image

images_init :: proc(allocator: runtime.Allocator) {
	cache := &state.images
	dui.image_cache_init(cache, image_upload, image_release_texture, nil, &state.decoder)
	cache.list = make([dynamic]dui.Cached_Image, 0, 64, allocator)
	cache.ids = make(map[string]int, 64, allocator)
	cache.free = make([dynamic]int, 0, 16, allocator)
	cache.shrink = 8
	cache.source = image_source
	state.decoder.thread_context = applog.thread_context()
	state.image_used = make([dynamic]bool, 0, 64, allocator)
	state.image_missing = make([dynamic]bool, 0, 64, allocator)
}

@(private = "file")
image_upload :: proc(_: rawptr, decoded: ^dui.Decoded) -> u32 {
	return host_image_texture(decoded^)
}

@(private = "file")
image_release_texture :: proc(_: rawptr, texture: u32) {
	gpu_delete_texture(texture)
}

@(private = "file")
image_source :: proc(url: string, allocator: runtime.Allocator) -> ([]u8, bool) {
	@(thread_local)
	labelled: bool
	if !labelled {
		prof.thread_label("decode")
		labelled = true
	}
	if host.image_source == nil do return nil, false

	context.allocator = allocator
	bytes := host.image_source(url)
	if design.is_svg_file(bytes) {
		context.allocator = context.temp_allocator
		markup, _, _ := design.svg_file_markup(bytes)
		context.allocator = allocator
		delete(bytes)
		bytes = transmute([]u8)strings.clone(markup)
	}
	return bytes, bytes != nil
}

image_intern :: proc(url: string) -> int {
	main_only()

	context.allocator = state.allocator
	id := dui.image_cache_intern(&state.images, url)
	if id >= len(state.image_used) {
		resize(&state.image_used, id + 1)
		resize(&state.image_missing, id + 1)
	}
	state.image_used[id] = true
	return id
}

// Images load lazily the first time they are drawn, so off-screen frames fetch nothing.
// box_w/box_h is the box the image is drawn into in device px, which sizes the decode.
image_request :: proc(id: int, box_w, box_h: f32, fit: Image_Fit) -> ^Image {
	main_only()

	image := &state.images.list[id]
	dui.image_cache_draw(&state.images, id, image_drawn_px(image, box_w, box_h, fit))
	return image
}

// Longest side of the whole image as drawn in a box_w*box_h box, in device px.
image_drawn_px :: proc(image: ^Image, box_w, box_h: f32, fit: Image_Fit) -> f32 {
	image_w := f32(image.w)
	image_h := f32(image.h)
	if image_w <= 0 || image_h <= 0 {
		return max(box_w, box_h)
	}

	switch fit {
	case .Cover:
		scale := max(box_w / image_w, box_h / image_h)
		return max(image_w, image_h) * scale
	case .Contain, .None, .Scale_Down:
		scale := min(box_w / image_w, box_h / image_h)
		return max(image_w, image_h) * scale
	case .Fill:
	}

	return max(box_w, box_h)
}

// Uploads finished decodes as the frame's image budget allows.
images_poll :: proc() -> (arrived: bool) {
	main_only()

	for dui.sched_room(sched, dui.UNIT_IMAGE, dui.decode_next_weight(&state.decoder)) {
		decoded := dui.decode_take_one(&state.decoder) or_break

		arrived = true
		state.loads += 1
		weight := dui.decoded_weight(decoded)
		id := int(decoded.image)
		awaited :=
			id >= 0 &&
			id < len(state.images.list) &&
			state.images.list[id].ticket == decoded.ticket
		if awaited do scene_moved()

		dui.sched_unit_begin(sched, dui.UNIT_IMAGE)
		dui.image_cache_arrive(&state.images, &decoded)
		dui.sched_unit_end(sched, weight)
		if awaited do image_arrived(id)
	}
	return arrived
}

@(private = "file")
image_arrived :: proc(id: int) {
	#partial switch state.images.list[id].state {
	case .Failed:
		state.image_missing[id] = true
	case .Ready:
		if state.image_missing[id] do state.recovered_at = state.loads
		state.image_missing[id] = false
	}
}

// Whether something drawn after loads loads, with a missing image in it, can show that image now.
image_recovered :: proc(missing: bool, loads: u64) -> bool {
	return missing && loads < state.recovered_at
}

// image_changed loads the image at url again, whose bytes changed, and draws again what shows it.
image_changed :: proc(url: string) {
	main_only()

	id := state.images.ids[url] or_else -1
	if id < 0 do return

	dui.image_cache_unload(&state.images, id)
	state.image_missing[id] = false
	for &frame in state.frames {
		for &node in frame.nodes {
			if int(node.image) != id do continue

			frame.dirty = true
			break
		}
	}
	scene_changed()
}

image_release :: proc(id: int) {
	main_only()

	context.allocator = state.allocator
	dui.image_cache_forget(&state.images, id)
	state.image_missing[id] = false
}

// UV rect mapping the node box onto the image. Contain yields coordinates outside [0, 1],
// which the shader leaves transparent (letterboxing). pos is the CSS position as fractions of
// the free space: the image's offset in the box is (box - image) × pos on each axis.
fit_uv :: proc(fit: Image_Fit, pos: [2]f32, box_w, box_h: f32, image_w, image_h: i32) -> [4]f32 {
	empty_box := box_w <= 0 || box_h <= 0
	empty_image := image_w <= 0 || image_h <= 0
	if fit == .Fill || empty_box || empty_image {
		return {0, 0, 1, 1}
	}

	box_aspect := box_w / box_h
	image_aspect := f32(image_w) / f32(image_h)
	wider := image_aspect > box_aspect

	switch fit {
	case .Cover:
		// shown is the fraction of the image the box shows on the cropped axis.
		if wider {
			shown := box_aspect / image_aspect
			u := (1 - shown) * pos.x
			return {u, 0, u + shown, 1}
		}

		shown := image_aspect / box_aspect
		v := (1 - shown) * pos.y
		return {0, v, 1, v + shown}

	case .Contain, .None, .Scale_Down:
		// covered is the fraction of the box the image covers on the letterboxed axis.
		if wider {
			covered := box_aspect / image_aspect
			top := (1 - covered) * pos.y
			return {0, -top / covered, 1, (1 - top) / covered}
		}

		covered := image_aspect / box_aspect
		left := (1 - covered) * pos.x
		return {-left / covered, 0, (1 - left) / covered, 1}
	case .Fill:
	}

	return {0, 0, 1, 1}
}

bg_tile :: proc(node: ^Node, origin: Rect, image: ^Image) -> [2]f32 {
	natural := [2]f32{f32(image.size.x), f32(image.size.y)}
	if natural.x <= 0 || natural.y <= 0 {
		natural = {f32(image.w), f32(image.h)}
	}
	box := [2]f32{origin.w, origin.h}

	tile: [2]f32
	if !node.bg_sized && node.fit == .Contain {
		scale := min(box.x / natural.x, box.y / natural.y)
		// The side that follows the other is a whole number of px, as in Chrome.
		if natural.x * scale < box.x - 0.01 {
			tile = {max(math.round(natural.x * scale), 1), box.y}
		} else {
			tile = {box.x, max(math.round(natural.y * scale), 1)}
		}
		return {max(tile.x, 0.01), max(tile.y, 0.01)}
	}

	for axis in 0 ..< 2 {
		tile[axis] = node.bg_size[axis]
		if axis in node.bg_size_pct {
			tile[axis] = node.bg_size[axis] * box[axis]
		}
	}

	ratio := natural.x / max(natural.y, 1)
	switch {
	case tile.x <= 0 && tile.y <= 0:
		tile = natural
	case tile.x <= 0:
		tile.x = tile.y * ratio
	case tile.y <= 0:
		tile.y = tile.x / ratio
	}

	return {max(tile.x, 0.01), max(tile.y, 0.01)}
}

// fit_natural is whether an image is drawn at its own size in a box: object-fit: none, or
// scale-down when it fits.
fit_natural :: proc(node: ^Node, box: Rect, image: ^Image) -> bool {
	#partial switch node.fit {
	case .None:
		return true
	case .Scale_Down:
		return f32(image.size.x) <= box.w && f32(image.size.y) <= box.h
	}

	return false
}

// fit_position folds a node's px position offsets into fractions of a cover or contain image's
// free space.
fit_position :: proc(node: ^Node, origin: Rect, image_w, image_h: i32) -> [2]f32 {
	if node.image_px == {} || image_w <= 0 || image_h <= 0 do return node.image_pos

	box := [2]f32{origin.w, origin.h}
	size := [2]f32{f32(image_w), f32(image_h)}
	scale := min(box.x / size.x, box.y / size.y)
	if node.fit == .Cover do scale = max(box.x / size.x, box.y / size.y)
	free := box - size * scale

	pos := node.image_pos
	for axis in 0 ..< 2 {
		if abs(free[axis]) > 0.01 do pos[axis] += node.image_px[axis] / free[axis]
	}
	return pos
}

// fit_shift moves an image by its px offsets, in uv, on the axes where it fills its box exactly:
// there is no free space there for fit_position to use.
fit_shift :: proc(node: ^Node, origin: Rect, image_w, image_h: i32) -> [4]f32 {
	if node.image_px == {} || image_w <= 0 || image_h <= 0 do return {}

	box := [2]f32{origin.w, origin.h}
	size := [2]f32{f32(image_w), f32(image_h)}
	scale := min(box.x / size.x, box.y / size.y)
	if node.fit == .Cover do scale = max(box.x / size.x, box.y / size.y)
	drawn := size * scale
	if node.fit == .Fill do drawn = box

	shift: [2]f32
	for axis in 0 ..< 2 {
		full := abs(box[axis] - drawn[axis]) <= 0.01
		if full && drawn[axis] > 0 do shift[axis] = -node.image_px[axis] / drawn[axis]
	}
	return {shift.x, shift.y, shift.x, shift.y}
}

tile_uv :: proc(node: ^Node, origin: Rect, tile: [2]f32) -> [4]f32 {
	offset := ([2]f32{origin.w, origin.h} - tile) * node.image_pos + node.image_px
	return {
		-offset.x / tile.x,
		-offset.y / tile.y,
		(origin.w - offset.x) / tile.x,
		(origin.h - offset.y) / tile.y,
	}
}

snap_image :: proc(instance: ^Instance, image_w, image_h: i32) {
	size := [2]f32{f32(image_w), f32(image_h)}

	for axis in 0 ..< 2 {
		texels := (instance.uv[axis + 2] - instance.uv[axis]) * size[axis]
		if abs(texels - instance.rect[axis + 2]) > SNAP_DRIFT {
			continue
		}

		instance.rect[axis] = math.ceil(instance.rect[axis] - 0.5)
		offset := instance.rect[axis] - instance.uv[axis] * size[axis]
		correction := (offset - math.round(offset)) / size[axis]
		instance.uv[axis] += correction
		instance.uv[axis + 2] += correction
	}
}

SNAP_DRIFT :: 0.25

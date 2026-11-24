package renderer

import "core:math"
import "core:strings"

Image_State :: enum u8 {
	Idle,
	Loading,
	Ready,
	Failed,
}

IMAGE_BUDGET_DEFAULT :: 256 << 20
IMAGE_MIN_PX :: 128
IMAGE_MAX_PX :: 8192

Image :: struct {
	url:        string,
	texture:    u32,
	w, h:       i32,
	natural_w:  i32,
	natural_h:  i32,
	state:      Image_State,
	used:       bool, // sweep mark
	orphan:     bool, // released while loading; freed when the load answers
	limit:      i32, // longest side the host was asked to decode to
	upgrading:  bool, // reloading at another size; the current texture keeps being drawn
	last_frame: u64,
	// The largest size it's drawn at this frame and the last: an image drawn at two sizes
	// would otherwise reload at one, then the other, every frame.
	need:       f32,
	need_last:  f32,
	need_frame: u64,
	ticket:     u32,
}

image_intern :: proc(url: string) -> int {
	if existing_id, ok := state.image_ids[url]; ok {
		state.images[existing_id].orphan = false
		state.images[existing_id].used = true
		return existing_id
	}

	owned_url := strings.clone(url, state.allocator)
	new_image := Image {
		url  = owned_url,
		used = true,
	}

	id: int
	if free_count := len(state.image_free); free_count > 0 {
		id = state.image_free[free_count - 1]
		pop(&state.image_free)
		state.images[id] = new_image
	} else {
		id = len(state.images)
		append(&state.images, new_image)
	}

	state.image_ids[owned_url] = id
	return id
}

// Images load lazily the first time they are drawn, so off-screen frames fetch nothing.
// box_w/box_h is the box the image is drawn into in device px, which sizes the decode.
image_request :: proc(id: int, box_w, box_h: f32, fit: Image_Fit) -> ^Image {
	image := &state.images[id]
	image.last_frame = state.frame_index

	switch image.state {
	case .Idle:
		image.state = .Loading
		image.limit = image_limit(max(box_w, box_h))
		image_load(id, image)
	case .Ready:
		if image.need_frame != state.frame_index {
			image.need_last = image.need
			image.need = 0
			image.need_frame = state.frame_index
		}
		drawn_px := image_drawn_px(image, box_w, box_h, fit)
		image.need = max(image.need, drawn_px)
	case .Loading, .Failed:
	}

	return image
}

image_limit :: proc(px: f32) -> i32 {
	limit := i32(IMAGE_MIN_PX)
	for limit < IMAGE_MAX_PX && f32(limit) < px * 2 {
		limit *= 2
	}
	return limit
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
	case .Contain:
		scale := min(box_w / image_w, box_h / image_h)
		return max(image_w, image_h) * scale
	case .Fill:
	}

	return max(box_w, box_h)
}

images_retune :: proc() {
	for &image, id in state.images {
		needed_this_frame := image.need_frame == state.frame_index
		if image.state == .Ready && !image.upgrading && needed_this_frame {
			image_retune(id, &image)
		}
	}
}

image_retune :: proc(id: int, image: ^Image) {
	have := f32(max(image.w, image.h))
	need := max(image.need, image.need_last)
	limit := image_limit(need)
	capped := i32(have) + 1 >= image.limit
	grow := capped && limit > image.limit
	shrink := have >= IMAGE_MIN_PX * 4 && have >= need * 8 && limit < image.limit

	if !grow && !shrink {
		return
	}

	image.upgrading = true
	image.limit = limit
	image_load(id, image)
}

image_load :: proc(id: int, image: ^Image) {
	state.image_ticket += 1
	image.ticket = state.image_ticket
	host_image_load(i32(id), image.ticket, image.url, image.limit)
}

on_image_loaded :: proc(id: int, ticket: u32, texture: u32, w, h: i32, natural: [2]i32) {
	state.loads += 1

	is_stale := id < 0 || id >= len(state.images) || state.images[id].ticket != ticket
	if is_stale {
		if texture != 0 {
			gpu_delete_texture(texture)
		}
		return
	}

	image := &state.images[id]
	if natural.x > 0 && natural.y > 0 {
		image.natural_w = natural.x
		image.natural_h = natural.y
	}
	if image.upgrading && image.state == .Ready {
		image.upgrading = false
		if texture != 0 {
			gpu_delete_texture(image.texture)
			state.image_bytes -= image_bytes(image)
			image.texture = texture
			image.w = w
			image.h = h
			state.image_bytes += image_bytes(image)
		}

		if image.orphan {
			image_release(id)
		}

		scene_moved()
		return
	}

	if image.state != .Loading {
		if texture != 0 {
			gpu_delete_texture(texture)
		}
		return
	}

	if texture == 0 {
		image.state = .Failed
	} else {
		image.texture = texture
		image.w = w
		image.h = h
		image.state = .Ready
		state.image_bytes += image_bytes(image)
	}

	if image.orphan {
		image_release(id)
	}

	scene_moved()
}

// Texture bytes including the mip chain.
image_bytes :: #force_inline proc(image: ^Image) -> int {
	return int(image.w) * int(image.h) * 4 * 4 / 3
}

image_unload :: proc(image: ^Image) {
	if image.state == .Ready {
		gpu_delete_texture(image.texture)
		state.image_bytes -= image_bytes(image)
	}

	image.texture = 0
	image.w = 0
	image.h = 0
	image.state = .Idle
	image.upgrading = false
}

image_release :: proc(id: int) {
	image := &state.images[id]
	if image.state == .Loading || image.upgrading {
		image.orphan = true
		return
	}

	image_unload(image)
	delete_key(&state.image_ids, image.url)
	delete(image.url, state.allocator)
	image^ = {}
	append(&state.image_free, id)
}

// Least recently drawn images give their textures back until the budget holds again; they
// reload (from the HTTP cache, usually) when they become visible. Images drawn in the last two
// frames are kept so a frame never loses what it shows.
images_enforce_budget :: proc() {
	for state.image_bytes > state.image_budget {
		oldest := -1

		for &image, i in state.images {
			drawn_recently := image.last_frame + 2 > state.frame_index
			older_than_oldest := oldest < 0 || image.last_frame < state.images[oldest].last_frame
			if image.state == .Ready && !drawn_recently && older_than_oldest {
				oldest = i
			}
		}

		if oldest < 0 {
			return
		}

		image_unload(&state.images[oldest])
		state.stats.images_evicted += 1
	}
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

	case .Contain:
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

bg_tile :: proc(node: ^Node, image: ^Image) -> [2]f32 {
	natural := [2]f32{f32(image.natural_w), f32(image.natural_h)}
	if natural.x <= 0 || natural.y <= 0 {
		natural = {f32(image.w), f32(image.h)}
	}
	box := [2]f32{node.box.w, node.box.h}

	tile: [2]f32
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

tile_uv :: proc(node: ^Node, tile: [2]f32) -> [4]f32 {
	offset := ([2]f32{node.box.w, node.box.h} - tile) * node.image_pos
	return {-offset.x / tile.x, -offset.y / tile.y, (node.box.w - offset.x) / tile.x, (node.box.h - offset.y) / tile.y}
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

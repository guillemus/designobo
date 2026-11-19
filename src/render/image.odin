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
	if id, ok := st.image_ids[url]; ok {
		st.images[id].orphan = false
		st.images[id].used = true
		return id
	}

	owned := strings.clone(url, st.alloc)
	id: int

	if n := len(st.image_free); n > 0 {
		id = st.image_free[n - 1]
		pop(&st.image_free)
		st.images[id] = Image {
			url  = owned,
			used = true,
		}
	} else {
		id = len(st.images)
		append(&st.images, Image{url = owned, used = true})
	}

	st.image_ids[owned] = id
	return id
}

// Images load lazily the first time they are drawn, so off-screen frames fetch nothing.
// bw/bh is the box the image is drawn into in device px, which sizes the decode.
image_request :: proc(id: int, bw, bh: f32, fit: Image_Fit) -> ^Image {
	img := &st.images[id]
	img.last_frame = st.frame_index

	switch img.state {
	case .Idle:
		img.state = .Loading
		img.limit = image_limit(max(bw, bh))
		image_load(id, img)
	case .Ready:
		if img.need_frame != st.frame_index {
			img.need_last = img.need
			img.need = 0
			img.need_frame = st.frame_index
		}
		img.need = max(img.need, image_drawn_px(img, bw, bh, fit))
	case .Loading, .Failed:
	}

	return img
}

image_limit :: proc(px: f32) -> i32 {
	p := i32(IMAGE_MIN_PX)
	for p < IMAGE_MAX_PX && f32(p) < px * 2 {
		p *= 2
	}
	return p
}

// Longest side of the whole image as drawn in a bw*bh box, in device px.
image_drawn_px :: proc(img: ^Image, bw, bh: f32, fit: Image_Fit) -> f32 {
	iw, ih := f32(img.w), f32(img.h)
	if iw <= 0 || ih <= 0 {
		return max(bw, bh)
	}

	switch fit {
	case .Cover:
		s := max(bw / iw, bh / ih)
		return max(iw, ih) * s
	case .Contain:
		s := min(bw / iw, bh / ih)
		return max(iw, ih) * s
	case .Fill:
	}

	return max(bw, bh)
}

images_retune :: proc() {
	for &img, id in st.images {
		if img.state == .Ready && !img.upgrading && img.need_frame == st.frame_index {
			image_retune(id, &img)
		}
	}
}

image_retune :: proc(id: int, img: ^Image) {
	have := f32(max(img.w, img.h))
	need := max(img.need, img.need_last)
	limit := image_limit(need)
	capped := i32(have) + 1 >= img.limit
	grow := capped && limit > img.limit
	shrink := have >= IMAGE_MIN_PX * 4 && have >= need * 8 && limit < img.limit

	if !grow && !shrink {
		return
	}

	img.upgrading = true
	img.limit = limit
	image_load(id, img)
}

image_load :: proc(id: int, img: ^Image) {
	st.image_ticket += 1
	img.ticket = st.image_ticket
	host_image_load(i32(id), img.ticket, img.url, img.limit)
}

on_image_loaded :: proc(id: int, ticket: u32, texture: u32, w, h: i32) {
	st.loads += 1
	if id < 0 || id >= len(st.images) || st.images[id].ticket != ticket {
		if texture != 0 {
			gpu_delete_texture(texture)
		}
		return
	}

	img := &st.images[id]
	if img.upgrading && img.state == .Ready {
		img.upgrading = false
		if texture != 0 {
			gpu_delete_texture(img.texture)
			st.image_bytes -= image_bytes(img)
			img.texture, img.w, img.h = texture, w, h
			st.image_bytes += image_bytes(img)
		}

		if img.orphan {
			image_release(id)
		}

		scene_moved()
		return
	}

	if img.state != .Loading {
		if texture != 0 {
			gpu_delete_texture(texture)
		}
		return
	}

	if texture == 0 {
		img.state = .Failed
	} else {
		img.texture, img.w, img.h, img.state = texture, w, h, .Ready
		st.image_bytes += image_bytes(img)
	}

	if img.orphan {
		image_release(id)
	}

	scene_moved()
}

// Texture bytes including the mip chain.
image_bytes :: #force_inline proc(img: ^Image) -> int {
	return int(img.w) * int(img.h) * 4 * 4 / 3
}

image_unload :: proc(img: ^Image) {
	if img.state == .Ready {
		gpu_delete_texture(img.texture)
		st.image_bytes -= image_bytes(img)
	}

	img.texture, img.w, img.h = 0, 0, 0
	img.state = .Idle
	img.upgrading = false
}

image_release :: proc(id: int) {
	img := &st.images[id]
	if img.state == .Loading || img.upgrading {
		img.orphan = true
		return
	}

	image_unload(img)
	delete_key(&st.image_ids, img.url)
	delete(img.url, st.alloc)
	img^ = {}
	append(&st.image_free, id)
}

// Least recently drawn images give their textures back until the budget holds again; they
// reload (from the HTTP cache, usually) when they become visible. Images drawn in the last two
// frames are kept so a frame never loses what it shows.
images_enforce_budget :: proc() {
	for st.image_bytes > st.image_budget {
		oldest := -1

		for &img, i in st.images {
			if img.state == .Ready &&
			   img.last_frame + 2 <= st.frame_index &&
			   (oldest < 0 || img.last_frame < st.images[oldest].last_frame) {
				oldest = i
			}
		}

		if oldest < 0 {
			return
		}

		image_unload(&st.images[oldest])
		st.stats.images_evicted += 1
	}
}

// UV rect mapping the node box onto the image. Contain yields coordinates outside [0, 1],
// which the shader leaves transparent (letterboxing). pos is the CSS position as fractions of
// the free space: the image's offset in the box is (box - image) × pos on each axis.
fit_uv :: proc(fit: Image_Fit, pos: [2]f32, bw, bh: f32, iw, ih: i32) -> [4]f32 {
	if fit == .Fill || bw <= 0 || bh <= 0 || iw <= 0 || ih <= 0 {
		return {0, 0, 1, 1}
	}

	box_aspect := bw / bh
	img_aspect := f32(iw) / f32(ih)
	wider := img_aspect > box_aspect

	switch fit {
	case .Cover:
		// f is the fraction of the image the box shows on the cropped axis.
		if wider {
			f := box_aspect / img_aspect
			u := (1 - f) * pos.x
			return {u, 0, u + f, 1}
		}

		f := img_aspect / box_aspect
		v := (1 - f) * pos.y
		return {0, v, 1, v + f}

	case .Contain:
		// f is the fraction of the box the image covers on the letterboxed axis.
		if wider {
			f := box_aspect / img_aspect
			top := (1 - f) * pos.y
			return {0, -top / f, 1, (1 - top) / f}
		}

		f := img_aspect / box_aspect
		left := (1 - f) * pos.x
		return {-left / f, 0, (1 - left) / f, 1}
	case .Fill:
	}

	return {0, 0, 1, 1}
}

snap_image :: proc(inst: ^Instance, iw, ih: i32) {
	size := [2]f32{f32(iw), f32(ih)}

	for k in 0 ..< 2 {
		texels := (inst.uv[k + 2] - inst.uv[k]) * size[k]
		if abs(texels - inst.rect[k + 2]) > SNAP_DRIFT {
			continue
		}

		inst.rect[k] = math.ceil(inst.rect[k] - 0.5)
		off := inst.rect[k] - inst.uv[k] * size[k]
		d := (off - math.round(off)) / size[k]
		inst.uv[k] += d
		inst.uv[k + 2] += d
	}
}

SNAP_DRIFT :: 0.25

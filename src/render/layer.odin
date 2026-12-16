package renderer

import "core:hash"
import "core:math"
import "core:mem"
import "core:slice"
import "libs:dui"

// The scene's last pixels, kept apart from the labels and highlights drawn over them. While the
// camera pans by whole pixels and the scene stays the same, they move over and only the strips
// that came into view are drawn: zoomed in, a screen is many layers per pixel to draw again.
Scene_Layer :: struct {
	textures: [2]dui.Texture,
	// Which of textures holds the scene.
	current:  int,
	valid:    bool,
	// What the scene draws apart from where and which build (layer_content).
	content:  u64,
	builds:   u64,
	// Every pixel is at final quality.
	final:    bool,
	camera:   Camera,
	// The scene was drawn where the camera says (layer_in_place).
	in_place: bool,
	// The textures the pixels came from, with their generations, and the live screens.
	sources:  [dynamic][2]u32,
	lives:    [dynamic]Layer_Live,
	// Set by frame_flush: textures the scene reads may have changed under it.
	stale:    bool,
}

Layer_Live :: struct {
	uid:       u64,
	// What the entry draws (layer_live_words).
	words:     u64,
	transform: [4]f32,
}

// Draws the scene through the layer into host.target. False when it can't: draw it straight.
layer_draw :: proc() -> bool {
	when ODIN_OS != .Darwin {
		return false
	}

	layer := &state.layer
	gpu := host.gpu
	if host.alone || host.target == host.own_target || state.background.a != 255 {
		layer_free()
		return false
	}
	// Every frame of a zoom is drawn again: going through the layer would only copy it.
	if state.zooming {
		layer.valid = false
		return false
	}

	size := dui.texture_size(gpu, host.target)
	if size.x <= 0 || size.y <= 0 do return false

	for &texture in layer.textures {
		if texture != 0 && dui.texture_size(gpu, texture) == size do continue

		dui.texture_destroy(gpu, texture)
		texture = dui.target_create(gpu, size.x, size.y)
		layer.valid = false
		if texture == 0 do return false
	}

	cache := &state.cache
	content := layer_content()
	w, h := f32(size.x), f32(size.y)
	shift, whole := layer_shift()
	in_place := layer_in_place()
	// Two builds of the same scene at final quality draw the same pixels where both reach.
	same_build := cache.builds == layer.builds
	// A strip's backdrop would read the moved pixels; pixels kept in place need no strips.
	moves :=
		layer.valid &&
		layer.in_place &&
		in_place &&
		!layer.stale &&
		whole &&
		content == layer.content &&
		(same_build || layer.final) &&
		abs(shift.x) < w &&
		abs(shift.y) < h &&
		layer_sources_kept() &&
		layer_lives_follow(shift, same_build) &&
		(shift == {} || !layer_backdrops())
	layer.stale = false

	if !moves || shift != {} {
		from := layer.textures[layer.current]
		next := 1 - layer.current
		camera := host_camera(cache.reuse_transform)
		background := state.background
		layer.valid = false
		if !dui.pass_begin(
			gpu,
			layer.textures[next],
			camera,
			background,
			host_own(),
			buffer = &host.scene,
		) {
			return false
		}

		if moves {
			dui.pass_copy(gpu, from, shift, {0, 0, w, h})
			// What the copy left uncovered: rows across the top or bottom, then the side beside them.
			y0, y1 := max(shift.y, 0), min(h + shift.y, h)
			strips := [2][4]f32{{0, 0, w, y0}, {0, y0, max(shift.x, 0), y1 - y0}}
			if shift.y < 0 do strips[0] = {0, y1, w, h - y1}
			if shift.x < 0 do strips[1] = {w + shift.x, y0, -shift.x, y1 - y0}
			for strip in strips {
				if strip[2] <= 0 || strip[3] <= 0 do continue

				dui.pass_scissor(gpu, strip)
				scene_commands()
			}
			dui.pass_scissor(gpu, {})
			state.stats.layer_moves += 1
		} else {
			scene_commands()
		}
		dui.pass_end(gpu)
		layer.current = next
	}

	layer_keep(content, moves, shift)
	layer.in_place = in_place
	if dui.pass_begin(gpu, host.target, clear = host_clear_take()) {
		dui.pass_copy(gpu, layer.textures[layer.current], {0, 0}, {0, 0, w, h})
		dui.pass_end(gpu)
	}
	return true
}

layer_free :: proc() {
	layer := &state.layer
	for &texture in layer.textures {
		if texture != 0 do dui.texture_destroy(host.gpu, texture)
		texture = 0
	}
	layer.valid = false
}

// What the layer now holds: after a move, what it held too.
@(private = "file")
layer_keep :: proc(content: u64, moved: bool, shift: [2]f32) {
	layer := &state.layer
	cache := &state.cache
	if layer.sources == nil {
		layer.sources = make([dynamic][2]u32, state.allocator)
		layer.lives = make([dynamic]Layer_Live, state.allocator)
	}
	if !moved {
		clear(&layer.sources)
		clear(&layer.lives)
	}
	// Live screens the build no longer draws moved with the rest.
	for &live in layer.lives {
		live.transform.yz += shift
	}

	layer.final = cache.final && (layer.final || !moved)
	layer.valid = true
	layer.content = content
	layer.builds = cache.builds
	layer.camera = state.camera
	for texture in cache.textures {
		source := [2]u32{texture, gpu_texture_gen(texture)}
		if !slice.contains(layer.sources[:], source) do append(&layer.sources, source)
	}
	for ref in cache.refs {
		if ref.entry < 0 do continue

		live := Layer_Live {
			uid       = ref.uid,
			words     = layer_live_words(&state.lives.entries[ref.entry]),
			transform = ref.transform,
		}
		if was := layer_live_of(ref.uid); was != nil {
			was^ = live
		} else {
			append(&layer.lives, live)
		}
	}
}

// How far the camera moved since the layer, in device pixels, and whether by whole pixels.
@(private = "file")
layer_shift :: proc() -> (shift: [2]f32, whole: bool) {
	was := state.layer.camera
	if was.zoom != state.camera.zoom do return {}, false

	scale := state.camera.zoom * f64(state.pixel_ratio)
	x := (was.x - state.camera.x) * scale
	y := (was.y - state.camera.y) * scale
	shift = {f32(math.round(x)), f32(math.round(y))}
	whole = abs(x - math.round(x)) < 0.01 && abs(y - math.round(y)) < 0.01
	return shift, whole
}

// Whether the scene is drawn where the camera says: scene_reuse moves it by whole pixels, which
// is exact only when the camera moved by whole pixels since the build.
@(private = "file")
layer_in_place :: proc() -> bool {
	cache := &state.cache
	scale := state.camera.zoom * f64(state.pixel_ratio)
	x := (cache.camera.x - state.camera.x) * scale
	y := (cache.camera.y - state.camera.y) * scale
	reuse := cache.reuse_transform
	return abs(f64(reuse[1]) - x) < 0.01 && abs(f64(reuse[2]) - y) < 0.01
}

// What the scene draws apart from where and which build: the same content at a whole pixel move
// draws the same pixels moved.
@(private = "file")
layer_content :: proc() -> u64 {
	cache := &state.cache
	words := [10]u64 {
		state.scene_gen,
		state.resource_gen,
		state.base_gen,
		u64(transmute(u32)state.background),
		transmute(u64)state.camera.zoom,
		u64(transmute(u32)state.pixel_ratio),
		u64(transmute(u32)state.css_w),
		u64(transmute(u32)state.css_h),
		u64(transmute(u32)state.options),
		u64(transmute(u32)cache.reuse_transform[0]),
	}
	mark := hash.fnv64a(mem.ptr_to_bytes(&words))
	return hash.fnv64a(state.solo[:], mark)
}

@(private = "file")
layer_live_words :: proc(entry: ^Live_Entry) -> u64 {
	words := [5]u64 {
		u64(entry.gen),
		entry.version,
		u64(entry.edits),
		u64(entry.count),
		u64(entry.buffer.handle),
	}
	mark := hash.fnv64a(mem.ptr_to_bytes(&words))
	for texture in entry.textures {
		pair := [2]u32{texture[0], gpu_texture_gen(texture[0])}
		mark = hash.fnv64a(mem.ptr_to_bytes(&pair), mark)
	}
	return mark
}

// Whether no texture the layer's pixels came from was replaced since.
@(private = "file")
layer_sources_kept :: proc() -> bool {
	for source in state.layer.sources {
		if gpu_texture_gen(source[0]) != source[1] do return false
	}
	return true
}

// Whether every live screen drew the same as in the layer, moved by shift at the same scale. A
// screen drawn live now and not then was a picture there, unless it was out of the window; of the
// same build, none may come or go.
@(private = "file")
layer_lives_follow :: proc(shift: [2]f32, same_build: bool) -> bool {
	count := 0
	for ref in state.cache.refs {
		if ref.entry < 0 do continue

		was := layer_live_of(ref.uid)
		if was == nil {
			if same_build || layer_showed(ref, shift) do return false

			continue
		}
		count += 1

		if was.words != layer_live_words(&state.lives.entries[ref.entry]) do return false
		if ref.transform[0] != was.transform[0] || ref.transform[3] != was.transform[3] {
			return false
		}
		moved := ref.transform.yz - was.transform.yz
		if abs(moved.x - shift.x) > 0.01 || abs(moved.y - shift.y) > 0.01 do return false
	}
	return !same_build || count == len(state.layer.lives)
}

// Whether any of a live screen was inside the window before it moved by shift.
@(private = "file")
layer_showed :: proc(ref: Live_Ref, shift: [2]f32) -> bool {
	if int(ref.slot) >= len(state.frames) do return true

	frame := &state.frames[ref.slot]
	if frame.uid != ref.uid || len(frame.nodes) == 0 do return true

	rect := rect_expand(xform_rect(frame_xform(frame), frame.nodes[0].bounds), 2)
	rect.x -= shift.x
	rect.y -= shift.y
	window := Rect{0, 0, state.css_w * state.pixel_ratio, state.css_h * state.pixel_ratio}
	return rect_overlaps(rect, window)
}

@(private = "file")
layer_live_of :: proc(uid: u64) -> ^Layer_Live {
	for &live in state.layer.lives {
		if live.uid == uid do return &live
	}
	return nil
}

// A backdrop blur that is not baked reads pixels around it: drawn in strips it would read the moved
// ones instead of what is below it.
@(private = "file")
layer_backdrops :: proc() -> bool {
	if state.cache.reads_around do return true

	for ref in state.cache.refs {
		if ref.entry >= 0 && state.lives.entries[ref.entry].reads_around do return true
	}
	return false
}

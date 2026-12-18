#+build !js
#+private
package dui

import "core:math"
import "core:slice"
import "core:strings"
import sdl "libs/sdl3"

@(private)
Group :: struct {
	target:  Target,
	rect:    Rect, // device px drawn into (0, 0) .. (rect.w, rect.h) of target.texture
	opacity: f32,
}

HOLD_MAX_MS :: 150

LINE_CAP_EXTENSION :: 0.35
MIN_LINE_LENGTH :: 0.001
QUAD_PAD :: 1

renderer_init :: proc(
	renderer: ^Renderer,
	device: Native_Device,
	window: ^sdl.Window,
	format: Native_Format,
	density: f32,
) -> bool {
	renderer.density = density
	renderer.clip = NO_CLIP
	if renderer.generation == 0 do renderer.generation = 1
	gpu_device_init(renderer, device, window, format)
	if !gpu_init(renderer) do return false

	ramps_init(renderer, &renderer.ramps, ramps_reset, context.allocator)
	batch_init(&renderer.batch, context.allocator)
	when ODIN_OS == .Darwin {
		renderer.batch.fast_enabled = renderer.fast_pipeline != nil
	}
	images_init(renderer)
	renderer.sched.staging = &renderer.staging
	refresh_rate(renderer)
	return text_init(renderer)
}

refresh_rate :: proc(renderer: ^Renderer) {
	hz := renderer.hz
	if hz <= 0 {
		mode := sdl.GetCurrentDisplayMode(sdl.GetDisplayForWindow(renderer.window))
		if mode != nil do hz = f64(mode.refresh_rate)
	}
	sched_set_rate(&renderer.sched, hz)
}

renderer_frame_begin :: proc(
	renderer: ^Renderer,
	busy := false,
	start := -1.0,
) -> (
	arrived: bool,
) {
	sched_begin(&renderer.sched, busy, start)
	texture_read_poll(renderer)
	arrived = images_poll(renderer)
	if arrived {
		renderer.prev_valid = false
		renderer.screen_valid = false
		when ODIN_OS == .Darwin do metal_invalidate_drawables(renderer)
	}
	return arrived
}

renderer_frame_end :: proc(renderer: ^Renderer) -> (more: bool) {
	refused := sched_end(&renderer.sched)
	renderer.oom = false
	waiting := renderer.gpu_again || len(renderer.readbacks) > 0 || images_waiting(renderer)
	return refused || renderer.partial || waiting
}

renderer_destroy :: proc(renderer: ^Renderer) {
	readbacks_finish(renderer)
	delete(renderer.layer_stack)
	delete(renderer.gpu_regions)
	images_destroy(renderer)
	svgs_destroy(renderer)
	gpu_device_destroy(renderer)
	text_destroy(renderer)
	batch_destroy(&renderer.batch)
	ramps_destroy(&renderer.ramps)
	delete(renderer.groups)
	delete(renderer.group_textures)
	delete(renderer.frames)
	delete(renderer.warp_textures)
	delete(renderer.prev_cmds)
	delete(renderer.cur_cmds)
	delete(renderer.prev_bounds)
	delete(renderer.cur_bounds)
	delete(renderer.prev_text)
	delete(renderer.cur_text)
	delete(renderer.prev_gradients)
	delete(renderer.cur_gradients)
}

@(private)
scale_rect :: proc(rect: Rect, density: f32) -> Rect {
	return {rect.x * density, rect.y * density, rect.w * density, rect.h * density}
}

@(private)
current_target :: proc(renderer: ^Renderer) -> ^Target {
	if group_count := len(renderer.groups); group_count > 0 {
		return &renderer.groups[group_count - 1].target
	}
	return &renderer.main
}

@(private)
flush :: proc(renderer: ^Renderer) {
	sched_unit_begin(&renderer.sched, UNIT_UPLOAD)
	text_upload(renderer)
	sched_unit_end(&renderer.sched)
	space := renderer.batch.space
	batch_flush(renderer, current_target(renderer))
	renderer.batch.space = space
}

@(private)
gpu_set_clip :: proc(renderer: ^Renderer, rect: Rect, radii: [4]f32) {
	if rect.w < 0 {
		renderer.clip = NO_CLIP
		renderer.clip_radii = {}
		return
	}

	density := renderer.density
	x0 := math.floor(rect.x * density)
	y0 := math.floor(rect.y * density)
	x1 := math.ceil((rect.x + rect.w) * density)
	y1 := math.ceil((rect.y + rect.h) * density)
	renderer.clip = {x0, y0, max(0, x1 - x0), max(0, y1 - y0)}
	renderer.clip_radii = radii * density
}

@(private)
group_texture :: proc(renderer: ^Renderer, depth: int, w, h, max_w, max_h: u32) -> u32 {
	for len(renderer.group_textures) <= depth {
		append(&renderer.group_textures, 0)
	}

	need_w := max(w, 1)
	need_h := max(h, 1)
	texture := renderer.group_textures[depth]
	if texture != 0 {
		existing := renderer.textures[texture]
		if existing.texture != nil && existing.w >= need_w && existing.h >= need_h {
			return texture
		}
		gpu_delete_texture(renderer, texture)
		renderer.group_textures[depth] = 0
		need_w = max(need_w, existing.w)
		need_h = max(need_h, existing.h)
	}

	STEP :: u32(64)
	tw := min(((need_w + STEP - 1) / STEP) * STEP, max(max_w, need_w))
	th := min(((need_h + STEP - 1) / STEP) * STEP, max(max_h, need_h))
	texture = gpu_create_target(renderer, tw, th)
	renderer.group_textures[depth] = texture
	return texture
}

// An opacity group allocates only a tight render target around its subtree's bounds (rounded up
// in 64px steps) rather than a full-window offscreen surface.
@(private)
begin_group :: proc(renderer: ^Renderer, rect: Rect, opacity: f32) {
	flush(renderer)
	outer := current_target(renderer)
	outer_x, outer_y: f32
	outer_w, outer_h := renderer.frame_w, renderer.frame_h
	if len(renderer.groups) > 0 {
		og := renderer.groups[len(renderer.groups) - 1]
		if og.rect.w > 0 && og.rect.h > 0 {
			outer_x, outer_y = og.rect.x, og.rect.y
			outer_w, outer_h = u32(math.ceil(og.rect.w)), u32(math.ceil(og.rect.h))
		} else {
			if outer.camera.scale != 0 {
				outer_x, outer_y = -outer.camera.offset.x, -outer.camera.offset.y
			}
			outer_w = renderer.textures[outer.texture].w
			outer_h = renderer.textures[outer.texture].h
		}
	} else if outer.camera.scale != 0 {
		outer_x, outer_y = -outer.camera.offset.x, -outer.camera.offset.y
		outer_w = renderer.textures[outer.texture].w
		outer_h = renderer.textures[outer.texture].h
	}

	x0, y0 := outer_x, outer_y
	x1, y1 := outer_x + f32(outer_w), outer_y + f32(outer_h)
	if renderer.draw_host == nil {
		if rect.w < 0 || rect.h < 0 {
			x1, y1 = x0 + 1, y0 + 1
		} else if rect.w > 0 && rect.h > 0 {
			d := renderer.density
			if renderer.batch.space == DEVICE_SPACE {
				gx0 := math.floor(rect.x * d) - 2
				gy0 := math.floor(rect.y * d) - 2
				gx1 := math.ceil((rect.x + rect.w) * d) + 2
				gy1 := math.ceil((rect.y + rect.h) * d) + 2
				x0 = clamp(gx0, outer_x, outer_x + f32(outer_w))
				y0 = clamp(gy0, outer_y, outer_y + f32(outer_h))
				x1 = clamp(gx1, x0, outer_x + f32(outer_w))
				y1 = clamp(gy1, y0, outer_y + f32(outer_h))
				if renderer.clip.z < 1e8 {
					cx0 := math.floor(renderer.clip.x)
					cy0 := math.floor(renderer.clip.y)
					cx1 := math.ceil(renderer.clip.x + renderer.clip.z)
					cy1 := math.ceil(renderer.clip.y + renderer.clip.w)
					x0 = clamp(max(x0, cx0), outer_x, outer_x + f32(outer_w))
					y0 = clamp(max(y0, cy0), outer_y, outer_y + f32(outer_h))
					x1 = clamp(min(x1, cx1), x0, outer_x + f32(outer_w))
					y1 = clamp(min(y1, cy1), y0, outer_y + f32(outer_h))
				}
			} else {
				space := renderer.batch.space
				lo := [2]f32{max(f32), max(f32)}
				hi := [2]f32{min(f32), min(f32)}
				rx, ry, rw, rh := rect.x * d, rect.y * d, rect.w * d, rect.h * d
				for corner in ([4][2]f32{{0, 0}, {1, 0}, {0, 1}, {1, 1}}) {
					p := mat2_apply(
						space.xform,
						[2]f32{rx, ry} + corner * [2]f32{rw, rh} + space.shift,
					)
					lo = {min(lo.x, p.x), min(lo.y, p.y)}
					hi = {max(hi.x, p.x), max(hi.y, p.y)}
				}
				x0 = clamp(math.floor(lo.x) - 2, outer_x, outer_x + f32(outer_w))
				y0 = clamp(math.floor(lo.y) - 2, outer_y, outer_y + f32(outer_h))
				x1 = clamp(math.ceil(hi.x) + 2, x0, outer_x + f32(outer_w))
				y1 = clamp(math.ceil(hi.y) + 2, y0, outer_y + f32(outer_h))
			}
		}
	}

	gw := max(x1 - x0, 1)
	gh := max(y1 - y0, 1)
	texture := group_texture(renderer, len(renderer.groups), u32(gw), u32(gh), outer_w, outer_h)
	cam := Camera{1, {-x0, -y0}}
	if x0 == 0 && y0 == 0 && outer.camera.scale == 0 {
		cam = {}
	}
	group := Group {
		target = {texture = texture, camera = cam},
		rect = {x0, y0, gw, gh},
		opacity = opacity,
	}
	append(&renderer.groups, group)
}

@(private)
end_group :: proc(renderer: ^Renderer) {
	flush(renderer)
	group := pop(&renderer.groups)
	if group.target.texture == 0 do return
	size := renderer.textures[group.target.texture]
	if size.w == 0 || size.h == 0 do return

	dst := group.rect
	invariant(dst.w <= f32(size.w) && dst.h <= f32(size.h), "dui: group rect does not fit its texture")
	uv := [4]f32{0, 0, dst.w / f32(size.w), dst.h / f32(size.h)}
	space := renderer.batch.space
	renderer.batch.space = DEVICE_SPACE
	push_texture(renderer, group.target.texture, dst, uv, 0, group.opacity, NO_CLIP)
	renderer.batch.space = space
}

@(private)
gpu_draw_host :: proc(renderer: ^Renderer, command: Command) {
	if renderer.draw_host == nil do return

	flush(renderer)
	clip_radii := renderer.clip_radii
	pool := gpu_app_begin()
	renderer.draw_host(
		renderer,
		scale_rect(command.rect, renderer.density),
		renderer.density,
		command.user,
	)
	gpu_app_end(pool)
	renderer.clip_radii = clip_radii
}

@(private)
stroke_style :: #force_inline proc(command: ^Command) -> u16 {
	if command.border_style == .Solid do return 0
	style: u16 = 1 if command.border_style == .Dashed else 2

	sides := command.border_sides
	width := command.border_width
	if sides != {} {
		width = max(sides.left, sides.top, sides.right, sides.bottom)
	}

	if width < 3 do style += 4

	return style
}

@(private)
damage_rect :: #force_inline proc(r: Rect, d: f32, clip: [4]f32) -> [4]f32 {
	pad: f32 = 2.0
	x0 := max(r.x * d - pad, clip[0])
	y0 := max(r.y * d - pad, clip[1])
	x1 := min((r.x + r.w) * d + pad, clip[2])
	y1 := min((r.y + r.h) * d + pad, clip[3])
	if x1 <= x0 || y1 <= y0 do return {}
	return {x0, y0, x1, y1}
}

// Device px a command may draw on: x0, y0, x1, y1. Not ok for kinds damage can't follow.
@(private)
cmd_bbox :: proc(
	renderer: ^Renderer,
	command: ^Command,
	d: f32,
	clip: [4]f32,
) -> (
	bbox: [4]f32,
	ok: bool,
) {
	#partial switch command.kind {
	case .Rect, .Svg:
		return damage_rect(command.rect, d, clip), true

	case .Text:
		ink := text_ink(renderer, command)
		x0 := max(ink[0], clip[0])
		y0 := max(ink[1], clip[1])
		x1 := min(ink[2], clip[2])
		y1 := min(ink[3], clip[3])
		if x1 <= x0 || y1 <= y0 do return {}, true
		return {x0, y0, x1, y1}, true

	case .Line:
		half := (command.width * 0.5 + command.width * LINE_CAP_EXTENSION) * d + 2.0
		x0 := max(min(command.a.x, command.b.x) * d - half, clip[0])
		y0 := max(min(command.a.y, command.b.y) * d - half, clip[1])
		x1 := min(max(command.a.x, command.b.x) * d + half, clip[2])
		y1 := min(max(command.a.y, command.b.y) * d + half, clip[3])
		if x1 <= x0 || y1 <= y0 do return {}, true
		return {x0, y0, x1, y1}, true

	case .Shadow:
		r := command.rect
		pad := 1.5 * command.width * d + 4.0
		x0 := max(r.x * d - pad, clip[0])
		y0 := max(r.y * d - pad, clip[1])
		x1 := min((r.x + r.w) * d + pad, clip[2])
		y1 := min((r.y + r.h) * d + pad, clip[3])
		if x1 <= x0 || y1 <= y0 do return {}, true
		return {x0, y0, x1, y1}, true

	case .Clip:
		return {}, true
	}
	return {}, false
}

// Device px a Text command's glyphs may cover, x0, y0, x1, y1: each glyph where gpu_draw_text puts
// it, with the ink of its face. A run isn't cut at its rect, and marks can stack far above it.
@(private)
text_ink :: proc(renderer: ^Renderer, command: ^Command) -> [4]f32 {
	if command.color.a == 0 || len(command.text) == 0 do return {}

	fonts := &renderer.fonts
	face_idx := primary_face(fonts, command.font)
	if face_idx == NO_FACE do return {}

	face := &fonts.faces[face_idx]
	density := renderer.density
	em := command.size * density
	if em <= 0 do return {}

	baseline := (command.rect.y + face.ascent * command.size) * density
	pen_x := command.rect.x * density
	box := [4]f32{max(f32), max(f32), min(f32), min(f32)}
	// Pixel snapping and atlas cells reach a little past the outline.
	PAD :: 2

	if !command.rtl && !face.png && !face.colr && em < VECTOR_MIN_EM {
		ascii := face_ascii(face, renderer.shaper.buffer)
		if face_ascii_can_fast(ascii, command.text) {
			bytes := transmute([]u8)command.text
			first_x := pen_x
			last_x := pen_x
			for byte_value, i in bytes {
				first_x = min(first_x, pen_x)
				last_x = max(last_x, pen_x)
				char_idx := byte_value - ASCII_MIN
				pen_x += ascii.advance[char_idx] * em
				if ascii.has_kern && i + 1 < len(bytes) {
					pen_x += ascii.kern[char_idx][bytes[i + 1] - ASCII_MIN] * em
				}
			}
			return {
				first_x + ascii.ink[0] * em - PAD,
				baseline - ascii.ink[3] * em - PAD,
				last_x + ascii.ink[2] * em + PAD,
				baseline - ascii.ink[1] * em + PAD,
			}
		}
	}

	shaped := shape_line(renderer, command.font, command.text, command.rtl)
	glyphs := pool_glyphs(&renderer.shaper, shaped)
	for visual_idx in 0 ..< len(glyphs) {
		glyph := glyphs[len(glyphs) - 1 - visual_idx] if command.rtl else glyphs[visual_idx]
		glyph_x := pen_x
		pen_x += glyph.advance * em
		if .Hidden in glyph.flags do continue

		ink := fonts.faces[glyph.face].ink
		x := glyph_x + glyph.offset_x * em
		y := baseline - glyph.offset_y * em
		box[0] = min(box[0], x + ink[0] * em)
		box[1] = min(box[1], y - ink[3] * em)
		box[2] = max(box[2], x + ink[2] * em)
		box[3] = max(box[3], y - ink[1] * em)
	}
	if box[2] < box[0] do return {}
	return box + {-PAD, -PAD, PAD, PAD}
}

// After a frame that rebuilt its command list: it becomes the one the next frame compares with.
@(private)
prev_cmds_keep :: proc(renderer: ^Renderer) {
	if !renderer.cmds_rebuilt do return

	renderer.prev_cmds, renderer.cur_cmds = renderer.cur_cmds, renderer.prev_cmds
	renderer.prev_bounds, renderer.cur_bounds = renderer.cur_bounds, renderer.prev_bounds
	renderer.prev_text, renderer.cur_text = renderer.cur_text, renderer.prev_text
	renderer.prev_gradients, renderer.cur_gradients =
		renderer.cur_gradients, renderer.prev_gradients
	renderer.cmds_rebuilt = false
	renderer.text_kept = len(renderer.prev_text)
	renderer.gradients_kept = len(renderer.prev_gradients)
}

// Keeps command with a copy of its text or gradient, which go with the frame.
@(private)
prev_cmd_set :: proc(
	entry: ^Prev_Cmd,
	command: ^Command,
	text: ^[dynamic]u8,
	gradients: ^[dynamic]Gradient,
) {
	entry.command = command^
	if command.kind == .Text || command.kind == .Svg {
		entry.copy_at = len(text)
		append(text, command.text)
	} else if command.kind == .Rect && command.gradient != nil {
		entry.copy_at = len(gradients)
		append(gradients, command.gradient^)
	}
}

// Whether command draws what the kept one drew, given the same clip: every field its kind draws
// from, compared in full.
@(private)
prev_cmd_same :: proc(renderer: ^Renderer, prev: ^Prev_Cmd, command: ^Command) -> bool {
	was := &prev.command
	if was.kind != command.kind do return false

	#partial switch command.kind {
	case .Rect:
		same_border :=
			was.border == command.border &&
			was.border_width == command.border_width &&
			was.border_style == command.border_style &&
			was.border_sides == command.border_sides
		same_fill := was.rect == command.rect && was.color == command.color
		if !same_fill || was.radius != command.radius || !same_border do return false
		if (was.gradient == nil) != (command.gradient == nil) do return false
		if command.gradient == nil do return true

		was_gradient := &renderer.prev_gradients[prev.copy_at]
		gradient := command.gradient
		if was_gradient.angle != gradient.angle || was_gradient.count != gradient.count {
			return false
		}
		return slice.equal(was_gradient.stops[:was_gradient.count], gradient.stops[:gradient.count])

	case .Text, .Svg:
		same := was.rect == command.rect && was.color == command.color && was.size == command.size
		same = same && was.font == command.font && was.rtl == command.rtl
		if command.kind == .Svg do same = same && was.opacity == command.opacity
		if !same || len(was.text) != len(command.text) do return false

		was_text := renderer.prev_text[prev.copy_at:][:len(was.text)]
		return string(was_text) == command.text

	case .Line:
		same_ends := was.a == command.a && was.b == command.b
		return same_ends && was.width == command.width && was.color == command.color

	case .Shadow:
		same_box := was.rect == command.rect && was.radius == command.radius
		return same_box && was.width == command.width && was.color == command.color

	case .Clip:
		if was.rect.w < 0 && command.rect.w < 0 do return true

		return was.rect == command.rect && was.clip_radii == command.clip_radii
	}
	return false
}

// The device px a Clip command limits drawing to, x0, y0, x1, y1, inside the frame.
@(private)
clip_bounds :: proc(command: ^Command, d, frame_w, frame_h: f32) -> [4]f32 {
	if command.rect.w < 0 do return {0, 0, frame_w, frame_h}

	x0 := max(math.floor(command.rect.x * d), 0)
	y0 := max(math.floor(command.rect.y * d), 0)
	x1 := min(math.ceil((command.rect.x + command.rect.w) * d), frame_w)
	y1 := min(math.ceil((command.rect.y + command.rect.h) * d), frame_h)
	return {x0, y0, max(x0, x1), max(y0, y1)}
}

// The last Clip command before end, or nil.
@(private)
last_clip :: proc(entries: []Prev_Cmd) -> ^Command {
	#reverse for &entry in entries {
		if entry.command.kind == .Clip do return &entry.command
	}
	return nil
}

@(private)
bbox_union :: #force_inline proc(dst: ^[4]f32, src: [4]f32) {
	if src[2] <= src[0] || src[3] <= src[1] do return
	if dst[2] <= dst[0] {
		dst^ = src
		return
	}
	dst[0] = min(dst[0], src[0])
	dst[1] = min(dst[1], src[1])
	dst[2] = max(dst[2], src[2])
	dst[3] = max(dst[3], src[3])
}

// damage is x, y, w, h in whole device px.
@(private)
prepare_damage :: proc(
	renderer: ^Renderer,
	commands: []Command,
	clear_color: Color,
	has_gpu: bool,
	w, h: u32,
) -> (
	damage: [4]f32,
	use_partial: bool,
	can_cache: bool,
) {
	// Not yet checked on Direct3D 12: Windows redraws whole frames.
	when ODIN_OS == .Windows {
		return {}, false, false
	}
	if clear_color.a != 255 ||
	   has_gpu ||
	   len(renderer.gpu_regions) > 0 ||
	   len(commands) == 0 {
		return {}, false, false
	}

	fw := f32(w)
	fh := f32(h)
	d := renderer.density
	n := len(commands)
	prev_usable :=
		renderer.prev_valid &&
		renderer.prev_w == w &&
		renderer.prev_h == h &&
		renderer.prev_clear == clear_color &&
		renderer.prev_density == d &&
		renderer.prev_atlas_gen == renderer.atlas.gen &&
		renderer.prev_emoji_gen == renderer.emoji.gen
	// The copies a frame updating in place adds stay until a rebuild: it rebuilds once they double.
	copies_room :=
		len(renderer.prev_text) <= 2 * renderer.text_kept + 4096 &&
		len(renderer.prev_gradients) <= 2 * renderer.gradients_kept + 64
	in_place := prev_usable && copies_room && len(renderer.prev_cmds) == n
	renderer.cmds_rebuilt = !in_place

	// A command draws in the clip of the last Clip before it: after a Clip that changed, the
	// commands up to the next one count as changed, as their clip may have.
	box: [4]f32
	clip := [4]f32{0, 0, fw, fh}
	clip_changed := false
	if in_place {
		for &command, i in commands {
			if command.kind == .Clip do clip = clip_bounds(&command, d, fw, fh)
			kept := &renderer.prev_cmds[i]
			same := prev_cmd_same(renderer, kept, &command)
			if command.kind == .Clip || kept.command.kind == .Clip do clip_changed = !same
			if same && !clip_changed {
				when DUI_ASSERTS {
					bbox, _ := cmd_bbox(renderer, &command, d, clip)
					bbox_kept := bbox == renderer.prev_bounds[i]
					invariant(bbox_kept, "dui: an unchanged command moved its bounds")
				}
				continue
			}

			bbox, ok := cmd_bbox(renderer, &command, d, clip)
			if !ok do return {}, false, false

			bbox_union(&box, renderer.prev_bounds[i])
			bbox_union(&box, bbox)
			renderer.prev_bounds[i] = bbox
			if !same do prev_cmd_set(kept, &command, &renderer.prev_text, &renderer.prev_gradients)
		}
	} else {
		resize(&renderer.cur_cmds, n)
		resize(&renderer.cur_bounds, n)
		clear(&renderer.cur_text)
		clear(&renderer.cur_gradients)
		for &command, i in commands {
			if command.kind == .Clip do clip = clip_bounds(&command, d, fw, fh)
			bbox, ok := cmd_bbox(renderer, &command, d, clip)
			if !ok {
				renderer.cmds_rebuilt = false
				return {}, false, false
			}

			renderer.cur_bounds[i] = bbox
			entry := &renderer.cur_cmds[i]
			prev_cmd_set(entry, &command, &renderer.cur_text, &renderer.cur_gradients)
		}
	}

	can_cache = true
	if !prev_usable do return {}, false, true

	if !in_place {
		prev := renderer.prev_cmds[:]
		cur := renderer.cur_cmds[:]
		p_len := len(prev)
		min_len := min(p_len, n)
		pre := 0
		for pre < min_len && prev_cmd_same(renderer, &prev[pre], &cur[pre].command) {
			pre += 1
		}

		if p_len == n {
			for i in pre ..< n {
				same := prev_cmd_same(renderer, &prev[i], &cur[i].command)
				if cur[i].command.kind == .Clip || prev[i].command.kind == .Clip {
					clip_changed = !same
				}
				if same && !clip_changed do continue

				bbox_union(&box, renderer.prev_bounds[i])
				bbox_union(&box, renderer.cur_bounds[i])
			}
		} else {
			suf := 0
			limit := min_len - pre
			for suf < limit {
				same := prev_cmd_same(renderer, &prev[p_len - 1 - suf], &cur[n - 1 - suf].command)
				if !same do break

				suf += 1
			}
			// The same end's commands before its first Clip draw in the clip of the last before it.
			before_clip := 0
			for before_clip < suf && cur[n - suf + before_clip].command.kind != .Clip {
				before_clip += 1
			}
			prev_clip := last_clip(prev[:p_len - suf])
			cur_clip := last_clip(cur[:n - suf])
			same_clip := prev_clip == nil && cur_clip == nil
			if prev_clip != nil && cur_clip != nil {
				same_rect := prev_clip.rect == cur_clip.rect
				same_clip = same_rect && prev_clip.clip_radii == cur_clip.clip_radii
			}
			if !same_clip do suf -= before_clip

			for i in pre ..< p_len - suf {
				bbox_union(&box, renderer.prev_bounds[i])
			}
			for i in pre ..< n - suf {
				bbox_union(&box, renderer.cur_bounds[i])
			}
		}
	}

	if box[2] <= box[0] || box[3] <= box[1] {
		return {}, true, true
	}

	dx0 := max(math.floor(box[0]), 0)
	dy0 := max(math.floor(box[1]), 0)
	dx1 := min(math.ceil(box[2]), fw)
	dy1 := min(math.ceil(box[3]), fh)
	dw := dx1 - dx0
	dh := dy1 - dy0
	if dw <= 0 || dh <= 0 {
		return {}, true, true
	}
	if dw * dh >= 0.45 * fw * fh {
		return {}, false, true
	}
	return {dx0, dy0, dw, dh}, true, true
}

render :: proc(
	renderer: ^Renderer,
	commands: []Command,
	clear_color: Color,
	size := [2]i32{},
	has_gpu := true,
	direct := false,
	force_present := true,
) {
	zone(.Render)

	density := renderer.density
	width, height := size.x, size.y
	if renderer.window != nil do _ = sdl.GetWindowSizeInPixels(renderer.window, &width, &height)
	if renderer.window != nil && renderer.scale > 0 {
		_ = sdl.GetWindowSize(renderer.window, &width, &height)
		scale := renderer.scale / window_units(renderer.window)
		width = i32(math.round(f32(width) * scale))
		height = i32(math.round(f32(height) * scale))
	}
	target_w := u32(max(width, 1))
	target_h := u32(max(height, 1))
	background := sdl.FColor {
		f32(clear_color.r) / 255,
		f32(clear_color.g) / 255,
		f32(clear_color.b) / 255,
		f32(clear_color.a) / 255,
	}

	// Compute damage before acquiring a command buffer or drawable: a frame with zero visual
	// damage skips GPU work entirely, avoiding drawable allocation and driver pool wakeups.
	damage, use_partial, can_cache := prepare_damage(
		renderer,
		commands,
		clear_color,
		has_gpu,
		target_w,
		target_h,
	)
	if use_partial &&
	   (damage[2] <= 0 || damage[3] <= 0) &&
	   renderer.screen_valid &&
	   !force_present &&
	   !renderer.oom {
		prev_cmds_keep(renderer)
		renderer.frame_skipped = true
		renderer.partial = false
		renderer.held = false
		renderer.held_since = 0
		return
	}

	renderer.frame_skipped = false
	had_prev_diff := use_partial
	frame_damage_box := [4]f32{0, 0, f32(target_w), f32(target_h)}
	if use_partial {
		frame_damage_box = {damage[0], damage[1], damage[0] + damage[2], damage[1] + damage[3]}
	}

	gpu_begin_frame(renderer, width, height, background, direct)
	if !renderer.prev_valid || renderer.frame_w != target_w || renderer.frame_h != target_h {
		use_partial = false
		had_prev_diff = false
		frame_damage_box = {0, 0, f32(renderer.frame_w), f32(renderer.frame_h)}
		if renderer.frame_w != target_w || renderer.frame_h != target_h {
			can_cache = false
		}
	}
	renderer.main_scissor = {}
	batch_begin(&renderer.batch)
	renderer.clip = NO_CLIP
	renderer.clip_radii = {}
	invariant(len(renderer.frames) == 0, "dui: frame started with open transforms")
	invariant(len(renderer.groups) == 0, "dui: frame started with open groups")
	clear(&renderer.frames)
	renderer.world = mat3_scale(density, density)
	renderer.partial = false
	text_begin_frame(renderer)
	renderer.images.frame = renderer.frame
	if has_gpu || len(renderer.gpu_regions) > 0 {
		gpu_regions_prepare(renderer, commands)
	} else {
		renderer.gpu_again = false
	}

	when ODIN_OS == .Darwin {
		if renderer.direct_frame {
			if force_present && (damage[2] <= 0 || damage[3] <= 0) {
				use_partial = false
			} else if use_partial {
				damage, use_partial = metal_drawable_damage(renderer, damage, use_partial)
			}
		}
	}

	if use_partial {
		if damage[2] <= 0 || damage[3] <= 0 {
			renderer.main.cleared = true
			prev_cmds_keep(renderer)
			text_end_frame(renderer)
			gpu_regions_end_frame(renderer)
			images_end_frame(renderer)
			svgs_end_frame(renderer)
			renderer.held = false
			renderer.held_since = 0
			return
		}
		renderer.main.cleared = true
		renderer.main_scissor = damage
		renderer.partial_frames += 1
		clear_rect := Rect{damage[0] - 2, damage[1] - 2, damage[2] + 4, damage[3] + 4}
		push_rect(renderer, clear_rect, clear_color)
	}

	bounds := renderer.cur_bounds[:] if renderer.cmds_rebuilt else renderer.prev_bounds[:]
	invariant(!use_partial || len(bounds) == len(commands), "dui: partial frame is missing command bounds")
	for &command, i in commands {
		if use_partial && command.kind != .Clip {
			b := bounds[i]
			if b[2] <= damage[0] ||
			   b[0] >= damage[0] + damage[2] ||
			   b[3] <= damage[1] ||
			   b[1] >= damage[1] + damage[3] {
				continue
			}
		}
		switch command.kind {
		case .Rect:
			d := renderer.density
			rect := Rect {
				command.rect.x * d,
				command.rect.y * d,
				command.rect.w * d,
				command.rect.h * d,
			}
			sides := command.border_sides
			push_rect(
				renderer,
				rect,
				command.color,
				command.radius * d,
				command.border,
				command.border_width * d,
				[4]f32{sides.top, sides.right, sides.bottom, sides.left} * d,
				stroke_style(&command),
				command.gradient,
			)

		case .Shadow:
			rect := scale_rect(command.rect, renderer.density)
			push_shadow(
				renderer,
				rect,
				command.radius * renderer.density,
				command.width * renderer.density,
				command.color,
			)

		case .Line:
			push_line(
				renderer,
				command.a * renderer.density,
				command.b * renderer.density,
				command.width * renderer.density,
				command.color,
			)

		case .Text:
			gpu_draw_text(renderer, &command)

		case .Clip:
			gpu_set_clip(renderer, command.rect, command.clip_radii)

		case .Image:
			gpu_draw_image(renderer, command)

		case .Svg:
			gpu_draw_svg(renderer, command)

		case .Group_Begin:
			begin_group(renderer, command.rect, command.opacity)

		case .Group_End:
			if len(renderer.groups) > 0 do end_group(renderer)

		case .Host:
			gpu_draw_host(renderer, command)

		case .Gpu:
			gpu_region_draw(renderer, command)

		case .Transform_Begin:
			transform_begin(renderer, command)

		case .Transform_End:
			if len(renderer.frames) > 0 do transform_end(renderer)
		}
	}

	for len(renderer.frames) > 0 {
		transform_end(renderer)
	}
	for len(renderer.groups) > 0 {
		end_group(renderer)
	}
	flush(renderer)
	invariant(len(renderer.batch.instances) == 0 && len(renderer.batch.fast_quads) == 0 && len(renderer.batch.commands) == 0, "dui: batch is not empty after the final flush")
	renderer.main_scissor = {}
	text_end_frame(renderer)
	gpu_regions_end_frame(renderer)
	images_end_frame(renderer)
	svgs_end_frame(renderer)

	if !renderer.partial {
		if can_cache {
			prev_cmds_keep(renderer)
			renderer.prev_valid = true
			renderer.prev_w = renderer.frame_w
			renderer.prev_h = renderer.frame_h
			renderer.prev_clear = clear_color
			renderer.prev_density = density
			renderer.prev_atlas_gen = renderer.atlas.gen
			renderer.prev_emoji_gen = renderer.emoji.gen
			when ODIN_OS == .Darwin {
				if renderer.direct_frame {
					rec_box :=
						frame_damage_box if had_prev_diff else [4]f32{0, 0, f32(renderer.frame_w), f32(renderer.frame_h)}
					metal_record_drawable(renderer, rec_box)
				}
			}
		} else {
			renderer.prev_valid = false
			when ODIN_OS == .Darwin do metal_invalidate_drawables(renderer)
		}
		when ODIN_OS == .Darwin {
			renderer.screen_valid = !renderer.direct_frame || renderer.frame_tex != nil
		} else {
			renderer.screen_valid = true
		}
		renderer.held = false
		renderer.held_since = 0
		return
	}
	renderer.prev_valid = false
	renderer.screen_valid = false
	when ODIN_OS == .Darwin do metal_invalidate_drawables(renderer)

	now := real_ms()
	if renderer.held_since == 0 {
		renderer.held_since = now
	}
	renderer.held = now - renderer.held_since <= HOLD_MAX_MS
}

present :: proc(renderer: ^Renderer) {
	if renderer.frame_skipped {
		renderer.frame_skipped = false
		return
	}
	gpu_end_frame(renderer, !renderer.held)
}

// Releases transient GPU targets, buffers, and spare swapchain drawables after a window sits idle.
@(private)
renderer_idle_trim :: proc(renderer: ^Renderer) {
	if renderer.device == nil || renderer.pass != nil do return
	if len(renderer.uploads) > 0 || len(renderer.groups) > 0 || len(renderer.frames) > 0 do return

	for h in renderer.group_textures {
		if h != 0 do gpu_delete_texture(renderer, h)
	}
	clear(&renderer.group_textures)

	for h in renderer.warp_textures {
		if h != 0 do gpu_delete_texture(renderer, h)
	}
	clear(&renderer.warp_textures)

	for &h in renderer.layers {
		if h != 0 {
			gpu_delete_texture(renderer, h)
			h = 0
		}
	}

	if renderer.window != nil && renderer.main.texture != 0 {
		gpu_delete_texture(renderer, renderer.main.texture)
		renderer.main.texture = 0
		renderer.prev_valid = false
		renderer.screen_valid = false
	}

	if len(renderer.batch.instances) == 0 && cap(renderer.batch.instances) > 1024 {
		shrink(&renderer.batch.instances)
	}
	if len(renderer.batch.fast_quads) == 0 && cap(renderer.batch.fast_quads) > 1024 {
		shrink(&renderer.batch.fast_quads)
	}
	atlas_trim(renderer, &renderer.atlas, 1)
	atlas_trim(renderer, &renderer.emoji, 1)
	shrink(&renderer.svgs.pixels)
	shrink(&renderer.svgs.coverage)
	shrink(&renderer.raster_scratch.pixels)
	gpu_trim_idle(renderer)
}

// Puts backdrop behind straight RGBA pixels. The alpha stays.
@(private)
pixels_backdrop :: proc(pixels: []u8, backdrop: [3]u8) {
	for pixel_at := 0; pixel_at + 3 < len(pixels); pixel_at += 4 {
		alpha := u32(pixels[pixel_at + 3])
		if alpha == 255 do continue

		for channel in 0 ..< 3 {
			front := u32(pixels[pixel_at + channel]) * alpha
			behind := u32(backdrop[channel]) * (255 - alpha)
			pixels[pixel_at + channel] = u8((front + behind + 127) / 255)
		}
	}
}

// With a backdrop the shot is opaque, as a see-through window looks over that colour.
screenshot :: proc(renderer: ^Renderer, path: string, backdrop: Maybe([3]u8) = nil) -> bool {
	pixels, width, height, ok := gpu_capture(renderer)
	if !ok do return false

	if behind, see_through := backdrop.?; see_through {
		pixels_backdrop(pixels, behind)
		for pixel_at := 3; pixel_at < len(pixels); pixel_at += 4 {
			pixels[pixel_at] = 255
		}
	}

	surface := sdl.CreateSurfaceFrom(
		i32(width),
		i32(height),
		.RGBA32,
		raw_data(pixels),
		i32(width * 4),
	)
	if surface == nil do return false

	defer sdl.DestroySurface(surface)

	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	return sdl.SavePNG(surface, cpath)
}

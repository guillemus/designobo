#+build !js
#+private
package dui

import "core:math"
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
gpu_set_clip :: proc(renderer: ^Renderer, rect: Rect) {
	if rect.w < 0 {
		renderer.clip = NO_CLIP
		return
	}

	density := renderer.density
	x0 := math.floor(rect.x * density)
	y0 := math.floor(rect.y * density)
	x1 := math.ceil((rect.x + rect.w) * density)
	y1 := math.ceil((rect.y + rect.h) * density)
	renderer.clip = {x0, y0, max(0, x1 - x0), max(0, y1 - y0)}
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
		target  = {texture = texture, camera = cam},
		rect    = {x0, y0, gw, gh},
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
	pool := gpu_app_begin()
	renderer.draw_host(
		renderer,
		scale_rect(command.rect, renderer.density),
		renderer.density,
		command.user,
	)
	gpu_app_end(pool)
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
cmd_hash_and_bbox :: proc(
	command: ^Command,
	d: f32,
	clip: [4]f32,
	frame_w: f32,
) -> (
	hash: u64,
	bbox: [4]f32,
	ok: bool,
) {
	clip_h := mix(
		u64(transmute(u32)clip[0]) | (u64(transmute(u32)clip[1]) << 32),
		u64(transmute(u32)clip[2]) | (u64(transmute(u32)clip[3]) << 32),
	)
	#partial switch command.kind {
	case .Rect:
		r := command.rect
		xy := u64(transmute(u32)r.x) | (u64(transmute(u32)r.y) << 32)
		wh := u64(transmute(u32)r.w) | (u64(transmute(u32)r.h) << 32)
		cb := u64(transmute(u32)command.color) | (u64(transmute(u32)command.border) << 32)
		rb := u64(transmute(u32)command.radius) | (u64(transmute(u32)command.border_width) << 32)
		h := mix(0x101 ~ clip_h, xy)
		h = mix(h ~ wh, cb)
		h = mix(h, rb)
		if command.border_style != .Solid || command.border_sides != {} {
			s1 := u64(transmute(u32)command.border_sides.left) | (u64(transmute(u32)command.border_sides.top) << 32)
			s2 := u64(transmute(u32)command.border_sides.right) | (u64(transmute(u32)command.border_sides.bottom) << 32)
			h = mix(h ~ u64(command.border_style), s1)
			h = mix(h, s2)
		}
		if command.gradient != nil {
			g := command.gradient
			h = mix(h, u64(transmute(u32)g.angle) | (u64(g.count) << 32))
			for stop in g.stops[:g.count] {
				h = mix(h, u64(transmute(u32)stop.pos) | (u64(transmute(u32)stop.color) << 32))
			}
		}
		pad: f32 = 2.0
		x0 := max(r.x * d - pad, clip[0])
		y0 := max(r.y * d - pad, clip[1])
		x1 := min((r.x + r.w) * d + pad, clip[2])
		y1 := min((r.y + r.h) * d + pad, clip[3])
		if x1 <= x0 || y1 <= y0 do return h, {}, true
		return h, {x0, y0, x1, y1}, true

	case .Text:
		r := command.rect
		xy := u64(transmute(u32)r.x) | (u64(transmute(u32)r.y) << 32)
		cs := u64(transmute(u32)command.color) | (u64(transmute(u32)command.size) << 32)
		fr := u64(command.font) | (u64(command.rtl) << 32)
		h := mix(0x202 ~ clip_h, xy)
		h = mix(h ~ cs, fr ~ hash_string(command.text))
		em := command.size * d
		pad_x := max(em * 0.75, 4.0)
		pad_top := max(em * 0.75, 4.0)
		pad_bot := max(em * 1.75, 8.0)
		rx := r.x * d
		ry := r.y * d
		x0 := rx - pad_x if r.w > 0 else 0
		x1 := rx + r.w * d + pad_x if r.w > 0 else frame_w
		y0 := ry - pad_top
		y1 := ry + (max(r.h * d, em) if r.w > 0 else 2.5 * em) + pad_bot
		x0 = max(x0, clip[0])
		y0 = max(y0, clip[1])
		x1 = min(x1, clip[2])
		y1 = min(y1, clip[3])
		if x1 <= x0 || y1 <= y0 do return h, {}, true
		return h, {x0, y0, x1, y1}, true

	case .Line:
		aa := u64(transmute(u32)command.a.x) | (u64(transmute(u32)command.a.y) << 32)
		bb := u64(transmute(u32)command.b.x) | (u64(transmute(u32)command.b.y) << 32)
		wc := u64(transmute(u32)command.width) | (u64(transmute(u32)command.color) << 32)
		h := mix(0x404 ~ clip_h, aa)
		h = mix(h ~ bb, wc)
		half := (command.width * 0.5 + command.width * LINE_CAP_EXTENSION) * d + 2.0
		x0 := max(min(command.a.x, command.b.x) * d - half, clip[0])
		y0 := max(min(command.a.y, command.b.y) * d - half, clip[1])
		x1 := min(max(command.a.x, command.b.x) * d + half, clip[2])
		y1 := min(max(command.a.y, command.b.y) * d + half, clip[3])
		if x1 <= x0 || y1 <= y0 do return h, {}, true
		return h, {x0, y0, x1, y1}, true

	case .Shadow:
		r := command.rect
		xy := u64(transmute(u32)r.x) | (u64(transmute(u32)r.y) << 32)
		wh := u64(transmute(u32)r.w) | (u64(transmute(u32)r.h) << 32)
		rw := u64(transmute(u32)command.radius) | (u64(transmute(u32)command.width) << 32)
		h := mix(0x505 ~ clip_h, xy)
		h = mix(h ~ wh, rw ~ u64(transmute(u32)command.color))
		pad := 1.5 * command.width * d + 4.0
		x0 := max(r.x * d - pad, clip[0])
		y0 := max(r.y * d - pad, clip[1])
		x1 := min((r.x + r.w) * d + pad, clip[2])
		y1 := min((r.y + r.h) * d + pad, clip[3])
		if x1 <= x0 || y1 <= y0 do return h, {}, true
		return h, {x0, y0, x1, y1}, true

	case .Clip:
		r := command.rect
		xy := u64(transmute(u32)r.x) | (u64(transmute(u32)r.y) << 32)
		wh := u64(transmute(u32)r.w) | (u64(transmute(u32)r.h) << 32)
		return mix(0x303, xy) ~ wh, {}, true
	}
	return 0, {}, false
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

@(private)
prepare_damage :: proc(
	renderer: ^Renderer,
	commands: []Command,
	clear_color: Color,
	has_gpu: bool,
	w, h: u32,
) -> (
	damage: [4]f32, // x, y, w, h in whole device px
	use_partial: bool,
	can_cache: bool,
) {
	when ODIN_OS != .Darwin {
		return {}, false, false
	}
	if !renderer.batch.fast_enabled || clear_color.a != 255 || has_gpu || len(renderer.gpu_regions) > 0 || len(commands) == 0 {
		return {}, false, false
	}

	fw := f32(w)
	fh := f32(h)
	d := renderer.density
	n := len(commands)
	if cap(renderer.cur_cmds) < n {
		reserve(&renderer.cur_cmds, max(n, cap(renderer.cur_cmds) * 2))
	}
	non_zero_resize(&renderer.cur_cmds, n)
	cur := renderer.cur_cmds[:]

	active_clip := [4]f32{0, 0, fw, fh}
	for i in 0 ..< n {
		cmd := &commands[i]
		if cmd.kind == .Clip {
			if cmd.rect.w < 0 {
				active_clip = {0, 0, fw, fh}
			} else {
				x0 := max(math.floor(cmd.rect.x * d), 0)
				y0 := max(math.floor(cmd.rect.y * d), 0)
				x1 := min(math.ceil((cmd.rect.x + cmd.rect.w) * d), fw)
				y1 := min(math.ceil((cmd.rect.y + cmd.rect.h) * d), fh)
				active_clip = {x0, y0, max(x0, x1), max(y0, y1)}
			}
		}
		h_cmd, bbox, ok := cmd_hash_and_bbox(cmd, d, active_clip, fw)
		if !ok {
			return {}, false, false
		}
		cur[i] = {h_cmd, bbox}
	}

	can_cache = true
	if !renderer.prev_valid ||
	   renderer.prev_w != w ||
	   renderer.prev_h != h ||
	   renderer.prev_clear != clear_color ||
	   renderer.prev_density != d ||
	   renderer.prev_atlas_gen != renderer.atlas.gen ||
	   renderer.prev_emoji_gen != renderer.emoji.gen {
		return {}, false, true
	}

	prev := renderer.prev_cmds[:]
	p_len := len(prev)
	min_len := min(p_len, n)
	pre := 0
	for pre < min_len && prev[pre].hash == cur[pre].hash && prev[pre].rect == cur[pre].rect {
		pre += 1
	}
	if pre == p_len && pre == n {
		return {}, true, true
	}

	suf := 0
	limit := min_len - pre
	for suf < limit &&
	    prev[p_len - 1 - suf].hash == cur[n - 1 - suf].hash &&
	    prev[p_len - 1 - suf].rect == cur[n - 1 - suf].rect {
		suf += 1
	}

	box: [4]f32
	if p_len == n {
		for i in pre ..< n - suf {
			if prev[i].hash != cur[i].hash || prev[i].rect != cur[i].rect {
				bbox_union(&box, prev[i].rect)
				bbox_union(&box, cur[i].rect)
			}
		}
	} else {
		for i in pre ..< p_len - suf {
			bbox_union(&box, prev[i].rect)
		}
		for i in pre ..< n - suf {
			bbox_union(&box, cur[i].rect)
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
		renderer.prev_cmds, renderer.cur_cmds = renderer.cur_cmds, renderer.prev_cmds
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
			renderer.prev_cmds, renderer.cur_cmds = renderer.cur_cmds, renderer.prev_cmds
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
		clear_dst := batch_alloc_fast(&renderer.batch)
		clear_dst^ = Fast_Quad {
			rect   = {damage[0] - 2, damage[1] - 2, damage[2] + 4, damage[3] + 4},
			clip   = NO_CLIP,
			color0 = clear_color,
			meta   = {u8(Fast_Kind.Rect), 0, 1, 0},
		}
		dmg_x0 := damage[0]
		dmg_y0 := damage[1]
		dmg_x1 := damage[0] + damage[2]
		dmg_y1 := damage[1] + damage[3]
		cur_cmds := renderer.cur_cmds[:]
		for &command, cmd_idx in commands {
			if command.kind == .Clip {
				gpu_set_clip(renderer, command.rect)
				continue
			}
			b := cur_cmds[cmd_idx].rect
			if b[2] <= dmg_x0 || b[0] >= dmg_x1 || b[3] <= dmg_y0 || b[1] >= dmg_y1 {
				continue
			}
			#partial switch command.kind {
			case .Rect:
				d := renderer.density
				rect := Rect{command.rect.x * d, command.rect.y * d, command.rect.w * d, command.rect.h * d}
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
			}
		}
		flush(renderer)
		renderer.main_scissor = {}
		text_end_frame(renderer)
		gpu_regions_end_frame(renderer)
		images_end_frame(renderer)
		svgs_end_frame(renderer)
		if !renderer.partial {
			renderer.prev_cmds, renderer.cur_cmds = renderer.cur_cmds, renderer.prev_cmds
			renderer.prev_valid = true
			renderer.prev_w = renderer.frame_w
			renderer.prev_h = renderer.frame_h
			renderer.prev_clear = clear_color
			renderer.prev_density = density
			renderer.prev_atlas_gen = renderer.atlas.gen
			renderer.prev_emoji_gen = renderer.emoji.gen
			when ODIN_OS == .Darwin {
				if renderer.direct_frame {
					metal_record_drawable(renderer, frame_damage_box)
				}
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
		return
	}

	for &command in commands {
		switch command.kind {
		case .Rect:
			d := renderer.density
			rect := Rect{command.rect.x * d, command.rect.y * d, command.rect.w * d, command.rect.h * d}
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
			gpu_set_clip(renderer, command.rect)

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
	text_end_frame(renderer)
	gpu_regions_end_frame(renderer)
	images_end_frame(renderer)
	svgs_end_frame(renderer)

	if !renderer.partial {
		if can_cache {
			renderer.prev_cmds, renderer.cur_cmds = renderer.cur_cmds, renderer.prev_cmds
			renderer.prev_valid = true
			renderer.prev_w = renderer.frame_w
			renderer.prev_h = renderer.frame_h
			renderer.prev_clear = clear_color
			renderer.prev_density = density
			renderer.prev_atlas_gen = renderer.atlas.gen
			renderer.prev_emoji_gen = renderer.emoji.gen
			when ODIN_OS == .Darwin {
				if renderer.direct_frame {
					rec_box := frame_damage_box if had_prev_diff else [4]f32{0, 0, f32(renderer.frame_w), f32(renderer.frame_h)}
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
	shrink(&renderer.svgs.pixels)
	shrink(&renderer.svgs.coverage)
	shrink(&renderer.raster_scratch.pixels)
	gpu_trim_idle(renderer)
}

screenshot :: proc(renderer: ^Renderer, path: string) -> bool {
	pixels, width, height, ok := gpu_capture(renderer)
	if !ok do return false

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

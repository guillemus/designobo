package renderer

import "core:math"
import "core:slice"
import "libs:dui"

// What a live screen draws without detail, drawn once each time the screen changes instead of on
// every frame: one small texture of it serves every zoom, as one quad in the live recording.
//
// The wide blurs (filter and backdrop-filter): the screen is drawn offscreen at a low scale up to
// its last blur, and the last pass of each goes into a texture of its own.
//
// The base: the stack of gradients and glows a screen starts with, when all of them cover it whole.

// Baked when its sigma is at least this many texels: stretched, it looks the same.
BAKE_MIN_SIGMA :: BLUR_LOW_SIGMA
BAKE_MAX_SCALE :: 4
BAKE_MIN_AMOUNT :: BAKE_MIN_SIGMA / BAKE_MAX_SCALE
BAKE_MAX_SIDE :: 4096
BAKE_MAX_AREA :: 4 << 20
BAKE_TARGET_IDLE :: 600
// px baked in a frame before the screens left wait for the next, drawn as without a bake till then.
BAKE_FRAME_AREA :: 1 << 19

BASE_SCALE :: 0.5
BASE_MAX_AREA :: 1 << 20
// A gradient that changes by at most this many 8-bit levels a px looks the same at BASE_SCALE.
BASE_MAX_SLOPE :: 1
BASE_MIN_BLUR :: 16
// Fewer fills cost about what the base does.
BASE_MIN_FILLS :: 2

Blur_Kind :: enum u8 {
	Filter,
	Backdrop,
	Base,
}

Baked_Blur :: struct {
	node:    i32,
	kind:    Blur_Kind,
	texture: dui.Texture,
	w, h:    i32,
	rect:    Rect, // what the texture holds, in frame units
	scale:   f32, // texels per frame unit
}

Baked_Image :: struct {
	id:      i32,
	texture: u32,
	w:       i32,
}

Bake :: struct {
	version:      u64,
	gen:          u32,
	edits:        u32,
	background:   Color,
	loads:        u64,
	incomplete:   bool,
	retry:        bool,
	missing:      bool, // it has an image that failed to load
	blurs:        [dynamic]Baked_Blur,
	count:        int, // of blurs, the ones in use
	images:       [dynamic]Baked_Image,
	bytes:        int,
	// While recording: where the last kept blur ends.
	commands_end: int,
	base:         Baked_Blur,
	// The paint position after the base, 0 without one.
	base_end:     int,
	// While recording the base: draw_frame stops at base_end.
	base_only:    bool,
	shadows:      Shadow_Bake,
}

Bake_Draw :: struct {
	first, count: int,
	target:       dui.Texture, // 0 for the shared one
	keep:         bool, // draws over what target holds
}

Bakes :: struct {
	batch:   Batch,
	scratch: Batch,
	draws:   [dynamic]Bake_Draw,
	// The bakes of a frame are drawn into it one after the other.
	target:  dui.Texture,
	used:    u64,
	// px recorded since the last flush.
	area:    f32,
}

bakes_init :: proc() {
	bakes := &state.bakes
	batch_init(&bakes.batch, state.allocator)
	batch_init(&bakes.scratch, state.allocator)
	bakes.draws = make([dynamic]Bake_Draw, 0, 8, state.allocator)
}

bake_free :: proc(bake: ^Bake) {
	for blur in bake.blurs {
		dui.texture_destroy(host.gpu, blur.texture)
	}
	dui.texture_destroy(host.gpu, bake.base.texture)
	shadow_bake_free(&bake.shadows)
	delete(bake.blurs)
	delete(bake.images)
	bake^ = {}
}

// The baked blur of a node in the live recording being made, if it has one.
baked_blur :: proc(node_idx: int, kind: Blur_Kind) -> ^Baked_Blur {
	if state.baked == nil do return nil

	for &blur in state.baked.blurs[:state.baked.count] {
		if int(blur.node) == node_idx && blur.kind == kind && blur.texture != 0 {
			return &blur
		}
	}
	return nil
}

// Whether what the bake was drawn from still looks the same, beside the screen itself.
bake_valid :: proc(bake: ^Bake) -> bool {
	if bake.count > 0 && bake.background != state.background do return false

	for baked in bake.images {
		image := &state.images.list[baked.id]
		sharper := image.texture != baked.texture && image.w > baked.w
		if image.state == .Ready && sharper do return false
	}
	return true
}

bake_update :: proc(frame: ^Frame, bake: ^Bake) {
	same_screen :=
		bake.version == frame.version && bake.gen == frame.gen && bake.edits == frame.edits
	still_coming := bake.incomplete && (bake.retry || bake.loads != state.loads)
	still_coming ||= image_recovered(bake.missing, bake.loads)
	if same_screen && !still_coming && bake_valid(bake) do return

	bake.version = frame.version
	bake.gen = frame.gen
	bake.edits = frame.edits
	bake.background = state.background
	bake.loads = state.loads
	bake.incomplete = false
	bake.retry = false
	bake.missing = false
	bake.count = 0
	bake.base_end = 0
	clear(&bake.images)

	base_end := base_plan(frame)
	area, scale, blurs := bake_plan(frame, base_end)
	if (base_end > 0 || blurs) && state.bakes.area >= BAKE_FRAME_AREA {
		bake.incomplete = true
		bake.retry = true
		state.more_frames = true
		return
	}

	if base_end > 0 {
		base_record(frame, bake, base_end)
	} else {
		dui.texture_destroy(host.gpu, bake.base.texture)
		bake.base = {}
	}
	if blurs do bake_record(frame, bake, area, scale)

	for len(bake.blurs) > bake.count {
		blur := pop(&bake.blurs)
		dui.texture_destroy(host.gpu, blur.texture)
	}
	bake.bytes = int(bake.base.w) * int(bake.base.h) * 4 + shadow_bake_bytes(&bake.shadows)
	for blur in bake.blurs {
		bake.bytes += int(blur.w) * int(blur.h) * 4
	}
}

// The part of the frame its blurs read, in frame units, and the scale to draw it at.
@(private = "file")
bake_plan :: proc(frame: ^Frame, base_end: int) -> (Rect, f32, bool) {
	area: Rect
	found := false
	least := max(f32)
	most: f32

	for &node, node_idx in frame.nodes {
		effect := effect_of(frame, &node)
		if effect == nil || node.cut || paint_index(frame, node_idx) < base_end do continue

		for filter, i in effect.filters[:effect.filter_count] {
			if filter.amount < BAKE_MIN_AMOUNT do continue
			if filter.kind != .Blur || !blur_ends_chain(effect, i) do continue

			least = min(least, filter.amount)
			if !found do area = node.bounds
			area = rect_union(area, node.bounds)
			found = true
		}

		reach: f32
		last: f32
		for filter in effect.backdrop[:effect.backdrop_count] {
			if filter.kind != .Blur do continue

			reach += 3 * filter.amount
			last = filter.amount
		}
		if last < BAKE_MIN_AMOUNT do continue

		spread := max(abs(node.xform.scale), abs(node.xform.scale_y), 1)
		box := rect_expand(xform_rect(node.xform, node.box), reach * spread + 1)
		least = min(least, last)
		most = max(most, reach * spread)
		if !found do area = box
		area = rect_union(area, box)
		found = true
	}
	if !found do return {}, 0, false

	// Inside a warp, boxes are in a space of their own.
	whole := rect_expand(frame.nodes[0].bounds, most + 1)
	if len(frame.warps) > 0 {
		area = whole
	} else {
		area = rect_intersect(area, whole)
	}
	if area.w <= 0 || area.h <= 0 do return {}, 0, false

	scale := clamp(4 * BAKE_MIN_SIGMA / max(least, 0.01), 0.5, BAKE_MAX_SCALE)
	scale = min(
		scale,
		BAKE_MAX_SIDE / area.w,
		BAKE_MAX_SIDE / area.h,
		math.sqrt(BAKE_MAX_AREA / (area.w * area.h)),
	)
	return area, scale, true
}

// Whether only color functions come after the filter at index, which the composite applies.
blur_ends_chain :: proc(effect: ^Effect, index: int) -> bool {
	if effect.blend != 0 do return false

	for later in effect.filters[index + 1:effect.filter_count] {
		if later.kind == .Blur || later.kind == .Drop_Shadow do return false
	}
	return true
}

@(private = "file")
bake_record :: proc(frame: ^Frame, bake: ^Bake, area: Rect, scale: f32) {
	bakes := &state.bakes
	if bake.blurs == nil {
		bake.blurs = make([dynamic]Baked_Blur, 0, 8, state.allocator)
		bake.images = make([dynamic]Baked_Image, 0, 0, state.allocator)
	}

	view := Rect{0, 0, math.ceil(area.w * scale), math.ceil(area.h * scale)}
	if !bake_target_fit(int(view.w), int(view.h)) do return

	transform := Xform {
		offset_x = -area.x * scale,
		offset_y = -area.y * scale,
		scale    = scale,
		scale_y  = scale,
	}
	bake.commands_end = 0
	bake_draw(frame, bake, transform, view)
	if bake.commands_end > 0 && bake.commands_end <= len(bakes.scratch.commands) {
		commands := bakes.scratch.commands[:bake.commands_end]
		bake_queue(commands, 0)
		bake_images_keep(bake, commands)
	}
}

// Records the frame into the scratch batch.
@(private = "file")
bake_draw :: proc(frame: ^Frame, bake: ^Bake, transform: Xform, view: Rect) {
	state.bakes.area += view.w * view.h
	recording := bake_recording_begin()

	// The canvas shows through the screen, but nothing around it gets into its blurs: those fade
	// out at its edge over what is there, as CSS ends a backdrop at it.
	if !bake.base_only {
		under := Instance {
			rect   = rect_to_clip(xform_rect(transform, frame.nodes[0].bounds)),
			clip   = NO_CLIP,
			color0 = state.background,
			params = {1, 0, 0, 1},
			meta   = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
		}
		batch_push(&state.batch, under)
	}

	state.baking = bake
	draw_frame(frame, transform, view)
	state.baking = nil

	retry, waits, missing := bake_recording_end(recording)
	bake.retry ||= retry
	bake.incomplete ||= bake.retry || waits || frame.text_pending
	bake.missing ||= missing
}

// What recording into the scratch batch puts aside.
Bake_Recording :: struct {
	batch:         Batch,
	more_frames:   bool,
	partial:       bool,
	unready:       type_of(state.unready),
	missing_drawn: type_of(state.missing_drawn),
	flushes:       type_of(state.flushes),
}

bake_recording_begin :: proc() -> Bake_Recording {
	recording := Bake_Recording {
		batch         = state.batch,
		more_frames   = state.more_frames,
		partial       = state.partial,
		unready       = state.unready,
		missing_drawn = state.missing_drawn,
		flushes       = state.flushes,
	}

	state.batch = state.bakes.scratch
	batch_begin(&state.batch)
	state.more_frames = false
	state.partial = false
	state.picturing = true
	return recording
}

// Whether something was drawn below final quality, waits for a font or an image, or is an image
// that failed to load.
bake_recording_end :: proc(recording: Bake_Recording) -> (retry, waits, missing: bool) {
	state.picturing = false
	batch_close(&state.batch)
	state.bakes.scratch = state.batch
	state.batch = recording.batch

	retry = state.more_frames || state.partial || state.flushes != recording.flushes
	waits = state.unready != recording.unready
	missing = state.missing_drawn != recording.missing_drawn
	state.more_frames = recording.more_frames || retry
	state.partial = recording.partial
	return retry, waits, missing
}

// Has the scratch batch's commands drawn into target at the next flush.
bake_queue :: proc(commands: []Draw_Command, target: dui.Texture, keep := false) {
	bakes := &state.bakes
	draw := Bake_Draw {
		first  = len(bakes.batch.commands),
		count  = len(commands),
		target = target,
		keep   = keep,
	}
	append(&bakes.draws, draw)

	first_instance := len(bakes.batch.instances)
	append(&bakes.batch.instances, ..bakes.scratch.instances[:])
	for command in commands {
		moved := command
		moved.first += first_instance
		append(&bakes.batch.commands, moved)
	}
}

@(private = "file")
bake_images_keep :: proc(bake: ^Bake, commands: []Draw_Command) {
	for image, id in state.images.list {
		if image.texture == 0 do continue

		for &command in commands {
			if !slice.contains(command.textures[:command.used], image.texture) do continue

			append(&bake.images, Baked_Image{i32(id), image.texture, i32(image.w)})
			break
		}
	}
}

@(private = "file")
bake_target_fit :: proc(w, h: int) -> bool {
	bakes := &state.bakes
	bakes.used = state.frame_index
	size := dui.texture_size(host.gpu, bakes.target)
	if bakes.target != 0 && size.x >= w && size.y >= h do return true

	// The bakes waiting for this one still have to fit.
	waiting: [2]int
	if len(bakes.draws) > 0 do waiting = size
	dui.texture_destroy(host.gpu, bakes.target)
	bakes.target = dui.target_create(host.gpu, max(w, waiting.x), max(h, waiting.y))
	return bakes.target != 0
}

// The texture the last pass of a node's blur draws into, w*h of it. rect is in the px transform
// maps to, and the pass draws it at pass_scale. 0 when the blur is not baked: draw it as always.
bake_keep :: proc(
	node_idx: int,
	kind: Blur_Kind,
	transform: Xform,
	rect: [4]f32,
	pass_scale: f32,
	w, h: i32,
) -> dui.Texture {
	bake := state.baking
	if bake.count == len(bake.blurs) do append(&bake.blurs, Baked_Blur{})
	blur := &bake.blurs[bake.count]

	// Kept unless the screen's blurs changed size for good.
	fits := blur.texture != 0 && blur.w >= w && blur.h >= h && blur.w * blur.h <= 4 * w * h
	if fits {
		gpu_texture_bump(blur.texture)
	} else {
		dui.texture_destroy(host.gpu, blur.texture)
		blur.texture = dui.target_create(host.gpu, int(w), int(h))
		blur.w = w
		blur.h = h
	}

	bake.count += 1
	blur.node = i32(node_idx)
	blur.kind = kind
	blur.scale = pass_scale * transform.scale
	blur.rect = {
		(rect[0] - transform.offset_x) / transform.scale,
		(rect[1] - transform.offset_y) / transform.scale,
		rect[2] / transform.scale,
		rect[3] / transform.scale,
	}
	return blur.texture
}

// The baked blur as blur_passes returns one: its device rect, and the scale its texture holds it at.
baked_rect :: proc(blur: ^Baked_Blur, transform: Xform) -> ([4]f32, f32) {
	rect := rect_to_clip(xform_rect(transform, blur.rect))
	return rect, blur.scale / transform.scale
}

bakes_flush :: proc() {
	bakes := &state.bakes
	bakes.area = 0
	if len(bakes.draws) == 0 do return

	dui.buffer_write(host.gpu, &host.bakes, bakes.batch.instances[:])
	for draw in bakes.draws {
		target := draw.target
		if target == 0 do target = bakes.target
		// 0 is the window's own.
		if target == 0 do continue

		background: Maybe(Color) = Color{}
		if draw.keep do background = nil
		if !dui.pass_begin(
			host.gpu,
			target,
			clear = background,
			own = host_own(),
			buffer = &host.bakes,
		) {
			continue
		}

		dui.draw_commands(host.gpu, bakes.batch.commands[draw.first:][:draw.count])
		dui.pass_end(host.gpu)
	}

	state.stats.instances += u32(len(bakes.batch.instances))
	batch_begin(&bakes.batch)
	clear(&bakes.draws)
}

// Lets go of the offscreen target once nothing was baked for a while.
bakes_trim :: proc(now := false) {
	bakes := &state.bakes
	idle := state.frame_index > bakes.used + BAKE_TARGET_IDLE
	if bakes.target == 0 || len(bakes.draws) > 0 || (!now && !idle) do return

	dui.texture_destroy(host.gpu, bakes.target)
	bakes.target = 0
}

// The paint position the base of frame ends at, 0 without one: boxes that cover the root whole with
// smooth fills, and the wide glows clipped to it.
@(private = "file")
base_plan :: proc(frame: ^Frame) -> int {
	root := &frame.nodes[0]
	if !xform_plain(root.xform) do return 0

	whole := xform_rect(root.xform, root.box)
	if whole.w < 64 || whole.h < 64 do return 0

	fills := 0
	end := 0
	paint_pos := 0
	walk: for paint_pos < len(frame.nodes) {
		node := &frame.nodes[paint_node(frame, paint_pos)]
		span := paint_span(frame, paint_node(frame, paint_pos))
		if node.cut || node.opacity <= 0.002 {
			paint_pos += span
			continue
		}

		if node.effect_index != 0 {
			if !base_glow(frame, node, whole) do break walk

			fills += 1
			paint_pos += span
			end = paint_pos
			continue
		}

		smooth, count := base_box(frame, node, whole)
		if !smooth do break walk

		fills += count
		paint_pos += 1
		if count > 0 do end = paint_pos
	}

	if fills < BASE_MIN_FILLS do return 0
	return end
}

// Whether a node is a wide glow that a clip around it keeps inside whole.
@(private = "file")
base_glow :: proc(frame: ^Frame, node: ^Node, whole: Rect) -> bool {
	effect := effect_of(frame, node)
	plain :=
		effect.backdrop_count == 0 &&
		effect.blend == 0 &&
		effect.mask < 0 &&
		!effect.has_clip &&
		!effect.text_clip &&
		node.warp_index == 0 &&
		!node.fixed
	if !plain || effect.filter_count == 0 do return false

	last := effect.filters[effect.filter_count - 1]
	if last.kind != .Blur || last.amount < BASE_MIN_BLUR do return false

	for ancestor_idx := node.parent;; ancestor_idx = frame.nodes[ancestor_idx].parent {
		ancestor := &frame.nodes[ancestor_idx]
		if ancestor.clip && xform_rect(ancestor.xform, ancestor.box) == whole do return true
		if ancestor_idx == 0 do return false
	}
}

// Whether a box paints nothing but smooth fills over the whole root, and how many.
@(private = "file")
base_box :: proc(frame: ^Frame, node: ^Node, whole: Rect) -> (smooth: bool, fills: int) {
	plain :=
		node.kind == .Box &&
		node.table == .None &&
		node.warp_index == 0 &&
		node.opacity >= 0.999 &&
		node.stroke_width == 0 &&
		node.outline_width == 0 &&
		node.shadow_count == 0 &&
		node.bleed == {} &&
		node.bg_clip == .Border &&
		!node.fixed &&
		!node.part &&
		xform_plain(node.xform)
	if !plain do return false, 0

	if node.under.a > 0 do fills += 1
	for &layer in frame.fills[node.layer_first:][:node.layer_count] {
		if !base_fill(&layer, {node.box.w, node.box.h}) do return false, 0

		fills += 1
	}
	switch node.fill_kind {
	case .None:
	case .Solid:
		fills += 1
	case .Gradient:
		if !base_fill(&frame.fills[node.gradient], {node.box.w, node.box.h}) do return false, 0

		fills += 1
	case .Image:
		return false, 0
	}

	// Rounded corners are the root's alone, which the composite cuts.
	root := &frame.nodes[0]
	same_box := xform_rect(node.xform, node.box) == whole
	same_corners := node.radius == root.radius && node.radius_y == root.radius_y
	square := node.radius == {} && node.radius_y == {}
	fits := same_box && (same_corners || square && root.clip)
	if !fits && (fills > 0 || node.clip) do return false, 0

	return true, fills
}

@(private = "file")
base_fill :: proc(layer: ^Fill_Layer, size: [2]f32) -> bool {
	if layer.kind == .Solid do return true
	if layer.kind != .Gradient do return false

	gradient := &layer.gradient
	moved := layer.bg_sized || gradient.tile_pos != {}
	if moved || gradient.repeating || gradient.kind == .Conic do return false

	length: f32
	if gradient.kind == .Radial {
		center := gradient.at
		for axis in 0 ..< 2 {
			if axis in gradient.at_pct do center[axis] *= size[axis]
		}
		radius := radial_radius(gradient, center, size)
		length = min(radius.x, radius.y)
	} else {
		length = min(size.x, size.y)
	}

	stops, _ := resolved_stops(gradient, size)
	for i in 1 ..< len(stops) {
		from := stops[i - 1].color
		to := stops[i].color
		change: f32
		for channel in 0 ..< 4 {
			a := f32(from[channel])
			b := f32(to[channel])
			if channel < 3 {
				a *= f32(from.a) / 255
				b *= f32(to.a) / 255
			}
			change = max(change, abs(b - a))
		}
		if change > BASE_MAX_SLOPE * length * (stops[i].pos - stops[i - 1].pos) do return false
	}
	return true
}

@(private = "file")
base_record :: proc(frame: ^Frame, bake: ^Bake, base_end: int) {
	root := &frame.nodes[0]
	whole := xform_rect(root.xform, root.box)
	scale := min(f32(BASE_SCALE), math.sqrt(BASE_MAX_AREA / (whole.w * whole.h)))

	// Whole texels, so no edge texel is half covered.
	w := max(i32(math.round(whole.w * scale)), 1)
	h := max(i32(math.round(whole.h * scale)), 1)
	base := &bake.base
	if base.texture != 0 && base.w == w && base.h == h {
		gpu_texture_bump(base.texture)
	} else {
		dui.texture_destroy(host.gpu, base.texture)
		base.texture = dui.target_create(host.gpu, int(w), int(h))
	}
	base.kind = .Base
	base.w = w
	base.h = h
	base.rect = whole
	if base.texture == 0 do return

	bake.base_end = base_end

	transform := Xform {
		scale   = f32(w) / whole.w,
		scale_y = f32(h) / whole.h,
	}
	transform.offset_x = -whole.x * transform.scale
	transform.offset_y = -whole.y * transform.scale_y
	bake.base_only = true
	bake_draw(frame, bake, transform, {0, 0, f32(w), f32(h)})
	bake.base_only = false
	commands := state.bakes.scratch.commands[:]
	bake_queue(commands, base.texture)
	bake_images_keep(bake, commands)
}

// Draws the base of the live recording's bake; returns the paint position after it.
base_push :: proc(frame: ^Frame, transform: Xform, bake: ^Bake) -> int {
	if bake.base_end == 0 do return 0

	root := &frame.nodes[0]
	rect := rect_to_clip(xform_rect(transform, bake.base.rect))
	instance := layer_instance(bake.base.texture, rect, {}, 0, 0)
	instance.uv = {0, 0, f32(bake.base.w), f32(bake.base.h)}
	instance.params.x = 1
	instance.clip = rect
	instance.clip_radii = root.radius * transform.scale
	instance.clip_radii_y = root.radius_y * transform.scale
	state.batch.space = DEVICE_SPACE
	batch_push(&state.batch, instance)
	return bake.base_end
}

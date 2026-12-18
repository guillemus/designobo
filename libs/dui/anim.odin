package dui

import "base:runtime"
import "core:math"

Ease_Proc :: #type proc(progress: f32) -> f32

Cubic_Bezier :: struct {
	x1, y1, x2, y2: f32,
}

Spring :: struct {
	stiffness: f32,
	damping:   f32,
	mass:      f32,
}

Ease :: union {
	Ease_Proc,
	Cubic_Bezier,
	Spring,
}

EASE :: Cubic_Bezier{0.25, 0.1, 0.25, 1}
EASE_IN :: Cubic_Bezier{0.42, 0, 1, 1}
EASE_OUT :: Cubic_Bezier{0, 0, 0.58, 1}
EASE_IN_OUT :: Cubic_Bezier{0.42, 0, 0.58, 1}
LINEAR :: Cubic_Bezier{1.0 / 3, 1.0 / 3, 2.0 / 3, 2.0 / 3}

SPRING_STIFFNESS :: 170
SPRING_DAMPING :: 26
SPRING_STEP :: 1.0 / 240
FRAME_WAKE :: 1.0 / 120
RETARGET_LEAD :: 1.0 / 60

Timing :: struct {
	duration: f32,
	delay:    f32,
	ease:     Ease,
}

Transition_Property :: enum u8 {
	Colors,
	Opacity,
	Shadow,
	Shape,
	Translate,
	Size,
	Position,
	Transform,
}

Transition_Properties :: bit_set[Transition_Property;u8]

DEFAULT_TRANSITION_PROPERTIES :: Transition_Properties{.Colors, .Opacity, .Shadow, .Shape}

Transition :: struct {
	using timing: Timing,
	properties:   Transition_Properties,
	colors:       Timing,
	opacity:      Timing,
	shadow:       Timing,
	shape:        Timing,
	translate:    Timing,
	size:         Timing,
	position:     Timing,
	transform:    Timing,
	off:          bool,
}

Motion :: struct {
	started:  f64,
	updated:  f64,
	progress: f32,
	velocity: f32,
	moving:   bool,
}

cubic_bezier :: proc(curve: Cubic_Bezier, progress: f32) -> f32 {
	if progress <= 0 do return 0
	if progress >= 1 do return 1

	x1 := clamp(curve.x1, 0, 1)
	x2 := clamp(curve.x2, 0, 1)

	cx := 3 * x1
	bx := 3 * (x2 - x1) - cx
	ax := 1 - cx - bx
	cy := 3 * curve.y1
	by := 3 * (curve.y2 - curve.y1) - cy
	ay := 1 - cy - by

	s := progress
	for _ in 0 ..< 8 {
		error := ((ax * s + bx) * s + cx) * s - progress
		if abs(error) < 1e-5 {
			return ((ay * s + by) * s + cy) * s
		}

		slope := (3 * ax * s + 2 * bx) * s + cx
		if abs(slope) < 1e-6 do break

		s -= error / slope
	}

	low: f32 = 0
	high: f32 = 1
	s = progress
	for _ in 0 ..< 20 {
		x := ((ax * s + bx) * s + cx) * s
		if abs(x - progress) < 1e-5 do break

		if x < progress {
			low = s
		} else {
			high = s
		}
		s = (low + high) / 2
	}

	return ((ay * s + by) * s + cy) * s
}

transition_timing :: proc(
	ui: ^UI,
	transition: Transition,
	property: Transition_Property,
) -> Timing {
	specific: Timing
	switch property {
	case .Colors:
		specific = transition.colors
	case .Opacity:
		specific = transition.opacity
	case .Shadow:
		specific = transition.shadow
	case .Shape:
		specific = transition.shape
	case .Translate:
		specific = transition.translate
	case .Size:
		specific = transition.size
	case .Position:
		specific = transition.position
	case .Transform:
		specific = transition.transform
	}

	return merge_timing(merge_timing(specific, transition.timing), ui.styles.transition.timing)
}

transition_properties :: proc(transition: Transition) -> Transition_Properties {
	if transition.off do return {}
	if transition.properties == {} do return DEFAULT_TRANSITION_PROPERTIES

	return transition.properties
}

motion_speed :: proc(ui: ^UI) -> f32 {
	if ui.prefers_reduced_motion do return 0

	return max(ui.styles.motion, 0)
}

@(private)
merge_timing :: proc(primary, fallback: Timing) -> Timing {
	result := primary
	if result.duration <= 0 do result.duration = fallback.duration
	if result.ease == nil do result.ease = fallback.ease
	if result.delay <= 0 do result.delay = fallback.delay

	return result
}

ease_progress :: proc(ease: Ease, progress: f32) -> f32 {
	switch curve in ease {
	case Ease_Proc:
		return curve(progress)
	case Cubic_Bezier:
		return cubic_bezier(curve, progress)
	case Spring:
		return progress
	}

	return cubic_bezier(EASE_OUT, progress)
}

@(private)
motion_retarget :: proc(ui: ^UI, motion: ^Motion, from, to, shown, target: []f32, timing: Timing) {
	old_velocity := motion.velocity
	if !motion.moving do old_velocity = 0

	dot: f32 = 0
	length_squared: f32 = 0
	for value_idx in 0 ..< len(target) {
		old_delta := to[value_idx] - from[value_idx]
		new_delta := target[value_idx] - shown[value_idx]
		dot += old_velocity * old_delta * new_delta
		length_squared += new_delta * new_delta
	}

	copy(from, shown)
	copy(to, target)

	motion.velocity = 0
	if length_squared > 0 do motion.velocity = dot / length_squared

	motion.progress = 0
	lead := clamp(ui.time - ui.previous_time, 0, RETARGET_LEAD)
	motion.started = ui.time + f64(timing.delay * motion_speed(ui)) - lead
	motion.updated = motion.started
	// Back where it shows, as when a build run again takes back a hover: nothing to glide.
	motion.moving = length_squared > 0
}

@(private)
motion_step :: proc(ui: ^UI, motion: ^Motion, timing: Timing) -> f32 {
	if !motion.moving do return 1

	speed := motion_speed(ui)
	if speed <= 0 {
		motion.moving = false
		return 1
	}

	if ui.time < motion.started {
		wake(ui, motion.started)
		return 0
	}

	eased: f32 = 1
	if spring, is_spring := timing.ease.(Spring); is_spring {
		stiffness := spring.stiffness
		if stiffness <= 0 do stiffness = SPRING_STIFFNESS

		damping := spring.damping
		if damping <= 0 do damping = SPRING_DAMPING

		mass := spring.mass
		if mass <= 0 do mass = 1

		elapsed := min(f32(ui.time - motion.updated) / speed, 0.1)
		motion.updated = ui.time
		steps := int(math.ceil(elapsed / SPRING_STEP))
		if steps > 0 {
			step := elapsed / f32(steps)
			for _ in 0 ..< steps {
				force := -stiffness * (motion.progress - 1) - damping * motion.velocity
				motion.velocity += force / mass * step
				motion.progress += motion.velocity * step
			}
		}

		settled := abs(1 - motion.progress) < 0.001 && abs(motion.velocity) < 0.01
		if settled {
			motion.progress = 1
			motion.velocity = 0
			motion.moving = false
		}

		eased = motion.progress
	} else {
		duration := timing.duration
		progress: f32 = 1
		if duration > 0 {
			progress = clamp(f32(ui.time - motion.started) / (duration * speed), 0, 1)
		}

		motion.progress = progress
		eased = ease_progress(timing.ease, progress)
		if progress >= 1 {
			eased = 1
			motion.moving = false
		}
	}

	if motion.moving do wake(ui, ui.time + FRAME_WAKE)

	return eased
}

@(private)
tween_values :: proc(ui: ^UI, motion: ^Motion, from, to, shown, target: []f32, timing: Timing) {
	invariant(len(from) == len(target), "dui: tween from and target differ in length")
	invariant(len(to) == len(target), "dui: tween to and target differ in length")
	invariant(len(shown) == len(target), "dui: tween shown and target differ in length")

	changed := false
	for value_idx in 0 ..< len(target) {
		if target[value_idx] != to[value_idx] {
			changed = true
			break
		}
	}

	if changed {
		motion_retarget(ui, motion, from, to, shown, target, timing)
	}

	if !motion.moving {
		copy(shown, to)
		return
	}

	eased := motion_step(ui, motion, timing)
	if !motion.moving {
		copy(shown, to)
		return
	}

	for value_idx in 0 ..< len(target) {
		shown[value_idx] = from[value_idx] + (to[value_idx] - from[value_idx]) * eased
	}
}

@(private)
snap_values :: proc(motion: ^Motion, from, to, shown, target: []f32) {
	invariant(len(from) == len(target), "dui: tween from and target differ in length")
	invariant(len(to) == len(target), "dui: tween to and target differ in length")
	invariant(len(shown) == len(target), "dui: tween shown and target differ in length")

	copy(from, target)
	copy(to, target)
	copy(shown, target)
	motion.moving = false
	motion.velocity = 0
}

Tween_State :: struct {
	motion: Motion,
	from:   [4]f32,
	to:     [4]f32,
	shown:  [4]f32,
}

@(private)
tween_slice :: proc(ui: ^UI, id: Id, target: []f32, timing: Timing) -> []f32 {
	tween_state, fresh := get_state(ui, id, Tween_State)
	count := len(target)
	from := tween_state.from[:count]
	to := tween_state.to[:count]
	shown := tween_state.shown[:count]
	if fresh {
		snap_values(&tween_state.motion, from, to, shown, target)
		return shown
	}

	tween_values(
		ui,
		&tween_state.motion,
		from,
		to,
		shown,
		target,
		merge_timing(timing, ui.styles.transition.timing),
	)

	return shown
}

tween_f32 :: proc(
	ui: ^UI,
	target: f32,
	timing: Timing = {},
	key: u64 = 0,
	loc := #caller_location,
) -> f32 {
	values := [1]f32{target}
	shown := tween_slice(ui, sub_id(make_id(ui, loc, key), 0x7ee1), values[:], timing)

	return shown[0]
}

tween_vec2 :: proc(
	ui: ^UI,
	target: Vec2,
	timing: Timing = {},
	key: u64 = 0,
	loc := #caller_location,
) -> Vec2 {
	values := [2]f32{target.x, target.y}
	shown := tween_slice(ui, sub_id(make_id(ui, loc, key), 0x7ee2), values[:], timing)

	return {shown[0], shown[1]}
}

tween_color :: proc(
	ui: ^UI,
	target: Color,
	timing: Timing = {},
	key: u64 = 0,
	loc := #caller_location,
) -> Color {
	id := sub_id(make_id(ui, loc, key), 0x7ee4)
	values := color_values(target)
	if previous := peek_state(ui, id, Tween_State); previous != nil {
		match_hidden_rgb(values[:], previous.to[:])
	}

	if ui.look_snap {
		tween_state, _ := get_state(ui, id, Tween_State)
		snap_values(
			&tween_state.motion,
			tween_state.from[:],
			tween_state.to[:],
			tween_state.shown[:],
			values[:],
		)
		return target
	}
	shown := tween_slice(ui, id, values[:], timing)

	return values_color(shown)
}

tween :: proc {
	tween_f32,
	tween_vec2,
	tween_color,
}

Presence_State :: struct {
	motion: Motion,
	from:   [1]f32,
	to:     [1]f32,
	shown:  [1]f32,
}

presence_value :: proc(ui: ^UI, id: Id, open: bool, timing: Timing = {}) -> f32 {
	state_id := sub_id(id, 0x9e5)
	if !open {
		existing := peek_state(ui, state_id, Presence_State)
		if existing == nil || existing.shown[0] <= 0 do return 0
	}

	presence_state, _ := get_state(ui, state_id, Presence_State)
	target := [1]f32{0}
	if open do target[0] = 1

	tween_values(
		ui,
		&presence_state.motion,
		presence_state.from[:],
		presence_state.to[:],
		presence_state.shown[:],
		target[:],
		merge_timing(timing, ui.styles.transition.timing),
	)

	return presence_state.shown[0]
}

Presence :: struct {
	from:      Look,
	timing:    Timing,
	using box: Box,
}

@(private)
presence_end :: proc(
	ui: ^UI,
	open: bool,
	options: Presence,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if !ok do return

	if !open {
		ui.inert -= 1
		invariant(ui.inert >= 0, "dui: inert count went negative")
	}
	leave(ui)
}

@(require_results, deferred_in_out = presence_end)
presence :: proc(ui: ^UI, open: bool, options: Presence = {}, loc := #caller_location) -> bool {
	id := make_id(ui, loc, options.key)
	amount := presence_value(ui, id, open, options.timing)
	if !open && amount <= 0 do return false

	box := options.box
	box.transition = {}
	box.hover = {}
	box.pressed = {}
	box.focus = {}

	settled := visual_from_box(box)
	start := settled
	start.opacity[0] = 0
	apply_look(&start, options.from)
	shown := mix_visual(start, settled, amount)
	visual_to_box(&box, shown)

	if !open do ui.inert += 1
	enter_node(ui, id, box)

	return true
}

@(private)
Visual :: struct {
	colors:    [16]f32,
	opacity:   [1]f32,
	shadow:    [8]f32,
	shape:     [2]f32,
	translate: [2]f32,
	transform: [TRANSFORM_VALUES]f32,
	// What of the transform doesn't tween: it takes the target's.
	mat:       Mat3,
	backface:  bool,
}

@(private)
visual_group :: proc(visual: ^Visual, property: Transition_Property) -> []f32 {
	#partial switch property {
	case .Colors:
		return visual.colors[:]
	case .Opacity:
		return visual.opacity[:]
	case .Shadow:
		return visual.shadow[:]
	case .Shape:
		return visual.shape[:]
	case .Translate:
		return visual.translate[:]
	case .Transform:
		return visual.transform[:]
	}

	return nil
}

VISUAL_PROPERTIES :: [6]Transition_Property {
	.Colors,
	.Opacity,
	.Shadow,
	.Shape,
	.Translate,
	.Transform,
}

@(private)
TRANSFORM_VALUES :: 11

// A transform's fields as values that tween well: scale as it shows (0 is 1) and perspective as
// its inverse, so none (0) eases into a distance.
@(private)
put_transform :: proc(visual: ^Visual, t: Transform) {
	sx := t.scale.x if t.scale.x != 0 else 1
	sy := t.scale.y if t.scale.y != 0 else 1
	inverse: f32 = 1 / t.perspective if t.perspective > 0 else 0
	visual.transform = {
		sx,
		sy,
		t.rotate,
		t.skew.x,
		t.skew.y,
		t.rotate_x,
		t.rotate_y,
		t.translate_z,
		inverse,
		t.origin.x,
		t.origin.y,
	}
	visual.mat = t.mat
	visual.backface = t.backface_hidden
}

@(private)
visual_transform :: proc(visual: Visual) -> Transform {
	v := visual.transform
	t := Transform {
		scale           = {v[0], v[1]},
		rotate          = v[2],
		skew            = {v[3], v[4]},
		rotate_x        = v[5],
		rotate_y        = v[6],
		translate_z     = v[7],
		origin          = {v[9], v[10]},
		backface_hidden = visual.backface,
		mat             = visual.mat,
	}
	if v[8] > 1e-9 do t.perspective = 1 / v[8]
	return t
}

@(private)
color_values :: proc(color: Color) -> [4]f32 {
	return {f32(color.r), f32(color.g), f32(color.b), f32(color.a)}
}

@(private)
values_color :: proc(values: []f32) -> Color {
	return {
		u8(clamp(math.round(values[0]), 0, 255)),
		u8(clamp(math.round(values[1]), 0, 255)),
		u8(clamp(math.round(values[2]), 0, 255)),
		u8(clamp(math.round(values[3]), 0, 255)),
	}
}

@(private)
put_color :: proc(values: []f32, slot: int, color: Color) {
	channels := color_values(color)
	copy(values[slot * 4:][:4], channels[:])
}

@(private)
match_hidden_rgb :: proc(target, reference: []f32) {
	for slot := 0; slot + 4 <= len(target); slot += 4 {
		if target[slot + 3] == 0 {
			target[slot] = reference[slot]
			target[slot + 1] = reference[slot + 1]
			target[slot + 2] = reference[slot + 2]
		}
	}
}

@(private)
visual_from_box :: proc(box: Box) -> Visual {
	visual: Visual
	put_color(visual.colors[:], 0, box.fill)
	put_color(visual.colors[:], 1, box.border)
	put_color(visual.colors[:], 2, box.text.color)

	visual.opacity[0] = box.opacity
	if box.opacity <= 0 do visual.opacity[0] = 1

	put_color(visual.shadow[:], 0, box.shadow.color)
	visual.shadow[4] = box.shadow.offset.x
	visual.shadow[5] = box.shadow.offset.y
	visual.shadow[6] = box.shadow.blur
	visual.shadow[7] = box.shadow.spread

	visual.shape[0] = box.radius
	visual.shape[1] = box.border_width
	visual.translate[0] = box.translate.x
	visual.translate[1] = box.translate.y
	put_transform(&visual, box.transform)

	return visual
}

@(private)
apply_look :: proc(visual: ^Visual, look: Look) {
	if look.fill.a == 255 {
		put_color(visual.colors[:], 0, look.fill)
	} else if look.fill.a > 0 {
		put_color(visual.colors[:], 3, look.fill)
	}

	if look.border.a > 0 do put_color(visual.colors[:], 1, look.border)
	if look.text.a > 0 do put_color(visual.colors[:], 2, look.text)
	if look.tint.a > 0 do put_color(visual.colors[:], 3, look.tint)
	if look.opacity > 0 do visual.opacity[0] = look.opacity

	if look.shadow != {} {
		put_color(visual.shadow[:], 0, look.shadow.color)
		visual.shadow[4] = look.shadow.offset.x
		visual.shadow[5] = look.shadow.offset.y
		visual.shadow[6] = look.shadow.blur
		visual.shadow[7] = look.shadow.spread
	}

	if look.radius > 0 do visual.shape[0] = look.radius
	if look.border_width > 0 do visual.shape[1] = look.border_width

	if look.translate != {} {
		visual.translate[0] = look.translate.x
		visual.translate[1] = look.translate.y
	}
	if look.transform != {} do put_transform(visual, look.transform)
}

@(private)
look_gradient :: proc(gradient: ^Gradient, look: Look) {
	if look.gradient.count > 0 {
		gradient^ = look.gradient
	} else if look.fill.a == 255 {
		gradient^ = {}
	}
}

@(private)
mix_visual :: proc(a, b: Visual, amount: f32) -> Visual {
	a, b := a, b
	match_hidden_rgb(a.colors[:], b.colors[:])
	match_hidden_rgb(b.colors[:], a.colors[:])
	match_hidden_rgb(a.shadow[:4], b.shadow[:4])
	match_hidden_rgb(b.shadow[:4], a.shadow[:4])

	result: Visual
	for property in VISUAL_PROPERTIES {
		from := visual_group(&a, property)
		to := visual_group(&b, property)
		into := visual_group(&result, property)
		for value_idx in 0 ..< len(into) {
			into[value_idx] = from[value_idx] + (to[value_idx] - from[value_idx]) * amount
		}
	}
	result.mat = b.mat
	result.backface = b.backface

	return result
}

@(private)
visual_to_box :: proc(box: ^Box, visual: Visual) {
	visual := visual
	box.fill = values_color(visual.colors[0:4])
	box.border = values_color(visual.colors[4:8])
	box.text.color = values_color(visual.colors[8:12])
	box.opacity = max(visual.opacity[0], MIN_OPACITY)
	box.shadow = {
		color  = values_color(visual.shadow[0:4]),
		offset = {visual.shadow[4], visual.shadow[5]},
		blur   = max(visual.shadow[6], 0),
		spread = visual.shadow[7],
	}
	box.radius = max(visual.shape[0], 0)
	box.border_width = max(visual.shape[1], 0)
	box.translate = {visual.translate[0], visual.translate[1]}
	box.transform = visual_transform(visual)
}

MIN_OPACITY :: 0.0001

@(private)
Box_Motion :: struct {
	from:    Visual,
	to:      Visual,
	shown:   Visual,
	motions: [Transition_Property]Motion,
	box:     Id,
	// Built last with its hover, pressed or focus look, which it may be about to leave.
	looked:  bool,
}

BOX_MOTION_TAG :: 0x7a45

// Whether the box, or one inside it, is on its way to a new look or may start for one.
@(private)
box_gliding :: proc(ui: ^UI, id: Id) -> bool {
	if ui.box_motion_count == 0 do return false

	if ui.glide_frame != ui.frame {
		ui.glide_frame = ui.frame
		clear(&ui.glide_ids)
		for _, entry in ui.states {
			if entry.type != Box_Motion do continue

			box_motion := (^Box_Motion)(entry.data)
			gliding := box_motion.looked
			for motion in box_motion.motions {
				gliding ||= motion.moving
			}
			if !gliding do continue

			holder := box_motion.box
			for _ in 0 ..< MAX_CHAIN_DEPTH {
				if holder == 0 || holder in ui.glide_ids do break
				ui.glide_ids[holder] = true
				previous := prev_get(ui, holder) or_break
				holder = previous.parent
			}
		}
	}
	return id in ui.glide_ids
}

@(private)
apply_look_direct :: proc(
	ui: ^UI,
	node: ^Node,
	#by_ptr look: Look,
	tint: ^Color,
	gradient: ^Gradient,
	text_color: ^Color,
	opacity: ^f32,
	shadow: ^Shadow,
	translate: ^Vec2,
	transform: ^Transform,
	has_transform: ^bool,
) {
	if look.fill.a == 255 {
		node.fill = look.fill
		gradient^ = {}
	} else if look.fill.a > 0 {
		tint^ = look.fill
	}
	if look.gradient.count > 0 {
		gradient^ = look.gradient
	}
	if look.border.a > 0 do node.border = look.border
	if look.text.a > 0 do text_color^ = look.text
	if look.tint.a > 0 do tint^ = look.tint
	if look.opacity > 0 do opacity^ = look.opacity
	if look.shadow != {} do shadow^ = look.shadow
	if look.radius > 0 do node.radius = look.radius
	if look.border_width > 0 do node.border_width = look.border_width
	if look.translate != {} do translate^ = look.translate
	if look.transform != {} {
		transform^ = look.transform
		has_transform^ = true
	}
}

@(private)
write_extra_visual :: proc(
	ui: ^UI,
	node: ^Node,
	tint: Color,
	gradient: ^Gradient,
	opacity: f32,
	shadow: Shadow,
	translate: Vec2,
	transform: ^Transform,
	check_transform: bool,
) {
	if tint.a > 0 {
		ex := node_extra_mut(ui, node)
		ex.tint = tint
		node.bits += {.Has_Tint}
	}
	if gradient.count > 0 {
		ex := node_extra_mut(ui, node)
		ex.gradient = gradient^
		node.bits += {.Has_Gradient}
	}
	if opacity > 0 && opacity < 1 {
		ex := node_extra_mut(ui, node)
		ex.opacity = opacity
		node.bits += {.Has_Opacity}
	}
	if shadow.color.a > 0 {
		ex := node_extra_mut(ui, node)
		ex.shadow = shadow
		node.bits += {.Has_Shadow}
	}
	if translate != {} {
		ex := node_extra_mut(ui, node)
		ex.translate = translate
		node.bits += {.Has_Translate}
	}
	if check_transform && transform_set(transform^) {
		ex := node_extra_mut(ui, node)
		ex.transform = transform^
		node.bits += {.Has_Transform}
	}
}

// What the hit test needs to take the pointer where the box rests too.
@(private)
look_moved :: proc(ui: ^UI, node: ^Node, rest_translate, translate: Vec2, rest_radius: f32) {
	if translate != rest_translate {
		node_extra_mut(ui, node).look_shift = translate - rest_translate
	}
	if node.radius > rest_radius {
		node_extra_mut(ui, node).look_round = node.radius - rest_radius
	}
}

@(private)
resolve_look_ptr :: proc(
	ui: ^UI,
	node: ^Node,
	id: Id,
	#by_ptr box: Box,
	style: ^Text_Style,
	eff_fill: Color,
	eff_border: Color,
	eff_border_width: f32,
	eff_opacity: f32,
	eff_gradient: ^Gradient,
	has_hover: bool,
	has_pressed: bool,
	has_focus: bool,
	has_transition: bool,
) -> (
	look_text: Color,
) {
	rest_radius := node.radius
	hovered := false
	pressed := false
	focused := false
	if .Disabled not_in node.flags {
		if has_hover do hovered = is_hovered(ui, id) && ui.inert == 0
		if has_pressed do pressed = ui.inert == 0 && press_shown(ui, id)
		if has_focus do focused = ui.focus == id
	}

	speed := motion_speed(ui)
	properties := transition_properties(box.transition)
	if has_transition {
		ex := node_extra_mut(ui, node)
		ex.transition = box.transition
		node.bits += {.Has_Transition}
		if .Size in properties do node.bits += {.Has_Size_Trans}
		if .Position in properties do node.bits += {.Has_Pos_Trans}
	}

	// Zero-allocation direct path when motion is disabled or transitions are turned off.
	if speed <= 0 || properties == {} {
		tint: Color
		gradient := eff_gradient^
		opacity := eff_opacity
		shadow := box.shadow
		translate := box.translate
		transform := box.transform
		has_t := transform != {}
		if hovered do apply_look_direct(ui, node, box.hover, &tint, &gradient, &look_text, &opacity, &shadow, &translate, &transform, &has_t)
		if focused do apply_look_direct(ui, node, box.focus, &tint, &gradient, &look_text, &opacity, &shadow, &translate, &transform, &has_t)
		if pressed do apply_look_direct(ui, node, box.pressed, &tint, &gradient, &look_text, &opacity, &shadow, &translate, &transform, &has_t)
		write_extra_visual(
			ui,
			node,
			tint,
			&gradient,
			opacity,
			shadow,
			translate,
			&transform,
			has_t,
		)
		look_moved(ui, node, box.translate, translate, rest_radius)
		return look_text
	}

	motion_id := sub_id(id, BOX_MOTION_TAG)
	existing := peek_state(ui, motion_id, Box_Motion) if ui.box_motion_count > 0 else nil

	// Resting interactive box with no explicit transition and no active motion: zero state allocation!
	if !has_transition && existing == nil && !hovered && !pressed && !focused {
		transform := box.transform
		write_extra_visual(
			ui,
			node,
			{},
			eff_gradient,
			eff_opacity,
			box.shadow,
			box.translate,
			&transform,
			transform != {},
		)
		return {}
	}

	tracks_text :=
		box.text.color.a > 0 ||
		(has_hover && box.hover.text.a > 0) ||
		(has_pressed && box.pressed.text.a > 0) ||
		(has_focus && box.focus.text.a > 0)

	resting := visual_from_box_eff(box, eff_fill, eff_border, eff_border_width, eff_opacity)
	if tracks_text do put_color(resting.colors[:], 2, style.color)

	target := resting
	gradient := eff_gradient^
	if hovered {
		apply_look(&target, box.hover)
		look_gradient(&gradient, box.hover)
	}
	if focused {
		apply_look(&target, box.focus)
		look_gradient(&gradient, box.focus)
	}
	if pressed {
		apply_look(&target, box.pressed)
		look_gradient(&gradient, box.pressed)
	}

	box_motion, fresh := get_state(ui, motion_id, Box_Motion)
	if fresh do ui.box_motion_count += 1
	box_motion.box = id
	box_motion.looked = hovered || pressed || focused
	// If this box existed last frame in resting state without a Box_Motion state, seed from resting
	// so the transition from resting -> hovered/pressed/focused eases smoothly.
	if fresh && !has_transition && prev_find(ui, id) >= 0 {
		for property in VISUAL_PROPERTIES {
			rest_vals := visual_group(&resting, property)
			snap_values(
				&box_motion.motions[property],
				visual_group(&box_motion.from, property),
				visual_group(&box_motion.to, property),
				visual_group(&box_motion.shown, property),
				rest_vals,
			)
		}
		fresh = false
	}

	if .Size in properties {
		keep_state(ui, sub_id(id, SIZE_W_TAG))
		keep_state(ui, sub_id(id, SIZE_H_TAG))
	}
	if .Position in properties {
		keep_state(ui, sub_id(id, POSITION_TAG))
	}

	any_moving := false
	for property in VISUAL_PROPERTIES {
		target_values := visual_group(&target, property)
		from := visual_group(&box_motion.from, property)
		to := visual_group(&box_motion.to, property)
		shown := visual_group(&box_motion.shown, property)
		motion := &box_motion.motions[property]

		// The window's other palette comes at once, whatever else is moving goes on.
		new_palette := ui.look_snap && (property == .Colors || property == .Shadow)
		if fresh || new_palette || property not_in properties {
			snap_values(motion, from, to, shown, target_values)
			continue
		}

		if property == .Colors {
			match_hidden_rgb(target_values, to)
			match_hidden_rgb(shown, target_values)
		}
		if property == .Shadow {
			match_hidden_rgb(target_values[:4], to[:4])
			match_hidden_rgb(shown[:4], target_values[:4])
		}

		tween_values(
			ui,
			motion,
			from,
			to,
			shown,
			target_values,
			transition_timing(ui, box.transition, property),
		)
		if motion.moving do any_moving = true
	}

	// Once settled back to resting state with no explicit transition, allow GC of Box_Motion next frame.
	if !has_transition && !any_moving && !hovered && !pressed && !focused {
		if entry, ok := &ui.states[motion_id]; ok {
			entry.frame = 0
		}
	}

	shown := box_motion.shown
	node.fill = values_color(shown.colors[0:4])
	node.border = values_color(shown.colors[4:8])
	tint := values_color(shown.colors[12:16])
	if tracks_text {
		look_text = values_color(shown.colors[8:12])
	}

	opacity := max(shown.opacity[0], MIN_OPACITY)
	if opacity >= 1 do opacity = 0

	shadow := Shadow {
		color  = values_color(shown.shadow[0:4]),
		offset = {shown.shadow[4], shown.shadow[5]},
		blur   = max(shown.shadow[6], 0),
		spread = shown.shadow[7],
	}
	node.radius = max(shown.shape[0], 0)
	node.border_width = max(shown.shape[1], 0)
	translate := Vec2{shown.translate[0], shown.translate[1]}
	shown.mat = target.mat
	shown.backface = target.backface
	transform := visual_transform(shown)
	write_extra_visual(ui, node, tint, &gradient, opacity, shadow, translate, &transform, true)
	look_moved(ui, node, box.translate, translate, rest_radius)
	return look_text
}

@(private)
visual_from_box_eff :: proc(
	#by_ptr box: Box,
	fill, border: Color,
	border_width, opacity: f32,
) -> Visual {
	visual: Visual
	put_color(visual.colors[:], 0, fill)
	put_color(visual.colors[:], 1, border)
	put_color(visual.colors[:], 2, box.text.color)

	visual.opacity[0] = opacity
	if opacity <= 0 do visual.opacity[0] = 1

	put_color(visual.shadow[:], 0, box.shadow.color)
	visual.shadow[4] = box.shadow.offset.x
	visual.shadow[5] = box.shadow.offset.y
	visual.shadow[6] = box.shadow.blur
	visual.shadow[7] = box.shadow.spread

	visual.shape[0] = box.radius
	visual.shape[1] = border_width
	visual.translate[0] = box.translate.x
	visual.translate[1] = box.translate.y
	put_transform(&visual, box.transform)

	return visual
}

Layout_Motion :: struct {
	motion: Motion,
	from:   [2]f32,
	to:     [2]f32,
	shown:  [2]f32,
}

@(private)
LAYOUT_EPSILON :: 0.01
SIZE_W_TAG :: 0x512e
SIZE_H_TAG :: 0x512f
POSITION_TAG :: 0x5130

@(private)
layout_tween :: proc(
	ui: ^UI,
	node: ^Node,
	tag: u64,
	target: []f32,
	property: Transition_Property,
) -> []f32 {
	layout_motion, fresh := get_state(ui, sub_id(node.id, tag), Layout_Motion)
	count := len(target)
	from := layout_motion.from[:count]
	to := layout_motion.to[:count]
	shown := layout_motion.shown[:count]
	if fresh {
		snap_values(&layout_motion.motion, from, to, shown, target)
		return shown
	}

	for value_idx in 0 ..< count {
		if abs(target[value_idx] - to[value_idx]) < LAYOUT_EPSILON {
			target[value_idx] = to[value_idx]
		}
	}

	ex := node_extra(ui, node)
	transition := ex.transition if ex != nil else Transition{}
	tween_values(
		ui,
		&layout_motion.motion,
		from,
		to,
		shown,
		target,
		transition_timing(ui, transition, property),
	)

	return shown
}

mix_color :: proc(a, b: Color, t: f32) -> Color {
	a, b := a, b
	if a.a == 0 do a = {b.r, b.g, b.b, 0}
	if b.a == 0 do b = {a.r, a.g, a.b, 0}

	return blend(a, b, t)
}

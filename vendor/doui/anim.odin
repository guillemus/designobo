package doui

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
	if progress <= 0 {
		return 0
	}
	if progress >= 1 {
		return 1
	}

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

transition_timing :: proc(ui: ^Context, transition: Transition, property: Transition_Property) -> Timing {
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
	}
	return merge_timing(merge_timing(specific, transition.timing), ui.styles.transition.timing)
}

transition_properties :: proc(transition: Transition) -> Transition_Properties {
	if transition.off {
		return {}
	}
	if transition.properties == {} {
		return DEFAULT_TRANSITION_PROPERTIES
	}
	return transition.properties
}

motion_speed :: proc(ui: ^Context) -> f32 {
	if ui.prefers_reduced_motion {
		return 0
	}
	return max(ui.styles.motion, 0)
}

@(private)
merge_timing :: proc(primary, fallback: Timing) -> Timing {
	result := primary
	if result.duration <= 0 {
		result.duration = fallback.duration
	}
	if result.ease == nil {
		result.ease = fallback.ease
	}
	if result.delay <= 0 {
		result.delay = fallback.delay
	}
	return result
}

@(private)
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
motion_retarget :: proc(ui: ^Context, motion: ^Motion, from, to, shown, target: []f32, timing: Timing) {
	old_velocity := motion.velocity
	if !motion.moving {
		old_velocity = 0
	}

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
	if length_squared > 0 {
		motion.velocity = dot / length_squared
	}
	motion.progress = 0
	lead := clamp(ui.time - ui.previous_time, 0, RETARGET_LEAD)
	motion.started = ui.time + f64(timing.delay * motion_speed(ui)) - lead
	motion.updated = motion.started
	motion.moving = true
}

@(private)
motion_step :: proc(ui: ^Context, motion: ^Motion, timing: Timing) -> f32 {
	if !motion.moving {
		return 1
	}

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
		if stiffness <= 0 {
			stiffness = SPRING_STIFFNESS
		}
		damping := spring.damping
		if damping <= 0 {
			damping = SPRING_DAMPING
		}
		mass := spring.mass
		if mass <= 0 {
			mass = 1
		}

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

	if motion.moving {
		wake(ui, ui.time + FRAME_WAKE)
	}
	return eased
}

@(private)
tween_values :: proc(ui: ^Context, motion: ^Motion, from, to, shown, target: []f32, timing: Timing) {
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
tween_slice :: proc(ui: ^Context, id: Id, target: []f32, timing: Timing) -> []f32 {
	tween_state, fresh := get_state(ui, id, Tween_State)
	count := len(target)
	from := tween_state.from[:count]
	to := tween_state.to[:count]
	shown := tween_state.shown[:count]
	if fresh {
		snap_values(&tween_state.motion, from, to, shown, target)
		return shown
	}
	tween_values(ui, &tween_state.motion, from, to, shown, target, merge_timing(timing, ui.styles.transition.timing))
	return shown
}

tween_f32 :: proc(ui: ^Context, target: f32, timing: Timing = {}, key: u64 = 0, loc := #caller_location) -> f32 {
	values := [1]f32{target}
	shown := tween_slice(ui, sub_id(make_id(ui, loc, key), 0x7ee1), values[:], timing)
	return shown[0]
}

tween_vec2 :: proc(ui: ^Context, target: Vec2, timing: Timing = {}, key: u64 = 0, loc := #caller_location) -> Vec2 {
	values := [2]f32{target.x, target.y}
	shown := tween_slice(ui, sub_id(make_id(ui, loc, key), 0x7ee2), values[:], timing)
	return {shown[0], shown[1]}
}

tween_color :: proc(ui: ^Context, target: Color, timing: Timing = {}, key: u64 = 0, loc := #caller_location) -> Color {
	id := sub_id(make_id(ui, loc, key), 0x7ee4)
	values := color_values(target)
	if previous := peek_state(ui, id, Tween_State); previous != nil {
		match_hidden_rgb(values[:], previous.to[:])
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

presence_value :: proc(ui: ^Context, id: Id, open: bool, timing: Timing = {}) -> f32 {
	state_id := sub_id(id, 0x9e5)
	if !open {
		existing := peek_state(ui, state_id, Presence_State)
		if existing == nil || existing.shown[0] <= 0 {
			return 0
		}
	}

	presence_state, _ := get_state(ui, state_id, Presence_State)
	target := [1]f32{0}
	if open {
		target[0] = 1
	}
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
presence_end :: proc(ui: ^Context, open: bool, options: Presence, loc: runtime.Source_Code_Location, ok: bool) {
	if !ok do return

	if !open {
		ui.inert -= 1
	}
	leave(ui)
}

@(require_results, deferred_in_out = presence_end)
presence :: proc(ui: ^Context, open: bool, options: Presence = {}, loc := #caller_location) -> bool {
	id := make_id(ui, loc, options.key)
	amount := presence_value(ui, id, open, options.timing)
	if !open && amount <= 0 {
		return false
	}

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

	if !open {
		ui.inert += 1
	}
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
	}
	return nil
}

VISUAL_PROPERTIES :: [5]Transition_Property{.Colors, .Opacity, .Shadow, .Shape, .Translate}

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
	if box.opacity <= 0 {
		visual.opacity[0] = 1
	}

	put_color(visual.shadow[:], 0, box.shadow.color)
	visual.shadow[4] = box.shadow.offset.x
	visual.shadow[5] = box.shadow.offset.y
	visual.shadow[6] = box.shadow.blur
	visual.shadow[7] = box.shadow.spread

	visual.shape[0] = box.radius
	visual.shape[1] = box.border_width
	visual.translate[0] = box.translate.x
	visual.translate[1] = box.translate.y
	return visual
}

@(private)
apply_look :: proc(visual: ^Visual, look: Look) {
	if look.fill.a == 255 {
		put_color(visual.colors[:], 0, look.fill)
	} else if look.fill.a > 0 {
		put_color(visual.colors[:], 3, look.fill)
	}
	if look.border.a > 0 {
		put_color(visual.colors[:], 1, look.border)
	}
	if look.text.a > 0 {
		put_color(visual.colors[:], 2, look.text)
	}
	if look.tint.a > 0 {
		put_color(visual.colors[:], 3, look.tint)
	}
	if look.opacity > 0 {
		visual.opacity[0] = look.opacity
	}
	if look.shadow != {} {
		put_color(visual.shadow[:], 0, look.shadow.color)
		visual.shadow[4] = look.shadow.offset.x
		visual.shadow[5] = look.shadow.offset.y
		visual.shadow[6] = look.shadow.blur
		visual.shadow[7] = look.shadow.spread
	}
	if look.radius > 0 {
		visual.shape[0] = look.radius
	}
	if look.border_width > 0 {
		visual.shape[1] = look.border_width
	}
	if look.translate != {} {
		visual.translate[0] = look.translate.x
		visual.translate[1] = look.translate.y
	}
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
}

MIN_OPACITY :: 0.0001

@(private)
Box_Motion :: struct {
	from:    Visual,
	to:      Visual,
	shown:   Visual,
	motions: [Transition_Property]Motion,
}

@(private)
resolve_look :: proc(ui: ^Context, node: ^Node, id: Id, box: Box) {
	has_states := box.hover != {} || box.pressed != {} || box.focus != {}
	if !has_states && box.transition == {} {
		node.look = {
			fill     = box.fill,
			border   = box.border,
			gradient = box.gradient,
		}
		return
	}

	tracks_text := box.text.color.a > 0 || box.hover.text.a > 0 || box.pressed.text.a > 0 || box.focus.text.a > 0

	target := visual_from_box(box)
	if tracks_text {
		put_color(target.colors[:], 2, node.style.color)
	}

	gradient := box.gradient
	if .Disabled not_in node.flags {
		hovered := is_hovered(ui, id) && ui.inert == 0
		pressed := hovered && ui.active == id && ui.pointer.down[.Left]
		if hovered {
			apply_look(&target, box.hover)
			look_gradient(&gradient, box.hover)
		}
		if ui.focus == id {
			apply_look(&target, box.focus)
			look_gradient(&gradient, box.focus)
		}
		if pressed {
			apply_look(&target, box.pressed)
			look_gradient(&gradient, box.pressed)
		}
	}

	box_motion, fresh := get_state(ui, sub_id(id, 0x7a45), Box_Motion)
	properties := transition_properties(box.transition)
	if .Size in properties {
		keep_state(ui, sub_id(id, SIZE_W_TAG))
		keep_state(ui, sub_id(id, SIZE_H_TAG))
	}
	if .Position in properties {
		keep_state(ui, sub_id(id, POSITION_TAG))
	}
	for property in VISUAL_PROPERTIES {
		target_values := visual_group(&target, property)
		from := visual_group(&box_motion.from, property)
		to := visual_group(&box_motion.to, property)
		shown := visual_group(&box_motion.shown, property)
		motion := &box_motion.motions[property]

		if fresh || property not_in properties {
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
		tween_values(ui, motion, from, to, shown, target_values, transition_timing(ui, box.transition, property))
	}

	shown := box_motion.shown
	node.look = {
		fill     = values_color(shown.colors[0:4]),
		border   = values_color(shown.colors[4:8]),
		tint     = values_color(shown.colors[12:16]),
		gradient = gradient,
	}
	if tracks_text {
		node.look.text = values_color(shown.colors[8:12])
	}

	node.box.opacity = max(shown.opacity[0], MIN_OPACITY)
	if node.box.opacity >= 1 {
		node.box.opacity = 0
	}
	node.box.shadow = {
		color  = values_color(shown.shadow[0:4]),
		offset = {shown.shadow[4], shown.shadow[5]},
		blur   = max(shown.shadow[6], 0),
		spread = shown.shadow[7],
	}
	node.box.radius = max(shown.shape[0], 0)
	node.box.border_width = max(shown.shape[1], 0)
	node.box.translate = {shown.translate[0], shown.translate[1]}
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
layout_tween :: proc(ui: ^Context, node: ^Node, tag: u64, target: []f32, property: Transition_Property) -> []f32 {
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
	tween_values(
		ui,
		&layout_motion.motion,
		from,
		to,
		shown,
		target,
		transition_timing(ui, node.box.transition, property),
	)
	return shown
}

mix_color :: proc(a, b: Color, t: f32) -> Color {
	a, b := a, b
	if a.a == 0 {
		a = {b.r, b.g, b.b, 0}
	}
	if b.a == 0 {
		b = {a.r, a.g, a.b, 0}
	}
	return blend(a, b, t)
}

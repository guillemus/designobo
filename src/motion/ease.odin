package motion

import "core:math"

Bezier :: [4]f32

EASE_OUT :: Bezier{0.16, 1, 0.3, 1}
EASE_IN :: Bezier{0.7, 0, 0.84, 0}
EASE_IN_OUT :: Bezier{0.65, 0, 0.35, 1}
EASE_STANDARD :: Bezier{0.2, 0, 0, 1}

@(private = "file")
BEZIER_SEARCH_STEPS :: 24

clamp01 :: proc(x: f32) -> f32 {
	return clamp(x, 0, 1)
}

lerp :: proc(a, b, k: f32) -> f32 {
	return a + (b - a) * k
}

progress :: proc(t, start, duration: f32) -> f32 {
	if duration <= 0 {
		if t >= start {
			return 1
		}
		return 0
	}

	return clamp01((t - start) / duration)
}

bezier :: proc(curve: Bezier, x: f32) -> f32 {
	if x <= 0 {
		return 0
	}
	if x >= 1 {
		return 1
	}

	low: f32 = 0
	high: f32 = 1
	u: f32
	for _ in 0 ..< BEZIER_SEARCH_STEPS {
		u = (low + high) * 0.5
		if cubic(curve.x, curve.z, u) < x {
			low = u
		} else {
			high = u
		}
	}

	return cubic(curve.y, curve.w, u)
}

@(private = "file")
cubic :: proc(p1, p2, u: f32) -> f32 {
	v := 1 - u
	return 3 * v * v * u * p1 + 3 * v * u * u * p2 + u * u * u
}

ease :: proc(t, start, duration: f32, curve := EASE_OUT) -> f32 {
	return bezier(curve, progress(t, start, duration))
}

spring :: proc(t, start: f32, duration: f32 = 0.5, bounce: f32 = 0) -> f32 {
	elapsed := t - start
	if elapsed <= 0 {
		return 0
	}

	angular_speed := 2 * math.PI / max(duration, 0.01)
	damping := 1 - clamp(bounce, -4, 0.95)
	if damping < 1 {
		damped_speed := angular_speed * math.sqrt(1 - damping * damping)
		decay := math.exp(-damping * angular_speed * elapsed)
		sine_weight := damping * angular_speed / damped_speed
		oscillation :=
			math.cos(damped_speed * elapsed) + sine_weight * math.sin(damped_speed * elapsed)
		return 1 - decay * oscillation
	}
	if damping == 1 {
		return 1 - math.exp(-angular_speed * elapsed) * (1 + angular_speed * elapsed)
	}

	spread := math.sqrt(damping * damping - 1)
	fast_root := -angular_speed * (damping - spread)
	slow_root := -angular_speed * (damping + spread)
	fast_weight := slow_root / (slow_root - fast_root)
	slow_weight := -fast_root / (slow_root - fast_root)
	return(
		1 -
		(fast_weight * math.exp(fast_root * elapsed) +
				slow_weight * math.exp(slow_root * elapsed)) \
	)
}

pulse :: proc(t, start, duration: f32) -> f32 {
	return math.sin(math.PI * progress(t, start, duration))
}

typed :: proc(full_text: string, t, start, per_second: f32) -> string {
	shown_count := int(max(t - start, 0) * per_second)
	rune_count := 0
	for _, byte_offset in full_text {
		if rune_count == shown_count {
			return full_text[:byte_offset]
		}
		rune_count += 1
	}

	return full_text
}

Beats :: struct {
	time: f32,
}

beat :: proc(beats: ^Beats, name: string, gap: f32) -> f32 {
	beats.time += tune(name, gap)
	return beats.time
}

smooth :: proc(x: f32) -> f32 {
	x := clamp01(x)
	return x * x * (3 - 2 * x)
}

Key :: struct {
	time:  f32,
	point: [2]f32,
}

path :: proc(keys: []Key, t: f32, curve := EASE_IN_OUT) -> [2]f32 {
	if len(keys) == 0 {
		return {}
	}
	if t <= keys[0].time {
		return keys[0].point
	}

	for i in 1 ..< len(keys) {
		if t < keys[i].time {
			from_key := keys[i - 1]
			to_key := keys[i]
			span := max(to_key.time - from_key.time, 1e-4)
			k := bezier(curve, (t - from_key.time) / span)
			return from_key.point + (to_key.point - from_key.point) * k
		}
	}

	return keys[len(keys) - 1].point
}

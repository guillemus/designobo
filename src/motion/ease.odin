package motion

import "core:math"

Bezier :: [4]f32

EASE_OUT :: Bezier{0.16, 1, 0.3, 1}
EASE_IN :: Bezier{0.7, 0, 0.84, 0}
EASE_IN_OUT :: Bezier{0.65, 0, 0.35, 1}
EASE_STANDARD :: Bezier{0.2, 0, 0, 1}

clamp01 :: proc(x: f32) -> f32 {
	return clamp(x, 0, 1)
}

lerp :: proc(a, b, k: f32) -> f32 {
	return a + (b - a) * k
}

progress :: proc(t, start, duration: f32) -> f32 {
	if duration <= 0 do return t >= start ? 1 : 0
	return clamp01((t - start) / duration)
}

bezier :: proc(c: Bezier, x: f32) -> f32 {
	if x <= 0 do return 0
	if x >= 1 do return 1
	lo, hi: f32 = 0, 1
	u: f32
	for _ in 0 ..< 24 {
		u = (lo + hi) * 0.5
		if cubic(c.x, c.z, u) < x {
			lo = u
		} else {
			hi = u
		}
	}
	return cubic(c.y, c.w, u)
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
	s := t - start
	if s <= 0 do return 0
	w := 2 * math.PI / max(duration, 0.01)
	z := 1 - clamp(bounce, -4, 0.95)
	if z < 1 {
		wd := w * math.sqrt(1 - z * z)
		return 1 - math.exp(-z * w * s) * (math.cos(wd * s) + z * w / wd * math.sin(wd * s))
	}
	if z == 1 do return 1 - math.exp(-w * s) * (1 + w * s)
	q := math.sqrt(z * z - 1)
	r1, r2 := -w * (z - q), -w * (z + q)
	c1, c2 := r2 / (r2 - r1), -r1 / (r2 - r1)
	return 1 - (c1 * math.exp(r1 * s) + c2 * math.exp(r2 * s))
}

pulse :: proc(t, start, duration: f32) -> f32 {
	return math.sin(math.PI * progress(t, start, duration))
}

typed :: proc(s: string, t, start, per_second: f32) -> string {
	n := int(max(t - start, 0) * per_second)
	i := 0
	for _, at in s {
		if i == n do return s[:at]
		i += 1
	}
	return s
}

Beats :: struct {
	t: f32,
}

beat :: proc(b: ^Beats, name: string, gap: f32) -> f32 {
	b.t += tune(name, gap)
	return b.t
}

rise :: proc(t, start: f32, distance: f32 = 14, duration: f32 = 0.55, bounce: f32 = 0.12) -> (dy, alpha: f32) {
	k := spring(t, start, duration, bounce)
	return (1 - k) * distance, clamp01(k * 1.5)
}

smooth :: proc(x: f32) -> f32 {
	x := clamp01(x)
	return x * x * (3 - 2 * x)
}

Key :: struct {
	t: f32,
	p: [2]f32,
}

path :: proc(keys: []Key, t: f32, curve := EASE_IN_OUT) -> [2]f32 {
	if len(keys) == 0 do return {}
	if t <= keys[0].t do return keys[0].p
	for i in 1 ..< len(keys) {
		if t < keys[i].t {
			a, b := keys[i - 1], keys[i]
			k := bezier(curve, (t - a.t) / max(b.t - a.t, 1e-4))
			return a.p + (b.p - a.p) * k
		}
	}
	return keys[len(keys) - 1].p
}

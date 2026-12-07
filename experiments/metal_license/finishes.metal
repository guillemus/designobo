#include <metal_stdlib>
using namespace metal;

struct V {
	float4 pos [[position]];
};

// Matches Uniforms in main.odin. Lengths are in device pixels; unit is pixels per design point.
struct U {
	float2 size;
	float2 mouse;
	float time;
	float unit;
	float radius;
	float hover;
	float press;
	float hero;
	int finish;
	float _pad;
};

vertex V vs(uint id [[vertex_id]]) {
	float2 p = float2((id << 1) & 2, id & 2);
	V v;
	v.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
	return v;
}

float hash21(float2 p) {
	p = fract(p * float2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float noise(float2 p) {
	float2 i = floor(p);
	float2 f = fract(p);
	float2 u = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + float2(1, 0));
	float c = hash21(i + float2(0, 1));
	float d = hash21(i + float2(1, 1));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(float2 p, int octaves = 5) {
	float s = 0.0;
	float a = 0.5;
	for (int i = 0; i < octaves; i++) {
		s += a * noise(p);
		p = p * 2.03 + 17.1;
		a *= 0.5;
	}
	return s;
}

float box_sdf(float2 p, float2 half_size, float r) {
	float2 q = abs(p) - half_size + r;
	return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// Horizontal brush marks: they change fast down the plate and slowly across it.
float brushed(float2 p, float coarse) {
	float lines = noise(float2(p.x * 0.035, p.y * 3.2 * coarse));
	float fine = hash21(float2(floor(p.y * 5.0 * coarse), floor(p.x * 0.015)));
	return lines * 0.65 + fine * 0.35;
}

// A photo studio for chrome to reflect: bright sky and two softboxes over a dark floor.
float3 studio(float3 r, float horizon) {
	float up = -r.y;
	float3 sky = mix(float3(0.78, 0.82, 0.88), float3(0.98, 0.99, 1.0), smoothstep(horizon, horizon + 0.45, up));
	sky = mix(sky, float3(0.60, 0.65, 0.74), smoothstep(0.6, 1.0, up));
	float3 ground = mix(float3(0.07, 0.07, 0.08), float3(0.34, 0.32, 0.31), smoothstep(horizon - 0.05, horizon - 0.9, up));
	float3 c = mix(ground, sky, smoothstep(horizon - 0.012, horizon + 0.012, up));
	float above = smoothstep(horizon, horizon + 0.04, up);
	c += 0.40 * smoothstep(0.07, 0.0, abs(r.x + 0.42)) * above;
	c += 0.28 * smoothstep(0.05, 0.0, abs(r.x - 0.50)) * above;
	return c;
}

// Thin-film interference, as on heat-anodised titanium.
float3 film(float t) {
	return 0.5 + 0.5 * cos(6.28318 * (t + float3(0.0, 0.33, 0.67)));
}

// Perlage: overlapping discs laid row by row, each later one on top. Returns the point relative
// to the top disc's centre.
float2 perlage(float2 p, float cell) {
	float row_h = cell * 0.75;
	float row0 = floor(p.y / row_h);
	float best = -1e9;
	float2 top = float2(0.0);
	for (int j = -1; j <= 2; j++) {
		float row = row0 - float(j);
		float off = (row - 2.0 * floor(row * 0.5)) * 0.5;
		float col0 = floor(p.x / cell - off);
		for (int i = -1; i <= 1; i++) {
			float col = col0 + float(i);
			float2 centre = float2((col + off + 0.5) * cell, (row + 0.5) * row_h);
			float2 q = p - centre;
			float order = row * 1000.0 + col;
			if (length(q) < cell * 0.72 && order > best) {
				best = order;
				top = q;
			}
		}
	}
	return top;
}

float mercury_height(float2 p, float time, float2 m, float ripple) {
	float h = fbm(p * 0.045 + float2(time * 0.10, time * 0.04), 3) * 2.2;
	float r = length(p - m);
	h += ripple * sin(r * 0.55 - time * 7.0) * exp(-r * 0.045);
	return h;
}

fragment float4 fs(V v [[stage_in]], constant U &u [[buffer(0)]]) {
	float2 p = v.pos.xy / u.unit;
	float2 size = u.size / u.unit;
	float2 c = size * 0.5;
	float2 uv = p / size;

	float d = box_sdf(p - c, c, u.radius);
	float alpha = clamp(0.5 - d * u.unit, 0.0, 1.0);
	if (alpha <= 0.0) return float4(0.0);

	float e = 0.05;
	float2 g = float2(
		box_sdf(p - c + float2(e, 0), c, u.radius) - box_sdf(p - c - float2(e, 0), c, u.radius),
		box_sdf(p - c + float2(0, e), c, u.radius) - box_sdf(p - c - float2(0, e), c, u.radius));
	g = length(g) > 1e-5 ? normalize(g) : float2(0.0, -1.0);

	// A rounded bevel that sinks in when pressed.
	float t = clamp(-d / 2.2, 0.0, 1.0);
	float slope = (1.0 - smoothstep(0.0, 1.0, t)) * 1.5 * mix(1.0, -0.7, u.press);
	float3 n = normalize(float3(g * slope, 1.0));

	// The light hangs above the pointer. A far pointer acts like one just past the plate.
	float2 m_raw = u.mouse / u.unit;
	float2 m = clamp(m_raw, float2(-70.0), size + 70.0);
	float out_dist = length(max(abs(m_raw - c) - c, 0.0));
	float energy = mix(0.45, 1.0, exp(-out_dist / 110.0)) + 0.3 * u.hover;
	float3 l = normalize(float3(m, 48.0) - float3(p, 0.0));
	float3 h = normalize(l + float3(0, 0, 1));
	float lambert = clamp(dot(n, l) / max(l.z, 0.25), 0.35, 1.7);

	float3 col;
	if (u.finish == 0) {
		// Brushed aluminium: brushed horizontally, so the highlight is a vertical streak.
		float b = brushed(p, 1.0);
		float3 base = float3(0.75, 0.77, 0.80) * mix(1.10, 0.85, uv.y) * (0.92 + 0.16 * b);
		col = base * mix(1.0, lambert, 0.8);
		float band = exp(-pow((p.x - m.x) / 24.0, 2.0));
		col += float3(0.32) * band * (0.45 + 0.9 * b) * energy;
	} else if (u.finish == 1 || u.finish == 2) {
		// Chrome reflects the studio off a slightly domed face; the pointer turns the reflection.
		float3 nn = n;
		nn.xy += float2((uv.x - 0.5) * 0.30, (uv.y - 0.5) * 1.4);
		nn.xy -= clamp((m - c) / float2(size.x, 60.0), -1.0, 1.0) * float2(0.14, 0.04);
		float horizon = -0.46;
		if (u.finish == 2) {
			// Mercury: the surface flows, and ripples spread from the pointer.
			float ripple = 0.35 * u.hover + 1.2 * u.press;
			float k = 0.5;
			float hx = mercury_height(p + float2(k, 0), u.time, m, ripple) - mercury_height(p - float2(k, 0), u.time, m, ripple);
			float hy = mercury_height(p + float2(0, k), u.time, m, ripple) - mercury_height(p - float2(0, k), u.time, m, ripple);
			nn.xy -= float2(hx, hy) / (2.0 * k);
			horizon = -0.40;
		}
		nn = normalize(nn);
		float3 r = reflect(float3(0, 0, -1), nn);
		col = studio(r, horizon);
		if (u.finish == 2) col = pow(col, 1.3) * float3(0.80, 0.84, 0.92);
		col += pow(max(dot(nn, h), 0.0), 160.0) * 1.1 * energy;
	} else if (u.finish == 3) {
		// Anodised titanium: brushed grey under a film whose colour turns with the light.
		float b = brushed(p, 0.6);
		float3 base = float3(0.60, 0.60, 0.62) * (0.9 + 0.2 * b) * mix(1.06, 0.88, uv.y);
		float thick = 0.40 + 0.32 * uv.x + 0.20 * fbm(p * 0.03 + u.time * 0.03) + 0.30 * dot(l.xy, float2(0.8, 0.35)) + 0.15 * n.y;
		float3 f = film(thick);
		f = mix(float3(dot(f, float3(0.333))), f, 0.65);
		col = base * mix(float3(1.0), f * 1.35, 0.55) * mix(1.0, lambert, 0.7);
		float band = exp(-pow((p.x - m.x) / 28.0, 2.0));
		col += mix(float3(1.0), f, 0.5) * 0.30 * band * (0.5 + b) * energy;
	} else {
		// Champagne gold perlage: each disc is turned in circles, so it lights up along the
		// light's direction.
		float2 q = perlage(p, 7.0);
		float ql = length(q);
		float2 qd = ql > 1e-3 ? q / ql : float2(0.0);
		float2 ld = normalize(m - p + float2(1e-4));
		float bow = pow(abs(dot(qd, ld)), 5.0);
		float rings = 0.5 + 0.5 * sin(ql * 9.0);
		float rim = smoothstep(7.0 * 0.72 - 1.0, 7.0 * 0.72, ql);
		col = float3(0.86, 0.71, 0.47) * (0.74 + 0.06 * rings) * mix(1.08, 0.88, uv.y);
		col += float3(1.0, 0.91, 0.72) * 0.34 * bow * energy;
		col *= (1.0 - 0.20 * rim) * mix(1.0, lambert, 0.8);
	}

	// Light catching the bevel, then a dark hairline round the edge.
	col += pow(max(dot(n, h), 0.0), 40.0) * (1.0 - t) * 0.45 * energy;
	col *= mix(0.5, 1.0, smoothstep(0.0, 1.2, -d * u.unit));

	// The icon plate is the same finish, smoked.
	if (u.hero < 0.5) col *= 0.30;
	col *= 1.0 - 0.07 * u.press;

	col = clamp(col, 0.0, 1.0);
	return float4(col * alpha, alpha);
}

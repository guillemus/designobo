#include <metal_stdlib>
using namespace metal;

// The license pill's brushed aluminium plate. The light hangs above the pointer.

struct V {
	float4 pos [[position]];
};

// Matches Pill_Uniforms in license_ui.odin. Lengths are in device pixels; unit is pixels per point.
struct U {
	float2 size;
	float2 mouse;
	float unit;
	float radius;
	float hover;
	float press;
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

float box_sdf(float2 p, float2 half_size, float r) {
	float2 q = abs(p) - half_size + r;
	return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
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

	// A far pointer acts like one just past the plate.
	float2 m_raw = u.mouse / u.unit;
	float2 m = clamp(m_raw, float2(-70.0), size + 70.0);
	float out_dist = length(max(abs(m_raw - c) - c, 0.0));
	float energy = mix(0.45, 1.0, exp(-out_dist / 110.0)) + 0.3 * u.hover;
	float3 l = normalize(float3(m, 48.0) - float3(p, 0.0));
	float3 h = normalize(l + float3(0, 0, 1));
	float lambert = clamp(dot(n, l) / max(l.z, 0.25), 0.35, 1.7);

	// Brushed horizontally, so the highlight is a vertical streak under the light.
	float lines = noise(float2(p.x * 0.035, p.y * 3.2));
	float fine = hash21(float2(floor(p.y * 5.0), floor(p.x * 0.015)));
	float b = lines * 0.65 + fine * 0.35;
	float3 col = float3(0.75, 0.77, 0.80) * mix(1.10, 0.85, uv.y) * (0.92 + 0.16 * b);
	col *= mix(1.0, lambert, 0.8);
	float band = exp(-pow((p.x - m.x) / 24.0, 2.0));
	col += float3(0.32) * band * (0.45 + 0.9 * b) * energy;

	// Light catching the bevel, then a dark hairline round the edge.
	col += pow(max(dot(n, h), 0.0), 40.0) * (1.0 - t) * 0.45 * energy;
	col *= mix(0.5, 1.0, smoothstep(0.0, 1.2, -d * u.unit));
	col *= 1.0 - 0.07 * u.press;

	col = clamp(col, 0.0, 1.0);
	return float4(col * alpha, alpha);
}

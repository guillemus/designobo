#include <metal_stdlib>
using namespace metal;

// The license card: a brushed aluminium slab, tilted in 3D, lit from above the pointer.

struct V {
	float4 pos [[position]];
};

// Matches Card_Uniforms in license_card.odin. Lengths are in points.
struct U {
	float4 right;
	float4 down;
	float4 normal; // w: the camera's distance
	float4 button; // x, y, w, h from the card's top left
	float2 size;
	float2 card;
	float2 light; // from the region's center
	float unit;   // pixels per point
	float hover;
	float press;
};

constant float RADIUS = 16.0;
constant float THICKNESS = 7.0;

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

// Where the ray through screen point p meets the card, `depth` behind its face.
float2 card_point(float2 p, float depth, constant U &u) {
	float3 camera = float3(0, 0, u.normal.w);
	float3 ray = float3(p, 0.0) - camera;
	float3 origin = -u.normal.xyz * depth;
	float t = dot(origin - camera, u.normal.xyz) / dot(ray, u.normal.xyz);
	float3 hit = camera + ray * t - origin;
	return float2(dot(hit, u.right.xyz), dot(hit, u.down.xyz));
}

float cover(float d, float unit) {
	return clamp(0.5 - d * unit, 0.0, 1.0);
}

fragment float4 fs(V v [[stage_in]], constant U &u [[buffer(0)]], texture2d<float> face [[texture(0)]]) {
	constexpr sampler linear(filter::linear, address::clamp_to_zero);
	float2 p = v.pos.xy / u.unit - u.size * 0.5;
	float2 half_card = u.card * 0.5;
	float3 n = u.normal.xyz;

	float2 cast = p - float2(-n.x * 40.0, 12.0 - n.y * 30.0);
	float shade = box_sdf(cast, half_card - 12.0, RADIUS);
	float4 out = float4(0, 0, 0, 0.6 * (1.0 - smoothstep(-12.0, 24.0, shade)));

	// The slab's side: slices behind the face, darker the deeper they are.
	for (int i = 8; i >= 1; i--) {
		float depth = THICKNESS * float(i) / 8.0;
		float2 q = card_point(p, depth, u);
		float a = cover(box_sdf(q, half_card, RADIUS), u.unit);
		float3 side = float3(0.46, 0.48, 0.52) * mix(1.05, 0.55, float(i) / 8.0);
		side *= mix(1.25, 0.8, q.y / u.card.y + 0.5);
		out = float4(side * a, a) + out * (1.0 - a);
	}

	float2 q = card_point(p, 0.0, u);
	float d = box_sdf(q, half_card, RADIUS);
	float alpha = cover(d, u.unit);
	if (alpha <= 0.0) return out;

	float2 at = q + half_card;
	float2 uv = at / u.card;
	float3 point = u.right.xyz * q.x + u.down.xyz * q.y;
	float3 l = normalize(float3(u.light, 260.0) - point);
	float3 h = normalize(l + normalize(float3(0, 0, u.normal.w) - point));

	float lines = noise(float2(q.x * 0.035, q.y * 3.2));
	float fine = hash21(float2(floor(q.y * 5.0), 0.0));
	float b = lines * 0.65 + fine * 0.35;
	float3 col = float3(0.74, 0.76, 0.79) * mix(1.10, 0.84, uv.y) * (0.92 + 0.16 * b);
	col *= mix(1.0, clamp(dot(n, l) / 0.85, 0.6, 1.2), 0.6);

	// Brushed horizontally, so the highlight is a vertical streak that slides as the card turns.
	float streak = u.light.x * 0.35 - n.x * 700.0;
	float band = exp(-pow((q.x - streak) / 70.0, 2.0));
	float second = exp(-pow((q.x - streak + 230.0) / 40.0, 2.0));
	col += float3(0.24) * (band + 0.4 * second) * (0.45 + 0.9 * b);
	col += pow(max(dot(n, h), 0.0), 60.0) * 0.14;

	float e = 0.5;
	float2 g = float2(
		box_sdf(q + float2(e, 0), half_card, RADIUS) - box_sdf(q - float2(e, 0), half_card, RADIUS),
		box_sdf(q + float2(0, e), half_card, RADIUS) - box_sdf(q - float2(0, e), half_card, RADIUS));
	g = length(g) > 1e-5 ? normalize(g) : float2(0.0, -1.0);
	float bevel = 1.0 - smoothstep(0.0, 2.5, -d);
	col += dot(g, float2(-0.45, -0.9)) * bevel * 0.3;

	float2 button_half = u.button.zw * 0.5;
	float2 from_button = at - u.button.xy - button_half;
	float button_d = box_sdf(from_button, button_half, 8.0);
	float button_a = cover(button_d, u.unit);
	float lip = cover(box_sdf(from_button - float2(0, 1), button_half, 8.0), u.unit);
	col = mix(col, float3(0.95), lip * (1.0 - button_a) * 0.6);
	float3 button_col = float3(0.09, 0.095, 0.105) + 0.09 * u.hover - 0.05 * u.press;
	col = mix(col, button_col, button_a);

	// Engraved: a light copy of the ink one point below it.
	float4 ink = face.sample(linear, uv);
	float shine = face.sample(linear, uv - float2(0, 1.0 / u.card.y)).a;
	col = mix(col, float3(1.0), shine * 0.55 * (1.0 - ink.a) * (1.0 - button_a));
	col = ink.rgb + col * (1.0 - ink.a);

	col = clamp(col, 0.0, 1.0);
	return float4(col * alpha, alpha) + out * (1.0 - alpha);
}

shader_type canvas_item;

// Water rising over a full-screen ColorRect (classes/RSHydration.gd). Purely
// procedural: no textures and no screen reads, since the overlay window is
// transparent and the desktop behind it can't be sampled.
//
// Positions are in units of the rect's height (y down, 0 = top, 1 = bottom), so
// waves and bubbles keep their shape on any screen; `aspect` = width / height.

// 0.0 = no water on screen, 1.0 = the whole rect is under water.
uniform float level : hint_range(0.0, 1.0) = 0.0;
uniform float aspect = 1.777;
uniform float wave_height : hint_range(0.0, 0.02) = 0.012;
uniform vec4 shallow_color : source_color = vec4(0.25, 0.72, 0.95, 0.45);
uniform vec4 deep_color : source_color = vec4(0.02, 0.22, 0.55, 0.65);
uniform vec4 foam_color : source_color = vec4(0.90, 0.98, 1.00, 0.85);

// How far past the edges the surface rests at level 0 and 1. Must be more than
// the highest wave (1.85 * wave_height) plus BACK_OFFSET and FOAM_SIZE.
const float OVERSHOOT = 0.065;
const float BACK_OFFSET = 0.012;
const float FOAM_SIZE = 0.009;
const float EDGE = 0.0015;

float hash(vec2 p) {
	vec3 p3 = fract(vec3(p.x, p.y, p.x) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float surface_wave(float x, float t) {
	return (sin(x * 7.0 + t * 1.9) + 0.55 * sin(x * 13.0 - t * 2.6) + 0.3 * sin(x * 23.0 + t * 3.7)) * wave_height;
}

// Rising bubbles, at most one per grid cell. Returns their brightness (0 to 1).
float bubble_layer(vec2 p, float cells, float speed, float seed, float t) {
	vec2 grid = p * cells + vec2(seed, t * speed);
	float rnd = hash(floor(grid) + vec2(seed));
	float exists = step(0.8, rnd);
	float a = fract(rnd * 37.0);
	float b = fract(rnd * 91.0);
	float radius = mix(0.06, 0.18, a);
	vec2 center = vec2(0.5 + 0.2 * sin(t * 1.5 + b * 6.283), mix(0.3, 0.7, b));
	float d = length(fract(grid) - center);
	float disc = 1.0 - smoothstep(radius * 0.8, radius, d);
	float rim = mix(0.25, 1.0, smoothstep(radius * 0.4, radius * 0.85, d));
	return exists * disc * rim;
}

void fragment() {
	float t = TIME;
	vec2 p = vec2(UV.x * aspect, UV.y);
	float rest = mix(1.0 + OVERSHOOT, -OVERSHOOT, level);
	float front_y = rest + surface_wave(p.x, t);
	float back_y = rest - BACK_OFFSET + surface_wave(p.x * 0.8 + 2.0, -t * 0.8);
	float in_front = smoothstep(front_y - EDGE, front_y + EDGE, p.y);
	float in_back = smoothstep(back_y - EDGE, back_y + EDGE, p.y);
	float depth = max(p.y - front_y, 0.0);

	// Darker and denser further down.
	vec4 water = mix(shallow_color, deep_color, smoothstep(0.0, 0.9, depth));

	// Wobbling light, strongest near the surface.
	float light = sin(p.x * 17.0 + 1.5 * sin(p.y * 9.0 + t) + t * 0.8)
			* sin(p.y * 15.0 + 1.5 * sin(p.x * 8.0 - t * 0.7) - t * 0.6);
	light = max(light, 0.0);
	water.rgb += vec3(0.16) * light * light * exp(-depth * 2.5);

	float bubbles = max(bubble_layer(p, 9.0, 1.1, 3.0, t), bubble_layer(p, 17.0, 1.7, 11.0, t) * 0.7);
	bubbles *= smoothstep(0.02, 0.06, depth);
	float foam = 1.0 - smoothstep(FOAM_SIZE * 0.4, FOAM_SIZE, depth);
	water = mix(water, foam_color, clamp(max(foam, bubbles * 0.6), 0.0, 1.0));

	// A second, fainter wave shows just behind the front one.
	COLOR.rgb = mix(shallow_color.rgb, min(water.rgb, vec3(1.0)), in_front);
	COLOR.a = mix(shallow_color.a * 0.55 * in_back, water.a, in_front);
}

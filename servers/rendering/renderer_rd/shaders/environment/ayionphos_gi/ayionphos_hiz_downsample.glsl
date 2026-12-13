#[compute]

#version 450

#VERSION_DEFINES

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform texture2D src_depth;
layout(set = 0, binding = 1) uniform sampler point_sampler;
layout(rg32f, set = 0, binding = 2) uniform restrict writeonly image2D dst_hiz;

layout(push_constant, std430) uniform Params {
	ivec2 dst_size;
	ivec2 src_size;
}
params;

vec2 load_hiz_sample(ivec2 p_pos) {
	ivec2 clamped = clamp(p_pos, ivec2(0), params.src_size - ivec2(1));
#ifdef MODE_MIP0
	float d = texelFetch(sampler2D(src_depth, point_sampler), clamped, 0).r;
	return vec2(d, d);
#else
	return texelFetch(sampler2D(src_depth, point_sampler), clamped, 0).rg;
#endif
}

void main() {
	ivec2 pixel_pos = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(pixel_pos, params.dst_size))) {
		return;
	}

	ivec2 base = pixel_pos * 2;
	vec2 s00 = load_hiz_sample(base + ivec2(0, 0));
	vec2 s10 = load_hiz_sample(base + ivec2(1, 0));
	vec2 s01 = load_hiz_sample(base + ivec2(0, 1));
	vec2 s11 = load_hiz_sample(base + ivec2(1, 1));

	// Godot Reverse-Z: R = Closest (max), G = Furthest (min)
	float closest = max(max(s00.x, s10.x), max(s01.x, s11.x));
	float furthest = min(min(s00.y, s10.y), min(s01.y, s11.y));

#ifdef MODE_ODD_WIDTH
	vec2 s20 = load_hiz_sample(base + ivec2(2, 0));
	vec2 s21 = load_hiz_sample(base + ivec2(2, 1));
	closest = max(closest, max(s20.x, s21.x));
	furthest = min(furthest, min(s20.y, s21.y));
#endif

#ifdef MODE_ODD_HEIGHT
	vec2 s02 = load_hiz_sample(base + ivec2(0, 2));
	vec2 s12 = load_hiz_sample(base + ivec2(1, 2));
	closest = max(closest, max(s02.x, s12.x));
	furthest = min(furthest, min(s02.y, s12.y));
#endif

#if defined(MODE_ODD_WIDTH) && defined(MODE_ODD_HEIGHT)
	vec2 s22 = load_hiz_sample(base + ivec2(2, 2));
	closest = max(closest, s22.x);
	furthest = min(furthest, s22.y);
#endif

	imageStore(dst_hiz, pixel_pos, vec4(closest, furthest, 0.0, 0.0));
}

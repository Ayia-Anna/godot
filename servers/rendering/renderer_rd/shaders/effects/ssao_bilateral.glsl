#[compute]

#version 450

#VERSION_DEFINES

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform sampler2D depth_tex;
layout(set = 0, binding = 1) uniform sampler2D normal_tex;
layout(set = 0, binding = 2) uniform sampler2D previous_tex;
layout(set = 0, binding = 3) uniform sampler2D raw_tex;
layout(r8, set = 0, binding = 4) uniform restrict writeonly image2D result_tex;

layout(push_constant, std430) uniform Params {
	mat4 inv_projection;
	float radius;
	float intensity;
	float power;
	float detail;
	float horizon;
	float sharpness;
	float fade_start;
	float fade_end;
	float projection_scale;
	uint orthogonal;
	uint stage;
	uint pad;
} params;

// Each half-resolution sample represents the lower right pixel of a 2x2 block.
ivec2 source_pixel(ivec2 p) {
	return min(2 * p + 1, textureSize(depth_tex, 0) - 1);
}

vec3 position_at(ivec2 p) {
	vec2 uv = (vec2(p) + 0.5) / vec2(textureSize(depth_tex, 0));
	vec4 pos = params.inv_projection * vec4(uv * 2.0 - 1.0, texelFetch(depth_tex, p, 0).r, 1.0);
	return pos.xyz / max(pos.w, 1e-7);
}

float gather_visibility(ivec2 p, ivec2 size) {
	ivec2 pixel = source_pixel(p);
	vec3 center = position_at(pixel);
	if (-center.z >= params.fade_end || texelFetch(depth_tex, pixel, 0).r == 0.0) {
		return 1.0;
	}
	vec3 n = texelFetch(normal_tex, pixel, 0).xyz * 2.0 - 1.0;
	n *= inversesqrt(max(dot(n, n), 1e-8));
	float jitter = fract(dot(vec2(p % 4), vec2(0.754877666, 0.569840296)));
	float angle = jitter * 1.570796327;
	vec2 dir = vec2(cos(angle), sin(angle));
	float distance_scale = params.orthogonal != 0u ? 1.0 : max(0.001, -center.z);
	float radius_px = min(float(size.x) * 0.13333333, params.radius * params.projection_scale / distance_scale);
	float occ = 0.0;
	for (int i = 0; i < 4; i++) {
		for (int j = 0; j < 3; j++) {
			ivec2 q = clamp(p + ivec2(round(dir * (1.0 + 0.25 * radius_px * (float(j) + jitter)))), ivec2(0), size - 1);
			vec3 delta = position_at(source_pixel(q)) - center;
			float d2 = dot(delta, delta);
			float elevation = dot(n, delta) * inversesqrt(max(d2, 1e-8));
			occ += max(0.0, elevation - params.horizon) * max(0.0, 1.0 - d2 / (params.radius * params.radius));
		}
		dir = vec2(-dir.y, dir.x);
	}
	return clamp(1.0 - occ / (6.0 * max(1.0 - params.horizon, 0.001)), 0.0, 1.0);
}

float depth_weight(float z, ivec2 q) {
	float dz = (position_at(source_pixel(q)).z - z) * params.sharpness;
	return exp2(-dz * dz);
}

float filter_visibility(ivec2 p, ivec2 size, ivec2 axis) {
	float z = position_at(source_pixel(p)).z;
	float total = 0.0;
	float weight = 0.0;
	for (int k = -2; k <= 2; k++) {
		ivec2 q = clamp(p + k * axis, ivec2(0), size - 1);
		float w = exp2(-0.5 * float(k * k)) * depth_weight(z, q);
		total += texelFetch(previous_tex, q, 0).r * w;
		weight += w;
	}
	return total / weight;
}

// Resolve at full resolution. Reject background samples at thin silhouettes.
float resolve_visibility(ivec2 p) {
	float z = position_at(p).z;
	if (-z >= params.fade_end || texelFetch(depth_tex, p, 0).r == 0.0) {
		return 1.0;
	}
	vec2 coord = (vec2(p) - 1.0) * 0.5;
	ivec2 base = ivec2(floor(coord));
	vec2 frac = fract(coord);
	float total = 0.0;
	float weight = 0.0;
	for (int i = 0; i < 4; i++) {
		ivec2 corner = ivec2(i & 1, i >> 1);
		ivec2 q = clamp(base + corner, ivec2(0), textureSize(previous_tex, 0) - 1);
		vec2 factors = mix(1.0 - frac, frac, vec2(corner));
		float w = factors.x * factors.y * depth_weight(z, q);
		float filtered = texelFetch(previous_tex, q, 0).r;
		total += mix(filtered, texelFetch(raw_tex, q, 0).r, params.detail) * w;
		weight += w;
	}
	float visibility = weight > 0.0001 ? total / weight : 1.0;
	float fade = smoothstep(params.fade_start, params.fade_end, -z);
	return mix(pow(clamp(1.0 - params.intensity * (1.0 - visibility), 0.06, 1.0), params.power), 1.0, fade);
}

void main() {
	ivec2 p = ivec2(gl_GlobalInvocationID.xy);
	ivec2 size = imageSize(result_tex);
	if (any(greaterThanEqual(p, size))) {
		return;
	}
	float result;
	if (params.stage == 0u) {
		result = gather_visibility(p, size);
	} else if (params.stage < 3u) {
		result = filter_visibility(p, size, params.stage == 1u ? ivec2(1, 0) : ivec2(0, 1));
	} else {
		result = resolve_visibility(p);
	}
	imageStore(result_tex, p, vec4(result));
}

#[compute]

#version 450

#VERSION_DEFINES

// Dispatched via DispatchIndirect over compacted unhit rays (64 rays per workgroup).
// Strictly WebGPU-compliant: 13 sampled textures total (<= 16 WebGPU Core minimum), 0 texture arrays, 0 subgroups.
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"

struct AyCompactedRay {
	vec4 origin_dist; // xyz = probe_world_pos, w = last_visible_dist
	vec4 dir_packed; // xyz = ray_dir, w = uintBitsToFloat((trace_x & 0xFFFF) | ((trace_y & 0xFFFF) << 16))
	vec4 normal_meta; // xyz = probe_world_normal, w = uintBitsToFloat(is_moving ? 1u : 0u)
};

layout(set = 0, binding = 1, std140) uniform AyionphosWorldTraceData {
	vec4 cascade_offset_tocell[4]; // xyz = cascade world offset (y pre-scaled by y_mult), w = to_cell
	uint cascade_count;
	float grid_size;
	float y_mult;
	float max_steps;
}
world_trace;

layout(set = 0, binding = 2, std430) restrict readonly buffer CompactCountBuf {
	uint count;
	uint max_rays;
	uint pad0;
	uint pad1;
}
compact_count;

layout(set = 0, binding = 3, std430) restrict readonly buffer CompactedRaysBuf {
	AyCompactedRay rays[];
}
compacted_rays;

layout(set = 0, binding = 4) uniform sampler linear_sampler;
layout(rgba16f, set = 0, binding = 5) uniform restrict writeonly image2D dst_trace_radiance;
layout(r32ui, set = 0, binding = 6) uniform restrict writeonly uimage2D dst_trace_hit;

// Set 1: 3 Live Clipmap Cascades (SDF + Light + Aniso0 + Aniso1 = 12) + Sky Octmap (1) = 13 sampled textures (<= 16 WebGPU limit)
layout(set = 1, binding = 0) uniform texture3D sdf_cascade_0;
layout(set = 1, binding = 1) uniform texture3D sdf_cascade_1;
layout(set = 1, binding = 2) uniform texture3D sdf_cascade_2;

layout(set = 1, binding = 3) uniform texture3D light_cascade_0;
layout(set = 1, binding = 4) uniform texture3D light_cascade_1;
layout(set = 1, binding = 5) uniform texture3D light_cascade_2;

layout(set = 1, binding = 6) uniform texture3D aniso0_cascade_0;
layout(set = 1, binding = 7) uniform texture3D aniso0_cascade_1;
layout(set = 1, binding = 8) uniform texture3D aniso0_cascade_2;

layout(set = 1, binding = 9) uniform texture3D aniso1_cascade_0;
layout(set = 1, binding = 10) uniform texture3D aniso1_cascade_1;
layout(set = 1, binding = 11) uniform texture3D aniso1_cascade_2;

#ifdef USE_RADIANCE_OCTMAP_ARRAY
layout(set = 1, binding = 12) uniform texture2DArray sky_irradiance;
#else
layout(set = 1, binding = 12) uniform texture2D sky_irradiance;
#endif
layout(set = 1, binding = 13) uniform sampler linear_sampler_mipmaps;

vec3 sample_sky_fallback(vec3 p_dir) {
	if ((ay_frame.flags & AY_FLAG_HAS_SKY_RADIANCE) != 0u) {
		vec2 oct_uv = ay_unit_vec_to_oct(normalize(p_dir));
#ifdef USE_RADIANCE_OCTMAP_ARRAY
		vec3 sky = textureLod(sampler2DArray(sky_irradiance, linear_sampler_mipmaps), vec3(oct_uv, 0.0), 2.0).rgb;
#else
		vec3 sky = textureLod(sampler2D(sky_irradiance, linear_sampler_mipmaps), oct_uv, 2.0).rgb;
#endif
		return sky * ay_frame.sky_color_energy.a;
	}
	return ay_frame.sky_color_energy.rgb * ay_frame.sky_color_energy.a;
}

float sample_sdf(uint p_c, vec3 p_uvw) {
	if (p_c == 0u) {
		return textureLod(sampler3D(sdf_cascade_0, linear_sampler), p_uvw, 0.0).r;
	} else if (p_c == 1u) {
		return textureLod(sampler3D(sdf_cascade_1, linear_sampler), p_uvw, 0.0).r;
	}
	return textureLod(sampler3D(sdf_cascade_2, linear_sampler), p_uvw, 0.0).r;
}

vec3 sample_aniso_radiance(uint p_c, vec3 p_uvw, vec3 p_ray_dir) {
	const float eps = 1.0 / 128.0;
	vec3 grad = vec3(
			sample_sdf(p_c, p_uvw + vec3(eps, 0.0, 0.0)) - sample_sdf(p_c, p_uvw - vec3(eps, 0.0, 0.0)),
			sample_sdf(p_c, p_uvw + vec3(0.0, eps, 0.0)) - sample_sdf(p_c, p_uvw - vec3(0.0, eps, 0.0)),
			sample_sdf(p_c, p_uvw + vec3(0.0, 0.0, eps)) - sample_sdf(p_c, p_uvw - vec3(0.0, 0.0, eps)));
	float glen = length(grad);
	vec3 hit_normal = (glen > 1e-4) ? (grad / glen) : (-p_ray_dir);
	// Strongly bias evaluation normal toward -ray_dir so thin slanted roofs/walls always sample their interior face
	vec3 eval_n = normalize(mix(hit_normal, -p_ray_dir, 0.55));

	vec3 hit_light;
	vec4 aniso0;
	vec2 aniso1;
	if (p_c == 0u) {
		hit_light = textureLod(sampler3D(light_cascade_0, linear_sampler), p_uvw, 0.0).rgb;
		aniso0 = textureLod(sampler3D(aniso0_cascade_0, linear_sampler), p_uvw, 0.0);
		aniso1 = textureLod(sampler3D(aniso1_cascade_0, linear_sampler), p_uvw, 0.0).rg;
	} else if (p_c == 1u) {
		hit_light = textureLod(sampler3D(light_cascade_1, linear_sampler), p_uvw, 0.0).rgb;
		aniso0 = textureLod(sampler3D(aniso0_cascade_1, linear_sampler), p_uvw, 0.0);
		aniso1 = textureLod(sampler3D(aniso1_cascade_1, linear_sampler), p_uvw, 0.0).rg;
	} else {
		hit_light = textureLod(sampler3D(light_cascade_2, linear_sampler), p_uvw, 0.0).rgb;
		aniso0 = textureLod(sampler3D(aniso0_cascade_2, linear_sampler), p_uvw, 0.0);
		aniso1 = textureLod(sampler3D(aniso1_cascade_2, linear_sampler), p_uvw, 0.0).rg;
	}

	vec3 pos_w = max(eval_n, vec3(0.0));
	vec3 neg_w = max(-eval_n, vec3(0.0));
	float aniso_weight = dot(pos_w, aniso0.rgb) + dot(neg_w, vec3(aniso0.a, aniso1.rg));
	return hit_light * aniso_weight;
}

void main() {
	uint idx = gl_GlobalInvocationID.x;
	uint total_rays = min(compact_count.count, compact_count.max_rays);
	if (idx >= total_rays) {
		return;
	}

	AyCompactedRay entry = compacted_rays.rays[idx];
	vec3 probe_world_pos = entry.origin_dist.xyz;
	float last_vis_dist = entry.origin_dist.w;
	vec3 ray_dir = normalize(entry.dir_packed.xyz);
	uint packed_coord = floatBitsToUint(entry.dir_packed.w);
	ivec2 trace_buf_coord = ivec2(int(packed_coord & 0xFFFFu), int((packed_coord >> 16u) & 0xFFFFu));
	vec3 probe_normal = entry.normal_meta.xyz;
	bool b_moving = (floatBitsToUint(entry.normal_meta.w) & 1u) != 0u;

	float inv_grid = 1.0 / world_trace.grid_size;
	float cell0 = 1.0 / max(world_trace.cascade_offset_tocell[0].w, 1e-4);

	// Pullback start: keep normal + ray bias compact (~8-10cm) so rays at beam/roof junctions
	// never punch straight through thin slanted roofs into outdoor sky.
	float start_t = max(cell0 * 0.25, last_vis_dist - cell0 * 0.65);
	vec3 origin_world = probe_world_pos + probe_normal * (cell0 * 0.45) + ray_dir * start_t;

	vec3 ray_pos = vec3(origin_world.x, origin_world.y * world_trace.y_mult, origin_world.z);
	vec3 ray_dir_scaled = normalize(vec3(ray_dir.x, ray_dir.y * world_trace.y_mult, ray_dir.z));
	vec3 inv_dir = vec3(
			abs(ray_dir_scaled.x) > 1e-6 ? 1.0 / ray_dir_scaled.x : 1e6,
			abs(ray_dir_scaled.y) > 1e-6 ? 1.0 / ray_dir_scaled.y : 1e6,
			abs(ray_dir_scaled.z) > 1e-6 ? 1.0 / ray_dir_scaled.z : 1e6);

	float max_remain = max(ay_frame.max_world_trace_dist - start_t, 0.0);
	float traveled = start_t;
	bool b_hit = false;
	uint hit_cascade = 0u;
	vec3 hit_uvw = vec3(0.0);
	int total_steps = 0;
	int max_steps = int(world_trace.max_steps);

	for (uint c = 0u; c < world_trace.cascade_count && !b_hit && max_remain > 0.05 && total_steps < max_steps; c++) {
		vec3 offset = world_trace.cascade_offset_tocell[c].xyz;
		float to_cell = world_trace.cascade_offset_tocell[c].w;
		vec3 pos = (ray_pos - offset) * to_cell;

		// Keep a 1-voxel safety margin inside cascade bounds
		if (any(lessThan(pos, vec3(0.5))) || any(greaterThanEqual(pos, vec3(world_trace.grid_size - 0.5)))) {
			continue;
		}

		vec3 t0 = -pos * inv_dir;
		vec3 t1 = (vec3(world_trace.grid_size) - pos) * inv_dir;
		vec3 tmax = max(t0, t1);
		float max_advance = min(max_remain * to_cell, min(tmax.x, min(tmax.y, tmax.z)));

		float advance = 0.0;
		while (advance < max_advance && total_steps < max_steps) {
			vec3 cur = pos + ray_dir_scaled * advance;
			vec3 uvw = cur * inv_grid;
			float dist = sample_sdf(c, uvw) * 255.0 - 1.0;
			total_steps++;

			// 0.22 threshold + 0.18 min step prevents tunneling through 1-voxel-thick diagonal slanted roofs
			if (dist < 0.22 && (traveled + advance / to_cell) >= cell0 * 0.55) {
				b_hit = true;
				hit_cascade = c;
				hit_uvw = uvw;
				traveled += advance / to_cell;
				break;
			}
			advance += max(dist * 0.85, 0.18);
		}

		if (!b_hit) {
			float step_world = max_advance / to_cell;
			pos += ray_dir_scaled * max_advance;
			ray_pos = pos / to_cell + offset;
			traveled += step_world;
			max_remain -= step_world;
		}
	}

	vec3 radiance;
	float hit_dist;
	if (b_hit) {
		radiance = sample_aniso_radiance(hit_cascade, hit_uvw, ray_dir);
		radiance = ay_clamp_firefly(radiance, ay_frame.max_ray_intensity);
		if (ay_frame.sky_leaking > 0.001) {
			radiance += sample_sky_fallback(ray_dir) * ay_frame.sky_leaking;
		}
		hit_dist = clamp(traveled, 0.0, ay_frame.max_world_trace_dist);
	} else {
		radiance = sample_sky_fallback(ray_dir);
		hit_dist = ay_frame.max_world_trace_dist;
	}

	if (ay_frame.debug_mode == AY_DEBUG_TRACE_SOURCES) {
		radiance = b_hit ? vec3(0.15, 0.45, 1.0) : vec3(0.1, 0.85, 0.95);
	}

	imageStore(dst_trace_radiance, trace_buf_coord, vec4(radiance, 1.0));
	imageStore(dst_trace_hit, trace_buf_coord, uvec4(ay_encode_probe_ray_hit(hit_dist, b_hit, b_moving, false), 0u, 0u, 0u));
}

#[compute]

#version 450

#VERSION_DEFINES

// Dispatched via DispatchIndirect over compacted unhit rays (64 rays per workgroup).
// Strictly WebGPU-compliant: 15 sampled textures total (<= 16 WebGPU Core minimum), 0 texture arrays, 0 subgroups.
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"
#include "ayionphos_rc_inc.glsl"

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
layout(set = 0, binding = 7, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};
layout(set = 0, binding = 8, std430) restrict readonly buffer RCIndirectionBuf {
	uint pool_idx[];
}
rc_indirection;
layout(set = 0, binding = 9) uniform texture2D rc_radiance_atlas;
layout(set = 0, binding = 10) uniform texture2D rc_depth_atlas;
layout(set = 0, binding = 11) uniform sampler point_sampler;

// Set 1: 3 Live Clipmap Cascades (SDF + Light + Aniso0 + Aniso1 = 12) + Sky Octmap (1) -> 15 total sampled textures (<= 16 WebGPU limit)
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

	// Check if World Radiance Cache has ready probes around this Screen Probe to cap near-field SDF marching
	bool rc_active = ((ay_frame.flags & AY_FLAG_USE_RADIANCE_CACHE) != 0u) && (rc.enabled != 0u);
	uint rc_clip = rc_active ? ay_rc_find_clipmap(rc, probe_world_pos) : AY_RC_CLIPMAPS;
	bool has_rc_probe = false;
	ivec3 rc_base_world = ivec3(0);
	vec3 rc_frac = vec3(0.0);
	if (rc_clip < AY_RC_CLIPMAPS) {
		vec3 fcell = probe_world_pos * rc.clipmap_spacing[rc_clip].y - vec3(rc.clipmap_origin_cell[rc_clip].xyz) - vec3(0.5);
		ivec3 base_local = ivec3(floor(fcell));
		rc_frac = clamp(fcell - vec3(base_local), vec3(0.0), vec3(1.0));
		rc_base_world = rc.clipmap_origin_cell[rc_clip].xyz + base_local;
		for (int dz = 0; dz < 2 && !has_rc_probe; dz++) {
			for (int dy = 0; dy < 2 && !has_rc_probe; dy++) {
				for (int dx = 0; dx < 2 && !has_rc_probe; dx++) {
					ivec3 wc = rc_base_world + ivec3(dx, dy, dz);
					if (ay_rc_world_cell_in_clipmap(rc, rc_clip, wc)) {
						if (ay_rc_is_probe_ready(rc_indirection.pool_idx[ay_rc_toroidal_cell_index(rc_clip, wc)])) {
							has_rc_probe = true;
						}
					}
				}
			}
		}
	}

	float trace_cutoff = has_rc_probe ? min(ay_frame.max_world_trace_dist, rc.clipmap_spacing[rc_clip].z) : ay_frame.max_world_trace_dist;
	float max_remain = max(trace_cutoff - start_t, 0.0);
	float traveled = start_t;
	bool b_hit = false;
	uint hit_cascade = 0u;
	vec3 hit_uvw = vec3(0.0);
	uint last_cascade = 0u;
	vec3 last_uvw = vec3(0.5);
	float last_dist = 10.0;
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
			last_cascade = c;
			last_uvw = uvw;
			last_dist = dist;

			// 0.22 threshold + tight 0.18 min step within 2m prevents tunneling through thin slanted roofs;
			// relax min step beyond 2m so long interior rays never exhaust max_steps and leak sky.
			float cur_traveled = traveled + advance / to_cell;
			if (dist < 0.22 && cur_traveled >= cell0 * 0.55) {
				b_hit = true;
				hit_cascade = c;
				hit_uvw = uvw;
				traveled = cur_traveled;
				break;
			}
			float min_step = (cur_traveled < 2.0) ? 0.18 : 0.45;
			advance += max(dist * 0.90, min_step);
		}

		if (!b_hit) {
			float step_world = max_advance / to_cell;
			pos += ray_dir_scaled * max_advance;
			ray_pos = pos / to_cell + offset;
			traveled += step_world;
			max_remain -= step_world;
		}
	}

	// Never falsely treat a grazing step-limit timeout inside an enclosed room as outdoor sky!
	if (!b_hit && total_steps >= max_steps && last_dist < 1.5) {
		b_hit = true;
		hit_cascade = last_cascade;
		hit_uvw = last_uvw;
	}

	vec3 radiance;
	float hit_dist;
	bool b_reached_rc = false;
	float rc_sky_vis = 0.0;

	if (b_hit) {
		radiance = sample_aniso_radiance(hit_cascade, hit_uvw, ray_dir);
		radiance = ay_clamp_firefly(radiance, ay_frame.max_ray_intensity);
		if (ay_frame.sky_leaking > 0.001) {
			radiance += sample_sky_fallback(ray_dir) * ay_frame.sky_leaking;
		}
		hit_dist = clamp(traveled, 0.0, ay_frame.max_world_trace_dist);
	} else if (has_rc_probe) {
		// Trilinear + Sphere Parallax lookup into World Radiance Cache
		vec4 rc_accum = vec4(0.0);
		float dist_accum = 0.0;
		float w_sum = 0.0;
		float rc_spacing = rc.clipmap_spacing[rc_clip].x;

		for (int dz = 0; dz < 2; dz++) {
			for (int dy = 0; dy < 2; dy++) {
				for (int dx = 0; dx < 2; dx++) {
					ivec3 wc = rc_base_world + ivec3(dx, dy, dz);
					if (!ay_rc_world_cell_in_clipmap(rc, rc_clip, wc)) {
						continue;
					}
					uint raw = rc_indirection.pool_idx[ay_rc_toroidal_cell_index(rc_clip, wc)];
					if (!ay_rc_is_probe_ready(raw)) {
						continue;
					}
					float tw = ((dx == 0) ? (1.0 - rc_frac.x) : rc_frac.x) *
							((dy == 0) ? (1.0 - rc_frac.y) : rc_frac.y) *
							((dz == 0) ? (1.0 - rc_frac.z) : rc_frac.z);
					tw = max(tw, 1e-4);

					vec3 rc_pos = ay_rc_cell_world_pos(rc, rc_clip, wc);
					ivec2 depth_px = ay_rc_probe_depth_texel(raw, ray_dir);
					float approx_hit_dist = max(texelFetch(sampler2D(rc_depth_atlas, point_sampler), depth_px, 0).r, rc_spacing * 0.5);
					vec3 hit_pt_est = probe_world_pos + ray_dir * approx_hit_dist;
					vec3 parallax_vec = hit_pt_est - rc_pos;
					float plen = length(parallax_vec);
					vec3 sample_dir = (plen > 1e-3) ? (parallax_vec / plen) : ray_dir;

					vec2 rc_uv = ay_rc_probe_oct_border_uv(raw, sample_dir);
					vec4 rc_val = textureLod(sampler2D(rc_radiance_atlas, linear_sampler), rc_uv, 0.0);

					// Strictly reject probes sitting behind the surface plane (e.g. outside an enclosed wall) to prevent sky/light leaking
					float plane_bias = dot(rc_pos - probe_world_pos, probe_normal);
					float normal_w = max(smoothstep(-0.02, 0.12, plane_bias), 0.0001);
					float w = tw * normal_w;

					rc_accum += rc_val * w;
					dist_accum += approx_hit_dist * w;
					w_sum += w;
				}
			}
		}

		if (w_sum > 1e-5) {
			rc_accum /= w_sum;
			rc_sky_vis = clamp(rc_accum.a, 0.0, 1.0);
			radiance = rc_accum.rgb + sample_sky_fallback(ray_dir) * rc_sky_vis;
			radiance = ay_clamp_firefly(radiance, ay_frame.max_ray_intensity);
			hit_dist = clamp(dist_accum / w_sum, trace_cutoff, ay_frame.max_world_trace_dist);
			b_reached_rc = true;
			b_hit = (rc_sky_vis < 0.5);
		} else {
			radiance = sample_sky_fallback(ray_dir);
			hit_dist = ay_frame.max_world_trace_dist;
		}
	} else {
		radiance = sample_sky_fallback(ray_dir);
		hit_dist = ay_frame.max_world_trace_dist;
	}

	if (ay_frame.debug_mode == AY_DEBUG_TRACE_SOURCES) {
		if (b_reached_rc) {
			radiance = mix(vec3(1.0, 0.9, 0.15), vec3(0.1, 0.85, 0.95), rc_sky_vis);
		} else {
			radiance = b_hit ? vec3(0.15, 0.45, 1.0) : vec3(0.1, 0.85, 0.95);
		}
	}

	imageStore(dst_trace_radiance, trace_buf_coord, vec4(radiance, 1.0));
	imageStore(dst_trace_hit, trace_buf_coord, uvec4(ay_encode_probe_ray_hit(hit_dist, b_hit, b_moving, b_reached_rc), 0u, 0u, 0u));
}

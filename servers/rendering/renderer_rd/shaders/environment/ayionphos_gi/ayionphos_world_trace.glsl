#[compute]

#version 450

#VERSION_DEFINES

// Dispatched via DispatchIndirect over compacted unhit rays (64 rays per workgroup).
// Strictly WebGPU-compliant: 15 sampled textures total (<= 16 WebGPU Core minimum), 0 texture arrays, 0 subgroups.
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"
#ifdef AY_RAY_STATS
layout(set = 2, binding = 0, std430) restrict buffer AyRayStats {
	uint values[];
}
ay_stats;
bool ay_stats_capture() {
	return (ay_frame.flags & 0x80000000u) != 0u;
}
#endif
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
layout(set = 0, binding = 10) uniform texture2D rc_hit_dist_atlas;
layout(set = 0, binding = 11) uniform sampler point_sampler;
layout(set = 0, binding = 12, std430) restrict readonly buffer RCProbeMetaBuf {
	AyRCProbeMeta meta[];
}
rc_meta;
#ifdef MODE_HYBRID_INDEXED
layout(set = 0, binding = 13, std430) restrict readonly buffer HybridMissIndicesBuf {
	uint indices[];
}
hybrid_miss_indices;
#endif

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

vec3 sample_sky_fallback(vec3 p_dir, float p_mip) {
	if ((ay_frame.flags & AY_FLAG_HAS_SKY_RADIANCE) != 0u) {
		vec2 oct_uv = ay_unit_vec_to_oct(normalize(p_dir));
#ifdef USE_RADIANCE_OCTMAP_ARRAY
		vec3 sky = textureLod(sampler2DArray(sky_irradiance, linear_sampler_mipmaps), vec3(oct_uv, 0.0), p_mip).rgb;
#else
		vec3 sky = textureLod(sampler2D(sky_irradiance, linear_sampler_mipmaps), oct_uv, p_mip).rgb;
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
	// Keep unsigned SDF gradient in incoming ray hemisphere so mix(hit_normal, -ray_dir) never cancels to 0/NaN
	if (dot(hit_normal, -p_ray_dir) < 0.0) {
		hit_normal = -hit_normal;
	}
	// Strongly bias evaluation normal toward -ray_dir so thin slanted roofs/walls always sample their interior face
	vec3 eval_sum = mix(hit_normal, -p_ray_dir, 0.55);
	float eval_len = length(eval_sum);
	vec3 eval_n = (eval_len > 1e-4) ? (eval_sum / eval_len) : (-p_ray_dir);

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

float rc_receiver_visibility(vec3 p_receiver, vec3 p_probe_pos) {
	vec3 pt = mix(p_receiver, p_probe_pos, 0.5);
	vec3 midpoint = vec3(pt.x, pt.y * world_trace.y_mult, pt.z);
	for (uint c = 0u; c < world_trace.cascade_count; c++) {
		vec4 cascade = world_trace.cascade_offset_tocell[c];
		vec3 grid_pos = (midpoint - cascade.xyz) * cascade.w;
		if (all(greaterThanEqual(grid_pos, vec3(0.5))) && all(lessThan(grid_pos, vec3(world_trace.grid_size - 0.5)))) {
			float sdf = sample_sdf(c, grid_pos / world_trace.grid_size) * 255.0 - 1.0;
			return smoothstep(-0.25, 0.35, sdf);
		}
	}
	return 1.0;
}

#include "ayionphos_rc_trace_inc.glsl"

void main() {
	uint idx = gl_GlobalInvocationID.x;
	uint total_rays = min(compact_count.count, compact_count.max_rays);
	if (idx >= total_rays) {
		return;
	}

#ifdef MODE_HYBRID_INDEXED
	uint ray_idx = hybrid_miss_indices.indices[idx];
	AyCompactedRay entry = compacted_rays.rays[ray_idx];
#else
	AyCompactedRay entry = compacted_rays.rays[idx];
#endif
	vec3 probe_world_pos = entry.origin_dist.xyz;
	float last_vis_dist = entry.origin_dist.w;
	vec3 ray_dir = normalize(entry.dir_packed.xyz);
	uint packed_coord = floatBitsToUint(entry.dir_packed.w);
	ivec2 trace_buf_coord = ivec2(int(packed_coord & 0xFFFFu), int((packed_coord >> 16u) & 0xFFFFu));
	vec3 probe_normal = entry.normal_meta.xyz;
	uint meta_flags = floatBitsToUint(entry.normal_meta.w);
	bool b_moving = (meta_flags & 1u) != 0u;
	bool b_skip_rc = (meta_flags & 2u) != 0u;
	float sky_mip = b_skip_rc ? 0.0 : 2.0;

	float inv_grid = 1.0 / world_trace.grid_size;
	float cell0 = 1.0 / max(world_trace.cascade_offset_tocell[0].w, 1e-4);

	// At grazing angles the ray barely moves away from its own surface. At normal
	// incidence let the forward step supply part of the bias to avoid skipping thin walls.
	float incidence = clamp(dot(probe_normal, ray_dir), 0.0, 1.0);
	float normal_bias = b_skip_rc ? 1.15 : 0.75 - 0.30 * incidence;
	float start_t = max(cell0 * (b_skip_rc ? 0.50 : 0.30), last_vis_dist - cell0 * 4.0);
	vec3 origin_world = probe_world_pos + probe_normal * (cell0 * normal_bias);
	vec3 start_pos = origin_world + ray_dir * start_t;

	vec3 ray_pos = vec3(start_pos.x, start_pos.y * world_trace.y_mult, start_pos.z);
	vec3 scaled_direction = vec3(ray_dir.x, ray_dir.y * world_trace.y_mult, ray_dir.z);
	float ray_scale = length(scaled_direction);
	vec3 ray_dir_scaled = scaled_direction / ray_scale;
	vec3 inv_dir = vec3(
			abs(ray_dir_scaled.x) > 1e-6 ? 1.0 / ray_dir_scaled.x : 1e6,
			abs(ray_dir_scaled.y) > 1e-6 ? 1.0 / ray_dir_scaled.y : 1e6,
			abs(ray_dir_scaled.z) > 1e-6 ? 1.0 / ray_dir_scaled.z : 1e6);

	AyRCCoverage coverage;
	bool can_sample_rc = !b_skip_rc && ((ay_frame.flags & AY_FLAG_USE_RADIANCE_CACHE) != 0u) && (rc.enabled != 0u);
	if (can_sample_rc) {
		float dither = ay_hash22(uvec2(trace_buf_coord), ay_frame.frame_index & 15u).x;
		can_sample_rc = get_rc_coverage(probe_world_pos, dither, coverage);
	}
	bool b_reached_rc = false;
	vec4 rc_value;
	float rc_distance;
#ifdef AY_RAY_STATS
	bool stats_rc_attempt = false;
#endif
	float max_remain = max(ay_frame.max_world_trace_dist - start_t, 0.0);
	float traveled = start_t;
	bool b_hit = false;
	bool incomplete_trace = false;
	// Like UE's GlobalDistanceFieldUtils.ush, track clearance to limit expansion near the receiver.
	float max_sdf_seen = (start_t >= cell0 * 0.85) ? 1.0 : 0.0;
	uint hit_cascade = 0u;
	vec3 hit_uvw = vec3(0.0);
	uint last_cascade = 0u;
	vec3 last_uvw = vec3(0.5);
	float last_dist = 10.0;
	int total_steps = 0;
	int max_steps = int(world_trace.max_steps);

	for (uint c = 0u; c < world_trace.cascade_count && !b_hit && !b_reached_rc && max_remain > 0.05 && total_steps < max_steps; c++) {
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
		float max_advance = min(max_remain * (to_cell * ray_scale), min(tmax.x, min(tmax.y, tmax.z)));

		// UE 5.9 LumenReflectionTracing.usf (L747): dither SDF step factor on near-mirror rays to break up stepping bands
		float step_factor = 0.90;
		if (b_skip_rc) {
			vec2 nc = vec2(trace_buf_coord) + float(ay_frame.frame_index & 7u) * vec2(5.588238, 5.588238);
			float ign = fract(52.9829189 * fract(dot(nc, vec2(0.06711056, 0.00583715))));
			step_factor = 0.88 * mix(0.92, 1.0 / 0.92, ign);
		}

		float advance = 0.0;
		float prev_advance = 0.0;
		bool has_prev_adv = false;
		while (advance < max_advance && total_steps < max_steps) {
			vec3 cur = pos + ray_dir_scaled * advance;
			vec3 uvw = cur * inv_grid;
			float dist = sample_sdf(c, uvw) * 255.0 - 1.0;
			total_steps++;
			last_cascade = c;
			last_uvw = uvw;
			last_dist = dist;

			float cur_traveled = traveled + advance / (to_cell * ray_scale);
			max_sdf_seen = max(max_sdf_seen, dist);
			// UE 5.9 LumenReflectionTracing.usf (L743): bExpandSurfaceUsingRayTimeInsteadOfMaxDistance = false.
			// Require escaping the starting surface's voxel staircase into open air before triggering a hit.
			// Ramp up to half a voxel for diffuse rays after leaving the receiver.
			float expand_dist = b_skip_rc ? 0.25 : mix(0.25, 0.50, smoothstep(0.5, 2.0, cur_traveled * to_cell));
			float expand_time = b_skip_rc ? max_sdf_seen : max(max_sdf_seen, max(cur_traveled * to_cell - 1.5, 0.0));
			float expand_amount = expand_dist * clamp(expand_time / (2.0 * expand_dist), 0.0, 1.0);
			bool cleared_start = max_sdf_seen >= 0.45 || cur_traveled >= cell0 * (b_skip_rc ? 3.0 : 1.5);

			if (dist < expand_amount && cur_traveled >= cell0 * 0.40 && cleared_start) {
				b_hit = true;
				hit_cascade = c;
				float lo_a = has_prev_adv ? prev_advance : max(advance - 0.5, 0.0);
				float hi_a = advance;
				for (int ref_i = 0; ref_i < 2; ref_i++) {
					float mid_a = 0.5 * (lo_a + hi_a);
					vec3 mid_uvw = (pos + ray_dir_scaled * mid_a) * inv_grid;
					float mid_d = sample_sdf(c, mid_uvw) * 255.0 - 1.0;
					if (mid_d < expand_amount) {
						hi_a = mid_a;
					} else {
						lo_a = mid_a;
					}
				}
				hit_uvw = (pos + ray_dir_scaled * hi_a) * inv_grid;
				traveled = max(traveled + hi_a / (to_cell * ray_scale), 0.0);
				break;
			}
			if (can_sample_rc && cur_traveled >= coverage.handoff_distance) {
				can_sample_rc = false;
#ifdef AY_RAY_STATS
				stats_rc_attempt = true;
#endif
				b_reached_rc = sample_rc(coverage, probe_world_pos, origin_world, probe_normal, ray_dir, cell0 * 0.65, rc_value, rc_distance);
				if (b_reached_rc) {
					break;
				}
			}
			prev_advance = advance;
			has_prev_adv = true;
			float min_step = b_skip_rc ? 0.20 : ((cur_traveled < 2.0) ? 0.18 : 0.42);
			advance += max(dist * step_factor, min_step);
		}

		if (!b_skip_rc && !b_hit && !b_reached_rc && total_steps >= max_steps && advance < max_advance) {
			// The untested part of this cascade cannot establish sky visibility.
			incomplete_trace = true;
			traveled += prev_advance / (to_cell * ray_scale);
			break;
		}
		if (!b_hit && !b_reached_rc) {
			float step_world = max_advance / (to_cell * ray_scale);
			pos += ray_dir_scaled * max_advance;
			ray_pos = pos / to_cell + offset;
			traveled += step_world;
			max_remain -= step_world;
		}
	}

	// Never falsely treat a grazing step-limit timeout inside an enclosed room as outdoor sky!
	if (!b_hit && !b_reached_rc && (incomplete_trace || (b_skip_rc && total_steps >= max_steps)) && last_dist < 1.5) {
		b_hit = true;
		hit_cascade = last_cascade;
		hit_uvw = last_uvw;
	}

	// A ray that finished marching the live cascades may still use the cache outside them.
	if (!b_hit && can_sample_rc && total_steps < max_steps) {
#ifdef AY_RAY_STATS
		stats_rc_attempt = true;
#endif
		b_reached_rc = sample_rc(coverage, probe_world_pos, origin_world, probe_normal, ray_dir, cell0 * 0.65, rc_value, rc_distance);
	}

#ifdef AY_RAY_STATS
	if (ay_stats_capture()) {
		atomicAdd(ay_stats.values[14], 1u);
		uint outcome_slot = b_hit ? 15u : (b_reached_rc ? 16u : 17u);
		atomicAdd(ay_stats.values[outcome_slot], 1u);
		if (stats_rc_attempt) {
			atomicAdd(ay_stats.values[18], 1u);
		}
		if (b_reached_rc) {
			atomicAdd(ay_stats.values[19], 1u);
		}
		if (total_steps >= max_steps) {
			atomicAdd(ay_stats.values[20], 1u);
		}
		atomicAdd(ay_stats.values[21], uint(total_steps));
	}
#endif

	vec3 radiance;
	float hit_dist;
	float rc_sky_vis = 0.0;

	if (b_hit) {
		radiance = sample_aniso_radiance(hit_cascade, hit_uvw, ray_dir);
		radiance = ay_clamp_firefly(radiance, ay_frame.max_ray_intensity);
		if (ay_frame.sky_leaking > 0.001) {
			radiance += sample_sky_fallback(ray_dir, sky_mip) * ay_frame.sky_leaking;
		}
		hit_dist = clamp(traveled, 0.0, ay_frame.max_world_trace_dist);
	} else if (b_reached_rc) {
		rc_sky_vis = clamp(rc_value.a, 0.0, 1.0);
		radiance = ay_clamp_firefly(rc_value.rgb + sample_sky_fallback(ray_dir, sky_mip) * rc_sky_vis, ay_frame.max_ray_intensity);
		hit_dist = rc_distance;
		b_hit = rc_sky_vis < 0.5;
	} else {
		float visibility = incomplete_trace ? smoothstep(1.5, 4.0, last_dist) : 1.0;
		radiance = sample_sky_fallback(ray_dir, sky_mip) * visibility;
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

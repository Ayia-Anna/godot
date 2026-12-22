#[compute]

#version 450

#VERSION_DEFINES

// Tier 2 Semi-Baked Sparse 4x4x4 Brick SDF World Trace (Dispatched via DispatchIndirect).
// Two clean WebGPU-compliant modes:
//   - MODE_FINAL (SEMI_BAKED): Traces Tier 2 Brick SDF -> World Radiance Cache -> Sky (9 sampled textures <= 16).
//   - MODE_HYBRID_PREPASS (HYBRID): Traces Tier 2 Brick SDF only (6 sampled textures <= 16);
//     hits write Green-sourced crisp radiance & b_hit=true, misses leave b_hit=false for Tier 1 fallback!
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
#include "ayionphos_baked_inc.glsl"

struct AyCompactedRay {
	vec4 origin_dist; // xyz = probe_world_pos, w = last_visible_dist
	vec4 dir_packed; // xyz = ray_dir, w = uintBitsToFloat((trace_x & 0xFFFF) | ((trace_y & 0xFFFF) << 16))
	vec4 normal_meta; // xyz = probe_world_normal, w = uintBitsToFloat(is_moving ? 1u : 0u)
};

layout(set = 0, binding = 1, std140) uniform BakedVolumeUBO {
	AyBakedVolumeData vol;
};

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

layout(set = 0, binding = 4, std430) restrict readonly buffer BakedIndirectionBuf {
	uint brick_ids[];
}
brick_indirection;

layout(set = 0, binding = 5) uniform sampler linear_sampler;
layout(rgba16f, set = 0, binding = 6) uniform restrict writeonly image2D dst_trace_radiance;
layout(r32ui, set = 0, binding = 7) uniform restrict writeonly uimage2D dst_trace_hit;

#ifndef MODE_HYBRID_PREPASS
layout(set = 0, binding = 8, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};
layout(set = 0, binding = 9, std430) restrict readonly buffer RCIndirectionBuf {
	uint pool_idx[];
}
rc_indirection;
layout(set = 0, binding = 10) uniform texture2D rc_radiance_atlas;
layout(set = 0, binding = 11) uniform texture2D rc_hit_dist_atlas;
layout(set = 0, binding = 12) uniform sampler point_sampler;
layout(set = 0, binding = 13, std430) restrict readonly buffer RCProbeMetaBuf {
	AyRCProbeMeta meta[];
}
rc_meta;
#else
layout(set = 0, binding = 8, std430) restrict buffer HybridMissCountBuf {
	uint count;
	uint max_rays;
	uint pad0;
	uint pad1;
}
hybrid_miss_count;
layout(set = 0, binding = 9, std430) restrict writeonly buffer HybridMissIndicesBuf {
	uint indices[];
}
hybrid_miss_indices;
layout(set = 0, binding = 10, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};
layout(set = 0, binding = 11, std430) restrict readonly buffer RCIndirectionBuf {
	uint pool_idx[];
}
rc_indirection;
layout(set = 0, binding = 12) uniform texture2D rc_radiance_atlas;

shared uint s_miss_flags[64];
shared uint s_miss_count;
shared uint s_miss_base;
#endif

// Set 1: Tier 2 Sparse Brick Atlases (6 sampled textures) + Sky in MODE_FINAL (total <= 9 / 16!)
layout(set = 1, binding = 0) uniform texture3D baked_coarse_sdf;
layout(set = 1, binding = 1) uniform texture3D baked_sdf_atlas;
layout(set = 1, binding = 2) uniform texture3D baked_light_atlas;
layout(set = 1, binding = 3) uniform texture3D baked_aniso0_atlas;
layout(set = 1, binding = 4) uniform texture3D baked_aniso1_atlas;

#ifndef MODE_HYBRID_PREPASS
#ifdef USE_RADIANCE_OCTMAP_ARRAY
layout(set = 1, binding = 5) uniform texture2DArray sky_irradiance;
#else
layout(set = 1, binding = 5) uniform texture2D sky_irradiance;
#endif
layout(set = 1, binding = 6) uniform sampler linear_mipmap_sampler;

vec3 sample_sky_fallback(vec3 p_dir, float p_mip) {
	if ((ay_frame.flags & AY_FLAG_HAS_SKY_RADIANCE) != 0u) {
		vec2 oct_uv = ay_unit_vec_to_oct(normalize(p_dir));
#ifdef USE_RADIANCE_OCTMAP_ARRAY
		vec3 sky = textureLod(sampler2DArray(sky_irradiance, linear_mipmap_sampler), vec3(oct_uv, 0.0), p_mip).rgb;
#else
		vec3 sky = textureLod(sampler2D(sky_irradiance, linear_mipmap_sampler), oct_uv, p_mip).rgb;
#endif
		return sky * ay_frame.sky_color_energy.a;
	}
	return ay_frame.sky_color_energy.rgb * ay_frame.sky_color_energy.a;
}
#endif

#include "ayionphos_baked_gradient_inc.glsl"

layout(set = 1, binding = 7) uniform texture3D bounce_material;

vec3 sample_dynamic_bounce(vec3 grid_pos, vec3 normal, vec3 uvw, vec3 receiver, ivec2 ray_coord);

vec3 sample_baked_aniso_radiance(uint p_bid, vec3 p_grid_pos, ivec3 p_bcell, vec3 p_local_ray_dir, vec3 p_receiver, ivec2 ray_coord) {
	vec3 uvw = ay_baked_voxel_to_atlas_uvw(vol, p_bid, p_grid_pos, p_bcell);

	vec3 grad = ay_baked_sdf_gradient(p_grid_pos, 0.75);
	float glen = length(grad);
	vec3 hit_normal = (glen > 1e-4) ? (grad / glen) : (-p_local_ray_dir);
	// Unsigned narrow-band SDF flips gradient sign if a hit lands across d=0; keep normal in incoming hemisphere
	// so mix(hit_normal, -ray_dir, 0.5) never cancels to zero/NaN and creates concentric black bands.
	if (dot(hit_normal, -p_local_ray_dir) < 0.0) {
		hit_normal = -hit_normal;
	}
	vec3 eval_sum = mix(hit_normal, -p_local_ray_dir, 0.50);
	float eval_len = length(eval_sum);
	vec3 eval_n = (eval_len > 1e-4) ? (eval_sum / eval_len) : (-p_local_ray_dir);

	vec4 hit_light = textureLod(sampler3D(baked_light_atlas, linear_sampler), uvw, 0.0);
	vec4 aniso0 = textureLod(sampler3D(baked_aniso0_atlas, linear_sampler), uvw, 0.0);
	vec2 aniso1 = textureLod(sampler3D(baked_aniso1_atlas, linear_sampler), uvw, 0.0).rg;

	// If the front-side hit landed slightly outside the 1-voxel dilation shell, step 0.5 voxels inward toward the surface
	if (hit_light.a < 0.05) {
		vec3 nudge_gpos = clamp(p_grid_pos + p_local_ray_dir * 0.5, vec3(0.0), vec3(vol.grid_size.xyz) - vec3(1e-3));
		ivec3 nudge_bcell = ay_baked_grid_to_brick_cell(vol, nudge_gpos);
		uint nudge_bid = brick_indirection.brick_ids[ay_baked_brick_linear_index(vol, nudge_bcell)];
		if (nudge_bid != AY_BAKED_INVALID_BRICK) {
			vec3 nudge_uvw = ay_baked_voxel_to_atlas_uvw(vol, nudge_bid, nudge_gpos, nudge_bcell);
			vec4 nl = textureLod(sampler3D(baked_light_atlas, linear_sampler), nudge_uvw, 0.0);
			if (nl.a > hit_light.a) {
				uvw = nudge_uvw;
				hit_light = nl;
				aniso0 = textureLod(sampler3D(baked_aniso0_atlas, linear_sampler), nudge_uvw, 0.0);
				aniso1 = textureLod(sampler3D(baked_aniso1_atlas, linear_sampler), nudge_uvw, 0.0).rg;
			}
		}
	}

	// Normalize both light and directional weights by trilinear surface coverage (alpha) to prevent cov^2 air-bleed darkening
	float cov = hit_light.a;
	if (cov <= 1e-4) {
		return vec3(0.0);
	}
	float inv_cov = 1.0 / cov;
	vec3 pos_w = max(eval_n, vec3(0.0));
	vec3 neg_w = max(-eval_n, vec3(0.0));
	float aniso_w = clamp((dot(pos_w, aniso0.rgb) + dot(neg_w, vec3(aniso0.a, aniso1.rg))) * inv_cov, 0.0, 1.0);
	vec3 result = (hit_light.rgb * inv_cov) * aniso_w;
	if (vol.emitters[0].center_count.w > 0.0 && ay_frame.bounce_feedback > 0.001 && glen > 1e-4) {
		result += sample_dynamic_bounce(p_grid_pos, hit_normal, uvw, p_receiver, ray_coord);
	}
	return result;
}

#ifndef MODE_HYBRID_PREPASS
float rc_receiver_visibility(vec3 p_receiver, vec3 p_probe_pos) {
	vec3 midpoint = (vol.world_to_volume * vec4(mix(p_receiver, p_probe_pos, 0.5), 1.0)).xyz;
	vec3 grid_pos = (midpoint - vol.local_min_voxel.xyz) * vol.local_max_inv_voxel.w;
	if (all(greaterThanEqual(grid_pos, vec3(0.0))) && all(lessThan(grid_pos, vec3(vol.grid_size.xyz)))) {
		ivec3 cell = ay_baked_grid_to_brick_cell(vol, grid_pos);
		uint brick = brick_indirection.brick_ids[ay_baked_brick_linear_index(vol, cell)];
		if (brick != AY_BAKED_INVALID_BRICK) {
			vec3 uvw = ay_baked_voxel_to_atlas_uvw(vol, brick, grid_pos, cell);
			float sdf = ay_baked_decode_sdf(textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw, 0.0).r);
			return smoothstep(-0.25, 0.35, sdf);
		}
	}
	return 1.0;
}

#include "ayionphos_rc_trace_inc.glsl"
#endif

layout(set = 0, binding = 14, std430) restrict readonly buffer DynamicVoxelBuffer {
	uint words[];
} dynamic_grid;

// Traverse only the occupied bounds and stop at the nearest baked surface.
// Grid distances stay in volume-local units even for non-cubic volumes.
bool trace_dynamic(vec3 origin, vec3 dir, vec3 inv_dir, float start, inout float limit, out uint hit_value, out ivec3 hit_cell) {
	const int dim = 48;
	vec3 cell_size = (vol.local_max_inv_voxel.xyz - vol.local_min_voxel.xyz) / float(dim);
	ivec3 low = ay_baked_unpack_xyz10(dynamic_grid.words[0]);
	ivec3 high = ay_baked_unpack_xyz10(dynamic_grid.words[1]);
	float entry;
	float exit_t;
	if (!ay_baked_intersect_aabb(origin, inv_dir, vol.local_min_voxel.xyz + vec3(low) * cell_size,
			vol.local_min_voxel.xyz + vec3(high + 1) * cell_size, entry, exit_t)) {
		return false;
	}
	float t = max(start, entry);
	float end_t = min(limit, exit_t);
	vec3 grid_origin = (origin - vol.local_min_voxel.xyz) / cell_size;
	ivec3 cell = clamp(ivec3(floor(grid_origin + dir * t / cell_size)), low, high);
	ivec3 step_dir = ivec3(sign(dir));
	vec3 next_t = (vec3(cell + max(step_dir, ivec3(0))) - grid_origin) * cell_size * inv_dir;
	next_t = mix(next_t, vec3(1e20), lessThan(abs(dir), vec3(1e-6)));
	vec3 delta = cell_size * abs(inv_dir);
	for (int i = 0; i < 3 * dim && t < end_t; i++) {
		uint value = dynamic_grid.words[2 + cell.x + dim * (cell.y + dim * cell.z)];
		if (value != 0u) {
			limit = t;
			hit_cell = cell;
			hit_value = value;
			return true;
		}
		t = min(next_t.x, min(next_t.y, next_t.z));
		ivec3 advance = ivec3(lessThanEqual(next_t, vec3(t)));
		cell += advance * step_dir;
		if (any(lessThan(cell, low)) || any(greaterThan(cell, high))) {
			break;
		}
		next_t += vec3(advance) * delta;
	}
	return false;
}

#include "ayionphos_dynamic_bounce_inc.glsl"

vec3 eval_dynamic_hit_radiance(uint p_value, vec3 p_hit_world_pos, vec3 p_ray_dir) {
	if (!ay_baked_dyn_is_diffuse(p_value)) {
		return ay_baked_decode_rgbe9995(p_value);
	}
	vec3 dyn_alb = ay_baked_unpack_rgb8(p_value);
	if (dot(dyn_alb, vec3(1.0)) <= 1e-4) {
		return vec3(0.0);
	}
	vec3 irr = vec3(0.0);
	if (((ay_frame.flags & AY_FLAG_USE_RADIANCE_CACHE) != 0u) && (rc.enabled != 0u)) {
		uint c = ay_rc_find_clipmap(rc, p_hit_world_pos);
		if (c < AY_RC_CLIPMAPS) {
			ivec3 wc = ivec3(floor(p_hit_world_pos * rc.clipmap_spacing[c].y));
			uint raw = rc_indirection.pool_idx[ay_rc_toroidal_cell_index(c, wc)];
			if (ay_rc_is_probe_ready(raw)) {
				vec2 uv = ay_rc_probe_oct_border_uv(raw, -p_ray_dir);
				vec4 rv = textureLod(sampler2D(rc_radiance_atlas, linear_sampler), uv, 0.0);
				irr = rv.rgb * rc.prev_exposure_to_current * (ay_frame.bounce_feedback * AY_INV_PI * 0.35);
			}
		}
	}
	return dyn_alb * irr;
}

void main() {
	uint idx = gl_GlobalInvocationID.x;
	uint total_rays = min(compact_count.count, compact_count.max_rays);
#ifdef MODE_HYBRID_PREPASS
	bool active_ray = idx < total_rays;
	bool is_miss = false;
	if (active_ray) {
#else
	if (idx >= total_rays) {
		return;
	}
#endif

	AyCompactedRay entry = compacted_rays.rays[idx];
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

	float vox_size = vol.local_min_voxel.w;
	float inv_vox = vol.local_max_inv_voxel.w;

	// UE 5.9 LumenReflectionTracing.usf (L726, L740): bias ray origin out of starting surface's voxel staircase
	// (especially tilted metallic mirrors whose baked albedo is black!) and pull back 4 voxels from screen-trace handoff.
	float start_t = max(vox_size * (b_skip_rc ? 0.50 : 0.35), last_vis_dist - vox_size * 4.0);
	vec3 origin_world = probe_world_pos + probe_normal * (vox_size * (b_skip_rc ? 1.15 : 0.75));

	vec3 local_origin = (vol.world_to_volume * vec4(origin_world, 1.0)).xyz;
	vec3 local_dir = normalize(mat3(vol.world_to_volume) * ray_dir);
	vec3 inv_local_dir = vec3(
			abs(local_dir.x) > 1e-6 ? 1.0 / local_dir.x : 1e6,
			abs(local_dir.y) > 1e-6 ? 1.0 / local_dir.y : 1e6,
			abs(local_dir.z) > 1e-6 ? 1.0 / local_dir.z : 1e6);

	// Check occupied cells once. For candidates beyond the cache handoff
	// keep marching the static SDF, so a nearer wall always wins.
	float dynamic_limit = ay_frame.max_world_trace_dist;
	uint dynamic_word = 0u;
	bool has_candidate = false;
	if ((vol.brick_grid_size.w & 2) != 0) {
		ivec3 dynamic_cell;
		has_candidate = trace_dynamic(local_origin, local_dir, inv_local_dir, start_t, dynamic_limit, dynamic_word, dynamic_cell);
	}

#ifndef MODE_HYBRID_PREPASS
	AyRCCoverage coverage;
	bool can_sample_rc = !has_candidate && !b_skip_rc && ((ay_frame.flags & AY_FLAG_USE_RADIANCE_CACHE) != 0u) && (rc.enabled != 0u);
	if (can_sample_rc) {
		float dither = ay_hash22(uvec2(trace_buf_coord), ay_frame.frame_index & 15u).x;
		can_sample_rc = get_rc_coverage(probe_world_pos, dither, coverage);
	}
	bool b_reached_rc = false;
	vec4 rc_value;
	float rc_distance;
#endif

#ifdef AY_RAY_STATS
	uint stats_steps = 0u;
	uint stats_empty = 0u;
	uint stats_fine = 0u;
	bool stats_rc_attempt = false;
	bool stats_limit = false;
#endif
	float t_enter = 0.0;
	float t_exit = 0.0;
	bool b_hit = false;
	bool b_timed_out = false;
	float tested_t = ay_frame.max_world_trace_dist;
	float hit_t = ay_frame.max_world_trace_dist;
	uint hit_bid = AY_BAKED_INVALID_BRICK;
	vec3 hit_gpos = vec3(0.0);
	ivec3 hit_bcell = ivec3(0);

	if (vol.brick_grid_size.w != 0 && ay_baked_intersect_aabb(local_origin, inv_local_dir, vol.local_min_voxel.xyz, vol.local_max_inv_voxel.xyz, t_enter, t_exit)) {
		float t_cur = max(t_enter, start_t);
		float t_end = min(t_exit, ay_frame.max_world_trace_dist);

		vec3 grid_f = vec3(vol.grid_size.xyz);
		vec3 inv_brick_grid = 1.0 / vec3(vol.brick_grid_size.xyz);

		int steps = 0;
		int max_steps = b_skip_rc ? 112 : 64;
		float max_sdf_seen = (t_cur >= vox_size * 0.85) ? 1.0 : 0.0;
		float prev_t = t_cur;
		bool has_prev = false;
		float last_d = 10.0;
		uint last_bid = AY_BAKED_INVALID_BRICK;
		vec3 last_gpos = vec3(0.0);
		ivec3 last_bcell = ivec3(0);

		// UE 5.9 LumenReflectionTracing.usf (L747): dither SDF step factor on near-mirror rays to break up stepping bands
		float step_factor = 0.88;
		if (b_skip_rc) {
			vec2 nc = vec2(trace_buf_coord) + float(ay_frame.frame_index & 7u) * vec2(5.588238, 5.588238);
			float ign = fract(52.9829189 * fract(dot(nc, vec2(0.06711056, 0.00583715))));
			step_factor = 0.85 * mix(0.92, 1.0 / 0.92, ign);
		}

		while (t_cur < t_end && steps < max_steps) {
#ifndef MODE_HYBRID_PREPASS
			if (can_sample_rc && t_cur >= coverage.handoff_distance) {
				can_sample_rc = false;
#ifdef AY_RAY_STATS
				stats_rc_attempt = true;
#endif
				b_reached_rc = sample_rc(coverage, probe_world_pos, origin_world, probe_normal, ray_dir, vox_size * 0.85, rc_value, rc_distance);
				if (b_reached_rc) {
					break;
				}
				// Insufficient visible cache coverage. Resume the same SDF march.
			}
#endif
			vec3 lpos = local_origin + local_dir * t_cur;
			vec3 gpos = (lpos - vol.local_min_voxel.xyz) * inv_vox;
			if (any(lessThan(gpos, vec3(0.0))) || any(greaterThanEqual(gpos, grid_f))) {
				break;
			}

			ivec3 bcell = ay_baked_grid_to_brick_cell(vol, gpos);
			uint bid = brick_indirection.brick_ids[ay_baked_brick_linear_index(vol, bcell)];
			steps++;
#ifdef AY_RAY_STATS
			stats_steps++;
#endif

			if (bid == AY_BAKED_INVALID_BRICK) {
#ifdef AY_RAY_STATS
				stats_empty++;
#endif
				// Empty brick: leap quickly via coarse brick-grid SDF!
				vec3 coarse_uvw = (gpos * 0.25) * inv_brick_grid;
				float coarse_vox = textureLod(sampler3D(baked_coarse_sdf, linear_sampler), coarse_uvw, 0.0).r * 32.0 * float(AY_BAKED_BRICK_DIM);
				max_sdf_seen = max(max_sdf_seen, 2.0);
				prev_t = t_cur;
				has_prev = true;
				t_cur += max(coarse_vox * 0.72, 1.25) * vox_size;
			} else {
#ifdef AY_RAY_STATS
				stats_fine++;
#endif
				vec3 uvw = ay_baked_voxel_to_atlas_uvw(vol, bid, gpos, bcell);
				float d = ay_baked_decode_sdf(textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw, 0.0).r);
				last_d = d;
				last_bid = bid;
				last_gpos = gpos;
				last_bcell = bcell;

				max_sdf_seen = max(max_sdf_seen, d);
				const float expand_dist = 0.25;
				// UE 5.9 LumenReflectionTracing.usf (L743): bExpandSurfaceUsingRayTimeInsteadOfMaxDistance = false.
				// Require the ray to genuinely escape the starting surface's voxel staircase into open air (max_sdf_seen >= 0.45)
				// before triggering a hit, preventing mirrors/glossy metals from self-intersecting their own black voxels!
				float expand_time = b_skip_rc ? max_sdf_seen : max(max_sdf_seen, max(t_cur * inv_vox - 1.5, 0.0));
				float expand_amount = expand_dist * clamp(expand_time / (2.0 * expand_dist), 0.0, 1.0);
				bool cleared_start = (max_sdf_seen >= 0.45) || (t_cur >= vox_size * 3.0);

				if (d < expand_amount && t_cur >= vox_size * 0.45 && cleared_start) {
					b_hit = true;
					// Refine hit back to the first front-side crossing so we never evaluate behind a 1-voxel surface shell
					float lo_t = has_prev ? prev_t : max(t_cur - vox_size * 0.5, 0.0);
					float hi_t = t_cur;
					for (int ref_i = 0; ref_i < 2; ref_i++) {
						float mid_t = 0.5 * (lo_t + hi_t);
						vec3 mid_g = (local_origin + local_dir * mid_t - vol.local_min_voxel.xyz) * inv_vox;
						if (all(greaterThanEqual(mid_g, vec3(0.0))) && all(lessThan(mid_g, grid_f))) {
							ivec3 mid_bc = ay_baked_grid_to_brick_cell(vol, mid_g);
							uint mid_bid = brick_indirection.brick_ids[ay_baked_brick_linear_index(vol, mid_bc)];
							if (mid_bid != AY_BAKED_INVALID_BRICK) {
								float mid_d = ay_baked_decode_sdf(textureLod(sampler3D(baked_sdf_atlas, linear_sampler), ay_baked_voxel_to_atlas_uvw(vol, mid_bid, mid_g, mid_bc), 0.0).r);
								if (mid_d < expand_amount) {
									hi_t = mid_t;
								} else {
									lo_t = mid_t;
								}
							} else {
								lo_t = mid_t;
							}
						}
					}
					hit_t = max(hi_t, 0.0);
					hit_gpos = clamp((local_origin + local_dir * hit_t - vol.local_min_voxel.xyz) * inv_vox, vec3(0.0), grid_f - vec3(1e-3));
					hit_bcell = ay_baked_grid_to_brick_cell(vol, hit_gpos);
					uint ref_bid = brick_indirection.brick_ids[ay_baked_brick_linear_index(vol, hit_bcell)];
					if (ref_bid != AY_BAKED_INVALID_BRICK) {
						hit_bid = ref_bid;
					} else {
						hit_bid = bid;
						hit_gpos = gpos;
						hit_bcell = bcell;
					}
					break;
				}
				prev_t = t_cur;
				has_prev = true;
				float min_step = b_skip_rc ? 0.22 : ((t_cur < 2.0) ? 0.22 : 0.42);
				t_cur += max(d * step_factor, min_step) * vox_size;
			}
		}

#ifdef AY_RAY_STATS
		stats_limit = steps >= max_steps;
#endif
		if (!b_hit && steps >= max_steps && t_cur < t_end) {
			b_timed_out = true;
			tested_t = t_cur;
		}
#ifndef MODE_HYBRID_PREPASS
		can_sample_rc = can_sample_rc && t_cur >= t_end;
#endif

		// Grazing timeout inside volume: treat as surface hit rather than outdoor sky
		if (!b_hit && steps >= max_steps && last_bid != AY_BAKED_INVALID_BRICK && last_d < 1.25) {
			b_hit = true;
			hit_t = t_cur;
			hit_bid = last_bid;
			hit_gpos = last_gpos;
			hit_bcell = last_bcell;
		}
	}

	bool b_dynamic_hit = has_candidate && dynamic_limit < hit_t && (!b_timed_out || dynamic_limit < tested_t);
	if (b_dynamic_hit) {
#ifdef AY_RAY_STATS
		if (ay_stats_capture()) {
			atomicAdd(ay_stats.values[3], 1u);
			atomicAdd(ay_stats.values[5], 1u);
#ifndef MODE_HYBRID_PREPASS
			if (stats_rc_attempt) {
				atomicAdd(ay_stats.values[9], 1u);
			}
			if (b_reached_rc) {
				atomicAdd(ay_stats.values[10], 1u);
			}
#endif
			if (stats_limit) {
				atomicAdd(ay_stats.values[11], 1u);
			}
			atomicAdd(ay_stats.values[12], stats_empty);
			atomicAdd(ay_stats.values[13], stats_fine);
		}
#endif
		vec3 dyn_hit_world = (vol.volume_to_world * vec4(local_origin + local_dir * dynamic_limit, 1.0)).xyz;
		vec3 dynamic_light = eval_dynamic_hit_radiance(dynamic_word, dyn_hit_world, ray_dir);
		vec3 color = ay_clamp_firefly(dynamic_light, ay_frame.max_ray_intensity);
		if (ay_frame.debug_mode == AY_DEBUG_TRACE_SOURCES) {
			color = vec3(1.0, 0.1, 0.8);
		}
		float dyn_dist = clamp(dynamic_limit, 0.0, ay_frame.max_world_trace_dist);
		imageStore(dst_trace_radiance, trace_buf_coord, vec4(color, 1.0));
		imageStore(dst_trace_hit, trace_buf_coord, uvec4(ay_encode_probe_ray_hit(dyn_dist, true, true, false), 0u, 0u, 0u));
	}
#ifdef MODE_HYBRID_PREPASS
	if (!b_dynamic_hit) {
#ifdef AY_RAY_STATS
		if (ay_stats_capture()) {
			atomicAdd(ay_stats.values[3], 1u);
			atomicAdd(ay_stats.values[b_hit ? 4 : 8], 1u);
			if (stats_limit) {
				atomicAdd(ay_stats.values[11], 1u);
			}
			atomicAdd(ay_stats.values[12], stats_empty);
			atomicAdd(ay_stats.values[13], stats_fine);
		}
#endif
		// In HYBRID mode, commit baked hits immediately and record misses into the inline miss index queue.
		if (b_hit) {
			vec3 radiance = sample_baked_aniso_radiance(hit_bid, hit_gpos, hit_bcell, local_dir, local_origin, trace_buf_coord);
			radiance = ay_clamp_firefly(radiance, ay_frame.max_ray_intensity);
			if (ay_frame.debug_mode == AY_DEBUG_TRACE_SOURCES) {
				radiance = vec3(0.15, 0.90, 0.25); // Green = Tier 2 Baked Brick Hit!
			}
			imageStore(dst_trace_radiance, trace_buf_coord, vec4(radiance, 1.0));
			imageStore(dst_trace_hit, trace_buf_coord, uvec4(ay_encode_probe_ray_hit(clamp(hit_t, 0.0, ay_frame.max_world_trace_dist), true, b_moving, false), 0u, 0u, 0u));
		} else {
			is_miss = true;
		}
	}
	} // end if (active_ray)

	// Pure shared-memory miss-index compaction in uniform control flow (0 subgroups -> 100% WebGPU Core).
	uint lid = gl_LocalInvocationID.x;
	if (lid == 0u) {
		s_miss_count = 0u;
		s_miss_base = 0u;
	}
	s_miss_flags[lid] = is_miss ? 1u : 0u;
	barrier();

	for (uint offset = 1u; offset < 64u; offset <<= 1u) {
		uint val = (lid >= offset) ? s_miss_flags[lid - offset] : 0u;
		barrier();
		s_miss_flags[lid] += val;
		barrier();
	}

	if (lid == 63u) {
		s_miss_count = s_miss_flags[63];
		if (s_miss_count > 0u) {
			s_miss_base = atomicAdd(hybrid_miss_count.count, s_miss_count);
		}
	}
	barrier();

	if (is_miss) {
		uint dst = s_miss_base + (s_miss_flags[lid] - 1u);
		if (dst < hybrid_miss_count.max_rays) {
			hybrid_miss_indices.indices[dst] = idx;
		}
	}
#else
	if (b_dynamic_hit) {
		return;
	}
	vec3 radiance;
	float hit_dist;
	float rc_sky_vis = 0.0;

	if (!b_hit && can_sample_rc) {
		// The ray left the baked volume before the handoff distance.
#ifdef AY_RAY_STATS
		stats_rc_attempt = true;
#endif
		b_reached_rc = sample_rc(coverage, probe_world_pos, origin_world, probe_normal, ray_dir, vox_size * 0.85, rc_value, rc_distance);
	}
#ifdef AY_RAY_STATS
	if (ay_stats_capture()) {
		atomicAdd(ay_stats.values[3], 1u);
		uint outcome_slot = b_hit ? 4u : (b_reached_rc ? 6u : 7u);
		atomicAdd(ay_stats.values[outcome_slot], 1u);
		if (stats_rc_attempt) {
			atomicAdd(ay_stats.values[9], 1u);
		}
		if (b_reached_rc) {
			atomicAdd(ay_stats.values[10], 1u);
		}
		if (stats_limit) {
			atomicAdd(ay_stats.values[11], 1u);
		}
		atomicAdd(ay_stats.values[12], stats_empty);
		atomicAdd(ay_stats.values[13], stats_fine);
	}
#endif
	if (b_hit) {
		radiance = sample_baked_aniso_radiance(hit_bid, hit_gpos, hit_bcell, local_dir, local_origin, trace_buf_coord);
		radiance = ay_clamp_firefly(radiance, ay_frame.max_ray_intensity);
		if (ay_frame.sky_leaking > 0.001) {
			radiance += sample_sky_fallback(ray_dir, sky_mip) * ay_frame.sky_leaking;
		}
		hit_dist = clamp(hit_t, 0.0, ay_frame.max_world_trace_dist);
	} else if (b_reached_rc) {
		rc_sky_vis = clamp(rc_value.a, 0.0, 1.0);
		radiance = rc_value.rgb + sample_sky_fallback(ray_dir, sky_mip) * rc_sky_vis;
		radiance = ay_clamp_firefly(radiance, ay_frame.max_ray_intensity);
		hit_dist = rc_distance;
		b_hit = rc_sky_vis < 0.5;
	} else {
		radiance = sample_sky_fallback(ray_dir, sky_mip);
		hit_dist = ay_frame.max_world_trace_dist;
	}

	if (ay_frame.debug_mode == AY_DEBUG_TRACE_SOURCES) {
		if (b_reached_rc) {
			radiance = mix(vec3(1.0, 0.9, 0.15), vec3(0.1, 0.85, 0.95), rc_sky_vis);
		} else {
			radiance = b_hit ? vec3(0.15, 0.90, 0.25) : vec3(0.1, 0.85, 0.95);
		}
	}

	imageStore(dst_trace_radiance, trace_buf_coord, vec4(radiance, 1.0));
	imageStore(dst_trace_hit, trace_buf_coord, uvec4(ay_encode_probe_ray_hit(hit_dist, b_hit, b_moving, b_reached_rc), 0u, 0u, 0u));
#endif
}

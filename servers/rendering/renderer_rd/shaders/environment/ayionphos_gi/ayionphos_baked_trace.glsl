#[compute]

#version 450

#VERSION_DEFINES

// Tier 2 Semi-Baked Sparse 4x4x4 Brick SDF World Trace (Dispatched via DispatchIndirect).
// Two clean WebGPU-compliant modes:
//   - MODE_FINAL (SEMI_BAKED): Traces Tier 2 Brick SDF -> World Radiance Cache -> Sky (8 sampled textures <= 16).
//   - MODE_HYBRID_PREPASS (HYBRID): Traces Tier 2 Brick SDF only (5 sampled textures <= 16);
//     hits write Green-sourced crisp radiance & b_hit=true, misses leave b_hit=false for Tier 1 fallback!
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"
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
#endif

// Set 1: Tier 2 Sparse Brick Atlases (5 sampled textures) + Sky in MODE_FINAL (total <= 8 / 16!)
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

vec3 sample_baked_aniso_radiance(uint p_bid, vec3 p_grid_pos, ivec3 p_bcell, vec3 p_local_ray_dir) {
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
	return (hit_light.rgb * inv_cov) * aniso_w;
}

#ifndef MODE_HYBRID_PREPASS
struct AyBakedRCCoverage {
	uint clipmap;
	uint probes[8];
	vec3 fraction;
	float handoff_distance;
};

bool get_baked_rc_coverage(vec3 p_world_pos, float p_dither, out AyBakedRCCoverage o_coverage) {
	for (uint c = 0u; c < AY_RC_CLIPMAPS; c++) {
		if (ay_rc_baked_clipmap_weight(rc, c, p_world_pos, ay_frame.camera_position.xyz) <= p_dither) {
			continue;
		}
		float spacing = rc.clipmap_spacing[c].x;
		// Lumen uses ProbeTMin plus a cell diagonal. Keep at least two diagonals of detailed
		// tracing, since this atlas also stores close hits for the baked surface-lighting pass.
		float handoff_distance = max(rc.clipmap_spacing[c].z, 2.0 * sqrt(3.0) * spacing);
		if (handoff_distance >= ay_frame.max_world_trace_dist) {
			break;
		}

		vec3 cell = p_world_pos * rc.clipmap_spacing[c].y - vec3(0.5);
		ivec3 base = ivec3(floor(cell));
		bool covered = true;
		for (uint i = 0u; i < 8u; i++) {
			ivec3 wc = base + ay_rc_corner_offset(i);
			uint raw = rc_indirection.pool_idx[ay_rc_toroidal_cell_index(c, wc)];
			if (raw >= AY_RC_POOL_SIZE) {
				covered = false;
				break;
			}
			AyRCProbeMeta probe = rc_meta.meta[raw];
			if (probe.clipmap != int(c) || any(notEqual(ivec3(probe.cell_x, probe.cell_y, probe.cell_z), wc))) {
				covered = false;
				break;
			}
			o_coverage.probes[i] = raw;
		}
		if (covered) {
			o_coverage.clipmap = c;
			o_coverage.fraction = fract(cell);
			o_coverage.handoff_distance = handoff_distance;
			return true;
		}
	}
	return false;
}

float baked_rc_texel_variance(vec4 p_texels) {
	float mean = dot(p_texels, vec4(0.25));
	vec4 delta = p_texels - mean;
	return dot(delta, delta) * 0.25;
}

bool sample_baked_rc(AyBakedRCCoverage p_coverage, vec3 p_world_pos, vec3 p_origin, vec3 p_normal, vec3 p_dir, out vec4 o_sample, out float o_distance) {
	vec4 radiance_sum = vec4(0.0);
	vec3 radiance_second_moment = vec3(0.0);
	float distance_sum = 0.0;
	float weight_sum = 0.0;
	uint clip = p_coverage.clipmap;
	float spacing = rc.clipmap_spacing[clip].x;
	float reproj_radius = max(rc.clipmap_spacing[clip].z * 1.5, spacing * 2.5);
	ivec3 base = ivec3(floor(p_world_pos * rc.clipmap_spacing[clip].y - vec3(0.5)));
	float vox_size = vol.local_min_voxel.w;
	vec3 receiver = p_world_pos + p_normal * (vox_size * 0.85);

	for (uint i = 0u; i < 8u; i++) {
		ivec3 offset = ay_rc_corner_offset(i);
		uint idx = p_coverage.probes[i];
		vec3 probe_pos = ay_rc_cell_world_pos(rc, clip, base + offset) + rc_meta.meta[idx].world_offset.xyz;
		vec3 trilinear = mix(vec3(1.0) - p_coverage.fraction, p_coverage.fraction, vec3(offset));
		float normal_weight = smoothstep(-0.02, 0.16, dot(probe_pos - p_world_pos, p_normal));
		float weight = trilinear.x * trilinear.y * trilinear.z * normal_weight;
		if (weight <= 1e-4) {
			continue;
		}

		vec3 midpoint = (vol.world_to_volume * vec4(mix(receiver, probe_pos, 0.5), 1.0)).xyz;
		vec3 grid_pos = (midpoint - vol.local_min_voxel.xyz) * vol.local_max_inv_voxel.w;
		if (all(greaterThanEqual(grid_pos, vec3(0.0))) && all(lessThan(grid_pos, vec3(vol.grid_size.xyz)))) {
			ivec3 cell = ay_baked_grid_to_brick_cell(vol, grid_pos);
			uint brick = brick_indirection.brick_ids[ay_baked_brick_linear_index(vol, cell)];
			if (brick != AY_BAKED_INVALID_BRICK) {
				vec3 uvw = ay_baked_voxel_to_atlas_uvw(vol, brick, grid_pos, cell);
				float sdf = ay_baked_decode_sdf(textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw, 0.0).r);
				weight *= smoothstep(-0.25, 0.35, sdf);
			}
		}
		vec3 to_receiver = receiver - probe_pos;
		float receiver_dist = length(to_receiver);
		if (receiver_dist > 0.20 && weight > 1e-4) {
			float probe_depth = texelFetch(sampler2D(rc_hit_dist_atlas, point_sampler), ay_rc_probe_depth_texel(idx, to_receiver / receiver_dist), 0).r;
			weight *= smoothstep(receiver_dist * 0.45, receiver_dist * 0.85, probe_depth);
		}
		if (weight <= 1e-4) {
			continue;
		}

		vec3 sample_dir;
		float correction;
		ay_rc_sphere_parallax(p_world_pos, p_dir, probe_pos, reproj_radius, sample_dir, correction);
		float depth = texelFetch(sampler2D(rc_hit_dist_atlas, point_sampler), ay_rc_probe_depth_texel(idx, sample_dir), 0).r;
		float ray_distance = dot(probe_pos + sample_dir * depth - p_origin, p_dir);
		// A cache hit inside the interval already tested by the detailed ray is nearby geometry
		// seen from another probe. Reject it instead of projecting it onto the receiving surface.
		weight *= smoothstep(p_coverage.handoff_distance - spacing * 0.5, p_coverage.handoff_distance, ray_distance);
		if (weight <= 1e-4) {
			continue;
		}
		vec2 uv = ay_rc_probe_oct_border_uv(idx, sample_dir);
		vec4 sample_value = textureLod(sampler2D(rc_radiance_atlas, linear_sampler), uv, 0.0);
		vec3 radiance = sample_value.rgb * correction;
		vec3 second_moment = radiance * radiance;
		if (sample_value.a < 0.5) {
			// A narrow emitter can occupy a large fraction of an 8x8 probe texel. Include
			// contrast across the directional footprint, even when a single probe has most of the weight.
			vec3 footprint_variance = vec3(
					baked_rc_texel_variance(textureGather(sampler2D(rc_radiance_atlas, linear_sampler), uv, 0)),
					baked_rc_texel_variance(textureGather(sampler2D(rc_radiance_atlas, linear_sampler), uv, 1)),
					baked_rc_texel_variance(textureGather(sampler2D(rc_radiance_atlas, linear_sampler), uv, 2)));
			second_moment += footprint_variance * (correction * correction);
		}
		radiance_sum += vec4(radiance, sample_value.a) * weight;
		radiance_second_moment += second_moment * weight;
		distance_sum += ray_distance * weight;
		weight_sum += weight;
	}

	if (weight_sum < 0.05) {
		return false;
	}
	o_sample = radiance_sum / weight_sum;
	vec3 mean_squared = o_sample.rgb * o_sample.rgb;
	vec3 variance = radiance_second_moment / weight_sum - mean_squared;
	// Fall back to the detailed ray when the direction is unresolved at cache resolution.
	// Ignore disagreement whose absolute energy is too small to affect the gathered lighting.
	if (any(greaterThan(variance, mean_squared * 0.25 + vec3(0.01)))) {
		return false;
	}
	o_distance = clamp(distance_sum / weight_sum, p_coverage.handoff_distance, ay_frame.max_world_trace_dist);
	return true;
}
#endif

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

#ifndef MODE_HYBRID_PREPASS
	AyBakedRCCoverage coverage;
	bool can_sample_rc = !b_skip_rc && ((ay_frame.flags & AY_FLAG_USE_RADIANCE_CACHE) != 0u) && (rc.enabled != 0u);
	if (can_sample_rc) {
		float dither = ay_hash22(uvec2(trace_buf_coord), ay_frame.frame_index & 15u).x;
		can_sample_rc = get_baked_rc_coverage(probe_world_pos, dither, coverage);
	}
	bool b_reached_rc = false;
	vec4 rc_value;
	float rc_distance;
#endif

	float t_enter = 0.0;
	float t_exit = 0.0;
	bool b_hit = false;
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
				b_reached_rc = sample_baked_rc(coverage, probe_world_pos, origin_world, probe_normal, ray_dir, rc_value, rc_distance);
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

			if (bid == AY_BAKED_INVALID_BRICK) {
				// Empty brick: leap quickly via coarse brick-grid SDF!
				vec3 coarse_uvw = (gpos * 0.25) * inv_brick_grid;
				float coarse_vox = textureLod(sampler3D(baked_coarse_sdf, linear_sampler), coarse_uvw, 0.0).r * 32.0 * float(AY_BAKED_BRICK_DIM);
				max_sdf_seen = max(max_sdf_seen, 2.0);
				prev_t = t_cur;
				has_prev = true;
				t_cur += max(coarse_vox * 0.72, 1.25) * vox_size;
			} else {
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

#ifdef MODE_HYBRID_PREPASS
	// In HYBRID mode, ONLY commit hits (leaving misses with b_hit=false so Tier 1 Live Clipmap seamlessly takes over!)
	if (b_hit) {
		vec3 radiance = sample_baked_aniso_radiance(hit_bid, hit_gpos, hit_bcell, local_dir);
		radiance = ay_clamp_firefly(radiance, ay_frame.max_ray_intensity);
		if (ay_frame.debug_mode == AY_DEBUG_TRACE_SOURCES) {
			radiance = vec3(0.15, 0.90, 0.25); // Green = Tier 2 Baked Brick Hit!
		}
		imageStore(dst_trace_radiance, trace_buf_coord, vec4(radiance, 1.0));
		imageStore(dst_trace_hit, trace_buf_coord, uvec4(ay_encode_probe_ray_hit(clamp(hit_t, 0.0, ay_frame.max_world_trace_dist), true, b_moving, false), 0u, 0u, 0u));
	}
#else
	vec3 radiance;
	float hit_dist;
	float rc_sky_vis = 0.0;

	if (!b_hit && can_sample_rc) {
		// The ray left the baked volume before the handoff distance.
		b_reached_rc = sample_baked_rc(coverage, probe_world_pos, origin_world, probe_normal, ray_dir, rc_value, rc_distance);
	}
	if (b_hit) {
		radiance = sample_baked_aniso_radiance(hit_bid, hit_gpos, hit_bcell, local_dir);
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

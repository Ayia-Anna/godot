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

vec3 sample_baked_aniso_radiance(uint p_bid, vec3 p_grid_pos, ivec3 p_bcell, vec3 p_local_ray_dir) {
	vec3 uvw = ay_baked_voxel_to_atlas_uvw(vol, p_bid, p_grid_pos, p_bcell);

	// Sub-voxel SDF gradient for accurate surface normal
	vec3 eps = vol.inv_atlas_texels.xyz * 0.75;
	vec3 grad = vec3(
			textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw + vec3(eps.x, 0.0, 0.0), 0.0).r -
					textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw - vec3(eps.x, 0.0, 0.0), 0.0).r,
			textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw + vec3(0.0, eps.y, 0.0), 0.0).r -
					textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw - vec3(0.0, eps.y, 0.0), 0.0).r,
			textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw + vec3(0.0, 0.0, eps.z), 0.0).r -
					textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw - vec3(0.0, 0.0, eps.z), 0.0).r);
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
		ivec3 nudge_bcell = clamp(ivec3(floor(nudge_gpos * 0.25)), ivec3(0), vol.brick_grid_size.xyz - ivec3(1));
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
	// Check World Radiance Cache coverage for near-field cutoff in SEMI_BAKED mode
	bool rc_active = !b_skip_rc && ((ay_frame.flags & AY_FLAG_USE_RADIANCE_CACHE) != 0u) && (rc.enabled != 0u);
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
#else
	float trace_cutoff = ay_frame.max_world_trace_dist;
#endif

	float t_enter = 0.0;
	float t_exit = 0.0;
	bool b_hit = false;
	float hit_t = trace_cutoff;
	uint hit_bid = AY_BAKED_INVALID_BRICK;
	vec3 hit_gpos = vec3(0.0);
	ivec3 hit_bcell = ivec3(0);

	if (vol.brick_grid_size.w != 0 && ay_baked_intersect_aabb(local_origin, inv_local_dir, vol.local_min_voxel.xyz, vol.local_max_inv_voxel.xyz, t_enter, t_exit)) {
		float t_cur = max(t_enter, start_t);
		float t_end = min(t_exit, trace_cutoff);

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
			vec3 lpos = local_origin + local_dir * t_cur;
			vec3 gpos = (lpos - vol.local_min_voxel.xyz) * inv_vox;
			if (any(lessThan(gpos, vec3(0.0))) || any(greaterThanEqual(gpos, grid_f))) {
				break;
			}

			ivec3 bcell = clamp(ivec3(floor(gpos * 0.25)), ivec3(0), vol.brick_grid_size.xyz - ivec3(1));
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
							ivec3 mid_bc = clamp(ivec3(floor(mid_g * 0.25)), ivec3(0), vol.brick_grid_size.xyz - ivec3(1));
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
					hit_bcell = clamp(ivec3(floor(hit_gpos * 0.25)), ivec3(0), vol.brick_grid_size.xyz - ivec3(1));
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
	bool b_reached_rc = false;
	float rc_sky_vis = 0.0;

	if (b_hit) {
		radiance = sample_baked_aniso_radiance(hit_bid, hit_gpos, hit_bcell, local_dir);
		radiance = ay_clamp_firefly(radiance, ay_frame.max_ray_intensity);
		if (ay_frame.sky_leaking > 0.001) {
			radiance += sample_sky_fallback(ray_dir, sky_mip) * ay_frame.sky_leaking;
		}
		hit_dist = clamp(hit_t, 0.0, ay_frame.max_world_trace_dist);
	} else if (has_rc_probe) {
		vec4 rc_accum = vec4(0.0);
		float dist_accum = 0.0;
		float w_sum = 0.0;
		vec4 rc_fb_accum = vec4(0.0);
		float dist_fb_accum = 0.0;
		float w_fb_sum = 0.0;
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

					vec3 rc_pos = ay_rc_cell_world_pos(rc, rc_clip, wc) + rc_meta.meta[raw & 0x7FFFFFFFu].world_offset.xyz;
					float plane_bias = dot(rc_pos - probe_world_pos, probe_normal);
					float normal_w = smoothstep(-0.02, 0.16, plane_bias);
					if (normal_w <= 1e-4) {
						continue;
					}

					float reproj_radius = max(rc.clipmap_spacing[rc_clip].z * 1.5, rc_spacing * 2.5);
					vec3 sample_dir;
					float solid_angle_corr;
					ay_rc_sphere_parallax(probe_world_pos, ray_dir, rc_pos, reproj_radius, sample_dir, solid_angle_corr);

					vec2 rc_uv = ay_rc_probe_oct_border_uv(raw, sample_dir);
					vec4 rc_val = textureLod(sampler2D(rc_radiance_atlas, linear_sampler), rc_uv, 0.0);
					rc_val.rgb *= solid_angle_corr;
					float approx_hit_dist = max(texelFetch(sampler2D(rc_hit_dist_atlas, point_sampler), ay_rc_probe_depth_texel(raw, sample_dir), 0).r, rc_spacing * 0.5);

					// Lightweight 1-tap midpoint Baked SDF check (OFFSET_USING_GBUFFER already pulls visible probes indoors)
					float vis_w = 1.0;
					vec3 seg_start = probe_world_pos + probe_normal * (vox_size * 0.85);
					vec3 seg_l0 = (vol.world_to_volume * vec4(seg_start, 1.0)).xyz;
					vec3 seg_l1 = (vol.world_to_volume * vec4(rc_pos, 1.0)).xyz;
					vec3 grid_f = vec3(vol.grid_size.xyz);
					vec3 gp = (mix(seg_l0, seg_l1, 0.50) - vol.local_min_voxel.xyz) * inv_vox;
					if (all(greaterThanEqual(gp, vec3(0.0))) && all(lessThan(gp, grid_f))) {
						ivec3 bc = clamp(ivec3(floor(gp * 0.25)), ivec3(0), vol.brick_grid_size.xyz - ivec3(1));
						uint b_id = brick_indirection.brick_ids[ay_baked_brick_linear_index(vol, bc)];
						if (b_id != AY_BAKED_INVALID_BRICK) {
							float sd = ay_baked_decode_sdf(textureLod(sampler3D(baked_sdf_atlas, linear_sampler), ay_baked_voxel_to_atlas_uvw(vol, b_id, gp, bc), 0.0).r);
							vis_w = smoothstep(-0.25, 0.35, sd);
						}
					}
					vec3 rc_to_probe = seg_start - rc_pos;
					float d_rc_probe = length(rc_to_probe);
					if (d_rc_probe > 0.20 && vis_w > 1e-3) {
						float probe_vis = texelFetch(sampler2D(rc_hit_dist_atlas, point_sampler), ay_rc_probe_depth_texel(raw, rc_to_probe / d_rc_probe), 0).r;
						vis_w *= smoothstep(d_rc_probe * 0.45, d_rc_probe * 0.85, probe_vis);
					}

					float w = tw * normal_w * vis_w;
					rc_accum += rc_val * w;
					dist_accum += approx_hit_dist * w;
					w_sum += w;

					float fb_w = tw * normal_w;
					rc_fb_accum += rc_val * fb_w;
					dist_fb_accum += approx_hit_dist * fb_w;
					w_fb_sum += fb_w;
				}
			}
		}

		if (w_sum <= 1e-4 && w_fb_sum > 1e-4) {
			rc_accum = rc_fb_accum;
			dist_accum = dist_fb_accum;
			w_sum = w_fb_sum;
		}

		if (w_sum > 1e-5) {
			rc_accum /= w_sum;
			rc_sky_vis = clamp(rc_accum.a, 0.0, 1.0);
			radiance = rc_accum.rgb + sample_sky_fallback(ray_dir, sky_mip) * rc_sky_vis;
			radiance = ay_clamp_firefly(radiance, ay_frame.max_ray_intensity);
			hit_dist = clamp(dist_accum / w_sum, trace_cutoff, ay_frame.max_world_trace_dist);
			b_reached_rc = true;
			b_hit = (rc_sky_vis < 0.5);
		} else {
			radiance = sample_sky_fallback(ray_dir, sky_mip);
			hit_dist = ay_frame.max_world_trace_dist;
		}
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

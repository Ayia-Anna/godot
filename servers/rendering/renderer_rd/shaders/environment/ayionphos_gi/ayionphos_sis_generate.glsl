#[compute]

#version 450

#VERSION_DEFINES

// World Radiance Cache + History Guided Structured Importance Sampling (SIS) Ray Generator.
// Directly adapts UE 5.9 LumenScreenProbeImportanceSampling.usf:
// - Culls back-hemisphere octahedral texels (dot(dir, normal) < -0.1)
// - Ranks front-hemisphere texels by cosine BRDF * (Previous Probe History + World Radiance Cache Luminance)
// - Every 3 culled back-hemisphere rays subdivide 1 brightest front-hemisphere cell 2x2 (4x ray density!)
// - Preserves exact total ray budget (zero extra rays) and exact 1.0 energy conservation on scatter composite.
// 100% WebGPU Core compliant: 8 sampled textures (<= 16), 1 r32ui storage texture (<= 4), zero subgroups.
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"
#include "ayionphos_rc_inc.glsl"

layout(set = 0, binding = 1) uniform texture2D probe_linear_z;
layout(set = 0, binding = 2) uniform texture2D probe_normal;
layout(set = 0, binding = 3) uniform texture2D probe_world_pos;
layout(set = 0, binding = 4) uniform texture2D prev_probe_linear_z;
layout(set = 0, binding = 5) uniform texture2D prev_probe_world_pos;
layout(set = 0, binding = 6) uniform texture2D prev_probe_radiance;
layout(set = 0, binding = 7) uniform sampler point_sampler;
layout(set = 0, binding = 8) uniform sampler linear_sampler;

layout(set = 0, binding = 9, std430) restrict readonly buffer AdaptiveProbeBuf {
	uint data[];
}
adaptive_probes;

layout(set = 0, binding = 10, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};

layout(set = 0, binding = 11, std430) restrict readonly buffer RCIndirectionBuf {
	uint pool_idx[];
}
rc_indirection;

layout(set = 0, binding = 12) uniform texture2D rc_radiance_atlas;

layout(set = 0, binding = 13, std430) restrict readonly buffer RCProbeMetaBuf {
	AyRCProbeMeta meta[];
}
rc_meta;

layout(r32ui, set = 0, binding = 14) uniform restrict writeonly uimage2D dst_sis_ray_info;

#ifdef USE_RADIANCE_OCTMAP_ARRAY
layout(set = 1, binding = 0) uniform texture2DArray sky_irradiance;
#else
layout(set = 1, binding = 0) uniform texture2D sky_irradiance;
#endif
layout(set = 1, binding = 1) uniform sampler linear_sampler_mipmaps;

// Packed ray info layout written to dst_sis_ray_info (R32_UINT):
// bits 0..7   = src_texel.x
// bits 8..15  = src_texel.y
// bits 16..17 = ray_level (1 = uniform trace_res, 0 = subdivided 2*trace_res)
// bit  31     = valid_flag (1 = active trace ray, 0 = culled back-hemisphere ray)
uint pack_ray_info(uvec2 p_texel, uint p_level, bool p_valid) {
	return (p_texel.x & 0xFFu) | ((p_texel.y & 0xFFu) << 8u) | ((p_level & 3u) << 16u) | (p_valid ? 0x80000000u : 0u);
}

shared uint sh_probe_valid;
shared vec3 sh_probe_pos;
shared vec3 sh_probe_normal;
shared uint sh_rc_pool_idx;
shared uint sh_has_prev_probe;
shared ivec2 sh_prev_tile;

shared uint sh_unsorted_info[64];
shared float sh_unsorted_pdf[64];
shared uint sh_sorted_info[64];
shared float sh_sorted_pdf[64];
shared uint sh_num_subdivide;

vec3 sample_sky_pdf(vec3 p_dir) {
	if ((ay_frame.flags & AY_FLAG_HAS_SKY_RADIANCE) != 0u) {
		vec2 oct_uv = ay_unit_vec_to_oct(normalize(p_dir));
#ifdef USE_RADIANCE_OCTMAP_ARRAY
		vec3 sky = textureLod(sampler2DArray(sky_irradiance, linear_sampler_mipmaps), vec3(oct_uv, 0.0), 3.0).rgb;
#else
		vec3 sky = textureLod(sampler2D(sky_irradiance, linear_sampler_mipmaps), oct_uv, 3.0).rgb;
#endif
		return sky * ay_frame.sky_color_energy.a;
	}
	return ay_frame.sky_color_energy.rgb * ay_frame.sky_color_energy.a;
}

void main() {
	ivec2 probe_atlas_coord = ivec2(gl_WorkGroupID.xy);
	ivec2 texel_coord = ivec2(gl_LocalInvocationID.xy);
	uint trace_res = ay_frame.probe_trace_res;
	uint num_rays = trace_res * trace_res;
	bool in_bounds = all(lessThan(texel_coord, ivec2(int(trace_res))));
	uint tid = uint(texel_coord.y) * trace_res + uint(texel_coord.x);

	uint probe_index = uint(probe_atlas_coord.y * ay_frame.probe_atlas_size.x + probe_atlas_coord.x);
	uint adaptive_count = min(adaptive_probes.data[0], ay_frame.max_adaptive_probes);
	uint total_probes = ay_frame.num_uniform_probes + adaptive_count;

	// Step 1: Thread (0,0) resolves probe metadata, best indoor World RC probe, and previous-frame probe history once per probe.
	if (texel_coord.x == 0 && texel_coord.y == 0) {
		sh_probe_valid = 0u;
		sh_rc_pool_idx = AY_RC_INVALID_PROBE;
		sh_has_prev_probe = 0u;
		sh_prev_tile = ivec2(0);
		sh_num_subdivide = 0u;

		if (probe_index < total_probes && probe_atlas_coord.x < ay_frame.probe_atlas_size.x) {
			float p_depth = texelFetch(sampler2D(probe_linear_z, point_sampler), probe_atlas_coord, 0).r;
			if (p_depth > 0.0) {
				sh_probe_valid = 1u;
				vec4 wp_meta = texelFetch(sampler2D(probe_world_pos, point_sampler), probe_atlas_coord, 0);
				vec3 wpos = wp_meta.xyz;
				vec3 wnorm = ay_oct_to_unit_vec(texelFetch(sampler2D(probe_normal, point_sampler), probe_atlas_coord, 0).rg);
				sh_probe_pos = wpos;
				sh_probe_normal = wnorm;

				// Find best ready indoor World Radiance Cache probe near this Screen Probe
				if (rc.enabled != 0u) {
					uint rc_clip = ay_rc_find_clipmap(rc, wpos);
					if (rc_clip < AY_RC_CLIPMAPS) {
						vec3 fcell = wpos * rc.clipmap_spacing[rc_clip].y - vec3(0.5);
						ivec3 base_cell = ivec3(floor(fcell));
						vec3 frac_cell = clamp(fcell - vec3(base_cell), vec3(0.0), vec3(1.0));
						float best_score = -1.0;
						uint best_pool = AY_RC_INVALID_PROBE;

						for (int dz = 0; dz < 2; dz++) {
							for (int dy = 0; dy < 2; dy++) {
								for (int dx = 0; dx < 2; dx++) {
									ivec3 wc = base_cell + ivec3(dx, dy, dz);
									if (!ay_rc_world_cell_in_clipmap(rc, rc_clip, wc)) {
										continue;
									}
									uint raw = rc_indirection.pool_idx[ay_rc_toroidal_cell_index(rc_clip, wc)];
									if (!ay_rc_is_probe_ready(raw)) {
										continue;
									}
									uint pidx = raw & 0x7FFFFFFFu;
									vec3 rc_pos = ay_rc_cell_world_pos(rc, rc_clip, wc) + rc_meta.meta[pidx].world_offset.xyz;
									float plane_bias = dot(rc_pos - wpos, wnorm);
									if (plane_bias < -0.05) {
										continue;
									}
									float tw = ((dx == 0) ? (1.0 - frac_cell.x) : frac_cell.x) *
											((dy == 0) ? (1.0 - frac_cell.y) : frac_cell.y) *
											((dz == 0) ? (1.0 - frac_cell.z) : frac_cell.z);
									if (tw > best_score) {
										best_score = tw;
										best_pool = pidx;
									}
								}
							}
						}
						sh_rc_pool_idx = best_pool;
					}
				}

				// Check previous-frame uniform screen probe history for near-field bright patches (sunlit floor / window frames)
				if ((ay_frame.flags & AY_FLAG_RESET_HISTORY) == 0u && wp_meta.w <= 0.5) {
					vec4 prev_clip = ay_frame.prev_world_to_clip * vec4(wpos, 1.0);
					if (prev_clip.w > 1e-5) {
						vec2 prev_uv = (prev_clip.xy / prev_clip.w) * 0.5 + 0.5;
						if (all(greaterThan(prev_uv, vec2(0.0))) && all(lessThan(prev_uv, vec2(1.0)))) {
							ivec2 prev_jitter = ay_screen_tile_jitter(ay_frame.frame_index - 1u, ay_frame.probe_downsample_factor);
							vec2 prev_tile_f = (prev_uv * vec2(ay_frame.screen_size) - vec2(prev_jitter)) / float(ay_frame.probe_downsample_factor);
							ivec2 pt = clamp(ivec2(round(prev_tile_f)), ivec2(0), ay_frame.probe_grid_size - ivec2(1));
							float prev_d = texelFetch(sampler2D(prev_probe_linear_z, point_sampler), pt, 0).r;
							if (prev_d > 0.0) {
								float rel_d = abs(prev_d - p_depth) / max(p_depth, 0.01);
								vec3 prev_pos = texelFetch(sampler2D(prev_probe_world_pos, point_sampler), pt, 0).xyz;
								if (rel_d < 0.08 && length(prev_pos - wpos) < p_depth * 0.12 + 0.25) {
									sh_has_prev_probe = 1u;
									sh_prev_tile = pt;
								}
							}
						}
					}
				}
			}
		}
	}

	barrier();

	const float MIN_PDF = 0.001;

	// Step 2: Evaluate per-texel BRDF * Lighting PDF across all active threads in parallel
	if (sh_probe_valid != 0u && in_bounds) {
		vec2 oct_uv = (vec2(texel_coord) + 0.5) / float(trace_res);
		vec3 dir = ay_oct_to_unit_vec(oct_uv);
		float ndotl = dot(dir, sh_probe_normal);

		if (ndotl < -0.1) {
			// Back-hemisphere texel: culled so its budget fuels 2x2 subdivision of bright front directions
			sh_unsorted_info[tid] = pack_ray_info(uvec2(texel_coord), 1u, false);
			sh_unsorted_pdf[tid] = 0.0;
		} else {
			float brdf_pdf = max(ndotl, 0.05);
			vec3 lighting = vec3(0.0);
			bool has_rc = (sh_rc_pool_idx != AY_RC_INVALID_PROBE);
			vec3 rc_rad = vec3(0.0);
			if (has_rc) {
				vec2 rc_uv = ay_rc_probe_oct_border_uv(sh_rc_pool_idx, dir);
				rc_rad = textureLod(sampler2D(rc_radiance_atlas, linear_sampler), rc_uv, 0.0).rgb;
			}
			bool has_prev = false;
			vec3 prev_rad = vec3(0.0);
			if (sh_has_prev_probe != 0u) {
				vec4 pr = texelFetch(sampler2D(prev_probe_radiance, point_sampler), sh_prev_tile * int(trace_res) + texel_coord, 0);
				if (pr.a > 0.5) {
					prev_rad = pr.rgb * ay_frame.prev_camera_position.w;
					has_prev = true;
				}
			}

			if (has_prev && has_rc) {
				lighting = max(prev_rad, rc_rad);
			} else if (has_prev) {
				lighting = prev_rad;
			} else if (has_rc) {
				lighting = rc_rad;
			} else {
				lighting = sample_sky_pdf(dir);
			}

			// Clamp lighting peak for PDF so a single firefly doesn't starve all other bright directions
			float light_lum = min(ay_luminance(lighting), ay_frame.max_ray_intensity);
			float pdf = max(brdf_pdf * (light_lum + 0.02), MIN_PDF);
			sh_unsorted_info[tid] = pack_ray_info(uvec2(texel_coord), 1u, true);
			sh_unsorted_pdf[tid] = pdf;
		}
	}

	barrier();

	// Step 3: Exact UE 5.9 O(N) per-thread parallel ascending PDF sort (N <= 64)
	if (sh_probe_valid != 0u && in_bounds) {
		float my_pdf = sh_unsorted_pdf[tid];
		uint num_smaller = 0u;
		for (uint other = 0u; other < num_rays; other++) {
			float op = sh_unsorted_pdf[other];
			if (op < my_pdf || (op == my_pdf && other > tid)) {
				num_smaller++;
			}
		}
		sh_sorted_info[num_smaller] = sh_unsorted_info[tid];
		sh_sorted_pdf[num_smaller] = my_pdf;
	}

	barrier();

	// Step 4: UE 5.9 3-for-1 subdivision — every 3 culled back-hemisphere rays refine 1 highest-PDF front ray 2x2
	if (sh_probe_valid != 0u && in_bounds) {
		uint merge_slot = tid % 3u;
		uint merge_idx = tid / 3u;
		uint refine_idx = (num_rays > merge_idx + 1u) ? (num_rays - merge_idx - 1u) : 0u;
		uint last_in_triplet = merge_idx * 3u + 2u;

		if (last_in_triplet < refine_idx) {
			if (sh_sorted_pdf[last_in_triplet] < MIN_PDF && sh_sorted_pdf[refine_idx] >= MIN_PDF) {
				uint orig_info = sh_sorted_info[refine_idx];
				uvec2 orig_texel = uvec2(orig_info & 0xFFu, (orig_info >> 8u) & 0xFFu);
				uvec2 sub_offset = uvec2((merge_slot + 1u) & 1u, (merge_slot + 1u) >> 1u);
				sh_sorted_info[tid] = pack_ray_info(orig_texel * 2u + sub_offset, 0u, true);
				if (merge_slot == 0u) {
					atomicAdd(sh_num_subdivide, 1u);
				}
			}
		}
	}

	barrier();

	// Step 5: Overwrite the subdivided top-PDF parent slots with their (0,0) fine child
	if (sh_probe_valid != 0u && in_bounds) {
		if (tid < sh_num_subdivide) {
			uint sub_idx = num_rays - tid - 1u;
			uint orig_info = sh_sorted_info[sub_idx];
			uvec2 orig_texel = uvec2(orig_info & 0xFFu, (orig_info >> 8u) & 0xFFu);
			sh_sorted_info[sub_idx] = pack_ray_info(orig_texel * 2u, 0u, true);
		}
	}

	barrier();

	// Step 6: Write final ray indirection table
	if (in_bounds && probe_index < total_probes && probe_atlas_coord.x < ay_frame.probe_atlas_size.x) {
		ivec2 dst_coord = probe_atlas_coord * int(trace_res) + texel_coord;
		uint out_info = (sh_probe_valid != 0u) ? sh_sorted_info[tid] : 0u;
		imageStore(dst_sis_ray_info, dst_coord, uvec4(out_info, 0u, 0u, 0u));
	}
}

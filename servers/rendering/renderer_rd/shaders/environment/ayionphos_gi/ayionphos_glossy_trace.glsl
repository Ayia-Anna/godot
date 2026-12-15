#[compute]

#version 450

#VERSION_DEFINES

// Phase 5: Half-Resolution Glossy & Mirror Reflection Ray Generation + Hi-Z Screen Trace + Shared-Memory Compaction.
// Modes:
//   - Default: Generates VNDF GGX rays (Heitz 2018 + UE 5.9 SmoothBias & GGXSamplingBias), traces Reverse-Z Hi-Z Screen Space,
//     and compacts misses directly into CompactedRaysBuf (zero subgroups, 6 sampled textures, 3 storage textures <= WebGPU Core).
//   - MODE_COMPACT_HYBRID: Re-compacts glossy rays that escaped Tier 2 Baked Volume for Tier 1 Live Clipmap fallback.
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"

#ifdef AY_RAY_STATS
layout(set = 2, binding = 0, std430) restrict buffer AyRayStats { uint values[]; } ay_stats;
bool ay_stats_capture() { return (ay_frame.flags & 0x80000000u) != 0u; }
uint ay_stats_capacity() {
    uint p = uint(ay_frame.probe_atlas_size.x * ay_frame.probe_atlas_size.y) * ay_frame.probe_trace_res * ay_frame.probe_trace_res;
    uint g = uint(ay_frame.hiz_size.x * ay_frame.hiz_size.y);
    return max(p, g);
}
#endif


struct AyCompactedRay {
	vec4 origin_dist; // xyz = world_pos, w = last_visible_dist
	vec4 dir_packed; // xyz = ray_dir, w = uintBitsToFloat((dst_x & 0xFFFF) | ((dst_y & 0xFFFF) << 16))
	vec4 normal_meta; // xyz = world_normal, w = uintBitsToFloat(flags: bit0=is_moving, bit1=skip_rc)
};

// UE 5.9 LumenReflectionsCombine.ush: SmoothStep-like bias below SmoothBias for cleaner low-roughness reflections.
float ay_apply_smooth_bias(float p_roughness, float p_smooth_bias) {
	if (p_smooth_bias > 0.0) {
		float x = clamp(p_roughness / p_smooth_bias, 0.0, 1.0);
		return p_roughness * x * x * (3.0 - 2.0 * x);
	}
	return p_roughness;
}

// 4-frame 2x2 Bayer sub-pixel jitter (matches UE 5.9 GetScreenTileJitter for half-res 2x2 tracing).
ivec2 ay_glossy_subpixel_jitter(uint p_frame_index) {
	uint m = p_frame_index & 3u;
	if (m == 0u) {
		return ivec2(0, 0);
	} else if (m == 1u) {
		return ivec2(1, 1);
	} else if (m == 2u) {
		return ivec2(1, 0);
	}
	return ivec2(0, 1);
}

#ifdef MODE_COMPACT_HYBRID

layout(set = 0, binding = 1) uniform texture2D depth_buffer;
layout(set = 0, binding = 2) uniform texture2D normal_roughness_buffer;
layout(set = 0, binding = 3) uniform utexture2D glossy_trace_hit;
layout(set = 0, binding = 4) uniform texture2D glossy_ray_dir_pdf;
layout(set = 0, binding = 5) uniform sampler point_sampler;

layout(set = 0, binding = 6, std430) restrict buffer CompactCountBuf {
	uint count;
	uint max_rays;
	uint pad0;
	uint pad1;
}
compact_count;

layout(set = 0, binding = 7, std430) restrict writeonly buffer CompactedRaysBuf {
	AyCompactedRay rays[];
}
compacted_rays;

layout(push_constant, std430) uniform Params {
	ivec2 trace_size;
	uint max_hiz_iterations;
	uint max_hiz_mip;
}
params;

shared uint shared_local_count;
shared uint shared_global_base;
shared uint shared_slot_flags[64];

void main() {
	ivec2 trace_coord = ivec2(gl_GlobalInvocationID.xy);
	ivec2 tid = ivec2(gl_LocalInvocationID.xy);
	uint lid = uint(tid.y * 8 + tid.x);

	if (lid == 0u) {
		shared_local_count = 0u;
		shared_global_base = 0u;
	}
	shared_slot_flags[lid] = 0u;

	bool needs_fallback = false;
	vec3 world_pos = vec3(0.0);
	vec3 world_normal = vec3(0.0, 1.0, 0.0);
	vec3 ray_dir = vec3(0.0, 1.0, 0.0);
	float last_vis_dist = 0.0;
	uint meta_flags = 0u;

	if (all(lessThan(trace_coord, params.trace_size))) {
		vec4 dir_pdf = texelFetch(sampler2D(glossy_ray_dir_pdf, point_sampler), trace_coord, 0);
		if (dir_pdf.w > 0.0) {
			uint encoded = texelFetch(usampler2D(glossy_trace_hit, point_sampler), trace_coord, 0).r;
			bool b_hit;
			bool b_moving;
			bool b_rc;
			ay_decode_probe_ray_hit(encoded, last_vis_dist, b_hit, b_moving, b_rc);
			if (!b_hit && !b_rc) {
				ivec2 full_pos = clamp(trace_coord * 2 + ay_glossy_subpixel_jitter(ay_frame.frame_index), ivec2(0), ay_frame.screen_size - ivec2(1));
				float dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), full_pos, 0).r;
				if (dev_z > 0.0) {
					vec2 full_uv = (vec2(full_pos) + 0.5) * ay_frame.inv_screen_size;
					world_pos = ay_reconstruct_world_pos(full_uv, dev_z);
					vec4 nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), full_pos, 0);
					float roughness;
					bool is_dyn;
					ay_decode_normal_roughness(nr, world_normal, roughness, is_dyn);
					float eff_rough = ay_apply_smooth_bias(roughness, 0.08);
					ray_dir = normalize(dir_pdf.xyz);
					bool b_skip_rc = (eff_rough < 0.22);
					meta_flags = ((b_moving || is_dyn) ? 1u : 0u) | (b_skip_rc ? 2u : 0u);
					needs_fallback = true;
				}
			}
		}
	}

	shared_slot_flags[lid] = needs_fallback ? 1u : 0u;
	barrier();

	for (uint offset = 1u; offset < 64u; offset <<= 1u) {
		uint val = (lid >= offset) ? shared_slot_flags[lid - offset] : 0u;
		barrier();
		shared_slot_flags[lid] += val;
		barrier();
	}

	if (lid == 63u) {
		shared_local_count = shared_slot_flags[63];
		if (shared_local_count > 0u) {
			shared_global_base = atomicAdd(compact_count.count, shared_local_count);
		}
	}
	barrier();

	if (needs_fallback) {
		uint dst_idx = shared_global_base + (shared_slot_flags[lid] - 1u);
		if (dst_idx < compact_count.max_rays) {
			uint packed_coord = (uint(trace_coord.x) & 0xFFFFu) | ((uint(trace_coord.y) & 0xFFFFu) << 16u);
			AyCompactedRay entry;
			entry.origin_dist = vec4(world_pos, last_vis_dist);
			entry.dir_packed = vec4(ray_dir, uintBitsToFloat(packed_coord));
			entry.normal_meta = vec4(world_normal, uintBitsToFloat(meta_flags));
			compacted_rays.rays[dst_idx] = entry;
		}
	}
}

#else

layout(set = 0, binding = 1) uniform texture2D depth_buffer;
layout(set = 0, binding = 2) uniform texture2D normal_roughness_buffer;
layout(set = 0, binding = 3) uniform texture2D hiz_texture;
layout(set = 0, binding = 4) uniform texture2D prev_scene_color;
layout(set = 0, binding = 5) uniform texture2D prev_z_buffer;
layout(set = 0, binding = 6) uniform sampler point_sampler;
layout(set = 0, binding = 7) uniform sampler linear_sampler;

layout(rgba16f, set = 0, binding = 8) uniform restrict writeonly image2D dst_glossy_radiance;
layout(r32ui, set = 0, binding = 9) uniform restrict writeonly uimage2D dst_glossy_hit;
layout(rgba16f, set = 0, binding = 10) uniform restrict writeonly image2D dst_glossy_ray_dir_pdf;

layout(set = 0, binding = 11, std430) restrict buffer CompactCountBuf {
	uint count;
	uint max_rays;
	uint pad0;
	uint pad1;
}
compact_count;

layout(set = 0, binding = 12, std430) restrict writeonly buffer CompactedRaysBuf {
	AyCompactedRay rays[];
}
compacted_rays;

layout(set = 0, binding = 13) uniform texture3D blue_noise_tex;

#ifdef USE_RADIANCE_OCTMAP_ARRAY
layout(set = 1, binding = 0) uniform texture2DArray sky_irradiance;
#else
layout(set = 1, binding = 0) uniform texture2D sky_irradiance;
#endif
layout(set = 1, binding = 1) uniform sampler linear_sampler_mipmaps;

layout(push_constant, std430) uniform Params {
	ivec2 trace_size;
	uint max_hiz_iterations;
	uint max_hiz_mip;
}
params;

shared uint shared_local_count;
shared uint shared_global_base;
shared uint shared_slot_flags[64];

vec3 sample_sky_reflection(vec3 p_dir, float p_roughness) {
	if ((ay_frame.flags & AY_FLAG_HAS_SKY_RADIANCE) != 0u) {
		vec2 oct_uv = ay_unit_vec_to_oct(normalize(p_dir));
		float mip = clamp(p_roughness * 4.0, 0.0, 3.0);
#ifdef USE_RADIANCE_OCTMAP_ARRAY
		vec3 sky = textureLod(sampler2DArray(sky_irradiance, linear_sampler_mipmaps), vec3(oct_uv, 0.0), mip).rgb;
#else
		vec3 sky = textureLod(sampler2D(sky_irradiance, linear_sampler_mipmaps), oct_uv, mip).rgb;
#endif
		return sky * ay_frame.sky_color_energy.a;
	}
	return ay_frame.sky_color_energy.rgb * ay_frame.sky_color_energy.a;
}

// Orthonormal basis from unit normal (Duff et al. 2017, branchless & singularity-free)
mat3 ay_tangent_basis(vec3 n) {
	float s = (n.z >= 0.0) ? 1.0 : -1.0;
	float a = -1.0 / (s + n.z);
	float b = n.x * n.y * a;
	vec3 t = vec3(1.0 + s * n.x * n.x * a, s * b, -s * n.x);
	vec3 bt = vec3(b, s + n.y * n.y * a, -n.y);
	return mat3(t, bt, n);
}

// Heitz 2018 Visible Normal Distribution Function (VNDF) GGX Importance Sampling (matches UE 5.9 ImportanceSampleVisibleGGX).
// Returns vec4(world_H, ray_pdf_L).
vec4 sample_vndf_ggx(vec2 p_u, float p_alpha, vec3 p_v_world, mat3 p_tbn) {
	vec3 ve = transpose(p_tbn) * p_v_world;
	ve.z = max(ve.z, 1e-4);

	// Stretch view vector into hemisphere configuration
	vec3 vh = normalize(vec3(p_alpha * ve.x, p_alpha * ve.y, ve.z));
	float lensq = vh.x * vh.x + vh.y * vh.y;
	vec3 t1 = (lensq > 1e-7) ? (vec3(-vh.y, vh.x, 0.0) * inversesqrt(lensq)) : vec3(1.0, 0.0, 0.0);
	vec3 t2 = cross(vh, t1);

	float r = sqrt(clamp(p_u.x, 0.0, 0.9999));
	float phi = 2.0 * AY_PI * p_u.y;
	float x = r * cos(phi);
	float y = r * sin(phi);
	float s = 0.5 * (1.0 + vh.z);
	y = (1.0 - s) * sqrt(max(1.0 - x * x, 0.0)) + s * y;

	vec3 nh = x * t1 + y * t2 + sqrt(max(1.0 - x * x - y * y, 0.0)) * vh;
	vec3 ne = normalize(vec3(p_alpha * nh.x, p_alpha * nh.y, max(nh.z, 1e-4)));

	// Compute GGX PDF w.r.t. reflected ray L: PDF(L) = D(H) * G1(V) / (4 * NdotV)
	float a2 = p_alpha * p_alpha;
	float denom = (ne.z * ne.z) * (a2 - 1.0) + 1.0;
	float D = a2 / max(AY_PI * denom * denom, 1e-6);
	float g1 = 2.0 * ve.z / max(ve.z + sqrt(a2 + (1.0 - a2) * ve.z * ve.z), 1e-5);
	float pdf = max((D * g1) / max(4.0 * ve.z, 1e-4), 1e-4);

	vec3 h_world = normalize(p_tbn * ne);
	return vec4(h_world, pdf);
}

vec3 apply_screen_space_ray_bias(vec3 p_world_pos, vec3 p_world_normal, vec2 p_screen_uv, float p_device_z, float p_linear_depth) {
	vec2 corner_uv = p_screen_uv + 0.5 * ay_frame.inv_screen_size;
	vec3 corner_world = ay_reconstruct_world_pos(corner_uv, p_device_z);
	float normal_bias = abs(dot(corner_world - p_world_pos, p_world_normal)) * 2.5 + 0.015 + p_linear_depth * 0.006;
	return p_world_pos + p_world_normal * normal_bias;
}

float clip_ray_to_screen_box(vec3 p0, vec3 p1, vec2 xy_bound) {
	vec3 d = p1 - p0;
	float t_max = 1.0;
	if (abs(d.x) > 1e-6) {
		float tx = (d.x > 0.0 ? (xy_bound.x - p0.x) : (0.0 - p0.x)) / d.x;
		t_max = min(t_max, max(tx, 0.0));
	}
	if (abs(d.y) > 1e-6) {
		float ty = (d.y > 0.0 ? (xy_bound.y - p0.y) : (0.0 - p0.y)) / d.y;
		t_max = min(t_max, max(ty, 0.0));
	}
	if (abs(d.z) > 1e-6) {
		float tz = (d.z > 0.0 ? (1.0 - p0.z) : (0.0 - p0.z)) / d.z;
		t_max = min(t_max, max(tz, 0.0));
	}
	return clamp(t_max, 0.0, 1.0);
}

void trace_hiz_glossy(
		vec3 p_ray_origin_world,
		vec3 p_ray_dir_world,
		float p_max_world_dist,
		bool p_use_full_res_depth,
		out bool o_hit,
		out bool o_uncertain,
		out vec3 o_hit_screen_uvz,
		out vec3 o_last_visible_uvz) {
	o_hit = false;
	o_uncertain = false;

	vec4 start_clip = ay_frame.world_to_clip * vec4(p_ray_origin_world, 1.0);
	if (start_clip.w <= 1e-5) {
		o_hit_screen_uvz = vec3(0.5, 0.5, 0.0);
		o_last_visible_uvz = o_hit_screen_uvz;
		return;
	}
	vec3 start_ndc = start_clip.xyz / start_clip.w;
	// UE 5.9 LumenReflectionTracing.usf: skip screen trace if bias pushed start off-screen
	if (any(lessThan(start_ndc.xy, vec2(-1.0))) || any(greaterThan(start_ndc.xy, vec2(1.0)))) {
		o_hit_screen_uvz = vec3(start_ndc.xy * 0.5 + 0.5, start_ndc.z);
		o_last_visible_uvz = o_hit_screen_uvz;
		return;
	}
	vec3 ray_start_hiz = vec3((start_ndc.xy * 0.5 + 0.5) * ay_frame.hiz_uv_scale, start_ndc.z);

	vec3 origin_view = (ay_frame.world_to_view * vec4(p_ray_origin_world, 1.0)).xyz;
	vec3 dir_view = mat3(ay_frame.world_to_view) * p_ray_dir_world;
	float max_t = p_max_world_dist;
	if (dir_view.z > 1e-4) {
		float t_near = max((-0.15 - origin_view.z) / dir_view.z, 0.0);
		max_t = min(max_t, t_near);
	}
	if (max_t <= 1e-4) {
		o_hit_screen_uvz = vec3(start_ndc.xy * 0.5 + 0.5, start_ndc.z);
		o_last_visible_uvz = o_hit_screen_uvz;
		return;
	}

	vec3 end_world = p_ray_origin_world + p_ray_dir_world * max_t;
	vec4 end_clip = ay_frame.world_to_clip * vec4(end_world, 1.0);
	vec3 end_ndc = end_clip.xyz / max(abs(end_clip.w), 1e-5);
	vec3 ray_end_hiz = vec3((end_ndc.xy * 0.5 + 0.5) * ay_frame.hiz_uv_scale, end_ndc.z);

	float clip_t = clip_ray_to_screen_box(ray_start_hiz, ray_end_hiz, ay_frame.hiz_uv_scale);
	ray_end_hiz = ray_start_hiz + (ray_end_hiz - ray_start_hiz) * clip_t;

	vec3 ray_dir_hiz = ray_end_hiz - ray_start_hiz;
	if (dot(ray_dir_hiz.xy, ray_dir_hiz.xy) < 1e-10) {
		o_hit_screen_uvz = vec3(start_ndc.xy * 0.5 + 0.5, start_ndc.z);
		o_last_visible_uvz = o_hit_screen_uvz;
		return;
	}

	vec3 inv_dir = vec3(
			abs(ray_dir_hiz.x) > 1e-7 ? 1.0 / ray_dir_hiz.x : 1e7,
			abs(ray_dir_hiz.y) > 1e-7 ? 1.0 / ray_dir_hiz.y : 1e7,
			abs(ray_dir_hiz.z) > 1e-7 ? 1.0 / ray_dir_hiz.z : 1e7);

	vec2 floor_offset = vec2(ray_dir_hiz.x < 0.0 ? -0.005 : 1.005, ray_dir_hiz.y < 0.0 ? -0.005 : 1.005);

	// Sharp mirrors can resolve silhouettes smaller than one HiZ mip-0 texel.
	int base_mip = p_use_full_res_depth ? -1 : 0;
	vec2 base_texel = p_use_full_res_depth ? ay_frame.inv_screen_size * ay_frame.hiz_uv_scale : ay_frame.inv_hiz_size;
	int mip_level = base_mip;
	int max_mip = int(params.max_hiz_mip);
	float cur_t = 0.0;
	float last_above_t = 0.0;
	vec3 cur_hiz = ray_start_hiz;

	{
		vec2 xy_plane = (floor(cur_hiz.xy / base_texel) + floor_offset) * base_texel;
		vec2 t_xy = (xy_plane - ray_start_hiz.xy) * inv_dir.xy;
		cur_t = max(min(t_xy.x, t_xy.y), 0.0);
		cur_hiz = ray_start_hiz + cur_t * ray_dir_hiz;
	}

	uint iter = 0u;
	uint max_iter = params.max_hiz_iterations;

	while (mip_level >= base_mip && iter < max_iter && cur_t < 1.0) {
		float mip_scale = exp2(float(mip_level));
		vec2 mip_texel = mip_level < 0 ? base_texel : ay_frame.inv_hiz_size * mip_scale;
		vec2 mip_res = 1.0 / mip_texel;

		vec2 xy_plane = (floor(cur_hiz.xy * mip_res) + floor_offset) * mip_texel;
		float tile_z;
		if (mip_level < 0) {
			tile_z = textureLod(sampler2D(depth_buffer, point_sampler), cur_hiz.xy / ay_frame.hiz_uv_scale, 0.0).r;
		} else {
			tile_z = textureLod(sampler2D(hiz_texture, point_sampler), cur_hiz.xy, float(mip_level)).r;
		}

		vec3 plane_t = (vec3(xy_plane, tile_z) - ray_start_hiz) * inv_dir;
		float z_plane_t = (ray_dir_hiz.z < 0.0 && plane_t.z >= cur_t) ? plane_t.z : 1.0;

		float next_t = min(plane_t.x, plane_t.y);
		bool above_surface = cur_hiz.z > tile_z;
		bool skipped_tile = above_surface;

		if (above_surface && z_plane_t < next_t) {
			next_t = z_plane_t;
			skipped_tile = false;
		}
		if (skipped_tile) {
			last_above_t = min(next_t, 1.0);
		}

		cur_t = above_surface ? max(next_t, cur_t + 1e-5) : cur_t;
		cur_hiz = ray_start_hiz + cur_t * ray_dir_hiz;
		mip_level = skipped_tile ? min(mip_level + 1, max_mip) : (mip_level - 1);
		iter++;
	}

	cur_t = (iter > 0u) ? min(cur_t, 1.0) : 0.0;
	cur_hiz = ray_start_hiz + cur_t * ray_dir_hiz;

	if (mip_level < base_mip && cur_t < 1.0) {
		vec2 hit_screen_uv = cur_hiz.xy / ay_frame.hiz_uv_scale;
		float full_z = textureLod(sampler2D(depth_buffer, point_sampler), hit_screen_uv, 0.0).r;
		if (full_z > 0.0) {
			float hit_linear = ay_linearize_depth(hit_screen_uv, full_z);
			float ray_linear = ay_linearize_depth(hit_screen_uv, cur_hiz.z);
			float thickness = ay_frame.relative_depth_thickness * max(hit_linear, 0.1) + 0.035;
			o_hit = (ray_linear >= hit_linear - 0.015) && ((ray_linear - hit_linear) < thickness);
			if (o_hit) {
				cur_hiz.z = full_z;
			}
		}
		if (!o_hit) {
			cur_hiz = ray_start_hiz + last_above_t * ray_dir_hiz;
		}
	}

	// 2-step thin-geometry certainty check
	if (o_hit) {
		vec2 remain_xy = ray_end_hiz.xy - cur_hiz.xy;
		float remain_len = length(remain_xy);
		if (remain_len > 1e-5) {
			float search_t = min(length(base_texel * 2.0) / remain_len, 1.0);
			for (int s = 1; s <= 2; s++) {
				vec3 sample_hiz = cur_hiz + (float(s) * 0.5) * search_t * (ray_end_hiz - cur_hiz);
				if (all(greaterThan(sample_hiz.xy, vec2(0.0))) && all(lessThan(sample_hiz.xy, ay_frame.hiz_uv_scale))) {
					float sz = p_use_full_res_depth
							? textureLod(sampler2D(depth_buffer, point_sampler), sample_hiz.xy / ay_frame.hiz_uv_scale, 0.0).r
							: textureLod(sampler2D(hiz_texture, point_sampler), sample_hiz.xy, 0.0).r;
					if (sample_hiz.z > sz) {
						o_uncertain = true;
					}
				}
			}
		}
	}

	o_hit_screen_uvz = vec3(cur_hiz.xy / ay_frame.hiz_uv_scale, cur_hiz.z);
	vec3 last_vis = ray_start_hiz + clamp(last_above_t, 0.0, 1.0) * ray_dir_hiz;
	o_last_visible_uvz = vec3(last_vis.xy / ay_frame.hiz_uv_scale, last_vis.z);
}

void main() {
	ivec2 trace_coord = ivec2(gl_GlobalInvocationID.xy);
	ivec2 tid = ivec2(gl_LocalInvocationID.xy);
	uint lid = uint(tid.y * 8 + tid.x);

	if (lid == 0u) {
		shared_local_count = 0u;
		shared_global_base = 0u;
	}
	shared_slot_flags[lid] = 0u;

	bool needs_world_trace = false;
	vec3 world_pos = vec3(0.0);
	vec3 world_normal = vec3(0.0, 1.0, 0.0);
	vec3 ray_dir = vec3(0.0, 1.0, 0.0);
	float last_vis_dist = 0.0;
	uint meta_flags = 0u;

	if (all(lessThan(trace_coord, params.trace_size))) {
		ivec2 full_pos = clamp(trace_coord * 2 + ay_glossy_subpixel_jitter(ay_frame.frame_index), ivec2(0), ay_frame.screen_size - ivec2(1));
		float dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), full_pos, 0).r;
		bool valid_glossy = false;
		float roughness = 1.0;
		bool is_dynamic = false;

		if (dev_z > 0.0) {
			vec4 nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), full_pos, 0);
			ay_decode_normal_roughness(nr, world_normal, roughness, is_dynamic);
			valid_glossy = (roughness < ay_frame.max_roughness_glossy);
		}

		if (!valid_glossy) {
			imageStore(dst_glossy_radiance, trace_coord, vec4(0.0));
			imageStore(dst_glossy_hit, trace_coord, uvec4(0u));
			imageStore(dst_glossy_ray_dir_pdf, trace_coord, vec4(0.0));
		} else {
			vec2 full_uv = (vec2(full_pos) + 0.5) * ay_frame.inv_screen_size;
			vec3 view_pos = ay_reconstruct_view_pos(full_uv, dev_z);
			world_pos = (ay_frame.view_to_world * vec4(view_pos, 1.0)).xyz;
			float linear_depth = max(-view_pos.z, 0.01);

			vec3 v_world = normalize(ay_frame.camera_position.xyz - world_pos);
			float eff_rough = ay_apply_smooth_bias(roughness, 0.08);
			float ray_pdf = 1e4;

			if (eff_rough < 0.005) {
				ray_dir = normalize(reflect(-v_world, world_normal));
			} else {
				// 64x64x16 3D STBN blue noise + UE 5.9 GGXSamplingBias (0.15) to trim noisy lobe tail
				vec2 u = texelFetch(sampler3D(blue_noise_tex, point_sampler), ivec3((trace_coord + ivec2(29, 13)) & 63, int(ay_frame.frame_index & 15u)), 0).rg;
				u.x *= (1.0 - 0.15);
				mat3 tbn = ay_tangent_basis(world_normal);
				vec4 h_pdf = sample_vndf_ggx(u, clamp(eff_rough * eff_rough, 0.0004, 1.0), v_world, tbn);
				ray_dir = normalize(reflect(-v_world, h_pdf.xyz));
				ray_pdf = h_pdf.w;

				// Safety guard against rare grazing microfacet ray dipping under geometric surface
				if (dot(ray_dir, world_normal) <= 0.001) {
					ray_dir = normalize(reflect(-v_world, world_normal));
					ray_pdf = max(ray_pdf, 1.0);
				}
			}

			imageStore(dst_glossy_ray_dir_pdf, trace_coord, vec4(ray_dir, ray_pdf));

			vec3 ray_origin = apply_screen_space_ray_bias(world_pos, world_normal, full_uv, dev_z, linear_depth) + ray_dir * 0.02;

			bool b_hit = false;
			bool b_uncertain = false;
			vec3 hit_uvz;
			vec3 last_vis_uvz;
			bool has_world = (ay_frame.flags & AY_FLAG_HAS_WORLD_SCENE) != 0u;
			bool sharp_mirror = has_world && eff_rough <= 0.04;
			trace_hiz_glossy(ray_origin, ray_dir, ay_frame.max_screen_trace_dist, sharp_mirror, b_hit, b_uncertain, hit_uvz, last_vis_uvz);
			b_hit = b_hit && !b_uncertain;


			vec3 hit_world_pos = ay_reconstruct_world_pos(hit_uvz.xy, hit_uvz.z);
			float hit_dist = clamp(length(hit_world_pos - world_pos), 0.0, ay_frame.max_world_trace_dist);
			vec3 radiance = vec3(0.0);
			bool b_moving = is_dynamic;
			float ign = texelFetch(sampler3D(blue_noise_tex, point_sampler), ivec3((trace_coord + ivec2(5, 43)) & 63, int((ay_frame.frame_index + 5u) & 15u)), 0).r;

			if (b_hit) {
				vec2 screen_delta_px = (hit_uvz.xy - full_uv) * vec2(ay_frame.screen_size);
				if (dot(screen_delta_px, screen_delta_px) < 4.0 || hit_dist < 0.05) {
					b_hit = false;
					b_uncertain = true;
				} else {
					ivec2 hit_px = clamp(ivec2(hit_uvz.xy * vec2(ay_frame.screen_size)), ivec2(0), ay_frame.screen_size - ivec2(1));
					vec4 hit_nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), hit_px, 0);
					vec3 hit_normal;
					float hit_r;
					bool hit_dyn;
					ay_decode_normal_roughness(hit_nr, hit_normal, hit_r, hit_dyn);
					// A valid front-facing hit MUST oppose ray_dir (dot < 0). Reject coplanar floor/wall/sphere self-hits!
					float hit_facing = dot(hit_normal, ray_dir);
					if (hit_facing > -0.02) {
						b_hit = false;
						b_uncertain = true;
					} else if (sharp_mirror) {
						// HZB treats each depth texel as a slab. Check that the mirror ray also
						// intersects the real surface's tangent plane within that texel.
						vec2 texel_center = (vec2(hit_px) + 0.5) * ay_frame.inv_screen_size;
						vec3 plane_point = ay_reconstruct_world_pos(texel_center, hit_uvz.z);
						float t_plane = dot(plane_point - ray_origin, hit_normal) / hit_facing;
						vec3 plane_hit = ray_origin + ray_dir * t_plane;
						vec4 plane_clip = ay_frame.world_to_clip * vec4(plane_hit, 1.0);
						vec3 plane_ndc = plane_clip.xyz / max(plane_clip.w, 1e-5);
						vec2 plane_uv = plane_ndc.xy * 0.5 + 0.5;
						vec2 texel_offset = abs(plane_uv - texel_center) / ay_frame.inv_screen_size;
						if (t_plane <= 0.0 || plane_clip.w <= 0.0 || any(greaterThan(texel_offset, vec2(0.5)))) {
							b_hit = false;
							b_uncertain = true;
						} else {
							hit_uvz = vec3(plane_uv, plane_ndc.z);
							hit_world_pos = plane_hit;
							hit_dist = min(length(plane_hit - world_pos), ay_frame.max_world_trace_dist);
						}
					}
					b_moving = b_moving || hit_dyn;
				}
			}

			bool rejected_at_edge = false;
			bool rejected_by_history = false;
			if (b_hit) {
				vec4 prev_clip = ay_frame.prev_world_to_clip * vec4(hit_world_pos, 1.0);
				if (prev_clip.w <= 1e-5) {
					b_hit = false;
					rejected_by_history = true;
				} else {
					vec3 prev_ndc = prev_clip.xyz / prev_clip.w;
					vec2 prev_uv = prev_ndc.xy * 0.5 + 0.5;
					float vignette = min(ay_compute_screen_vignette(hit_uvz.xy), ay_compute_screen_vignette(prev_uv));
					if (any(lessThan(prev_uv, vec2(0.002))) || any(greaterThan(prev_uv, vec2(0.998))) || (has_world ? (vignette < ign) : (vignette <= 1e-4))) {
						b_hit = false;
						rejected_at_edge = true;
					}

					if (b_hit) {
						// UE 5.9 LumenReflectionTracing.usf (L193): noise-dithered relative depth check + 2x2 min-error
						// so subpixel camera motion on curved/slanted reflectors does not spuriously reject valid screen hits.
						vec2 texel = ay_frame.inv_screen_size;
						float min_err = 1e6;
						bool any_prev_valid = false;
						for (int py = 0; py < 2; py++) {
							for (int px = 0; px < 2; px++) {
								vec2 puv = clamp(prev_uv + (vec2(float(px), float(py)) - vec2(0.5)) * texel, vec2(0.001), vec2(0.999));
								float pz = textureLod(sampler2D(prev_z_buffer, point_sampler), puv, 0.0).r;
								if (pz > 0.0) {
									any_prev_valid = true;
									min_err = min(min_err, abs(pz - prev_ndc.z));
								}
							}
						}
						float hist_thresh = 0.075 * mix(0.5, 2.0, ign) * max(prev_ndc.z, 0.01);
						if (!any_prev_valid || min_err > hist_thresh) {
							b_hit = false;
							rejected_by_history = true;
						}
					}

					if (b_hit) {
						// Cone-aware mip sampling: razor-sharp mip 0 for mirrors, prefiltered mip for rougher glossy surfaces
						float cone_mip = clamp(log2(max(eff_rough * eff_rough * hit_dist * 40.0, 1.0)), 0.0, 3.0);
						vec3 col = textureLod(sampler2D(prev_scene_color, linear_sampler_mipmaps), prev_uv, cone_mip).rgb;
						col *= ay_frame.prev_camera_position.w;
						col = ay_clamp_firefly(col, ay_frame.max_ray_intensity);
						radiance = has_world ? col : mix(sample_sky_reflection(ray_dir, eff_rough), col, vignette);
					}
				}
			}

			if (!b_hit) {
				if (has_world) {
					if (!rejected_at_edge && !rejected_by_history && !b_uncertain && last_vis_uvz.z > 0.0) {
						vec3 last_vis_world = ay_reconstruct_world_pos(last_vis_uvz.xy, last_vis_uvz.z);
						last_vis_dist = clamp(length(last_vis_world - world_pos), 0.0, ay_frame.max_screen_trace_dist);
					}
					hit_dist = last_vis_dist;
					radiance = vec3(0.0);
					// UE 5.9 RadianceCacheMinRoughness: sharp mirrors (eff_rough < 0.22) trace full World SDF instead of blurry 8x8 RC!
					bool b_skip_rc = (eff_rough < 0.22);
					meta_flags = (b_moving ? 1u : 0u) | (b_skip_rc ? 2u : 0u);
					needs_world_trace = true;
				} else {
					radiance = sample_sky_reflection(ray_dir, eff_rough);
					hit_dist = ay_frame.max_world_trace_dist;
				}
			}

#ifdef AY_RAY_STATS
			if (ay_stats_capture()) {
				uint stats_index = uint(trace_coord.y * ay_frame.hiz_size.x + trace_coord.x);
				ay_stats.values[stats_index] = 1u | (b_hit ? 2u : 0u);
			}
#endif
			imageStore(dst_glossy_radiance, trace_coord, vec4(radiance, 1.0));
			imageStore(dst_glossy_hit, trace_coord, uvec4(ay_encode_probe_ray_hit(hit_dist, b_hit, b_moving, false), 0u, 0u, 0u));
		}
	}

	// Pure shared-memory compaction for misses (zero subgroup ops -> 100% WebGPU Core compliant)
	shared_slot_flags[lid] = needs_world_trace ? 1u : 0u;
	barrier();

	for (uint offset = 1u; offset < 64u; offset <<= 1u) {
		uint val = (lid >= offset) ? shared_slot_flags[lid - offset] : 0u;
		barrier();
		shared_slot_flags[lid] += val;
		barrier();
	}

	if (lid == 63u) {
		shared_local_count = shared_slot_flags[63];
		if (shared_local_count > 0u) {
			shared_global_base = atomicAdd(compact_count.count, shared_local_count);
		}
	}
	barrier();

	if (needs_world_trace) {
		uint dst_idx = shared_global_base + (shared_slot_flags[lid] - 1u);
		if (dst_idx < compact_count.max_rays) {
			uint packed_coord = (uint(trace_coord.x) & 0xFFFFu) | ((uint(trace_coord.y) & 0xFFFFu) << 16u);
			AyCompactedRay entry;
			entry.origin_dist = vec4(world_pos, last_vis_dist);
			entry.dir_packed = vec4(ray_dir, uintBitsToFloat(packed_coord));
			entry.normal_meta = vec4(world_normal, uintBitsToFloat(meta_flags));
			compacted_rays.rays[dst_idx] = entry;
		}
	}
}
#endif

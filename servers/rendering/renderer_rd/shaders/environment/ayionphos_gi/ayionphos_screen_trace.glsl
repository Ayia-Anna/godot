#[compute]

#version 450

#VERSION_DEFINES

// Each 8x8 workgroup traces all octahedral rays for one Screen Probe.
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


layout(set = 0, binding = 1) uniform texture2D depth_buffer;
layout(set = 0, binding = 2) uniform texture2D hiz_texture;
layout(set = 0, binding = 3) uniform texture2D prev_scene_color;
layout(set = 0, binding = 4) uniform texture2D prev_z_buffer;
layout(set = 0, binding = 5) uniform texture2D probe_linear_z;
layout(set = 0, binding = 6) uniform texture2D probe_normal;
layout(set = 0, binding = 7) uniform texture2D probe_world_pos;
layout(set = 0, binding = 8) uniform sampler point_sampler;
layout(set = 0, binding = 9) uniform sampler linear_sampler;
layout(set = 0, binding = 10, std430) restrict readonly buffer AdaptiveProbeBuf {
	uint data[];
}
adaptive_probes;

layout(rgba16f, set = 0, binding = 11) uniform restrict writeonly image2D dst_trace_radiance;
layout(r32ui, set = 0, binding = 12) uniform restrict writeonly uimage2D dst_trace_hit;
layout(set = 0, binding = 13) uniform texture2D normal_roughness_buffer;
layout(set = 0, binding = 14) uniform texture3D blue_noise_tex;
layout(set = 0, binding = 15) uniform utexture2D sis_ray_info;

#ifdef USE_RADIANCE_OCTMAP_ARRAY
layout(set = 1, binding = 0) uniform texture2DArray sky_irradiance;
#else
layout(set = 1, binding = 0) uniform texture2D sky_irradiance;
#endif
layout(set = 1, binding = 1) uniform sampler linear_sampler_mipmaps;

layout(push_constant, std430) uniform Params {
	uint max_hiz_iterations;
	uint max_hiz_mip;
	float hiz_thickness_steps;
	float pad0;
}
params;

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

// Compute pixel-corner normal bias (UE 5.9 ApplyScreenSpaceRayBias) to prevent self-intersection with point-sampled depth.
vec3 apply_screen_space_ray_bias(vec3 p_world_pos, vec3 p_world_normal, vec2 p_screen_uv, float p_device_z, float p_linear_depth) {
	vec2 corner_uv = p_screen_uv + 0.5 * ay_frame.inv_screen_size;
	vec3 corner_world = ay_reconstruct_world_pos(corner_uv, p_device_z);
	float normal_bias = abs(dot(corner_world - p_world_pos, p_world_normal)) * 3.0 + 0.02 + p_linear_depth * 0.008;
	return p_world_pos + p_world_normal * normal_bias;
}

// Clip ray segment [p0, p1] against [0, bound] in XY and [0, 1] in Z. Returns tmax in [0, 1].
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

// Reverse-Z Stackless Hi-Z Traversal adapted from UE 5.9 HZBTracing.ush.
// Godot Reverse-Z: near = 1.0, far = 0.0. Above surface means ray_z > tile_closest_z.
void trace_hiz_screen(
		vec3 p_ray_origin_world,
		vec3 p_ray_dir_world,
		float p_max_world_dist,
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
	vec3 ray_start_hiz = vec3((start_ndc.xy * 0.5 + 0.5) * ay_frame.hiz_uv_scale, start_ndc.z);

	// Clamp ray world end before camera near plane (view_z == -0.02) so NDC projection stays valid
	vec3 origin_view = (ay_frame.world_to_view * vec4(p_ray_origin_world, 1.0)).xyz;
	vec3 dir_view = mat3(ay_frame.world_to_view) * p_ray_dir_world;
	float max_t = p_max_world_dist;
	if (dir_view.z > 1e-4) {
		// Moving toward camera (view space looks down -Z)
		float t_near = max((-0.05 - origin_view.z) / dir_view.z, 0.0);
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

	int mip_level = 0;
	int max_mip = int(params.max_hiz_mip);
	float cur_t = 0.0;
	float last_above_t = 0.0;
	vec3 cur_hiz = ray_start_hiz;

	// Step out of starting Hi-Z cell without hit test to avoid self-intersection
	{
		vec2 mip_res = vec2(ay_frame.hiz_size);
		vec2 xy_plane = (floor(cur_hiz.xy * mip_res) + floor_offset) * ay_frame.inv_hiz_size;
		vec2 t_xy = (xy_plane - ray_start_hiz.xy) * inv_dir.xy;
		cur_t = max(min(t_xy.x, t_xy.y), 0.0);
		cur_hiz = ray_start_hiz + cur_t * ray_dir_hiz;
	}

	uint iter = 0u;
	uint max_iter = params.max_hiz_iterations;

	while (mip_level >= 0 && iter < max_iter && cur_t < 1.0) {
		float mip_scale = exp2(float(mip_level));
		vec2 mip_texel = ay_frame.inv_hiz_size * mip_scale;
		vec2 mip_res = 1.0 / mip_texel;

		vec2 xy_plane = (floor(cur_hiz.xy * mip_res) + floor_offset) * mip_texel;
		float tile_z = textureLod(sampler2D(hiz_texture, point_sampler), cur_hiz.xy, float(mip_level)).r;

		vec3 plane_t = (vec3(xy_plane, tile_z) - ray_start_hiz) * inv_dir;
		// In Reverse-Z, moving away from camera means ray_dir_hiz.z < 0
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

	if (mip_level < 0 && cur_t < 1.0) {
		vec2 hit_screen_uv = cur_hiz.xy / ay_frame.hiz_uv_scale;
		float full_z = textureLod(sampler2D(depth_buffer, point_sampler), hit_screen_uv, 0.0).r;
		if (full_z > 0.0) {
			float hit_linear = ay_linearize_depth(hit_screen_uv, full_z);
			float ray_linear = ay_linearize_depth(hit_screen_uv, cur_hiz.z);
			float thickness = ay_frame.relative_depth_thickness * max(hit_linear, 0.1) + 0.04;
			o_hit = (ray_linear >= hit_linear - 0.02) && ((ray_linear - hit_linear) < thickness);
			if (o_hit) {
				cur_hiz.z = full_z;
			}
		}
		if (!o_hit) {
			cur_hiz = ray_start_hiz + last_above_t * ray_dir_hiz;
		}
	}

	// Optional 2-step thin-geometry certainty check
	if (o_hit && params.hiz_thickness_steps > 0.5) {
		vec2 remain_xy = ray_end_hiz.xy - cur_hiz.xy;
		float remain_len = length(remain_xy);
		if (remain_len > 1e-5) {
			float search_t = min(length(ay_frame.inv_hiz_size * params.hiz_thickness_steps) / remain_len, 1.0);
			for (int s = 1; s <= 2; s++) {
				vec3 sample_hiz = cur_hiz + (float(s) * 0.5) * search_t * (ray_end_hiz - cur_hiz);
				if (all(greaterThan(sample_hiz.xy, vec2(0.0))) && all(lessThan(sample_hiz.xy, ay_frame.hiz_uv_scale))) {
					float sz = textureLod(sampler2D(hiz_texture, point_sampler), sample_hiz.xy, 0.0).r;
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
	ivec2 probe_atlas_coord = ivec2(gl_WorkGroupID.xy);
	ivec2 texel_coord = ivec2(gl_LocalInvocationID.xy);

	uint trace_res = ay_frame.probe_trace_res;
	if (any(greaterThanEqual(texel_coord, ivec2(int(trace_res))))) {
		return;
	}

	uint probe_index = uint(probe_atlas_coord.y * ay_frame.probe_atlas_size.x + probe_atlas_coord.x);
	uint adaptive_count = min(adaptive_probes.data[0], ay_frame.max_adaptive_probes);
	uint total_probes = ay_frame.num_uniform_probes + adaptive_count;

	ivec2 trace_buf_coord = probe_atlas_coord * int(trace_res) + texel_coord;
	if (probe_index >= total_probes || probe_atlas_coord.x >= ay_frame.probe_atlas_size.x) {
		imageStore(dst_trace_radiance, trace_buf_coord, vec4(0.0));
		imageStore(dst_trace_hit, trace_buf_coord, uvec4(ay_encode_probe_ray_hit(0.0, false, false, false), 0u, 0u, 0u));
		return;
	}

	float p_depth = texelFetch(sampler2D(probe_linear_z, point_sampler), probe_atlas_coord, 0).r;
	if (p_depth <= 0.0) {
		imageStore(dst_trace_radiance, trace_buf_coord, vec4(0.0));
		imageStore(dst_trace_hit, trace_buf_coord, uvec4(ay_encode_probe_ray_hit(ay_frame.max_world_trace_dist, false, false, false), 0u, 0u, 0u));
		return;
	}

	vec4 world_pos_meta = texelFetch(sampler2D(probe_world_pos, point_sampler), probe_atlas_coord, 0);
	vec3 probe_world_pos = world_pos_meta.xyz;
	bool probe_is_dynamic = world_pos_meta.w > 0.5;
	vec2 oct_n = texelFetch(sampler2D(probe_normal, point_sampler), probe_atlas_coord, 0).rg;
	vec3 probe_world_normal = ay_oct_to_unit_vec(oct_n);

	// Reconstruct probe screen UV
	ivec2 probe_screen_pos;
	if (probe_index < ay_frame.num_uniform_probes) {
		probe_screen_pos = ay_uniform_probe_screen_pos(probe_atlas_coord, ay_frame.frame_index);
	} else {
		uint packed_pos = adaptive_probes.data[1u + (probe_index - ay_frame.num_uniform_probes)];
		probe_screen_pos = ivec2(int(packed_pos & 0xFFFFu), int((packed_pos >> 16u) & 0xFFFFu));
	}
	vec2 probe_screen_uv = (vec2(probe_screen_pos) + 0.5) * ay_frame.inv_screen_size;
	float probe_dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), probe_screen_pos, 0).r;

	// Decode Structured Importance Sampling (SIS) ray direction with 64x64x16 3D STBN blue noise
	uint ray_info = texelFetch(usampler2D(sis_ray_info, point_sampler), trace_buf_coord, 0).r;
	if ((ray_info & 0x80000000u) == 0u) {
		imageStore(dst_trace_radiance, trace_buf_coord, vec4(0.0, 0.0, 0.0, 0.0));
		imageStore(dst_trace_hit, trace_buf_coord, uvec4(ay_encode_probe_ray_hit(0.0, true, false, false), 0u, 0u, 0u));
		return;
	}
	uvec2 src_texel = uvec2(ray_info & 0xFFu, (ray_info >> 8u) & 0xFFu);
	uint ray_level = (ray_info >> 16u) & 3u;
	float mip_size = float(trace_res << (1u - ray_level));
	vec2 jitter = texelFetch(sampler3D(blue_noise_tex, point_sampler), ivec3(probe_atlas_coord & 63, int(ay_frame.frame_index & 15u)), 0).rg;
	vec2 ray_oct_uv = (vec2(src_texel) + mix(vec2(0.15), vec2(0.85), jitter)) / mip_size;
	vec3 ray_dir = ay_oct_to_unit_vec(ray_oct_uv);

	// Skip rays pointing behind the surface hemisphere
	if (dot(ray_dir, probe_world_normal) < -0.15) {
		imageStore(dst_trace_radiance, trace_buf_coord, vec4(0.0, 0.0, 0.0, 0.0));
		imageStore(dst_trace_hit, trace_buf_coord, uvec4(ay_encode_probe_ray_hit(0.0, true, false, false), 0u, 0u, 0u));
		return;
	}

	vec3 ray_origin = apply_screen_space_ray_bias(probe_world_pos, probe_world_normal, probe_screen_uv, probe_dev_z, p_depth) + ray_dir * 0.03;

	bool b_hit = false;
	bool b_uncertain = false;
	vec3 hit_uvz;
	vec3 last_vis_uvz;
	trace_hiz_screen(ray_origin, ray_dir, ay_frame.max_screen_trace_dist, b_hit, b_uncertain, hit_uvz, last_vis_uvz);

	b_hit = b_hit && !b_uncertain;

	vec3 hit_world_pos = ay_reconstruct_world_pos(hit_uvz.xy, hit_uvz.z);
	float hit_dist = clamp(length(hit_world_pos - probe_world_pos), 0.0, ay_frame.max_world_trace_dist);
	vec3 radiance = vec3(0.0);
	bool b_moving = probe_is_dynamic;
	float ign = texelFetch(sampler3D(blue_noise_tex, point_sampler), ivec3((trace_buf_coord + ivec2(19, 37)) & 63, int((ay_frame.frame_index + 7u) & 15u)), 0).r;

	// Reject self-intersections: require minimum screen travel, minimum world travel, and opposing hit normal
	if (b_hit) {
		vec2 screen_delta_px = (hit_uvz.xy - probe_screen_uv) * vec2(ay_frame.screen_size);
		if (dot(screen_delta_px, screen_delta_px) < 9.0 || hit_dist < 0.12) {
			b_hit = false;
		} else {
			ivec2 hit_px = clamp(ivec2(hit_uvz.xy * vec2(ay_frame.screen_size)), ivec2(0), ay_frame.screen_size - ivec2(1));
			vec4 hit_nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), hit_px, 0);
			vec3 hit_normal;
			float hit_r;
			bool hit_dyn;
			ay_decode_normal_roughness(hit_nr, hit_normal, hit_r, hit_dyn);
			// Discard hits on coplanar same-facing surfaces (prevents flat wall/floor self-feedback)
			if (dot(hit_normal, ray_dir) > 0.15) {
				b_hit = false;
			}
			b_moving = b_moving || hit_dyn;
		}
	}

	bool rejected_at_edge = false;
	if (b_hit) {
		// Reproject hit point into previous frame color buffer
		vec4 prev_clip = ay_frame.prev_world_to_clip * vec4(hit_world_pos, 1.0);
		if (prev_clip.w <= 1e-5) {
			b_hit = false;
		} else {
			vec3 prev_ndc = prev_clip.xyz / prev_clip.w;
			vec2 prev_uv = prev_ndc.xy * 0.5 + 0.5;
			float vignette = min(ay_compute_screen_vignette(hit_uvz.xy), ay_compute_screen_vignette(prev_uv));
			bool has_world = (ay_frame.flags & AY_FLAG_HAS_WORLD_SCENE) != 0u;
			// Match UE 5.9 LumenScreenProbeTracing.usf: stochastically hand off screen-border hits to World Trace
			// using 8-frame cyclic IGN so camera movement has no hard Screen->World border seam.
			if (any(lessThan(prev_uv, vec2(0.002))) || any(greaterThan(prev_uv, vec2(0.998))) || (has_world ? (vignette < ign) : (vignette <= 1e-4))) {
				b_hit = false;
				rejected_at_edge = true;
			}

			if (b_hit) {
				float prev_dev_z = textureLod(sampler2D(prev_z_buffer, point_sampler), prev_uv, 0.0).r;
				if (prev_dev_z <= 0.0) {
					b_hit = false;
				} else {
					float prev_depth_diff = abs(prev_dev_z - prev_ndc.z);
					if (prev_depth_diff > 0.05 * max(prev_ndc.z, 0.01)) {
						b_hit = false;
					}
				}
			}

			if (b_hit) {
				// Use filtered mip of prev_scene_color proportional to hit distance for cleaner diffuse energy gathering
				float color_mip = clamp(log2(max(hit_dist * 1.5, 1.0)), 0.0, 3.0);
				vec3 col = textureLod(sampler2D(prev_scene_color, linear_sampler_mipmaps), prev_uv, color_mip).rgb;
				col *= ay_frame.prev_camera_position.w;
				col = ay_clamp_firefly(col, ay_frame.max_ray_intensity);
				if (ay_frame.sky_leaking > 0.001) {
					col += sample_sky_fallback(ray_dir) * ay_frame.sky_leaking;
				}
				// When World Scene is active, NEVER mix outdoor sky into a valid indoor screen hit near screen borders!
				// Border rejections are handed off to World Trace instead.
				radiance = has_world ? col : mix(sample_sky_fallback(ray_dir), col, vignette);
			}
		}
	}

	// When World Scene is active, hand off unhit rays to World Trace via compacted queue.
	// Store last_visible_dist so World Trace can start right where screen-tracing confirmed empty space.
	if (!b_hit) {
		if ((ay_frame.flags & AY_FLAG_HAS_WORLD_SCENE) != 0u) {
			float last_vis_dist = 0.0;
			// Match UE 5.9 LumenScreenProbeTracing.usf (bWriteDepthOnMiss = !bUncertain):
			// Do not advance start distance past thin uncertain screen geometry so World Trace can still hit it.
			if (!rejected_at_edge && !b_uncertain && last_vis_uvz.z > 0.0) {
				vec3 last_vis_world = ay_reconstruct_world_pos(last_vis_uvz.xy, last_vis_uvz.z);
				last_vis_dist = clamp(length(last_vis_world - probe_world_pos), 0.0, ay_frame.max_screen_trace_dist);
			}
			hit_dist = last_vis_dist;
			radiance = vec3(0.0);
		} else {
			radiance = sample_sky_fallback(ray_dir);
			hit_dist = ay_frame.max_world_trace_dist;
		}
	}

	if (ay_frame.debug_mode == AY_DEBUG_TRACE_SOURCES) {
		if (b_hit) {
			radiance = vec3(1.0, 0.15, 0.1);
		} else if ((ay_frame.flags & AY_FLAG_HAS_WORLD_SCENE) == 0u) {
			radiance = vec3(0.1, 0.75, 1.0);
		}
	}

#ifdef AY_RAY_STATS
	if (ay_stats_capture()) {
		uint stats_index = uint(trace_buf_coord.y * (ay_frame.probe_atlas_size.x * int(trace_res)) + trace_buf_coord.x);
		ay_stats.values[stats_index] = 1u | (b_hit ? 2u : 0u);
	}
#endif

	// Alpha = 1.0 marks a valid hemisphere ray for filtering & SH projection.
	imageStore(dst_trace_radiance, trace_buf_coord, vec4(radiance, 1.0));
	imageStore(dst_trace_hit, trace_buf_coord, uvec4(ay_encode_probe_ray_hit(hit_dist, b_hit, b_moving, false), 0u, 0u, 0u));
}

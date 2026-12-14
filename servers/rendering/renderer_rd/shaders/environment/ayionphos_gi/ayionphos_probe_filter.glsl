#[compute]

#version 450

#VERSION_DEFINES

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"

layout(set = 0, binding = 1) uniform texture2D src_radiance;
layout(set = 0, binding = 2) uniform utexture2D src_trace_hit;
layout(set = 0, binding = 3) uniform texture2D probe_linear_z;
layout(set = 0, binding = 4) uniform texture2D probe_world_pos;
layout(set = 0, binding = 5) uniform texture2D prev_probe_linear_z;
layout(set = 0, binding = 6) uniform texture2D prev_probe_world_pos;
layout(set = 0, binding = 7) uniform texture2D prev_probe_radiance;
layout(set = 0, binding = 8) uniform sampler point_sampler;
layout(set = 0, binding = 9, std430) restrict readonly buffer AdaptiveProbeBuf {
	uint data[];
}
adaptive_probes;

layout(rgba16f, set = 0, binding = 10) uniform restrict writeonly image2D dst_filtered_radiance;

layout(push_constant, std430) uniform Params {
	float max_radiance_hit_angle;
	float position_weight_scale;
	float temporal_weight;
	uint pass_index;
}
params;

void gather_neighbor_ray(
		ivec2 p_neighbor_tile,
		ivec2 p_texel_coord,
		vec3 p_world_pos,
		vec3 p_ray_dir,
		float p_scene_depth,
		float p_my_hit_dist,
		bool p_relax_angle,
		inout vec3 io_radiance,
		inout float io_weight) {
	if (any(lessThan(p_neighbor_tile, ivec2(0))) || any(greaterThanEqual(p_neighbor_tile, ay_frame.probe_grid_size))) {
		return;
	}

	float n_depth = texelFetch(sampler2D(probe_linear_z, point_sampler), p_neighbor_tile, 0).r;
	if (n_depth <= 0.0) {
		return;
	}

	float rel_depth_diff = abs(n_depth - p_scene_depth) / max(p_scene_depth, 0.01);
	float pos_w = exp2(-params.position_weight_scale * rel_depth_diff * rel_depth_diff);
	if (pos_w <= 0.005) {
		return;
	}

	ivec2 n_trace_coord = p_neighbor_tile * int(ay_frame.probe_trace_res) + p_texel_coord;
	vec4 n_rad = texelFetch(sampler2D(src_radiance, point_sampler), n_trace_coord, 0);
	if (n_rad.a < 0.5) {
		return;
	}

	float n_hit_dist;
	bool n_hit;
	bool n_moving;
	bool n_rc;
	ay_decode_probe_ray_hit(texelFetch(usampler2D(src_trace_hit, point_sampler), n_trace_coord, 0).r, n_hit_dist, n_hit, n_moving, n_rc);

	float angle_w = 1.0;
	if (!p_relax_angle) {
		// UE 5.9 Lumen contact-shadow preservation: clamp neighbor hit distance to our own
		float clamped_dist = min(n_hit_dist, max(p_my_hit_dist, 0.05));
		vec3 n_world_pos = texelFetch(sampler2D(probe_world_pos, point_sampler), p_neighbor_tile, 0).xyz;
		vec3 n_hit_pos = n_world_pos + p_ray_dir * clamped_dist;
		vec3 to_n_hit = n_hit_pos - p_world_pos;
		float to_len = length(to_n_hit);
		if (to_len > 1e-4) {
			float cos_ang = clamp(dot(to_n_hit / to_len, p_ray_dir), -1.0, 1.0);
			float ang = acos(cos_ang);
			angle_w = 1.0 - clamp(ang / max(params.max_radiance_hit_angle, 0.05), 0.0, 1.0);
		}
	}

	float w = pos_w * angle_w;
	io_radiance += n_rad.rgb * w;
	io_weight += w;
}

void main() {
	ivec2 global_coord = ivec2(gl_GlobalInvocationID.xy);
	int trace_res = int(ay_frame.probe_trace_res);
	ivec2 probe_atlas_coord = global_coord / trace_res;
	ivec2 texel_coord = global_coord - probe_atlas_coord * trace_res;

	uint probe_index = uint(probe_atlas_coord.y * ay_frame.probe_atlas_size.x + probe_atlas_coord.x);
	uint adaptive_count = min(adaptive_probes.data[0], ay_frame.max_adaptive_probes);
	uint total_probes = ay_frame.num_uniform_probes + adaptive_count;

	if (probe_atlas_coord.x >= ay_frame.probe_atlas_size.x || probe_index >= total_probes) {
		return;
	}

	float scene_depth = texelFetch(sampler2D(probe_linear_z, point_sampler), probe_atlas_coord, 0).r;
	if (scene_depth <= 0.0) {
		imageStore(dst_filtered_radiance, global_coord, vec4(0.0));
		return;
	}

	vec4 self_rad = texelFetch(sampler2D(src_radiance, point_sampler), global_coord, 0);
	if (self_rad.a < 0.5) {
		imageStore(dst_filtered_radiance, global_coord, vec4(0.0));
		return;
	}

	float my_hit_dist;
	bool my_hit;
	bool my_moving;
	bool my_rc;
	ay_decode_probe_ray_hit(texelFetch(usampler2D(src_trace_hit, point_sampler), global_coord, 0).r, my_hit_dist, my_hit, my_moving, my_rc);

	vec4 pos_meta = texelFetch(sampler2D(probe_world_pos, point_sampler), probe_atlas_coord, 0);
	vec3 world_pos = pos_meta.xyz;
	bool is_dynamic = pos_meta.w > 0.5;

	ivec2 screen_tile_coord;
	if (probe_index < ay_frame.num_uniform_probes) {
		screen_tile_coord = probe_atlas_coord;
	} else {
		uint packed_pos = adaptive_probes.data[1u + (probe_index - ay_frame.num_uniform_probes)];
		ivec2 sp = ivec2(int(packed_pos & 0xFFFFu), int((packed_pos >> 16u) & 0xFFFFu));
		screen_tile_coord = clamp(sp / int(ay_frame.probe_downsample_factor), ivec2(0), ay_frame.probe_grid_size - ivec2(1));
	}

	vec2 ray_oct_uv = (vec2(texel_coord) + 0.5) / float(trace_res);
	vec3 ray_dir = ay_oct_to_unit_vec(ray_oct_uv);

	// Match UE 5.9 LumenScreenProbeFiltering.usf (SCREEN_PROBE_DISOCCLUSION + GLumenScreenProbeTemporalFilterProbes = 0):
	// Reproject into previous-frame probe depth/position to detect disocclusion (relaxes angle weight only).
	// Optional probe-level temporal blend only runs when params.temporal_weight > 0.001.
	vec3 hist_rad_sum = vec3(0.0);
	float hist_w_sum = 0.0;
	bool has_valid_history = false;
	bool do_probe_temporal = (params.temporal_weight > 0.001);
	if (params.pass_index == 0u && !is_dynamic && (ay_frame.flags & AY_FLAG_RESET_HISTORY) == 0u) {
		vec4 prev_clip = ay_frame.prev_world_to_clip * vec4(world_pos, 1.0);
		if (prev_clip.w > 1e-5) {
			vec2 prev_uv = (prev_clip.xy / prev_clip.w) * 0.5 + 0.5;
			if (all(greaterThan(prev_uv, vec2(0.0))) && all(lessThan(prev_uv, vec2(1.0)))) {
				ivec2 prev_jitter = ay_screen_tile_jitter(ay_frame.frame_index - 1u, ay_frame.probe_downsample_factor);
				vec2 prev_tile_f = (prev_uv * vec2(ay_frame.screen_size) - vec2(prev_jitter)) / float(ay_frame.probe_downsample_factor);
				ivec2 prev_tile00 = clamp(ivec2(floor(prev_tile_f)), ivec2(0), max(ay_frame.probe_grid_size - ivec2(2), ivec2(0)));
				vec2 bil = clamp(prev_tile_f - vec2(prev_tile00), vec2(0.0), vec2(1.0));

				for (int dy = 0; dy < 2; dy++) {
					for (int dx = 0; dx < 2; dx++) {
						ivec2 pt = clamp(prev_tile00 + ivec2(dx, dy), ivec2(0), ay_frame.probe_grid_size - ivec2(1));
						float prev_d = texelFetch(sampler2D(prev_probe_linear_z, point_sampler), pt, 0).r;
						if (prev_d > 0.0) {
							float rel_d = abs(prev_d - scene_depth) / max(scene_depth, 0.01);
							vec3 prev_pos = texelFetch(sampler2D(prev_probe_world_pos, point_sampler), pt, 0).xyz;
							float pos_dist = length(prev_pos - world_pos);
							if (rel_d < 0.08 && pos_dist < scene_depth * 0.12 + 0.25) {
								float bw = (dx == 0 ? (1.0 - bil.x) : bil.x) * (dy == 0 ? (1.0 - bil.y) : bil.y);
								float w = max(bw, 0.05) * exp2(-120.0 * rel_d * rel_d);
								if (do_probe_temporal) {
									vec4 prev_rad = texelFetch(sampler2D(prev_probe_radiance, point_sampler), pt * trace_res + texel_coord, 0);
									if (prev_rad.a > 0.5) {
										hist_rad_sum += prev_rad.rgb * (ay_frame.prev_camera_position.w * w);
										hist_w_sum += w;
									}
								} else {
									hist_w_sum += w;
								}
							}
						}
					}
				}
				has_valid_history = (hist_w_sum > 1e-4);
			}
		}
	}

	bool b_disoccluded = (params.pass_index == 0u) && !has_valid_history;
	// Match UE 5.9 LumenScreenProbeFiltering.usf L411-480:
	// Disocclusion only relaxes angle weight; outer 2-ring strong filter is only for moving/dynamic/reset.
	bool b_strong_filter = my_moving || is_dynamic || ((ay_frame.flags & AY_FLAG_RESET_HISTORY) != 0u);
	bool relax_angle = b_strong_filter || b_disoccluded;

	vec3 total_rad = self_rad.rgb;
	float total_w = 1.0;

	// Full 3x3 spatial filter with contact-shadow angle clamping to eliminate probe blotches cleanly
	gather_neighbor_ray(screen_tile_coord + ivec2(-1, 0), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, relax_angle, total_rad, total_w);
	gather_neighbor_ray(screen_tile_coord + ivec2(1, 0), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, relax_angle, total_rad, total_w);
	gather_neighbor_ray(screen_tile_coord + ivec2(0, -1), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, relax_angle, total_rad, total_w);
	gather_neighbor_ray(screen_tile_coord + ivec2(0, 1), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, relax_angle, total_rad, total_w);
	gather_neighbor_ray(screen_tile_coord + ivec2(-1, -1), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, relax_angle, total_rad, total_w);
	gather_neighbor_ray(screen_tile_coord + ivec2(1, -1), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, relax_angle, total_rad, total_w);
	gather_neighbor_ray(screen_tile_coord + ivec2(-1, 1), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, relax_angle, total_rad, total_w);
	gather_neighbor_ray(screen_tile_coord + ivec2(1, 1), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, relax_angle, total_rad, total_w);

	// Expand to outer cross + 2-ring diagonals only when moving, dynamic, or history reset (UE 5.9 bStrongFilter)
	if (b_strong_filter) {
		gather_neighbor_ray(screen_tile_coord + ivec2(-2, 0), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, true, total_rad, total_w);
		gather_neighbor_ray(screen_tile_coord + ivec2(2, 0), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, true, total_rad, total_w);
		gather_neighbor_ray(screen_tile_coord + ivec2(0, -2), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, true, total_rad, total_w);
		gather_neighbor_ray(screen_tile_coord + ivec2(0, 2), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, true, total_rad, total_w);
		gather_neighbor_ray(screen_tile_coord + ivec2(-2, -1), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, true, total_rad, total_w);
		gather_neighbor_ray(screen_tile_coord + ivec2(2, 1), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, true, total_rad, total_w);
		gather_neighbor_ray(screen_tile_coord + ivec2(-1, 2), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, true, total_rad, total_w);
		gather_neighbor_ray(screen_tile_coord + ivec2(1, -2), texel_coord, world_pos, ray_dir, scene_depth, my_hit_dist, true, total_rad, total_w);
	}

	vec3 filtered = total_rad / max(total_w, 1e-4);

	if (do_probe_temporal && has_valid_history) {
		vec3 prev_col = hist_rad_sum / hist_w_sum;
		float tw = my_moving ? (params.temporal_weight * 0.30) : params.temporal_weight;
		filtered = mix(filtered, prev_col, tw);
	}

	imageStore(dst_filtered_radiance, global_coord, vec4(filtered, my_moving ? 1.0 : 0.75));
}

#[compute]

#version 450

#VERSION_DEFINES

#include "ayionphos_common_inc.glsl"
#include "ayionphos_rc_inc.glsl"

#ifdef MODE_SETUP_INDIRECT
layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;

layout(set = 0, binding = 4, std430) restrict readonly buffer AdaptiveProbeBuf {
	uint data[];
}
adaptive_probes;

layout(set = 0, binding = 5, std430) restrict writeonly buffer IndirectArgsBuf {
	uint args[];
}
indirect_args;
#else
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 1) uniform texture2D depth_buffer;
layout(set = 0, binding = 2) uniform texture2D normal_roughness_buffer;
layout(set = 0, binding = 3) uniform sampler point_sampler;
layout(r32f, set = 0, binding = 4) uniform restrict writeonly image2D dst_probe_depth;
layout(rg8, set = 0, binding = 5) uniform restrict writeonly image2D dst_probe_normal;
layout(rgba32f, set = 0, binding = 6) uniform restrict writeonly image2D dst_probe_world_pos;
layout(set = 0, binding = 7, std430) restrict buffer AdaptiveProbeBuf {
	uint data[];
}
adaptive_probes;

#ifdef MODE_UNIFORM
layout(set = 0, binding = 8, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};

layout(set = 0, binding = 9, std430) restrict buffer RCCellMarkBuf {
	uint last_used[];
}
rc_cell_mark;

void mark_rc_cell(uint p_clip, ivec3 p_cell) {
	if (ay_rc_world_cell_in_clipmap(rc, p_clip, p_cell)) {
		atomicMax(rc_cell_mark.last_used[ay_rc_toroidal_cell_index(p_clip, p_cell)], rc.frame_index);
	}
}

void mark_rc_corners(uint p_clip, vec3 p_world_pos) {
	ivec3 base = ivec3(floor(p_world_pos * rc.clipmap_spacing[p_clip].y - vec3(0.5)));
	for (uint i = 0u; i < 8u; i++) {
		mark_rc_cell(p_clip, base + ay_rc_corner_offset(i));
	}
}
#endif

vec3 write_probe_gbuffer(ivec2 p_atlas_coord, ivec2 p_screen_pos, float p_device_z) {
	if (p_device_z <= 0.0) {
		imageStore(dst_probe_depth, p_atlas_coord, vec4(-1.0, 0.0, 0.0, 0.0));
		imageStore(dst_probe_normal, p_atlas_coord, vec4(0.5, 0.5, 0.0, 0.0));
		imageStore(dst_probe_world_pos, p_atlas_coord, vec4(0.0));
		return vec3(0.0);
	}

	vec2 uv = (vec2(p_screen_pos) + 0.5) * ay_frame.inv_screen_size;
	vec3 view_pos = ay_reconstruct_view_pos(uv, p_device_z);
	vec3 world_pos = (ay_frame.view_to_world * vec4(view_pos, 1.0)).xyz;
	float linear_depth = max(-view_pos.z, 0.001);

	vec4 nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), p_screen_pos, 0);
	vec3 world_normal;
	float roughness;
	bool is_dynamic;
	ay_decode_normal_roughness(nr, world_normal, roughness, is_dynamic);

	vec2 oct_n = ay_unit_vec_to_oct(world_normal);

	imageStore(dst_probe_depth, p_atlas_coord, vec4(linear_depth, 0.0, 0.0, 0.0));
	imageStore(dst_probe_normal, p_atlas_coord, vec4(oct_n, 0.0, 0.0));
	imageStore(dst_probe_world_pos, p_atlas_coord, vec4(world_pos, is_dynamic ? 1.0 : 0.0));
	return world_pos;
}
#endif

void main() {
#ifdef MODE_UNIFORM
	ivec2 tile_coord = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(tile_coord, ay_frame.probe_grid_size))) {
		return;
	}

	if (tile_coord.x == 0 && tile_coord.y == 0) {
		adaptive_probes.data[0] = 0u;
	}

	uint tile_base = ay_tile_list_base(tile_coord);
	adaptive_probes.data[tile_base] = 0u;

	ivec2 screen_pos = ay_uniform_probe_screen_pos(tile_coord, ay_frame.frame_index);
	float dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), screen_pos, 0).r;

	// If jittered pixel hits sky, search 2x2 corners within the tile to catch thin foreground silhouettes
	if (dev_z <= 0.0) {
		int step_half = max(int(ay_frame.probe_downsample_factor) / 2, 1);
		ivec2 tile_origin = tile_coord * int(ay_frame.probe_downsample_factor);
		for (int dy = 0; dy < 2 && dev_z <= 0.0; dy++) {
			for (int dx = 0; dx < 2 && dev_z <= 0.0; dx++) {
				ivec2 cand = clamp(tile_origin + ivec2(dx * step_half + 1, dy * step_half + 1), ivec2(0), ay_frame.screen_size - ivec2(1));
				float cz = texelFetch(sampler2D(depth_buffer, point_sampler), cand, 0).r;
				if (cz > 0.0) {
					screen_pos = cand;
					dev_z = cz;
				}
			}
		}
	}

	vec3 world_pos = write_probe_gbuffer(tile_coord, screen_pos, dev_z);

	// Mark surrounding 2x2x2 World Radiance Cache cells so GPU-driven pool allocates probes on visible surfaces
	if (dev_z > 0.0 && rc.enabled != 0u) {
		uint rc_c = AY_RC_CLIPMAPS;
		if ((ay_frame.flags & AY_FLAG_BAKED_WORLD_TRACE) != 0u) {
			// Request both interpolation neighborhoods wherever the baked trace can choose either layer.
			for (uint c = 0u; c < AY_RC_CLIPMAPS; c++) {
				float weight = ay_rc_baked_clipmap_weight(rc, c, world_pos, ay_frame.camera_position.xyz);
				if (weight > 0.0) {
					mark_rc_corners(c, world_pos);
					rc_c = c;
					if (weight >= 1.0) {
						break;
					}
				}
			}
		} else {
			rc_c = ay_rc_find_clipmap(rc, world_pos);
			if (rc_c < AY_RC_CLIPMAPS) {
				mark_rc_corners(rc_c, world_pos);
			}
		}
		if (rc_c < AY_RC_CLIPMAPS) {
			// Also mark enclosing coarser cell for cascade 1/2 world bounce coverage
			if (rc_c + 1u < AY_RC_CLIPMAPS) {
				uint c2 = rc_c + 1u;
				mark_rc_cell(c2, ivec3(floor(world_pos * rc.clipmap_spacing[c2].y)));
			}
		}
	}
#endif

#ifdef MODE_ADAPTIVE
	// Dispatched at half-tile resolution (2x2 candidates per uniform tile).
	// Reads depth_buffer directly for the 4 surrounding uniform probes to avoid same-texture read/write hazards in WebGPU.
	ivec2 sub_coord = ivec2(gl_GlobalInvocationID.xy);
	ivec2 sub_grid = ay_frame.probe_grid_size * 2;
	if (any(greaterThanEqual(sub_coord, sub_grid))) {
		return;
	}

	int sub_step = max(int(ay_frame.probe_downsample_factor) / 2, 1);
	ivec2 jitter = ay_screen_tile_jitter(ay_frame.frame_index + 7u, uint(sub_step));
	ivec2 screen_pos = clamp(sub_coord * sub_step + jitter, ivec2(0), ay_frame.screen_size - ivec2(1));

	float dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), screen_pos, 0).r;
	if (dev_z <= 0.0) {
		return;
	}

	vec2 uv = (vec2(screen_pos) + 0.5) * ay_frame.inv_screen_size;
	vec3 view_pos = ay_reconstruct_view_pos(uv, dev_z);
	vec3 world_pos = (ay_frame.view_to_world * vec4(view_pos, 1.0)).xyz;
	float linear_depth = max(-view_pos.z, 0.01);

	vec4 nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), screen_pos, 0);
	vec3 world_normal;
	float roughness;
	bool is_dynamic;
	ay_decode_normal_roughness(nr, world_normal, roughness, is_dynamic);

	ivec2 tile_jitter = ay_screen_tile_jitter(ay_frame.frame_index, ay_frame.probe_downsample_factor);
	vec2 tile_f = vec2(screen_pos - tile_jitter) / float(ay_frame.probe_downsample_factor);
	ivec2 tile00 = clamp(ivec2(floor(tile_f)), ivec2(0), max(ay_frame.probe_grid_size - ivec2(2), ivec2(0)));

	float max_plane_weight = 0.0;
	for (int dy = 0; dy < 2; dy++) {
		for (int dx = 0; dx < 2; dx++) {
			ivec2 t = clamp(tile00 + ivec2(dx, dy), ivec2(0), ay_frame.probe_grid_size - ivec2(1));
			ivec2 upos = ay_uniform_probe_screen_pos(t, ay_frame.frame_index);
			float uz = texelFetch(sampler2D(depth_buffer, point_sampler), upos, 0).r;
			if (uz > 0.0) {
				vec2 u_uv = (vec2(upos) + 0.5) * ay_frame.inv_screen_size;
				vec3 u_world = ay_reconstruct_world_pos(u_uv, uz);
				float plane_dist = abs(dot(u_world - world_pos, world_normal));
				float rel_diff = plane_dist / linear_depth;
				float w = exp2(-350.0 * rel_diff * rel_diff);
				max_plane_weight = max(max_plane_weight, w);
			}
		}
	}

	if (max_plane_weight < 0.08) {
		ivec2 owner_tile = clamp(screen_pos / int(ay_frame.probe_downsample_factor), ivec2(0), ay_frame.probe_grid_size - ivec2(1));
		uint tile_base = ay_tile_list_base(owner_tile);
		uint slot = atomicAdd(adaptive_probes.data[tile_base], 1u);
		if (slot < AY_MAX_ADAPTIVE_PER_TILE) {
			uint adaptive_idx = atomicAdd(adaptive_probes.data[0], 1u);
			if (adaptive_idx < ay_frame.max_adaptive_probes) {
				uint packed_pos = (uint(screen_pos.x) & 0xFFFFu) | ((uint(screen_pos.y) & 0xFFFFu) << 16u);
				adaptive_probes.data[1u + adaptive_idx] = packed_pos;
				adaptive_probes.data[tile_base + 1u + slot] = adaptive_idx;

				uint full_probe_idx = ay_frame.num_uniform_probes + adaptive_idx;
				ivec2 atlas_coord = ay_probe_index_to_atlas_coord(full_probe_idx);
				write_probe_gbuffer(atlas_coord, screen_pos, dev_z);
			} else {
				atomicMin(adaptive_probes.data[tile_base], slot);
			}
		}
	}
#endif

#ifdef MODE_SETUP_INDIRECT
	uint adaptive_count = min(adaptive_probes.data[0], ay_frame.max_adaptive_probes);
	uint total_probes = ay_frame.num_uniform_probes + adaptive_count;
	uint atlas_w = uint(ay_frame.probe_atlas_size.x);
	uint active_rows = (total_probes + atlas_w - 1u) / atlas_w;

	// Slot 0 (offset 0): Screen Trace & Probe-to-SH (1 workgroup per probe)
	indirect_args.args[0] = atlas_w;
	indirect_args.args[1] = max(active_rows, 1u);
	indirect_args.args[2] = 1u;
	indirect_args.args[3] = total_probes;

	// Slot 1 (offset 16 bytes): Probe Spatial Filter (8x8 threads over active trace atlas)
	uint trace_w = atlas_w * ay_frame.probe_trace_res;
	uint trace_h = max(active_rows, 1u) * ay_frame.probe_trace_res;
	indirect_args.args[4] = (trace_w + 7u) / 8u;
	indirect_args.args[5] = (trace_h + 7u) / 8u;
	indirect_args.args[6] = 1u;
	indirect_args.args[7] = active_rows;
#endif
}

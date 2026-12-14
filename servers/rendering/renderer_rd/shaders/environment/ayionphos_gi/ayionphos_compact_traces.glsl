#[compute]

#version 450

#VERSION_DEFINES

#include "ayionphos_common_inc.glsl"

// Compacted unhit ray entry (32 bytes, 16-byte aligned, coalesced sequential reads in World Trace).
struct AyCompactedRay {
	vec4 origin_dist; // xyz = probe_world_pos, w = last_visible_dist
	vec4 dir_packed; // xyz = ray_dir, w = uintBitsToFloat((trace_x & 0xFFFF) | ((trace_y & 0xFFFF) << 16))
	vec4 normal_meta; // xyz = probe_world_normal, w = uintBitsToFloat(is_dynamic ? 1u : 0u)
};

#ifdef MODE_SETUP_WORLD_INDIRECT
layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;

layout(set = 0, binding = 1, std430) restrict readonly buffer CompactCountBuf {
	uint count;
	uint max_rays;
	uint pad0;
	uint pad1;
}
compact_count;

layout(set = 0, binding = 2, std430) restrict writeonly buffer IndirectArgsBuf {
	uint args[];
}
indirect_args;

void main() {
	uint total_rays = min(compact_count.count, compact_count.max_rays);
	// Slot 2 (byte offset 32): World Trace DispatchIndirect (64 threads per workgroup)
	indirect_args.args[8] = (total_rays + 63u) / 64u;
	indirect_args.args[9] = 1u;
	indirect_args.args[10] = 1u;
	indirect_args.args[11] = total_rays;
}
#else

// Pure Workgroup Shared Memory compaction (zero subgroup/wave intrinsics for 100% WebGPU portability).
// Dispatched with 1 workgroup (8x8 = 64 threads) per active Screen Probe via indirect_args slot 0.
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 1) uniform texture2D trace_radiance;
layout(set = 0, binding = 2) uniform utexture2D trace_hit;
layout(set = 0, binding = 3) uniform texture2D probe_linear_z;
layout(set = 0, binding = 4) uniform texture2D probe_normal;
layout(set = 0, binding = 5) uniform texture2D probe_world_pos;
layout(set = 0, binding = 6) uniform sampler point_sampler;

layout(set = 0, binding = 7, std430) restrict readonly buffer AdaptiveProbeBuf {
	uint data[];
}
adaptive_probes;

layout(set = 0, binding = 8, std430) restrict buffer CompactCountBuf {
	uint count;
	uint max_rays;
	uint pad0;
	uint pad1;
}
compact_count;

layout(set = 0, binding = 9, std430) restrict writeonly buffer CompactedRaysBuf {
	AyCompactedRay rays[];
}
compacted_rays;

layout(set = 0, binding = 10) uniform texture3D blue_noise_tex;
layout(set = 0, binding = 11) uniform utexture2D sis_ray_info;

shared uint shared_local_count;
shared uint shared_global_base;
shared uint shared_slot_flags[64];

void main() {
	ivec2 probe_atlas_coord = ivec2(gl_WorkGroupID.xy);
	ivec2 texel_coord = ivec2(gl_LocalInvocationID.xy);
	uint lid = uint(texel_coord.y * 8 + texel_coord.x);

	if (lid == 0u) {
		shared_local_count = 0u;
		shared_global_base = 0u;
	}
	shared_slot_flags[lid] = 0u;

	uint trace_res = ay_frame.probe_trace_res;
	uint probe_index = uint(probe_atlas_coord.y * ay_frame.probe_atlas_size.x + probe_atlas_coord.x);
	uint adaptive_count = min(adaptive_probes.data[0], ay_frame.max_adaptive_probes);
	uint total_probes = ay_frame.num_uniform_probes + adaptive_count;

	bool needs_world_trace = false;
	ivec2 trace_buf_coord = probe_atlas_coord * int(trace_res) + texel_coord;
	float last_vis_dist = 0.0;
	bool b_moving = false;
	vec3 probe_pos = vec3(0.0);
	vec3 probe_n = vec3(0.0, 1.0, 0.0);
	vec3 ray_dir = vec3(0.0, 1.0, 0.0);

	if (probe_index < total_probes && probe_atlas_coord.x < ay_frame.probe_atlas_size.x && all(lessThan(texel_coord, ivec2(int(trace_res))))) {
		float p_depth = texelFetch(sampler2D(probe_linear_z, point_sampler), probe_atlas_coord, 0).r;
		if (p_depth > 0.0) {
			vec4 rad = texelFetch(sampler2D(trace_radiance, point_sampler), trace_buf_coord, 0);
			if (rad.a > 0.5) {
				uint encoded = texelFetch(usampler2D(trace_hit, point_sampler), trace_buf_coord, 0).r;
				bool b_hit;
				bool b_rc;
				ay_decode_probe_ray_hit(encoded, last_vis_dist, b_hit, b_moving, b_rc);
				if (!b_hit && !b_rc) {
					uint ray_info = texelFetch(usampler2D(sis_ray_info, point_sampler), trace_buf_coord, 0).r;
					if ((ray_info & 0x80000000u) != 0u) {
						needs_world_trace = true;
						vec4 wp_meta = texelFetch(sampler2D(probe_world_pos, point_sampler), probe_atlas_coord, 0);
						probe_pos = wp_meta.xyz;
						b_moving = b_moving || (wp_meta.w > 0.5);
						probe_n = ay_oct_to_unit_vec(texelFetch(sampler2D(probe_normal, point_sampler), probe_atlas_coord, 0).rg);

						// Reconstruct exact same SIS + 3D STBN jittered ray direction as ayionphos_screen_trace.glsl
						uvec2 src_texel = uvec2(ray_info & 0xFFu, (ray_info >> 8u) & 0xFFu);
						uint ray_level = (ray_info >> 16u) & 3u;
						float mip_size = float(trace_res << (1u - ray_level));
						vec2 jitter = texelFetch(sampler3D(blue_noise_tex, point_sampler), ivec3(probe_atlas_coord & 63, int(ay_frame.frame_index & 15u)), 0).rg;
						vec2 ray_oct_uv = (vec2(src_texel) + mix(vec2(0.15), vec2(0.85), jitter)) / mip_size;
						ray_dir = ay_oct_to_unit_vec(ray_oct_uv);
					}
				}
			}
		}
	}

	shared_slot_flags[lid] = needs_world_trace ? 1u : 0u;
	barrier();

	// Exclusive prefix sum in shared memory (64 threads, 6 steps, zero subgroup ops)
	for (uint offset = 1u; offset < 64u; offset <<= 1u) {
		uint val = 0u;
		if (lid >= offset) {
			val = shared_slot_flags[lid - offset];
		}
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
		uint local_idx = shared_slot_flags[lid] - 1u;
		uint dst_idx = shared_global_base + local_idx;
		if (dst_idx < compact_count.max_rays) {
			uint packed_coord = (uint(trace_buf_coord.x) & 0xFFFFu) | ((uint(trace_buf_coord.y) & 0xFFFFu) << 16u);
			AyCompactedRay entry;
			entry.origin_dist = vec4(probe_pos, last_vis_dist);
			entry.dir_packed = vec4(ray_dir, uintBitsToFloat(packed_coord));
			entry.normal_meta = vec4(probe_n, uintBitsToFloat(b_moving ? 1u : 0u));
			compacted_rays.rays[dst_idx] = entry;
		}
	}
}
#endif

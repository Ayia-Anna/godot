#[compute]

#version 450

#VERSION_DEFINES

// Structured Importance Sampling (SIS) Trace Scatter Composite.
// Directly adapts UE 5.9 ScreenProbeCompositeTracesWithScatterCS (LumenScreenProbeFiltering.usf:32-187):
// - Scatters variable-level traced rays (Level 1 = 1x weight, Level 0 = 0.25x weight) back into uniform gather octahedron.
// - Uses pure Workgroup Shared Memory uint atomics (24-bit fixed-point precision, zero image atomics, zero subgroups).
// - Preserves exact 1.0 energy conservation and minimum contact-shadow hit distance per gather texel.
// 100% WebGPU Core compliant: 4 sampled textures (<= 16), 2 storage textures (<= 4).
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"

layout(set = 0, binding = 1) uniform utexture2D sis_ray_info;
layout(set = 0, binding = 2) uniform texture2D trace_radiance;
layout(set = 0, binding = 3) uniform utexture2D trace_hit;
layout(set = 0, binding = 4) uniform texture2D probe_linear_z;
layout(set = 0, binding = 5) uniform sampler point_sampler;

layout(set = 0, binding = 6, std430) restrict readonly buffer AdaptiveProbeBuf {
	uint data[];
}
adaptive_probes;

layout(rgba16f, set = 0, binding = 7) uniform restrict writeonly image2D dst_gather_radiance;
layout(r32ui, set = 0, binding = 8) uniform restrict writeonly uimage2D dst_gather_hit;

shared uint sh_rad_r[64];
shared uint sh_rad_g[64];
shared uint sh_rad_b[64];
shared uint sh_weight_q[64];
shared uint sh_moving_q[64];
shared uint sh_min_dist[64];
shared uint sh_probe_valid;

void main() {
	ivec2 probe_atlas_coord = ivec2(gl_WorkGroupID.xy);
	ivec2 texel_coord = ivec2(gl_LocalInvocationID.xy);
	uint trace_res = ay_frame.probe_trace_res;
	bool in_bounds = all(lessThan(texel_coord, ivec2(int(trace_res))));
	uint tid = uint(texel_coord.y) * trace_res + uint(texel_coord.x);

	uint probe_index = uint(probe_atlas_coord.y * ay_frame.probe_atlas_size.x + probe_atlas_coord.x);
	uint adaptive_count = min(adaptive_probes.data[0], ay_frame.max_adaptive_probes);
	uint total_probes = ay_frame.num_uniform_probes + adaptive_count;
	bool active_probe = (probe_index < total_probes && probe_atlas_coord.x < ay_frame.probe_atlas_size.x);

	// Clear shared accumulators (all 64 threads participate uniformly before barrier)
	uint flat_tid = uint(texel_coord.y * 8 + texel_coord.x);
	sh_rad_r[flat_tid] = 0u;
	sh_rad_g[flat_tid] = 0u;
	sh_rad_b[flat_tid] = 0u;
	sh_weight_q[flat_tid] = 0u;
	sh_moving_q[flat_tid] = 0u;
	sh_min_dist[flat_tid] = floatBitsToUint(ay_frame.max_world_trace_dist);
	if (flat_tid == 0u) {
		float p_depth = active_probe ? texelFetch(sampler2D(probe_linear_z, point_sampler), probe_atlas_coord, 0).r : 0.0;
		sh_probe_valid = (p_depth > 0.0) ? 1u : 0u;
	}

	barrier();

	// 24-bit fixed-point quantization scale: supports up to 255x max_ray_intensity without uint32 overflow
	// while preserving dim indoor lighting precision down to < 1e-5.
	float max_int = max(ay_frame.max_ray_intensity, 1.0);
	float q_scale = 16777216.0 / max_int;

	if (sh_probe_valid != 0u && in_bounds) {
		ivec2 trace_coord = probe_atlas_coord * int(trace_res) + texel_coord;
		uint info = texelFetch(usampler2D(sis_ray_info, point_sampler), trace_coord, 0).r;
		bool b_valid = (info & 0x80000000u) != 0u;
		if (b_valid) {
			vec4 rad = texelFetch(sampler2D(trace_radiance, point_sampler), trace_coord, 0);
			if (rad.a > 0.5) {
				uvec2 src_texel = uvec2(info & 0xFFu, (info >> 8u) & 0xFFu);
				uint ray_level = (info >> 16u) & 3u;
				uvec2 gather_coord = (ray_level == 0u) ? (src_texel >> 1u) : src_texel;
				uint g_idx = gather_coord.y * trace_res + gather_coord.x;

				float sample_w = (ray_level == 0u) ? 0.25 : 1.0;
				uint weight_q = (ray_level == 0u) ? 1u : 4u;

				vec3 clamped_rad = ay_clamp_firefly(max(rad.rgb, vec3(0.0)), max_int);
				uint qr = uint(clamp(clamped_rad.r * sample_w * q_scale + 0.5, 0.0, 2.0e9));
				uint qg = uint(clamp(clamped_rad.g * sample_w * q_scale + 0.5, 0.0, 2.0e9));
				uint qb = uint(clamp(clamped_rad.b * sample_w * q_scale + 0.5, 0.0, 2.0e9));

				atomicAdd(sh_rad_r[g_idx], qr);
				atomicAdd(sh_rad_g[g_idx], qg);
				atomicAdd(sh_rad_b[g_idx], qb);
				atomicAdd(sh_weight_q[g_idx], weight_q);

				float hit_dist;
				bool b_hit;
				bool b_moving;
				bool b_rc;
				ay_decode_probe_ray_hit(texelFetch(usampler2D(trace_hit, point_sampler), trace_coord, 0).r, hit_dist, b_hit, b_moving, b_rc);
				if (b_moving) {
					atomicAdd(sh_moving_q[g_idx], weight_q);
				}
				atomicMin(sh_min_dist[g_idx], floatBitsToUint(max(hit_dist, 0.0)));
			}
		}
	}

	barrier();

	if (active_probe && in_bounds) {
		ivec2 dst_coord = probe_atlas_coord * int(trace_res) + texel_coord;
		if (sh_probe_valid != 0u && sh_weight_q[tid] > 0u) {
			float inv_q = max_int / 16777216.0;
			float w_norm = 4.0 / float(sh_weight_q[tid]);
			vec3 out_rad = vec3(float(sh_rad_r[tid]), float(sh_rad_g[tid]), float(sh_rad_b[tid])) * (inv_q * w_norm);
			bool out_moving = sh_moving_q[tid] > 0u;
			float out_dist = uintBitsToFloat(sh_min_dist[tid]);
			imageStore(dst_gather_radiance, dst_coord, vec4(out_rad, 1.0));
			imageStore(dst_gather_hit, dst_coord, uvec4(ay_encode_probe_ray_hit(out_dist, true, out_moving, false), 0u, 0u, 0u));
		} else {
			imageStore(dst_gather_radiance, dst_coord, vec4(0.0));
			imageStore(dst_gather_hit, dst_coord, uvec4(ay_encode_probe_ray_hit(0.0, false, false, false), 0u, 0u, 0u));
		}
	}
}

#[compute]

#version 450

#VERSION_DEFINES

// 1 workgroup (8x8 = 64 threads) per Screen Probe.
// Pure Workgroup Shared Memory reduction (zero subgroup/wave ops) for 100% WebGPU compatibility.
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"

layout(set = 0, binding = 1) uniform texture2D probe_radiance;
layout(set = 0, binding = 2) uniform texture2D probe_linear_z;
layout(set = 0, binding = 3) uniform texture2D probe_normal;
layout(set = 0, binding = 4) uniform sampler point_sampler;
layout(set = 0, binding = 5, std430) restrict readonly buffer AdaptiveProbeBuf {
	uint data[];
}
adaptive_probes;

layout(rgba16f, set = 0, binding = 6) uniform restrict writeonly image2D dst_sh_r;
layout(rgba16f, set = 0, binding = 7) uniform restrict writeonly image2D dst_sh_g;
layout(rgba16f, set = 0, binding = 8) uniform restrict writeonly image2D dst_sh_b;
layout(rgba16f, set = 0, binding = 9) uniform restrict writeonly image2D dst_octa_border;

shared vec4 shared_sh_r[64];
shared vec4 shared_sh_g[64];
shared vec4 shared_sh_b[64];
shared float shared_weight[64];
shared vec3 shared_octa[8][8];

void main() {
	ivec2 probe_atlas_coord = ivec2(gl_WorkGroupID.xy);
	ivec2 tid = ivec2(gl_LocalInvocationID.xy);
	uint linear_id = uint(tid.y * 8 + tid.x);

	uint probe_index = uint(probe_atlas_coord.y * ay_frame.probe_atlas_size.x + probe_atlas_coord.x);
	uint adaptive_count = min(adaptive_probes.data[0], ay_frame.max_adaptive_probes);
	uint total_probes = ay_frame.num_uniform_probes + adaptive_count;

	int trace_res = int(ay_frame.probe_trace_res);
	int border_res = trace_res + 2;

	bool in_bounds = (probe_atlas_coord.x < ay_frame.probe_atlas_size.x && probe_index < total_probes);
	float p_depth = in_bounds ? texelFetch(sampler2D(probe_linear_z, point_sampler), probe_atlas_coord, 0).r : 0.0;
	bool active_probe = in_bounds && (p_depth > 0.0);

	vec4 sh_r = vec4(0.0);
	vec4 sh_g = vec4(0.0);
	vec4 sh_b = vec4(0.0);
	float w_sum = 0.0;
	vec3 rad_rgb = vec3(0.0);

	if (active_probe && tid.x < trace_res && tid.y < trace_res) {
		vec3 p_normal = ay_oct_to_unit_vec(texelFetch(sampler2D(probe_normal, point_sampler), probe_atlas_coord, 0).rg);
		ivec2 src_coord = probe_atlas_coord * trace_res + tid;
		vec4 sample_rad = texelFetch(sampler2D(probe_radiance, point_sampler), src_coord, 0);
		rad_rgb = sample_rad.rgb;
		shared_octa[tid.y][tid.x] = rad_rgb;

		if (sample_rad.a > 0.25) {
			vec2 oct_uv = (vec2(tid) + 0.5) / float(trace_res);
			vec3 dir = ay_oct_to_unit_vec(oct_uv);
			// Only accumulate upper hemisphere rays; equal-area solid angle per texel = 4*PI / N
			float ndotl = dot(dir, p_normal);
			if (ndotl > -0.1) {
				float solid_angle = (4.0 * AY_PI) / float(trace_res * trace_res);
				vec4 basis = ay_sh_basis_l1(dir) * solid_angle;
				sh_r = basis * rad_rgb.r;
				sh_g = basis * rad_rgb.g;
				sh_b = basis * rad_rgb.b;
				w_sum = (sample_rad.a > 0.9) ? 1.0 : 0.0;
			}
		}
	} else {
		shared_octa[tid.y][tid.x] = vec3(0.0);
	}

	shared_sh_r[linear_id] = sh_r;
	shared_sh_g[linear_id] = sh_g;
	shared_sh_b[linear_id] = sh_b;
	shared_weight[linear_id] = w_sum;

	barrier();

	// Parallel tree reduction across 64 threads (top-level uniform barrier for strict WGSL uniformity)
	for (uint stride = 32u; stride > 0u; stride >>= 1u) {
		if (linear_id < stride) {
			shared_sh_r[linear_id] += shared_sh_r[linear_id + stride];
			shared_sh_g[linear_id] += shared_sh_g[linear_id + stride];
			shared_sh_b[linear_id] += shared_sh_b[linear_id + stride];
			shared_weight[linear_id] += shared_weight[linear_id + stride];
		}
		barrier();
	}

	if (!in_bounds) {
		return;
	}

	if (!active_probe) {
		if (linear_id == 0u) {
			imageStore(dst_sh_r, probe_atlas_coord, vec4(0.0));
			imageStore(dst_sh_g, probe_atlas_coord, vec4(0.0));
			imageStore(dst_sh_b, probe_atlas_coord, vec4(0.0));
		}
		return;
	}

	if (linear_id == 0u) {
		imageStore(dst_sh_r, probe_atlas_coord, shared_sh_r[0]);
		imageStore(dst_sh_g, probe_atlas_coord, shared_sh_g[0]);
		imageStore(dst_sh_b, probe_atlas_coord, shared_sh_b[0]);
	}

	// Write interior + 1px octahedral wrapped border to dst_octa_border (up to 10x10 = 100 texels, 64 threads do 2 iterations)
	ivec2 border_base = probe_atlas_coord * border_res;
	uint total_border_texels = uint(border_res * border_res);
	for (uint idx = linear_id; idx < total_border_texels; idx += 64u) {
		ivec2 bc = ivec2(int(idx % uint(border_res)), int(idx / uint(border_res)));
		ivec2 wrapped = ay_oct_wrap_border(bc, trace_res);
		vec3 col = shared_octa[wrapped.y][wrapped.x];
		float moving_avg = clamp(shared_weight[0] / float(trace_res * trace_res), 0.0, 1.0);
		imageStore(dst_octa_border, border_base + bc, vec4(col, moving_avg));
	}
}

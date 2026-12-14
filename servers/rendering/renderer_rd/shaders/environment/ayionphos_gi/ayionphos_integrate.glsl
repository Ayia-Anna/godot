#[compute]

#version 450

#VERSION_DEFINES

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"

layout(set = 0, binding = 1) uniform texture2D depth_buffer;
layout(set = 0, binding = 2) uniform texture2D normal_roughness_buffer;
layout(set = 0, binding = 3) uniform utexture2D short_range_ao_tex;
layout(set = 0, binding = 4) uniform texture2D short_range_gi_tex;
layout(set = 0, binding = 5) uniform texture2D probe_linear_z;
layout(set = 0, binding = 6) uniform texture2D probe_normal;
layout(set = 0, binding = 7) uniform texture2D probe_world_pos;
layout(set = 0, binding = 8) uniform texture2D probe_sh_r;
layout(set = 0, binding = 9) uniform texture2D probe_sh_g;
layout(set = 0, binding = 10) uniform texture2D probe_sh_b;
layout(set = 0, binding = 11) uniform texture2D probe_octa_border;
layout(set = 0, binding = 12) uniform sampler point_sampler;
layout(set = 0, binding = 13) uniform sampler linear_sampler;
layout(set = 0, binding = 14, std430) restrict readonly buffer AdaptiveProbeBuf {
	uint data[];
}
adaptive_probes;

layout(rgba16f, set = 0, binding = 15) uniform restrict writeonly image2D dst_raw_diffuse;
layout(rgba16f, set = 0, binding = 16) uniform restrict writeonly image2D dst_raw_specular;
layout(set = 0, binding = 17) uniform texture3D blue_noise_tex;

layout(push_constant, std430) uniform Params {
	ivec2 output_size;
	ivec2 srao_size;
}
params;

void accumulate_probe(
		ivec2 p_atlas_coord,
		float p_spatial_weight,
		vec3 p_world_pos,
		vec3 p_world_normal,
		vec3 p_bent_normal,
		vec3 p_reflect_dir,
		float p_linear_depth,
		vec2 p_oct_atlas_inv_size,
		inout vec4 io_sh_r,
		inout vec4 io_sh_g,
		inout vec4 io_sh_b,
		inout vec3 io_spec,
		inout float io_moving,
		inout float io_weight,
		inout vec4 io_fb_sh_r,
		inout vec4 io_fb_sh_g,
		inout vec4 io_fb_sh_b,
		inout vec3 io_fb_spec,
		inout float io_fb_weight) {
	float p_depth = texelFetch(sampler2D(probe_linear_z, point_sampler), p_atlas_coord, 0).r;
	if (p_depth <= 0.0) {
		return;
	}

	vec3 p_world = texelFetch(sampler2D(probe_world_pos, point_sampler), p_atlas_coord, 0).xyz;
	vec3 p_normal = ay_oct_to_unit_vec(texelFetch(sampler2D(probe_normal, point_sampler), p_atlas_coord, 0).rg);

	// Symmetric dual-plane distance (UE 5.9 plane weighting + probe-plane guard for 90-deg creases)
	float plane_dist = max(abs(dot(p_world - p_world_pos, p_world_normal)), abs(dot(p_world_pos - p_world, p_normal)) * 0.75);
	float rel_diff = plane_dist / max(p_linear_depth, 0.01);
	float plane_w = exp2(-350.0 * rel_diff * rel_diff);
	float fb_plane_w = exp2(-25.0 * rel_diff * rel_diff);

	float normal_w = clamp(dot(p_world_normal, p_normal) * 0.5 + 0.5, 0.05, 1.0);
	float w = p_spatial_weight * plane_w * normal_w;
	float fb_w = p_spatial_weight * fb_plane_w * normal_w;

	vec4 sr = texelFetch(sampler2D(probe_sh_r, point_sampler), p_atlas_coord, 0);
	vec4 sg = texelFetch(sampler2D(probe_sh_g, point_sampler), p_atlas_coord, 0);
	vec4 sb = texelFetch(sampler2D(probe_sh_b, point_sampler), p_atlas_coord, 0);

	// Sample octahedral radiance with 1px wrapped border for smooth specular reflection
	int trace_res = int(ay_frame.probe_trace_res);
	int border_res = trace_res + 2;
	vec2 oct_uv = ay_unit_vec_to_oct(p_reflect_dir);
	vec2 texel_uv = (vec2(p_atlas_coord * border_res) + vec2(1.0) + oct_uv * float(trace_res)) * p_oct_atlas_inv_size;
	vec4 spec_sample = textureLod(sampler2D(probe_octa_border, linear_sampler), texel_uv, 0.0);

	io_sh_r += sr * w;
	io_sh_g += sg * w;
	io_sh_b += sb * w;
	io_spec += spec_sample.rgb * w;
	io_moving += spec_sample.a * w;
	io_weight += w;

	io_fb_sh_r += sr * fb_w;
	io_fb_sh_g += sg * fb_w;
	io_fb_sh_b += sb * fb_w;
	io_fb_spec += spec_sample.rgb * fb_w;
	io_fb_weight += fb_w;
}

// Bilateral upsample of half-res Short-Range Bent Normal + AO + Short-Range GI
void sample_short_range_bilateral(
		vec2 p_uv,
		float p_linear_depth,
		vec3 p_world_normal,
		out vec3 o_bent_normal,
		out float o_ao,
		out vec3 o_short_gi) {
	vec2 srao_f = p_uv * vec2(params.srao_size) - 0.5;
	ivec2 base = ivec2(floor(srao_f));
	vec2 frac_uv = fract(srao_f);

	vec3 bn_sum = vec3(0.0);
	float ao_sum = 0.0;
	vec3 gi_sum = vec3(0.0);
	float w_sum = 0.0;

	for (int dy = 0; dy < 2; dy++) {
		for (int dx = 0; dx < 2; dx++) {
			ivec2 c = clamp(base + ivec2(dx, dy), ivec2(0), params.srao_size - ivec2(1));
			float bil_w = (dx == 0 ? (1.0 - frac_uv.x) : frac_uv.x) * (dy == 0 ? (1.0 - frac_uv.y) : frac_uv.y);

			ivec2 full_c = clamp(c * 2, ivec2(0), ay_frame.screen_size - ivec2(1));
			vec2 sample_uv = (vec2(full_c) + 0.5) * ay_frame.inv_screen_size;
			float s_dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), full_c, 0).r;
			if (s_dev_z <= 0.0) {
				continue;
			}
			float s_lin_d = ay_linearize_depth(sample_uv, s_dev_z);
			float rel_d = abs(s_lin_d - p_linear_depth) / max(p_linear_depth, 0.01);
			float depth_w = exp2(-120.0 * rel_d * rel_d);

			float w = bil_w * depth_w;
			uint packed_ao = texelFetch(usampler2D(short_range_ao_tex, point_sampler), c, 0).r;
			vec4 bn_ao = ay_unpack_bent_normal_ao(packed_ao);
			vec3 s_gi = texelFetch(sampler2D(short_range_gi_tex, point_sampler), c, 0).rgb;

			bn_sum += bn_ao.xyz * (bn_ao.w * w);
			ao_sum += bn_ao.w * w;
			gi_sum += s_gi * w;
			w_sum += w;
		}
	}

	if (w_sum > 1e-4) {
		o_ao = clamp(ao_sum / w_sum, 0.0, 1.0);
		o_bent_normal = dot(bn_sum, bn_sum) > 1e-6 ? normalize(bn_sum) : p_world_normal;
		o_short_gi = gi_sum / w_sum;
	} else {
		o_ao = 1.0;
		o_bent_normal = p_world_normal;
		o_short_gi = vec3(0.0);
	}
}

void main() {
	ivec2 out_pos = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(out_pos, params.output_size))) {
		return;
	}

	vec2 uv = (vec2(out_pos) + 0.5) / vec2(params.output_size);
	ivec2 full_pos = clamp(ivec2(floor(uv * vec2(ay_frame.screen_size))), ivec2(0), ay_frame.screen_size - ivec2(1));
	vec2 full_uv = (vec2(full_pos) + 0.5) * ay_frame.inv_screen_size;

	float dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), full_pos, 0).r;
	if (dev_z <= 0.0) {
		imageStore(dst_raw_diffuse, out_pos, vec4(0.0));
		imageStore(dst_raw_specular, out_pos, vec4(0.0));
		return;
	}

	vec3 view_pos = ay_reconstruct_view_pos(full_uv, dev_z);
	vec3 world_pos = (ay_frame.view_to_world * vec4(view_pos, 1.0)).xyz;
	float linear_depth = max(-view_pos.z, 0.01);

	vec4 nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), full_pos, 0);
	vec3 world_normal;
	float roughness;
	bool is_dynamic;
	ay_decode_normal_roughness(nr, world_normal, roughness, is_dynamic);

	vec3 view_dir_world = normalize(ay_frame.camera_position.xyz - world_pos);
	vec3 reflect_dir = normalize(reflect(-view_dir_world, world_normal));

	// Sample Short-Range Bent Normal + AO + Short-Range GI
	vec3 bent_normal;
	float short_ao;
	vec3 short_gi;
	sample_short_range_bilateral(uv, linear_depth, world_normal, bent_normal, short_ao, short_gi);

	// Debug visualization: Short-Range Bent Normal & AO
	if (ay_frame.debug_mode == AY_DEBUG_SHORT_RANGE_BENT_NORMAL) {
		vec3 vis = (bent_normal * 0.5 + 0.5) * short_ao;
		imageStore(dst_raw_diffuse, out_pos, vec4(vis, 1.0));
		imageStore(dst_raw_specular, out_pos, vec4(0.0, 0.0, 0.0, 1.0));
		return;
	}

	// Screen probe bilinear tile lookup with UE 5.9 BilinearExpand=1 (prevents 0-weight seams on tile edges)
	// + 64x64x16 3D STBN blue-noise dithering to hide tile grid without low-frequency boiling
	float down_f = float(ay_frame.probe_downsample_factor);
	vec2 bn_dither = texelFetch(sampler3D(blue_noise_tex, point_sampler), ivec3((out_pos + ivec2(31, 17)) & 63, int(ay_frame.frame_index & 15u)), 0).rg;
	vec2 dither = (bn_dither - 0.5) * down_f * 0.10;
	ivec2 jitter = ay_screen_tile_jitter(ay_frame.frame_index, ay_frame.probe_downsample_factor);
	vec2 tile_pos_f = (vec2(full_pos - jitter) + dither) / down_f;
	ivec2 tile00 = clamp(ivec2(floor(tile_pos_f)), ivec2(0), max(ay_frame.probe_grid_size - ivec2(2), ivec2(0)));
	vec2 raw_bil = clamp(tile_pos_f - vec2(tile00), vec2(0.0), vec2(1.0));
	vec2 bil = (raw_bil * down_f + 1.0) / (down_f + 2.0);

	int border_res = int(ay_frame.probe_trace_res) + 2;
	vec2 oct_atlas_inv_size = 1.0 / vec2(ay_frame.probe_atlas_size * border_res);

	vec4 sh_r = vec4(0.0);
	vec4 sh_g = vec4(0.0);
	vec4 sh_b = vec4(0.0);
	vec3 spec_acc = vec3(0.0);
	float moving_acc = 0.0;
	float w_acc = 0.0;

	vec4 fb_sh_r = vec4(0.0);
	vec4 fb_sh_g = vec4(0.0);
	vec4 fb_sh_b = vec4(0.0);
	vec3 fb_spec = vec3(0.0);
	float fb_w = 0.0;

	// 4 uniform surrounding screen probes
	accumulate_probe(clamp(tile00 + ivec2(0, 0), ivec2(0), ay_frame.probe_grid_size - ivec2(1)), (1.0 - bil.x) * (1.0 - bil.y), world_pos, world_normal, bent_normal, reflect_dir, linear_depth, oct_atlas_inv_size, sh_r, sh_g, sh_b, spec_acc, moving_acc, w_acc, fb_sh_r, fb_sh_g, fb_sh_b, fb_spec, fb_w);
	accumulate_probe(clamp(tile00 + ivec2(1, 0), ivec2(0), ay_frame.probe_grid_size - ivec2(1)), bil.x * (1.0 - bil.y), world_pos, world_normal, bent_normal, reflect_dir, linear_depth, oct_atlas_inv_size, sh_r, sh_g, sh_b, spec_acc, moving_acc, w_acc, fb_sh_r, fb_sh_g, fb_sh_b, fb_spec, fb_w);
	accumulate_probe(clamp(tile00 + ivec2(0, 1), ivec2(0), ay_frame.probe_grid_size - ivec2(1)), (1.0 - bil.x) * bil.y, world_pos, world_normal, bent_normal, reflect_dir, linear_depth, oct_atlas_inv_size, sh_r, sh_g, sh_b, spec_acc, moving_acc, w_acc, fb_sh_r, fb_sh_g, fb_sh_b, fb_spec, fb_w);
	accumulate_probe(clamp(tile00 + ivec2(1, 1), ivec2(0), ay_frame.probe_grid_size - ivec2(1)), bil.x * bil.y, world_pos, world_normal, bent_normal, reflect_dir, linear_depth, oct_atlas_inv_size, sh_r, sh_g, sh_b, spec_acc, moving_acc, w_acc, fb_sh_r, fb_sh_g, fb_sh_b, fb_spec, fb_w);

	// Check adaptive probes in current tile when uniform coverage is weak
	ivec2 owner_tile = clamp(full_pos / int(ay_frame.probe_downsample_factor), ivec2(0), ay_frame.probe_grid_size - ivec2(1));
	uint tile_base = ay_tile_list_base(owner_tile);
	uint tile_adaptive_count = min(adaptive_probes.data[tile_base], AY_MAX_ADAPTIVE_PER_TILE);
	uint max_adapt = min(adaptive_probes.data[0], ay_frame.max_adaptive_probes);

	for (uint a = 0u; a < tile_adaptive_count; a++) {
		uint adapt_idx = adaptive_probes.data[tile_base + 1u + a];
		if (adapt_idx < max_adapt) {
			uint packed_pos = adaptive_probes.data[1u + adapt_idx];
			ivec2 ap_pos = ivec2(int(packed_pos & 0xFFFFu), int((packed_pos >> 16u) & 0xFFFFu));
			float dist_px = length(vec2(full_pos - ap_pos));
			float spatial_w = max(0.05, 1.0 - dist_px / float(ay_frame.probe_downsample_factor));
			ivec2 ap_atlas = ay_probe_index_to_atlas_coord(ay_frame.num_uniform_probes + adapt_idx);
			accumulate_probe(ap_atlas, spatial_w, world_pos, world_normal, bent_normal, reflect_dir, linear_depth, oct_atlas_inv_size, sh_r, sh_g, sh_b, spec_acc, moving_acc, w_acc, fb_sh_r, fb_sh_g, fb_sh_b, fb_spec, fb_w);
		}
	}

	vec4 final_sh_r;
	vec4 final_sh_g;
	vec4 final_sh_b;
	vec3 spec_indirect;
	float moving_factor = is_dynamic ? 1.0 : 0.0;

	if (w_acc > 1e-4) {
		float inv_w = 1.0 / w_acc;
		final_sh_r = sh_r * inv_w;
		final_sh_g = sh_g * inv_w;
		final_sh_b = sh_b * inv_w;
		spec_indirect = spec_acc * inv_w;
		moving_factor = max(moving_factor, moving_acc * inv_w);
	} else if (fb_w > 1e-4) {
		float inv_w = 1.0 / fb_w;
		final_sh_r = fb_sh_r * inv_w;
		final_sh_g = fb_sh_g * inv_w;
		final_sh_b = fb_sh_b * inv_w;
		spec_indirect = fb_spec * inv_w;
	} else {
		vec3 fallback = ay_frame.sky_color_energy.rgb * ay_frame.sky_color_energy.a;
		imageStore(dst_raw_diffuse, out_pos, vec4(fallback, moving_factor));
		imageStore(dst_raw_specular, out_pos, vec4(fallback, 1.0));
		return;
	}

	// Evaluate diffuse irradiance along Bent Normal, modulated by Short-Range AO, plus pixel-accurate Short-Range GI
	vec3 diffuse_sh = vec3(
			ay_eval_sh_l1_channel(final_sh_r, bent_normal),
			ay_eval_sh_l1_channel(final_sh_g, bent_normal),
			ay_eval_sh_l1_channel(final_sh_b, bent_normal));

	float ao_mod = mix(1.0, short_ao, clamp(ay_frame.short_range_ao_strength, 0.0, 1.0));
	vec3 diffuse_indirect = diffuse_sh * ao_mod + short_gi * ay_frame.short_range_gi_strength;

	// Blend rough specular toward diffuse irradiance at very high roughness for stability
	float rough_lerp = smoothstep(0.75, 1.0, roughness);
	spec_indirect = mix(spec_indirect, diffuse_sh, rough_lerp) * mix(1.0, ao_mod, roughness);

	// Debug overlay for Screen Probe locations
	if (ay_frame.debug_mode == AY_DEBUG_SCREEN_PROBES) {
		ivec2 upos = ay_uniform_probe_screen_pos(owner_tile, ay_frame.frame_index);
		if (length(vec2(full_pos - upos)) < 2.2) {
			diffuse_indirect = vec3(0.1, 1.0, 0.2);
		}
		for (uint a = 0u; a < tile_adaptive_count; a++) {
			uint adapt_idx = adaptive_probes.data[tile_base + 1u + a];
			if (adapt_idx < max_adapt) {
				uint packed_pos = adaptive_probes.data[1u + adapt_idx];
				ivec2 ap_pos = ivec2(int(packed_pos & 0xFFFFu), int((packed_pos >> 16u) & 0xFFFFu));
				if (length(vec2(full_pos - ap_pos)) < 2.2) {
					diffuse_indirect = vec3(1.0, 0.2, 0.9);
				}
			}
		}
	}

	imageStore(dst_raw_diffuse, out_pos, vec4(max(diffuse_indirect, vec3(0.0)), clamp(moving_factor, 0.0, 1.0)));
	imageStore(dst_raw_specular, out_pos, vec4(max(spec_indirect, vec3(0.0)), clamp(ao_mod, 0.0, 1.0)));
}

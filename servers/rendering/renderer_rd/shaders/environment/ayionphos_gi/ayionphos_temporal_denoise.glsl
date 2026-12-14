#[compute]

#version 450

#VERSION_DEFINES

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"

layout(set = 0, binding = 1) uniform texture2D depth_buffer;
layout(set = 0, binding = 2) uniform texture2D normal_roughness_buffer;
layout(set = 0, binding = 3) uniform texture2D prev_depth_buffer;
layout(set = 0, binding = 4) uniform texture2D raw_diffuse;
layout(set = 0, binding = 5) uniform texture2D raw_specular;
layout(set = 0, binding = 6) uniform texture2D prev_diffuse_history;
layout(set = 0, binding = 7) uniform texture2D prev_specular_history;
layout(set = 0, binding = 8) uniform sampler point_sampler;
layout(set = 0, binding = 9) uniform sampler linear_sampler;

layout(rgba16f, set = 0, binding = 10) uniform restrict writeonly image2D dst_diffuse_history;
layout(rgba16f, set = 0, binding = 11) uniform restrict writeonly image2D dst_specular_history;
layout(rgba16f, set = 0, binding = 12) uniform restrict writeonly image2D dst_ambient_buffer;
layout(rgba16f, set = 0, binding = 13) uniform restrict writeonly image2D dst_reflection_buffer;
layout(r32f, set = 0, binding = 14) uniform restrict writeonly image2D dst_curr_depth;

layout(push_constant, std430) uniform Params {
	ivec2 output_size;
	ivec2 raw_size;
}
params;

void main() {
	ivec2 out_pos = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(out_pos, params.output_size))) {
		return;
	}

	vec2 uv = (vec2(out_pos) + 0.5) / vec2(params.output_size);
	ivec2 full_pos = clamp(ivec2(floor(uv * vec2(ay_frame.screen_size))), ivec2(0), ay_frame.screen_size - ivec2(1));
	vec2 full_uv = (vec2(full_pos) + 0.5) * ay_frame.inv_screen_size;

	float dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), full_pos, 0).r;
	imageStore(dst_curr_depth, out_pos, vec4(dev_z, 0.0, 0.0, 0.0));
	if (dev_z <= 0.0) {
		imageStore(dst_diffuse_history, out_pos, vec4(0.0));
		imageStore(dst_specular_history, out_pos, vec4(0.0));
		imageStore(dst_ambient_buffer, out_pos, vec4(0.0));
		imageStore(dst_reflection_buffer, out_pos, vec4(0.0));
		return;
	}

	vec4 nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), full_pos, 0);
	vec3 world_normal;
	float roughness;
	bool is_dynamic;
	ay_decode_normal_roughness(nr, world_normal, roughness, is_dynamic);

	vec3 view_pos = ay_reconstruct_view_pos(full_uv, dev_z);
	vec3 world_pos = (ay_frame.view_to_world * vec4(view_pos, 1.0)).xyz;
	float linear_depth = max(-view_pos.z, 0.01);

	vec4 curr_diff_sample = textureLod(sampler2D(raw_diffuse, linear_sampler), uv, 0.0);
	vec4 curr_spec_sample = textureLod(sampler2D(raw_specular, linear_sampler), uv, 0.0);
	vec3 curr_diff = curr_diff_sample.rgb;
	vec3 curr_spec = curr_spec_sample.rgb;
	float moving_factor = max(curr_diff_sample.a, is_dynamic ? 1.0 : 0.0);

	// Reproject via previous frame camera matrix:
	// - prev_uv_jittered matches prev_depth_buffer (which was rendered with prev_taa_jitter)
	// - prev_uv_history removes curr/prev TAA jitter so static pixels stay locked at 0.000px shift
	bool history_valid = (ay_frame.flags & AY_FLAG_RESET_HISTORY) == 0u;
	vec2 prev_uv_history = uv;
	vec4 hist_diff_acc = vec4(0.0);
	vec4 hist_spec_acc = vec4(0.0);
	float hist_w_sum = 0.0;

	if (history_valid && ay_frame.debug_mode == AY_DEBUG_NONE) {
		vec4 prev_clip = ay_frame.prev_world_to_clip * vec4(world_pos, 1.0);
		if (prev_clip.w <= 1e-5) {
			history_valid = false;
		} else {
			vec3 prev_ndc = prev_clip.xyz / prev_clip.w;
			vec2 prev_uv_jittered = prev_ndc.xy * 0.5 + 0.5;

			vec2 curr_ndc_unjittered = (full_uv * 2.0 - 1.0) - ay_frame.taa_jitter_curr_prev.xy;
			vec2 prev_ndc_unjittered = prev_ndc.xy - ay_frame.taa_jitter_curr_prev.zw;
			vec2 motion_uv = (prev_ndc_unjittered - curr_ndc_unjittered) * 0.5;
			prev_uv_history = uv + motion_uv;

			if (any(lessThan(prev_uv_history, vec2(0.001))) || any(greaterThan(prev_uv_history, vec2(0.999))) ||
					any(lessThan(prev_uv_jittered, vec2(0.001))) || any(greaterThan(prev_uv_jittered, vec2(0.999)))) {
				history_valid = false;
			} else {
				// 2x2 depth-validated bilinear history gather (UE 5.9 Lumen VisibilityWeights pattern)
				// Static camera => prev_uv_history == uv => exact single-texel fetch with zero bilinear smear.
				vec2 hist_f = prev_uv_history * vec2(params.output_size) - 0.5;
				ivec2 hist_base = ivec2(floor(hist_f));
				vec2 hist_frac = fract(hist_f);

				vec2 jitter_shift_px = (prev_uv_jittered - prev_uv_history) * vec2(params.output_size);
				ivec2 jitter_base = ivec2(floor(prev_uv_jittered * vec2(params.output_size) - 0.5));
				float z_thresh = is_dynamic ? 0.03 : 0.06;

				// First check 2x2 depth footprint around prev_uv_jittered for surface match
				bool any_depth_match = false;
				for (int dy = 0; dy < 2; dy++) {
					for (int dx = 0; dx < 2; dx++) {
						ivec2 d_coord = clamp(jitter_base + ivec2(dx, dy), ivec2(0), params.output_size - ivec2(1));
						float prev_dev_z = texelFetch(sampler2D(prev_depth_buffer, point_sampler), d_coord, 0).r;
						float rel_z = (prev_dev_z > 0.0) ? (abs(prev_dev_z - prev_ndc.z) / max(prev_ndc.z, 0.01)) : 10.0;
						if (prev_dev_z > 0.0 && rel_z <= z_thresh) {
							any_depth_match = true;
						}
					}
				}

				if (!any_depth_match) {
					history_valid = false;
				} else {
					bool is_static_uv = dot(motion_uv * vec2(params.output_size), motion_uv * vec2(params.output_size)) < 1e-3;
					if (is_static_uv) {
						// Static camera: exact unjittered pixel lookup, zero subpixel drift
						hist_diff_acc = texelFetch(sampler2D(prev_diffuse_history, point_sampler), out_pos, 0);
						hist_spec_acc = texelFetch(sampler2D(prev_specular_history, point_sampler), out_pos, 0);
						hist_w_sum = 1.0;
					} else {
						for (int dy = 0; dy < 2; dy++) {
							for (int dx = 0; dx < 2; dx++) {
								ivec2 h_coord = clamp(hist_base + ivec2(dx, dy), ivec2(0), params.output_size - ivec2(1));
								ivec2 d_coord = clamp(ivec2(round(vec2(h_coord) + jitter_shift_px)), ivec2(0), params.output_size - ivec2(1));
								float prev_dev_z = texelFetch(sampler2D(prev_depth_buffer, point_sampler), d_coord, 0).r;
								float rel_z = (prev_dev_z > 0.0) ? (abs(prev_dev_z - prev_ndc.z) / max(prev_ndc.z, 0.01)) : 10.0;
								if (prev_dev_z > 0.0 && rel_z <= z_thresh) {
									float bw = (dx == 0 ? (1.0 - hist_frac.x) : hist_frac.x) * (dy == 0 ? (1.0 - hist_frac.y) : hist_frac.y);
									bw = max(bw, 1e-4);
									hist_diff_acc += texelFetch(sampler2D(prev_diffuse_history, point_sampler), h_coord, 0) * bw;
									hist_spec_acc += texelFetch(sampler2D(prev_specular_history, point_sampler), h_coord, 0) * bw;
									hist_w_sum += bw;
								}
							}
						}
						if (hist_w_sum <= 1e-5) {
							history_valid = false;
						} else {
							hist_diff_acc /= hist_w_sum;
							hist_spec_acc /= hist_w_sum;
						}
					}
				}
			}
		}
	}

	vec3 resolved_diff = curr_diff;
	vec3 resolved_spec = curr_spec;
	float accum_frames = 1.0;

	// Disocclusion spatial fallback (first 1..3 frames when camera pans across new regions):
	// Applies a wide depth-aware 3x3 bilateral blur ONLY while history is young, then turns off at steady state!
	bool needs_disocc_blur = (!history_valid || (hist_diff_acc.a * 24.0 < 3.0)) && (ay_frame.debug_mode == AY_DEBUG_NONE);
	if (needs_disocc_blur) {
		vec3 blur_sum = curr_diff;
		float blur_w = 1.0;
		const ivec2 offs[8] = ivec2[](
				ivec2(-4, 0), ivec2(4, 0), ivec2(0, -4), ivec2(0, 4),
				ivec2(-3, -3), ivec2(3, -3), ivec2(-3, 3), ivec2(3, 3));
		for (int i = 0; i < 8; i++) {
			ivec2 sp = clamp(full_pos + offs[i], ivec2(0), ay_frame.screen_size - ivec2(1));
			float sz = texelFetch(sampler2D(depth_buffer, point_sampler), sp, 0).r;
			if (sz > 0.0) {
				float rel_z = abs(sz - dev_z) / max(dev_z, 0.01);
				if (rel_z < 0.04) {
					vec4 snr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), sp, 0);
					vec3 sn;
					float sr;
					bool sdyn;
					ay_decode_normal_roughness(snr, sn, sr, sdyn);
					float nw = pow(max(dot(world_normal, sn), 0.0), 8.0);
					float w = nw * exp2(-80.0 * rel_z * rel_z);
					if (w > 0.02) {
						vec2 suv = (vec2(sp) + 0.5) * ay_frame.inv_screen_size;
						blur_sum += textureLod(sampler2D(raw_diffuse, linear_sampler), suv, 0.0).rgb * w;
						blur_w += w;
					}
				}
			}
		}
		float young_blend = history_valid ? clamp(1.0 - (hist_diff_acc.a * 24.0) / 3.0, 0.0, 1.0) : 1.0;
		curr_diff = mix(curr_diff, blur_sum / blur_w, young_blend);
		resolved_diff = curr_diff;
	}

	if (history_valid && ay_frame.debug_mode == AY_DEBUG_NONE) {
		// UE 5.9 FastUpdateModeAmount carryover: rapidly clears trailing shadows/lighting after a dynamic object leaves
		moving_factor = max(moving_factor, clamp(hist_spec_acc.a * 0.72, 0.0, 1.0));

		float prev_frames = clamp(hist_diff_acc.a * 24.0, 0.0, 24.0);
		accum_frames = min(prev_frames + 1.0, 24.0);

		vec3 hist_d = hist_diff_acc.rgb * ay_frame.prev_camera_position.w;
		vec3 hist_s = hist_spec_acc.rgb * ay_frame.prev_camera_position.w;

		vec3 hist_d_tm = ay_reinhard_tonemap(hist_d);
		vec3 hist_s_tm = ay_reinhard_tonemap(hist_s);
		vec3 curr_d_tm = ay_reinhard_tonemap(curr_diff);
		vec3 curr_s_tm = ay_reinhard_tonemap(curr_spec);

		// UE 5.9 Lumen rule: only apply 3x3 neighborhood clamping in Fast Update Mode (dynamic objects / moving lights).
		// Static surfaces rely on depth disocclusion + full 16-frame accumulation so 16x16 Screen Probe jitter converges cleanly.
		if (moving_factor > 0.05) {
			vec3 diff_min = curr_d_tm;
			vec3 diff_max = curr_d_tm;
			vec3 spec_min = curr_s_tm;
			vec3 spec_max = curr_s_tm;
			vec2 raw_inv = 1.0 / vec2(params.raw_size);

			for (int dy = -1; dy <= 1; dy++) {
				for (int dx = -1; dx <= 1; dx++) {
					if (dx == 0 && dy == 0) {
						continue;
					}
					vec2 suv = clamp(uv + vec2(dx, dy) * raw_inv, vec2(0.0), vec2(1.0));
					vec3 sd = ay_reinhard_tonemap(textureLod(sampler2D(raw_diffuse, linear_sampler), suv, 0.0).rgb);
					vec3 ss = ay_reinhard_tonemap(textureLod(sampler2D(raw_specular, linear_sampler), suv, 0.0).rgb);
					diff_min = min(diff_min, sd);
					diff_max = max(diff_max, sd);
					spec_min = min(spec_min, ss);
					spec_max = max(spec_max, ss);
				}
			}

			vec3 clamped_d = clamp(hist_d_tm, diff_min, diff_max);
			vec3 clamped_s = clamp(hist_s_tm, spec_min, spec_max);
			float clamp_blend = smoothstep(0.05, 0.5, moving_factor);
			hist_d_tm = mix(hist_d_tm, clamped_d, clamp_blend);
			hist_s_tm = mix(hist_s_tm, clamped_s, clamp_blend);
		}

		// Fast Update Mode for dynamic objects or moving lighting to avoid ghosting;
		// Static surfaces accumulate 3 full 8-frame Hammersley cycles (24 frames) for rock-solid convergence.
		float min_alpha = mix(1.0 / 24.0, 0.30, moving_factor);
		float blend_alpha = max(min_alpha, 1.0 / accum_frames);

		resolved_diff = ay_reinhard_inverse(mix(hist_d_tm, curr_d_tm, blend_alpha));
		resolved_spec = ay_reinhard_inverse(mix(hist_s_tm, curr_s_tm, blend_alpha));
	}

	resolved_diff = max(resolved_diff, vec3(0.0));
	resolved_spec = max(resolved_spec, vec3(0.0));

	imageStore(dst_diffuse_history, out_pos, vec4(resolved_diff, accum_frames / 24.0));
	imageStore(dst_specular_history, out_pos, vec4(resolved_spec, moving_factor));

	vec3 out_ambient = resolved_diff * ay_frame.energy;
	vec3 out_refl = resolved_spec * ay_frame.energy;

	if (ay_frame.debug_mode == AY_DEBUG_SHORT_RANGE_BENT_NORMAL ||
			ay_frame.debug_mode == AY_DEBUG_SCREEN_PROBES ||
			ay_frame.debug_mode == AY_DEBUG_TRACE_SOURCES) {
		out_ambient = curr_diff;
		out_refl = vec3(0.0);
	} else if (ay_frame.debug_mode == AY_DEBUG_SPECULAR_INDIRECT) {
		out_ambient = out_refl;
	}

	imageStore(dst_ambient_buffer, out_pos, vec4(out_ambient, 1.0));
	imageStore(dst_reflection_buffer, out_pos, vec4(out_refl, 1.0));
}

#[compute]

#version 450

#VERSION_DEFINES

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"

layout(set = 0, binding = 1) uniform texture2D depth_buffer;
layout(set = 0, binding = 2) uniform texture2D normal_roughness_buffer;
layout(set = 0, binding = 3) uniform texture2D prev_z_buffer;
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
layout(set = 0, binding = 15) uniform texture2D refl_hit_dist;

layout(push_constant, std430) uniform Params {
	ivec2 output_size;
	ivec2 raw_size;
}
params;

// UE 5.9 LumenRGBToYCoCg / LumenYCoCgToRGB for perceptual specular variance clamping
vec3 ay_rgb_to_ycocg(vec3 rgb) {
	float y = dot(rgb, vec3(0.25, 0.5, 0.25));
	float co = dot(rgb, vec3(0.5, 0.0, -0.5));
	float cg = dot(rgb, vec3(-0.25, 0.5, -0.25));
	return vec3(y, co, cg);
}

vec3 ay_ycocg_to_rgb(vec3 ycocg) {
	float y = ycocg.x;
	float co = ycocg.y;
	float cg = ycocg.z;
	return max(vec3(y + co - cg, y + cg, y - co - cg), vec3(0.0));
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
	float spec_hit_dist = textureLod(sampler2D(refl_hit_dist, point_sampler), uv, 0.0).r;
	bool is_glossy = (roughness < ay_frame.max_roughness_glossy) && (spec_hit_dist > 0.01);

	// Reproject via previous frame camera matrix:
	// - prev_uv_jittered matches prev_z_buffer (which was rendered with prev_taa_jitter)
	// - prev_uv_history removes curr/prev TAA jitter so static pixels stay locked at 0.000px shift
	bool emitter_settling = (ay_frame.flags & AY_FLAG_EMITTER_SETTLING) != 0u;
	bool dynamic_cleared = (ay_frame.flags & AY_FLAG_DYNAMIC_CLEARED) != 0u;
	bool history_valid = (ay_frame.flags & AY_FLAG_RESET_HISTORY) == 0u;
	bool is_static_uv = false;
	vec2 prev_uv_history = uv;
	vec4 hist_diff_acc = vec4(0.0);
	vec4 hist_spec_surf = vec4(0.0);
	float hist_w_sum = 0.0;

	// Overlay debug modes bypass temporal accumulation; AY_DEBUG_SPECULAR_INDIRECT displays denoised reflections (matches UE 5.9).
	bool bypass_temporal = (ay_frame.debug_mode == AY_DEBUG_SHORT_RANGE_BENT_NORMAL ||
			ay_frame.debug_mode == AY_DEBUG_SCREEN_PROBES ||
			ay_frame.debug_mode == AY_DEBUG_TRACE_SOURCES);

	if (history_valid && !bypass_temporal) {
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
				vec2 hist_f = prev_uv_history * vec2(params.output_size) - 0.5;
				ivec2 hist_base = ivec2(floor(hist_f));
				vec2 hist_frac = fract(hist_f);

				vec2 jitter_shift_px = (prev_uv_jittered - prev_uv_history) * vec2(params.output_size);
				ivec2 jitter_base = ivec2(floor(prev_uv_jittered * vec2(params.output_size) - 0.5));
				float z_thresh = is_dynamic ? 0.03 : 0.06;

				bool any_depth_match = false;
				for (int dy = 0; dy < 2; dy++) {
					for (int dx = 0; dx < 2; dx++) {
						ivec2 d_coord = clamp(jitter_base + ivec2(dx, dy), ivec2(0), params.output_size - ivec2(1));
						float prev_dev_z = texelFetch(sampler2D(prev_z_buffer, point_sampler), d_coord, 0).r;
						float rel_z = (prev_dev_z > 0.0) ? (abs(prev_dev_z - prev_ndc.z) / max(prev_ndc.z, 0.01)) : 10.0;
						if (prev_dev_z > 0.0 && rel_z <= z_thresh) {
							any_depth_match = true;
						}
					}
				}

				if (!any_depth_match) {
					history_valid = false;
				} else {
					is_static_uv = dot(motion_uv * vec2(params.output_size), motion_uv * vec2(params.output_size)) < 1e-3;
					if (is_static_uv) {
						// Static camera: exact unjittered pixel lookup, zero subpixel drift
						hist_diff_acc = texelFetch(sampler2D(prev_diffuse_history, point_sampler), out_pos, 0);
						hist_spec_surf = texelFetch(sampler2D(prev_specular_history, point_sampler), out_pos, 0);
						hist_w_sum = 1.0;
					} else {
						for (int dy = 0; dy < 2; dy++) {
							for (int dx = 0; dx < 2; dx++) {
								ivec2 h_coord = clamp(hist_base + ivec2(dx, dy), ivec2(0), params.output_size - ivec2(1));
								ivec2 d_coord = clamp(ivec2(round(vec2(h_coord) + jitter_shift_px)), ivec2(0), params.output_size - ivec2(1));
								float prev_dev_z = texelFetch(sampler2D(prev_z_buffer, point_sampler), d_coord, 0).r;
								float rel_z = (prev_dev_z > 0.0) ? (abs(prev_dev_z - prev_ndc.z) / max(prev_ndc.z, 0.01)) : 10.0;
								if (prev_dev_z > 0.0 && rel_z <= z_thresh) {
									float bw = (dx == 0 ? (1.0 - hist_frac.x) : hist_frac.x) * (dy == 0 ? (1.0 - hist_frac.y) : hist_frac.y);
									bw = max(bw, 1e-4);
									hist_diff_acc += texelFetch(sampler2D(prev_diffuse_history, point_sampler), h_coord, 0) * bw;
									hist_spec_surf += texelFetch(sampler2D(prev_specular_history, point_sampler), h_coord, 0) * bw;
									hist_w_sum += bw;
								}
							}
						}
						if (hist_w_sum <= 1e-5) {
							history_valid = false;
						} else {
							hist_diff_acc /= hist_w_sum;
							hist_spec_surf /= hist_w_sum;
						}
					}
				}
			}
		}
	}

	// UE 5.9 LumenReflectionDenoiserTemporal.usf (L375-384): Virtual Reflection Hit Reprojection for narrow GGX lobes.
	// Tracks parallax motion of mirror/glossy reflections across moving cameras without smearing!
	bool spec_hit_hist_valid = false;
	vec4 hist_spec_hit = vec4(0.0);
	if (is_glossy && roughness < 0.32 && !is_static_uv && (ay_frame.flags & AY_FLAG_RESET_HISTORY) == 0u && !bypass_temporal) {
		vec3 cam_to_surf = world_pos - ay_frame.camera_position.xyz;
		float surf_dist = length(cam_to_surf);
		if (surf_dist > 1e-4) {
			vec3 virtual_hit_world = ay_frame.camera_position.xyz + (cam_to_surf / surf_dist) * (surf_dist + spec_hit_dist);
			vec4 prev_hit_clip = ay_frame.prev_world_to_clip * vec4(virtual_hit_world, 1.0);
			if (prev_hit_clip.w > 1e-5) {
				vec3 prev_hit_ndc = prev_hit_clip.xyz / prev_hit_clip.w;
				vec2 curr_ndc_unjittered = (full_uv * 2.0 - 1.0) - ay_frame.taa_jitter_curr_prev.xy;
				vec2 prev_hit_ndc_unjittered = prev_hit_ndc.xy - ay_frame.taa_jitter_curr_prev.zw;
				vec2 prev_hit_uv = uv + (prev_hit_ndc_unjittered - curr_ndc_unjittered) * 0.5;
				if (all(greaterThan(prev_hit_uv, vec2(0.002))) && all(lessThan(prev_hit_uv, vec2(0.998)))) {
					hist_spec_hit = textureLod(sampler2D(prev_specular_history, linear_sampler), prev_hit_uv, 0.0);
					spec_hit_hist_valid = (hist_spec_hit.a > 0.01);
				}
			}
		}
	}

	const float DIFF_MAX_FRAMES = 20.0; // Smooth static convergence paired with 64x64x16 3D STBN blue noise
	vec3 resolved_diff = curr_diff;
	vec3 resolved_spec = curr_spec;
	float diff_accum_frames = 0.0;
	float spec_accum_frames = 1.0;

	// Specular disocclusion spatial fallback for glossy reflections while history is young.
	// Diffuse matches UE 5.9 LumenScreenProbeGatherTemporal.usf directly (no sharp disocclusion blur step).
	bool needs_spec_disocc_blur = is_glossy && (roughness > 0.05) && (!history_valid || (hist_spec_surf.a * 24.0 < 3.0)) && !bypass_temporal;
	if (needs_spec_disocc_blur) {
		vec3 blur_spec_tm_sum = ay_reinhard_tonemap(curr_spec);
		float blur_spec_w = 1.0;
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
						float rw = exp2(-25.0 * (sr - roughness) * (sr - roughness));
						float sw = w * rw;
						blur_spec_tm_sum += ay_reinhard_tonemap(textureLod(sampler2D(raw_specular, linear_sampler), suv, 0.0).rgb) * sw;
						blur_spec_w += sw;
					}
				}
			}
		}
		float young_s_blend = history_valid ? clamp(1.0 - (hist_spec_surf.a * 24.0) / 3.0, 0.0, 1.0) : 1.0;
		curr_spec = mix(curr_spec, ay_reinhard_inverse(blur_spec_tm_sum / blur_spec_w), young_s_blend);
		resolved_spec = curr_spec;
	}

	// --- Diffuse Temporal Accumulation (UE 5.9 LumenScreenProbeGatherTemporal.usf: MaxFramesAccumulated = 10 + Fast Update Mode) ---
	if (history_valid && !bypass_temporal) {
		float prev_frames = clamp(hist_diff_acc.a * DIFF_MAX_FRAMES, 0.0, DIFF_MAX_FRAMES);
		diff_accum_frames = min(prev_frames + 1.0, DIFF_MAX_FRAMES);
		diff_accum_frames = min(diff_accum_frames, (1.0 - moving_factor * 0.7) * DIFF_MAX_FRAMES);

		vec3 hist_d = hist_diff_acc.rgb * ay_frame.prev_camera_position.w;
		vec3 hist_d_tm = ay_reinhard_tonemap(hist_d);
		vec3 curr_d_tm = ay_reinhard_tonemap(curr_diff);

		if (moving_factor > 0.05) {
			vec3 diff_min = curr_d_tm;
			vec3 diff_max = curr_d_tm;
			vec2 raw_inv = 1.0 / vec2(params.raw_size);

			for (int dy = -1; dy <= 1; dy++) {
				for (int dx = -1; dx <= 1; dx++) {
					if (dx == 0 && dy == 0) {
						continue;
					}
					vec2 suv = clamp(uv + vec2(dx, dy) * raw_inv, vec2(0.0), vec2(1.0));
					vec3 sd = ay_reinhard_tonemap(textureLod(sampler2D(raw_diffuse, linear_sampler), suv, 0.0).rgb);
					diff_min = min(diff_min, sd);
					diff_max = max(diff_max, sd);
				}
			}

			vec3 clamped_d = clamp(hist_d_tm, diff_min, diff_max);
			float clamp_blend = smoothstep(0.05, 0.5, moving_factor);
			hist_d_tm = mix(hist_d_tm, clamped_d, clamp_blend);
		}

		// Fast response to genuine lighting transitions (light switches, dynamic emitter removal/motion)
		// while leaving converged static noise (typically < 0.08 tonemapped) completely untouched.
		float diff_shock = smoothstep(0.14, 0.32, length(curr_d_tm - hist_d_tm));
		if (diff_shock > 0.0) {
			diff_accum_frames = min(diff_accum_frames, mix(DIFF_MAX_FRAMES, 4.0, diff_shock));
		}

		// The removed surface can no longer set the moving bit. During the
		// bounded clear window, retire only history with excess radiance.
		if (dynamic_cleared && ay_luminance(hist_d_tm - curr_d_tm) > 0.01) {
			diff_accum_frames = min(diff_accum_frames, 2.0);
		}
		float blend_alpha = 1.0 / (1.0 + diff_accum_frames);
		// Reduce lag only for pixels with a remaining color error. Preserve history age
		// and leave camera movement, resets and already-responsive samples alone.
		if (emitter_settling && is_static_uv) {
			blend_alpha = max(blend_alpha, smoothstep(0.005, 0.025, length(curr_d_tm - hist_d_tm)) / 12.0);
		}
		resolved_diff = ay_reinhard_inverse(mix(hist_d_tm, curr_d_tm, blend_alpha));
	}

	// --- Specular Temporal Accumulation (UE 5.9 Dual-Hypothesis Hit vs Surface + YCoCg Variance Clamping) ---
	if ((history_valid || spec_hit_hist_valid) && !bypass_temporal) {
		vec3 curr_s_tm = ay_reinhard_tonemap(curr_spec);
		vec3 hist_s_surf_tm = ay_reinhard_tonemap(hist_spec_surf.rgb * ay_frame.prev_camera_position.w);
		vec3 hist_s_hit_tm = ay_reinhard_tonemap(hist_spec_hit.rgb * ay_frame.prev_camera_position.w);

		vec3 chosen_hist_tm = hist_s_surf_tm;
		float prev_s_frames = clamp(hist_spec_surf.a * 24.0, 0.0, 24.0);
		float confidence = 1.0;

		// Only apply 3x3 YCoCg variance clamping when camera or scene is moving!
		// On a static camera/scene, disabling variance clamping prevents 1-ray GGX single-frame noise from punching
		// the converged temporal history and causing faint shimmer on satin/glossy walls and floors.
		bool needs_spec_clamp = (!is_static_uv && is_glossy) || (moving_factor > 0.05);
		if (needs_spec_clamp) {
			// Compute 3x3 YCoCg neighborhood mean & standard deviation (UE 5.9 LumenReflectionDenoiserTemporal.usf L74-112)
			vec3 c_yc = ay_rgb_to_ycocg(curr_s_tm);
			vec3 m1 = c_yc;
			vec3 m2 = c_yc * c_yc;
			vec2 raw_inv = 1.0 / vec2(params.raw_size);

			for (int dy = -1; dy <= 1; dy++) {
				for (int dx = -1; dx <= 1; dx++) {
					if (dx == 0 && dy == 0) {
						continue;
					}
					vec2 suv = clamp(uv + vec2(dx, dy) * raw_inv, vec2(0.0), vec2(1.0));
					vec3 s_yc = ay_rgb_to_ycocg(ay_reinhard_tonemap(textureLod(sampler2D(raw_specular, linear_sampler), suv, 0.0).rgb));
					m1 += s_yc;
					m2 += s_yc * s_yc;
				}
			}

			m1 *= (1.0 / 9.0);
			vec3 stddev = sqrt(max(m2 * (1.0 / 9.0) - m1 * m1, vec3(0.0)));
			float gamma = mix(1.25, 1.85, smoothstep(0.03, 0.35, roughness));
			vec3 extent = stddev * gamma + vec3(0.005);

			vec3 surf_yc = ay_rgb_to_ycocg(hist_s_surf_tm);
			vec3 clamped_surf_yc = clamp(surf_yc, m1 - extent, m1 + extent);

			if (spec_hit_hist_valid) {
				vec3 hit_yc = ay_rgb_to_ycocg(hist_s_hit_tm);
				vec3 clamped_hit_yc = clamp(hit_yc, m1 - extent, m1 + extent);

				float err_hit = length(m1 - hit_yc);
				float err_surf = history_valid ? length(m1 - surf_yc) : 1e6;
				float surf_alpha = (err_hit > err_surf + 0.01) ? 0.8 : 0.0;
				if (!history_valid) {
					surf_alpha = 0.0;
				}

				vec3 raw_yc = mix(hit_yc, surf_yc, surf_alpha);
				vec3 clamped_yc = mix(clamped_hit_yc, clamped_surf_yc, surf_alpha);
				float norm_dist = length(abs(clamped_yc - raw_yc) / max(extent, vec3(0.05)));
				confidence = clamp(1.0 - norm_dist * 0.5, 0.25, 1.0);
				chosen_hist_tm = ay_ycocg_to_rgb(clamped_yc);
				prev_s_frames = mix(clamp(hist_spec_hit.a * 24.0, 0.0, 24.0), prev_s_frames, surf_alpha);
			} else if (history_valid) {
				float norm_dist = length(abs(clamped_surf_yc - surf_yc) / max(extent, vec3(0.05)));
				confidence = clamp(1.0 - norm_dist * 0.5, 0.25, 1.0);
				float clamp_blend = is_glossy ? 1.0 : smoothstep(0.05, 0.5, moving_factor);
				// Only relax clipping for reprojected stationary surfaces in the rough
				// GGX/probe transition. Keep the original response for dynamic hits.
				if (!is_static_uv && is_glossy && moving_factor <= 0.05 && roughness >= 0.32) {
					float ggx = clamp(curr_spec_sample.a, 0.0, 1.0);
					// Adjacent reconstructed pixels can all share one bright half-res ray.
					// Only accelerate clipping for a corroborated lighting change.
					vec3 prev_d = ay_reinhard_tonemap(hist_diff_acc.rgb * ay_frame.prev_camera_position.w);
					float diffuse_change = abs(ay_luminance(ay_reinhard_tonemap(curr_diff) - prev_d));
					float shock = smoothstep(0.15, 0.30, abs(m1.x - surf_yc.x));
					float response = max(smoothstep(0.04, 0.15, diffuse_change), 1.0 - smoothstep(1.0, 5.0, prev_s_frames));
					clamp_blend = max(ggx * ggx, shock * response);
					confidence = mix(1.0, confidence, clamp_blend);
				}
				chosen_hist_tm = mix(hist_s_surf_tm, ay_ycocg_to_rgb(clamped_surf_yc), clamp_blend);
			}
		}

		// A single GGX ray can illuminate several adjacent reconstructed pixels.
		// Avoid resetting a mature rough reflection solely on that sample.
		float diffuse_delta = abs(ay_luminance(ay_reinhard_tonemap(curr_diff) - ay_reinhard_tonemap(hist_diff_acc.rgb * ay_frame.prev_camera_position.w)));
		float spec_delta = abs(ay_luminance(curr_s_tm - hist_s_surf_tm));
		if (!needs_spec_clamp && is_glossy && spec_delta > 0.30 && (roughness < 0.22 || diffuse_delta > 0.06)) {
			prev_s_frames = min(prev_s_frames, 4.0);
		}
		if (dynamic_cleared && ay_luminance(hist_s_surf_tm - curr_s_tm) > 0.01) {
			prev_s_frames = min(prev_s_frames, 2.0);
		}
		float max_spec_frames = (is_static_uv && moving_factor <= 0.05) ? 24.0 : (is_glossy ? mix(6.0, 18.0, smoothstep(0.03, 0.38, roughness)) : 24.0);
		spec_accum_frames = min(prev_s_frames * confidence + 1.0, max_spec_frames);

		float min_s_alpha = mix(1.0 / max_spec_frames, 0.35, moving_factor);
		float s_alpha = max(min_s_alpha, 1.0 / spec_accum_frames);
		// Reduce only small fluctuations on converged rough reflections. Never
		// change the stored age or slow recovery after movement/disocclusion.
		if (is_static_uv && is_glossy && roughness >= 0.32 && moving_factor <= 0.05 && prev_s_frames >= 23.0) {
			float delta = length(curr_s_tm - chosen_hist_tm);
			s_alpha *= mix(0.65, 1.0, smoothstep(0.025, 0.10, delta));
		}
		if (!dynamic_cleared && history_valid && is_glossy && roughness >= 0.20 && moving_factor <= 0.05 && hist_spec_surf.a > 0.24) {
			float isolated = (1.0 - smoothstep(0.03, 0.10, diffuse_delta)) * smoothstep(0.10, 0.30, spec_delta);
			chosen_hist_tm = mix(chosen_hist_tm, hist_s_surf_tm, isolated);
			s_alpha = mix(s_alpha, min(0.04, s_alpha), isolated);
		}
		if (emitter_settling && is_static_uv) {
			s_alpha = max(s_alpha, smoothstep(0.005, 0.025, length(curr_s_tm - hist_s_surf_tm)) / 12.0);
		}
		resolved_spec = ay_reinhard_inverse(mix(chosen_hist_tm, curr_s_tm, s_alpha));
	}

	resolved_diff = max(resolved_diff, vec3(0.0));
	resolved_spec = max(resolved_spec, vec3(0.0));

	imageStore(dst_diffuse_history, out_pos, vec4(resolved_diff, diff_accum_frames / DIFF_MAX_FRAMES));
	imageStore(dst_specular_history, out_pos, vec4(resolved_spec, spec_accum_frames / 24.0));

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

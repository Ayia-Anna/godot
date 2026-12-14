#[compute]

#version 450

#VERSION_DEFINES

// Phase 5: Full-Res Glossy Reflection Spatial Reconstruction & Combine with Rough Screen Probe Specular.
// Directly adapts UE 5.9 LumenReflectionResolve.usf (D_GGX / RayPDF BRDF-weighted neighbor reuse in tonemapped denoiser space)
// + LumenReflectionsCombine.ush (smooth LumenCombineReflectionsAlpha transition into Screen Probe Octahedral Specular).
// Strictly WebGPU Core compliant: 6 sampled textures (<= 16), 2 storage textures (RGBA16F & R32F <= 4), 0 subgroups.
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"

layout(set = 0, binding = 1) uniform texture2D depth_buffer;
layout(set = 0, binding = 2) uniform texture2D normal_roughness_buffer;
layout(set = 0, binding = 3) uniform texture2D glossy_trace_radiance;
layout(set = 0, binding = 4) uniform utexture2D glossy_trace_hit;
layout(set = 0, binding = 5) uniform texture2D glossy_ray_dir_pdf;
layout(set = 0, binding = 6) uniform texture2D raw_rough_specular;
layout(set = 0, binding = 7) uniform sampler point_sampler;
layout(set = 0, binding = 8) uniform sampler linear_sampler;

layout(rgba16f, set = 0, binding = 9) uniform restrict writeonly image2D dst_resolved_specular;
layout(r32f, set = 0, binding = 10) uniform restrict writeonly image2D dst_refl_hit_dist;
layout(set = 0, binding = 11) uniform texture3D blue_noise_tex;

layout(push_constant, std430) uniform Params {
	ivec2 output_size;
	ivec2 trace_size;
}
params;

float ay_apply_smooth_bias(float p_roughness, float p_smooth_bias) {
	if (p_smooth_bias > 0.0) {
		float x = clamp(p_roughness / p_smooth_bias, 0.0, 1.0);
		return p_roughness * x * x * (3.0 - 2.0 * x);
	}
	return p_roughness;
}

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

// UE 5.9 LumenReflectionResolve.usf (L59-74): BRDF(Ray) / RayPDF importance-sampling reuse weight
float ggx_brdf_reuse_weight(vec3 p_ray_dir, float p_ray_pdf, vec3 p_n, vec3 p_v, float p_a2) {
	vec3 h_sum = p_v + p_ray_dir;
	float h_len = length(h_sum);
	if (h_len < 1e-4) {
		return 0.0;
	}
	vec3 h = h_sum / h_len;
	float ndoth = max(dot(p_n, h), 0.0);
	float denom = (ndoth * ndoth) * (p_a2 - 1.0) + 1.0;
	float D = p_a2 / max(AY_PI * denom * denom, 1e-6);
	return clamp(D / max(p_ray_pdf, 1e-4), 0.0, 8.0);
}

// Concentric disk mapping (UE 5.9 UniformSampleDiskConcentric)
vec2 uniform_sample_disk_concentric(vec2 p_u) {
	vec2 p = p_u * 2.0 - 1.0;
	if (abs(p.x) < 1e-5 && abs(p.y) < 1e-5) {
		return vec2(0.0);
	}
	float r;
	float theta;
	if (abs(p.x) > abs(p.y)) {
		r = p.x;
		theta = (AY_PI * 0.25) * (p.y / p.x);
	} else {
		r = p.y;
		theta = (AY_PI * 0.5) - (AY_PI * 0.25) * (p.x / p.y);
	}
	return r * vec2(cos(theta), sin(theta));
}

void main() {
	ivec2 out_pos = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(out_pos, params.output_size))) {
		return;
	}

	vec2 uv = (vec2(out_pos) + 0.5) / vec2(params.output_size);
	ivec2 full_pos = clamp(ivec2(floor(uv * vec2(ay_frame.screen_size))), ivec2(0), ay_frame.screen_size - ivec2(1));
	vec2 full_uv = (vec2(full_pos) + 0.5) * ay_frame.inv_screen_size;

	vec4 rough_spec = texelFetch(sampler2D(raw_rough_specular, point_sampler), out_pos, 0);
	float dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), full_pos, 0).r;
	if (dev_z <= 0.0) {
		imageStore(dst_resolved_specular, out_pos, rough_spec);
		imageStore(dst_refl_hit_dist, out_pos, vec4(0.0));
		return;
	}

	vec4 nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), full_pos, 0);
	vec3 world_normal;
	float roughness;
	bool is_dynamic;
	ay_decode_normal_roughness(nr, world_normal, roughness, is_dynamic);

	// UE 5.9 LumenCombineReflectionsAlpha (smooth fade over 0.12 roughness band into Screen Probe Rough Specular)
	float glossy_alpha = clamp((ay_frame.max_roughness_glossy - roughness) / 0.12, 0.0, 1.0);
	if (glossy_alpha <= 1e-4) {
		imageStore(dst_resolved_specular, out_pos, rough_spec);
		imageStore(dst_refl_hit_dist, out_pos, vec4(0.0));
		return;
	}

	vec3 view_pos = ay_reconstruct_view_pos(full_uv, dev_z);
	vec3 world_pos = (ay_frame.view_to_world * vec4(view_pos, 1.0)).xyz;
	float linear_depth = max(-view_pos.z, 0.01);
	vec3 v_world = normalize(ay_frame.camera_position.xyz - world_pos);
	float eff_rough = ay_apply_smooth_bias(roughness, 0.08);
	float a2 = clamp(eff_rough * eff_rough, 0.0004, 1.0);
	a2 = a2 * a2;

	// Step 1: 2x2 Jittered Half-Res Bilateral Reconstruction (UE 5.9 LumenReflectionResolve.usf L198-229)
	ivec2 sub_jit = ay_glossy_subpixel_jitter(ay_frame.frame_index);
	ivec2 base_trace = clamp((full_pos - sub_jit) / 2, ivec2(0), max(params.trace_size - ivec2(2), ivec2(0)));

	vec3 center_rad_tm = vec3(0.0);
	float center_w = 0.0;
	float min_hit_dist = 1e6;
	bool any_valid = false;

	for (int dy = 0; dy < 2; dy++) {
		for (int dx = 0; dx < 2; dx++) {
			ivec2 tc = clamp(base_trace + ivec2(dx, dy), ivec2(0), params.trace_size - ivec2(1));
			vec4 dir_pdf = texelFetch(sampler2D(glossy_ray_dir_pdf, point_sampler), tc, 0);
			if (dir_pdf.w <= 0.0) {
				continue;
			}
			ivec2 sample_full = clamp(tc * 2 + sub_jit, ivec2(0), ay_frame.screen_size - ivec2(1));
			float s_dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), sample_full, 0).r;
			if (s_dev_z <= 0.0) {
				continue;
			}

			vec2 s_uv = (vec2(sample_full) + 0.5) * ay_frame.inv_screen_size;
			vec3 s_world = ay_reconstruct_world_pos(s_uv, s_dev_z);
			vec4 s_nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), sample_full, 0);
			vec3 s_normal;
			float s_r;
			bool s_dyn;
			ay_decode_normal_roughness(s_nr, s_normal, s_r, s_dyn);

			float plane_dist = abs(dot(s_world - world_pos, world_normal));
			float rel_d = plane_dist / linear_depth;
			float plane_w = exp2(-300.0 * rel_d * rel_d);
			float normal_w = pow(max(dot(world_normal, s_normal), 0.0), 16.0);

			vec2 delta_px = vec2(sample_full - full_pos);
			float spatial_w = max(2.0 - abs(delta_px.x), 0.0) * max(2.0 - abs(delta_px.y), 0.0);
			// Exact hit on this pixel gets priority for razor-sharp mirror reflections
			if (sample_full == full_pos) {
				spatial_w = 4.0;
			}

			float w = spatial_w * plane_w * normal_w;
			if (w > 1e-4) {
				vec3 s_rad = texelFetch(sampler2D(glossy_trace_radiance, point_sampler), tc, 0).rgb;
				float s_hit_d;
				bool s_hit;
				bool s_mov;
				bool s_rc;
				ay_decode_probe_ray_hit(texelFetch(usampler2D(glossy_trace_hit, point_sampler), tc, 0).r, s_hit_d, s_hit, s_mov, s_rc);

				center_rad_tm += ay_reinhard_tonemap(s_rad) * w;
				center_w += w;
				min_hit_dist = min(min_hit_dist, s_hit_d);
				any_valid = true;
			}
		}
	}

	// Fallback if all 4 bilateral samples failed (tiny 1px specular sliver)
	if (!any_valid) {
		ivec2 nearest_tc = clamp(full_pos / 2, ivec2(0), params.trace_size - ivec2(1));
		vec4 dir_pdf = texelFetch(sampler2D(glossy_ray_dir_pdf, point_sampler), nearest_tc, 0);
		if (dir_pdf.w > 0.0) {
			vec3 s_rad = texelFetch(sampler2D(glossy_trace_radiance, point_sampler), nearest_tc, 0).rgb;
			float s_hit_d;
			bool s_hit;
			bool s_mov;
			bool s_rc;
			ay_decode_probe_ray_hit(texelFetch(usampler2D(glossy_trace_hit, point_sampler), nearest_tc, 0).r, s_hit_d, s_hit, s_mov, s_rc);
			center_rad_tm = ay_reinhard_tonemap(s_rad);
			center_w = 1.0;
			min_hit_dist = s_hit_d;
			any_valid = true;
		}
	}

	if (!any_valid) {
		imageStore(dst_resolved_specular, out_pos, rough_spec);
		imageStore(dst_refl_hit_dist, out_pos, vec4(0.0));
		return;
	}

	vec3 accum_tm = center_rad_tm / center_w;
	float accum_w = 1.0;

	// Step 2: UE 5.9 BRDF/PDF Spatial Reconstruction (skipped on pure mirrors eff_rough <= 0.04 so mirrors stay 100% sharp!)
	float kernel_radius_px = clamp(eff_rough * 18.0, 0.0, 6.5);
	if (eff_rough > 0.04 && kernel_radius_px > 1.2) {
		vec2 seed = texelFetch(sampler3D(blue_noise_tex, point_sampler), ivec3((out_pos + ivec2(41, 7)) & 63, int(ay_frame.frame_index & 15u)), 0).rg;
		float cos_rot = cos(seed.x * 2.0 * AY_PI);
		float sin_rot = sin(seed.x * 2.0 * AY_PI);
		mat2 rot = mat2(cos_rot, -sin_rot, sin_rot, cos_rot);

		const int NUM_REUSE = 8;
		for (int i = 0; i < NUM_REUSE; i++) {
			vec2 h2 = fract(vec2((float(i) + 0.5) / float(NUM_REUSE), ay_hammersley8(uint(i)).y) + seed);
			vec2 disk = rot * uniform_sample_disk_concentric(h2);
			ivec2 n_full = full_pos + ivec2(round(disk * kernel_radius_px));
			ivec2 n_tc = n_full / 2;
			if (any(lessThan(n_tc, ivec2(0))) || any(greaterThanEqual(n_tc, params.trace_size))) {
				continue;
			}

			vec4 n_dir_pdf = texelFetch(sampler2D(glossy_ray_dir_pdf, point_sampler), n_tc, 0);
			if (n_dir_pdf.w <= 0.0) {
				continue;
			}

			ivec2 n_sample_full = clamp(n_tc * 2 + sub_jit, ivec2(0), ay_frame.screen_size - ivec2(1));
			float n_dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), n_sample_full, 0).r;
			if (n_dev_z <= 0.0) {
				continue;
			}

			vec2 n_uv = (vec2(n_sample_full) + 0.5) * ay_frame.inv_screen_size;
			vec3 n_world = ay_reconstruct_world_pos(n_uv, n_dev_z);
			vec4 n_nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), n_sample_full, 0);
			vec3 n_normal;
			float n_r;
			bool n_dyn;
			ay_decode_normal_roughness(n_nr, n_normal, n_r, n_dyn);

			float plane_dist = abs(dot(n_world - world_pos, world_normal));
			float rel_d = plane_dist / linear_depth;
			float plane_w = exp2(-220.0 * rel_d * rel_d);
			float normal_w = pow(max(dot(world_normal, n_normal), 0.0), 12.0);
			float rough_w = exp2(-25.0 * (n_r - roughness) * (n_r - roughness));

			float brdf_w = ggx_brdf_reuse_weight(normalize(n_dir_pdf.xyz), n_dir_pdf.w, world_normal, v_world, a2);
			float w = plane_w * normal_w * rough_w * brdf_w;
			if (w > 1e-4) {
				vec3 n_rad = texelFetch(sampler2D(glossy_trace_radiance, point_sampler), n_tc, 0).rgb;
				float n_hit_d;
				bool n_hit;
				bool n_mov;
				bool n_rc;
				ay_decode_probe_ray_hit(texelFetch(usampler2D(glossy_trace_hit, point_sampler), n_tc, 0).r, n_hit_d, n_hit, n_mov, n_rc);

				accum_tm += ay_reinhard_tonemap(n_rad) * w;
				accum_w += w;
				min_hit_dist = min(min_hit_dist, n_hit_d);
			}
		}
	}

	vec3 glossy_resolved = ay_reinhard_inverse(accum_tm / max(accum_w, 1e-4));
	// Modulate gently by Short-Range AO stored in rough_spec.a (prevents light leaking in dark crevices on glossy floors)
	float ao_mod = clamp(rough_spec.a, 0.0, 1.0);
	glossy_resolved *= mix(1.0, ao_mod, clamp(roughness * 1.5, 0.0, 1.0));

	vec3 combined_spec = mix(rough_spec.rgb, max(glossy_resolved, vec3(0.0)), glossy_alpha);
	float out_hit_dist = (min_hit_dist < 1e5) ? min_hit_dist : 0.0;

	imageStore(dst_resolved_specular, out_pos, vec4(combined_spec, glossy_alpha));
	imageStore(dst_refl_hit_dist, out_pos, vec4(out_hit_dist, 0.0, 0.0, 0.0));
}

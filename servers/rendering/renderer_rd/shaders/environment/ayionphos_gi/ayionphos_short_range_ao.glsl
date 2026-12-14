#[compute]

#version 450

#VERSION_DEFINES

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

#include "ayionphos_common_inc.glsl"

layout(set = 0, binding = 1) uniform texture2D depth_buffer;
layout(set = 0, binding = 2) uniform texture2D normal_roughness_buffer;
layout(set = 0, binding = 3) uniform texture2D hiz_texture;
layout(set = 0, binding = 4) uniform texture2D prev_scene_color;
layout(set = 0, binding = 5) uniform texture2D prev_depth_buffer;
layout(set = 0, binding = 6) uniform sampler point_sampler;
layout(set = 0, binding = 7) uniform sampler linear_sampler;

layout(r32ui, set = 0, binding = 8) uniform restrict writeonly uimage2D dst_bent_ao;
layout(rgba16f, set = 0, binding = 9) uniform restrict writeonly image2D dst_short_gi;
layout(set = 0, binding = 10) uniform texture3D blue_noise_tex;

layout(push_constant, std430) uniform Params {
	ivec2 output_size;
	uint slice_count;
	uint steps_per_slice;
	float max_screen_radius;
	float world_thickness;
	float pad0;
	float pad1;
}
params;

#define BITMASK_SECTORS 32u

uint compute_sector_bitmask(float p_min_angle, float p_max_angle) {
	float min_norm = clamp((p_min_angle + AY_PI * 0.5) * AY_INV_PI, 0.0, 1.0);
	float max_norm = clamp((p_max_angle + AY_PI * 0.5) * AY_INV_PI, 0.0, 1.0);
	if (max_norm <= min_norm) {
		return 0u;
	}
	uint start_bit = min(uint(floor(min_norm * float(BITMASK_SECTORS))), BITMASK_SECTORS - 1u);
	uint span_bits = clamp(uint(ceil((max_norm - min_norm) * float(BITMASK_SECTORS))), 0u, BITMASK_SECTORS - start_bit);
	if (span_bits == 0u) {
		return 0u;
	}
	uint mask = (span_bits >= BITMASK_SECTORS) ? 0xFFFFFFFFu : ((1u << span_bits) - 1u);
	return mask << start_bit;
}

vec3 sample_prev_color_validated(vec3 p_hit_world_pos) {
	vec4 prev_clip = ay_frame.prev_world_to_clip * vec4(p_hit_world_pos, 1.0);
	if (prev_clip.w <= 1e-5) {
		return vec3(0.0);
	}
	vec3 prev_ndc = prev_clip.xyz / prev_clip.w;
	vec2 prev_uv = prev_ndc.xy * 0.5 + 0.5;
	if (any(lessThan(prev_uv, vec2(0.002))) || any(greaterThan(prev_uv, vec2(0.998)))) {
		return vec3(0.0);
	}

	float vignette = ay_compute_screen_vignette(prev_uv);
	if (vignette <= 1e-4) {
		return vec3(0.0);
	}

	float prev_dev_z = textureLod(sampler2D(prev_depth_buffer, point_sampler), prev_uv, 0.0).r;
	if (prev_dev_z <= 0.0) {
		return vec3(0.0);
	}

	float expected_z = prev_ndc.z;
	float depth_diff = abs(prev_dev_z - expected_z);
	if (depth_diff > 0.03 * max(expected_z, 0.01)) {
		return vec3(0.0);
	}

	vec3 col = textureLod(sampler2D(prev_scene_color, linear_sampler), prev_uv, 0.0).rgb * vignette;
	col *= ay_frame.prev_camera_position.w;
	return ay_clamp_firefly(col, ay_frame.max_ray_intensity);
}

void main() {
	ivec2 out_pos = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(out_pos, params.output_size))) {
		return;
	}

	// Exact 2:1 integer mapping avoids float32 rounding jumps (which previously caused horizontal banding on flat floors/ceilings)
	ivec2 full_pos = clamp(out_pos * 2, ivec2(0), ay_frame.screen_size - ivec2(1));
	vec2 center_uv = (vec2(full_pos) + 0.5) * ay_frame.inv_screen_size;

	float device_z = texelFetch(sampler2D(depth_buffer, point_sampler), full_pos, 0).r;
	if (device_z <= 0.0) {
		imageStore(dst_bent_ao, out_pos, uvec4(ay_pack_bent_normal_ao(vec3(0.0, 1.0, 0.0), 1.0), 0u, 0u, 0u));
		imageStore(dst_short_gi, out_pos, vec4(0.0));
		return;
	}

	vec4 nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), full_pos, 0);
	vec3 world_normal;
	float roughness;
	bool is_dynamic;
	ay_decode_normal_roughness(nr, world_normal, roughness, is_dynamic);

	vec3 view_pos = ay_reconstruct_view_pos(center_uv, device_z);
	vec3 view_normal = normalize(mat3(ay_frame.world_to_view) * world_normal);
	vec3 view_dir = normalize(-view_pos);
	float linear_depth = max(-view_pos.z, 0.01);

	// 64x64x16 3D Spatiotemporal Blue Noise (STBN) eliminates low-frequency spatial clumping
	vec2 noise = texelFetch(sampler3D(blue_noise_tex, point_sampler), ivec3((out_pos + ivec2(11, 23)) & 63, int(ay_frame.frame_index & 15u)), 0).rg;

	vec3 bent_normal_view = vec3(0.0);
	float visibility_sum = 0.0;
	vec3 gi_accum = vec3(0.0);

	uint slice_count = max(params.slice_count, 1u);
	uint steps = max(params.steps_per_slice, 1u);
	float aspect = float(ay_frame.screen_size.x) / max(float(ay_frame.screen_size.y), 1.0);

	for (uint s = 0u; s < slice_count; s++) {
		float phi = (float(s) + noise.x) * (AY_PI / float(slice_count));
		vec2 omega = vec2(cos(phi), sin(phi));
		// View space +Y points up while UV +Y points down
		vec2 screen_dir = vec2(omega.x / aspect, -omega.y);

		// Construct slice plane orthogonal to view_dir
		vec3 dir_v = vec3(omega.x, omega.y, 0.0);
		vec3 ortho_dir_v = normalize(dir_v - dot(dir_v, view_dir) * view_dir);
		vec3 axis_v = normalize(cross(ortho_dir_v, view_dir));
		vec3 proj_normal = view_normal - axis_v * dot(view_normal, axis_v);
		float proj_normal_len = length(proj_normal);
		if (proj_normal_len < 1e-4) {
			visibility_sum += 1.0;
			bent_normal_view += view_normal;
			continue;
		}
		vec3 proj_n_norm = proj_normal / proj_normal_len;
		float cos_n = clamp(dot(proj_n_norm, view_dir), -1.0, 1.0);
		float n_angle = sign(dot(ortho_dir_v, proj_n_norm)) * acos(cos_n);

		// Build 32-bit visibility bitmask over slice hemisphere centered on projected normal
		uint occluded_mask = 0u;
		float step_scale = params.max_screen_radius / float(steps * steps);

		for (int side = 0; side < 2; side++) {
			float side_sign = (side == 0) ? 1.0 : -1.0;
			for (uint st = 0u; st < steps; st++) {
				float frac_step = float(st) + noise.y;
				float rad = frac_step * frac_step * step_scale + max(ay_frame.inv_screen_size.x, ay_frame.inv_screen_size.y) * 1.5;
				vec2 raw_sample_uv = center_uv + screen_dir * (rad * side_sign);
				if (any(lessThan(raw_sample_uv, vec2(0.001))) || any(greaterThan(raw_sample_uv, vec2(0.999)))) {
					break;
				}

				// Snap to exact full-res depth texel center so flat planes reconstruct with zero elevation error
				ivec2 sample_px = clamp(ivec2(floor(raw_sample_uv * vec2(ay_frame.screen_size))), ivec2(0), ay_frame.screen_size - ivec2(1));
				if (sample_px == full_pos) {
					continue;
				}
				float sample_dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), sample_px, 0).r;
				if (sample_dev_z <= 0.0) {
					continue;
				}

				vec2 sample_uv = (vec2(sample_px) + 0.5) * ay_frame.inv_screen_size;
				vec3 sample_view_pos = ay_reconstruct_view_pos(sample_uv, sample_dev_z);
				vec3 delta = sample_view_pos - view_pos;
				float dist_sq = dot(delta, delta);
				if (dist_sq < 1e-4) {
					continue;
				}

				float dist = sqrt(dist_sq);
				vec3 front_dir = delta / dist;
				// Reject nearly coplanar samples on flat walls/floors to prevent self-occlusion banding
				float ndotl = dot(view_normal, front_dir);
				if (ndotl < 0.04) {
					continue;
				}

				float thickness = params.world_thickness * (1.0 + linear_depth * 0.12);
				vec3 back_pos = sample_view_pos - view_dir * thickness;
				vec3 back_dir = normalize(back_pos - view_pos);

				float h_front = acos(clamp(dot(front_dir, view_dir), -1.0, 1.0));
				float h_back = acos(clamp(dot(back_dir, view_dir), -1.0, 1.0));

				float a0 = side_sign * h_front - n_angle;
				float a1 = side_sign * h_back - n_angle;
				float min_a = min(a0, a1);
				float max_a = max(a0, a1);

				uint new_bits = compute_sector_bitmask(min_a, max_a);
				uint unoccluded_new = new_bits & (~occluded_mask);
				occluded_mask |= new_bits;

				// Short-Range GI: gather direct radiance only from newly occluded non-coplanar geometry
				if (unoccluded_new != 0u && ay_frame.short_range_gi_strength > 0.001 && ndotl > 0.12) {
					ivec2 hit_full_pos = clamp(ivec2(sample_uv * vec2(ay_frame.screen_size)), ivec2(0), ay_frame.screen_size - ivec2(1));
					vec4 hit_nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), hit_full_pos, 0);
					vec3 hit_world_n;
					float hit_r;
					bool hit_dyn;
					ay_decode_normal_roughness(hit_nr, hit_world_n, hit_r, hit_dyn);
					vec3 hit_view_n = normalize(mat3(ay_frame.world_to_view) * hit_world_n);
					// Hit surface must face back toward shading point
					if (dot(hit_view_n, -front_dir) > 0.05) {
						float sector_weight = float(bitCount(unoccluded_new)) / float(BITMASK_SECTORS);
						float dist_fade = 1.0 - smoothstep(0.55, 1.0, rad / max(params.max_screen_radius, 1e-4));
						vec3 sample_world_pos = (ay_frame.view_to_world * vec4(sample_view_pos, 1.0)).xyz;
						vec3 hit_col = sample_prev_color_validated(sample_world_pos);
						gi_accum += hit_col * (ndotl * sector_weight * dist_fade);
					}
				}
			}
		}

		// Integrate unoccluded sectors for visibility and bent normal
		uint open_mask = ~occluded_mask;
		float open_frac = float(bitCount(open_mask)) / float(BITMASK_SECTORS);
		visibility_sum += open_frac * proj_normal_len;

		// Compute average unoccluded direction inside this slice
		vec2 dir_sum = vec2(0.0);
		for (uint b = 0u; b < BITMASK_SECTORS; b++) {
			if ((open_mask & (1u << b)) != 0u) {
				float ang = ((float(b) + 0.5) / float(BITMASK_SECTORS) - 0.5) * AY_PI + n_angle;
				dir_sum += vec2(sin(ang), cos(ang));
			}
		}
		if (dot(dir_sum, dir_sum) > 1e-5) {
			vec3 slice_bent = normalize(ortho_dir_v * dir_sum.x + view_dir * dir_sum.y);
			bent_normal_view += slice_bent * (open_frac * proj_normal_len);
		} else {
			bent_normal_view += view_normal * 0.001;
		}
	}

	float ao = clamp(visibility_sum / float(slice_count), 0.0, 1.0);
	vec3 bent_world = world_normal;
	if (dot(bent_normal_view, bent_normal_view) > 1e-5) {
		bent_world = normalize(mat3(ay_frame.view_to_world) * normalize(bent_normal_view));
		// Blend bent normal smoothly with geometric normal by strength
		bent_world = normalize(mix(world_normal, bent_world, clamp(ay_frame.short_range_ao_strength, 0.0, 1.0)));
	}

	// Normalize Short-Range GI energy over slices (energy-conserving albedo bounce scale)
	vec3 short_gi = (gi_accum / float(slice_count)) * 0.65;

	imageStore(dst_bent_ao, out_pos, uvec4(ay_pack_bent_normal_ao(bent_world, ao), 0u, 0u, 0u));
	imageStore(dst_short_gi, out_pos, vec4(short_gi, ao));
}

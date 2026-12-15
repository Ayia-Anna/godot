struct AyRCCoverage {
	uint clipmap;
	uint probes[8];
	vec3 fraction;
	float handoff_distance;
};

bool get_rc_coverage(vec3 p_world_pos, float p_dither, out AyRCCoverage o_coverage) {
	for (uint c = 0u; c < AY_RC_CLIPMAPS; c++) {
		if (ay_rc_clipmap_weight(rc, c, p_world_pos, ay_frame.camera_position.xyz) <= p_dither) {
			continue;
		}
		float spacing = rc.clipmap_spacing[c].x;
		// Lumen uses ProbeTMin plus a cell diagonal. Keep at least two diagonals of detailed
		// tracing, since the atlas is also sampled for surface lighting at shorter distances.
		float handoff_distance = max(rc.clipmap_spacing[c].z, 2.0 * sqrt(3.0) * spacing);
		if (handoff_distance >= ay_frame.max_world_trace_dist) {
			break;
		}

		vec3 cell = p_world_pos * rc.clipmap_spacing[c].y - vec3(0.5);
		ivec3 base = ivec3(floor(cell));
		bool covered = true;
		for (uint i = 0u; i < 8u; i++) {
			ivec3 wc = base + ay_rc_corner_offset(i);
			uint raw = rc_indirection.pool_idx[ay_rc_toroidal_cell_index(c, wc)];
			if (raw >= AY_RC_POOL_SIZE) {
				covered = false;
				break;
			}
			AyRCProbeMeta probe = rc_meta.meta[raw];
			if (probe.clipmap != int(c) || any(notEqual(ivec3(probe.cell_x, probe.cell_y, probe.cell_z), wc))) {
				covered = false;
				break;
			}
			o_coverage.probes[i] = raw;
		}
		if (covered) {
			o_coverage.clipmap = c;
			o_coverage.fraction = fract(cell);
			o_coverage.handoff_distance = handoff_distance;
			return true;
		}
	}
	return false;
}

float rc_texel_variance(vec4 p_texels) {
	float mean = dot(p_texels, vec4(0.25));
	vec4 delta = p_texels - mean;
	return dot(delta, delta) * 0.25;
}

bool sample_rc(AyRCCoverage p_coverage, vec3 p_world_pos, vec3 p_origin, vec3 p_normal, vec3 p_dir, float p_receiver_bias, out vec4 o_sample, out float o_distance) {
	vec4 radiance_sum = vec4(0.0);
	vec3 radiance_second_moment = vec3(0.0);
	float distance_sum = 0.0;
	float weight_sum = 0.0;
	uint clip = p_coverage.clipmap;
	float spacing = rc.clipmap_spacing[clip].x;
	float reproj_radius = max(rc.clipmap_spacing[clip].z * 1.5, spacing * 2.5);
	ivec3 base = ivec3(floor(p_world_pos * rc.clipmap_spacing[clip].y - vec3(0.5)));
	vec3 receiver = p_world_pos + p_normal * p_receiver_bias;

	for (uint i = 0u; i < 8u; i++) {
		ivec3 offset = ay_rc_corner_offset(i);
		uint idx = p_coverage.probes[i];
		vec3 probe_pos = ay_rc_cell_world_pos(rc, clip, base + offset) + rc_meta.meta[idx].world_offset.xyz;
		vec3 trilinear = mix(vec3(1.0) - p_coverage.fraction, p_coverage.fraction, vec3(offset));
		float normal_weight = smoothstep(-0.02, 0.16, dot(probe_pos - p_world_pos, p_normal));
		float weight = trilinear.x * trilinear.y * trilinear.z * normal_weight;
		if (weight <= 1e-4) {
			continue;
		}

		weight *= rc_receiver_visibility(mix(receiver, probe_pos, 0.5));
		vec3 to_receiver = receiver - probe_pos;
		float receiver_dist = length(to_receiver);
		if (receiver_dist > 0.20 && weight > 1e-4) {
			float probe_depth = texelFetch(sampler2D(rc_hit_dist_atlas, point_sampler), ay_rc_probe_depth_texel(idx, to_receiver / receiver_dist), 0).r;
			weight *= smoothstep(receiver_dist * 0.45, receiver_dist * 0.85, probe_depth);
		}
		if (weight <= 1e-4) {
			continue;
		}

		vec3 sample_dir;
		float correction;
		ay_rc_sphere_parallax(p_world_pos, p_dir, probe_pos, reproj_radius, sample_dir, correction);
		float depth = texelFetch(sampler2D(rc_hit_dist_atlas, point_sampler), ay_rc_probe_depth_texel(idx, sample_dir), 0).r;
		float ray_distance = dot(probe_pos + sample_dir * depth - p_origin, p_dir);
		// A cache hit inside the interval already tested by the detailed ray is nearby geometry
		// seen from another probe. Reject it instead of projecting it onto the receiving surface.
		weight *= smoothstep(p_coverage.handoff_distance - spacing * 0.5, p_coverage.handoff_distance, ray_distance);
		if (weight <= 1e-4) {
			continue;
		}
		vec2 uv = ay_rc_probe_oct_border_uv(idx, sample_dir);
		vec4 sample_value = textureLod(sampler2D(rc_radiance_atlas, linear_sampler), uv, 0.0);
		vec3 radiance = sample_value.rgb * correction;
		vec3 second_moment = radiance * radiance;
		if (sample_value.a < 0.5) {
			// A narrow emitter can occupy a large fraction of an 8x8 probe texel. Include
			// contrast across the directional footprint, even when a single probe has most of the weight.
			vec3 footprint_variance = vec3(
					rc_texel_variance(textureGather(sampler2D(rc_radiance_atlas, linear_sampler), uv, 0)),
					rc_texel_variance(textureGather(sampler2D(rc_radiance_atlas, linear_sampler), uv, 1)),
					rc_texel_variance(textureGather(sampler2D(rc_radiance_atlas, linear_sampler), uv, 2)));
			second_moment += footprint_variance * (correction * correction);
		}
		radiance_sum += vec4(radiance, sample_value.a) * weight;
		radiance_second_moment += second_moment * weight;
		distance_sum += ray_distance * weight;
		weight_sum += weight;
	}

	if (weight_sum < 0.05) {
		return false;
	}
	o_sample = radiance_sum / weight_sum;
	vec3 mean_squared = o_sample.rgb * o_sample.rgb;
	vec3 variance = radiance_second_moment / weight_sum - mean_squared;
	// Fall back to the detailed ray when the direction is unresolved at cache resolution.
	// Ignore disagreement whose absolute energy is too small to affect the gathered lighting.
	if (any(greaterThan(variance, mean_squared * 0.25 + vec3(0.01)))) {
		return false;
	}
	o_distance = clamp(distance_sum / weight_sum, p_coverage.handoff_distance, ay_frame.max_world_trace_dist);
	return true;
}

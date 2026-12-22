// Volumes have unsigned SDFs. March conservatively near thin surfaces and reject unverified segments.
bool ay_bounce_segment_clear(vec3 origin_grid, vec3 dir, float end_t) {
	float t = 0.0;
	for (int i = 0; i < 32 && t < end_t; i++) {
		vec3 g = origin_grid + dir * t;
		if (any(lessThan(g, vec3(0.0))) || any(greaterThanEqual(g, vec3(vol.grid_size.xyz)))) {
			return false;
		}
		float sdf = ay_baked_decode_sdf(ay_baked_sdf_gradient_tap(g));
		if (sdf < 0.25) {
			return false;
		}
		t += clamp(sdf * 0.7, 0.25, 2.0);
	}
	return t >= end_t;
}

// One emitter per ray. Never write this term into RC or bounce history.
// The centroid only aims the ray. Empty space and intervening diffuse cells cannot emit.
vec3 ay_sample_emitter(AyBounceEmitter source, vec3 grid_pos, vec3 normal, vec3 receiver) {
	vec3 cell_size = (vol.local_max_inv_voxel.xyz - vol.local_min_voxel.xyz) / 48.0;
	vec3 origin_grid = grid_pos + normal * 0.65;
	vec3 origin = origin_grid * vol.local_min_voxel.w;
	vec3 delta = source.center_count.xyz * cell_size - origin;
	float dist = length(delta);
	float facing = dot(normal, delta);
	if (dist < 1e-4 || dist >= 4.0 || facing <= 0.0) {
		return vec3(0.0);
	}
	vec3 dir = delta / dist;
	vec3 inv_dir = 1.0 / mix(dir, vec3(1e-6), lessThan(abs(dir), vec3(1e-6)));
	float limit = dist;
	uint word;
	ivec3 cell;
	if (!trace_dynamic(origin + vol.local_min_voxel.xyz, dir, inv_dir, 0.0, limit, word, cell) ||
			word != source.material_bounds.x ||
			any(lessThan(cell, ay_baked_unpack_xyz10(source.material_bounds.y))) ||
			any(greaterThan(cell, ay_baked_unpack_xyz10(source.material_bounds.z)))) {
		return vec3(0.0);
	}

	// Check the entire path to the sampled cell, including its center bias. Fail closed on exhaustion.
	float end_t = min(dist, limit + 0.5 * min(cell_size.x, min(cell_size.y, cell_size.z))) * vol.local_max_inv_voxel.w;
	if (!ay_bounce_segment_clear(origin_grid, dir, end_t)) {
		return vec3(0.0);
	}
	// A coarse screen probe can straddle a partition. Require the receiver to be in
	// the same visible region as the source before adding the short-range term.
	vec3 receiver_local = receiver - vol.local_min_voxel.xyz;
	vec3 receiver_delta = source.center_count.xyz * cell_size - receiver_local;
	float receiver_dist = length(receiver_delta);
	if (receiver_dist > 1e-4 && !ay_bounce_segment_clear(receiver_local * vol.local_max_inv_voxel.w,
			receiver_delta / receiver_dist, receiver_dist * vol.local_max_inv_voxel.w)) {
		return vec3(0.0);
	}
	float area = min(0.5, source.center_count.w * dot(cell_size, cell_size) / 12.0);
	float weight = area / (area + 3.14159265 * dist * dist);
	float cosine = facing / dist;
	return min(ay_baked_decode_rgbe9995(word), vec3(16.0)) *
			(weight * cosine * min(ay_frame.bounce_feedback, 0.88) * (1.0 - smoothstep(3.0, 4.0, dist)));
}

// Estimate incident solid angle before tracing. A distant source should not
// quadruple the weight of a nearer one when only the latter lights this hit.
float ay_emitter_importance(vec4 center_count, vec3 cell_size, vec3 origin, vec3 normal) {
	vec3 delta = center_count.xyz * cell_size - origin;
	float d2 = max(dot(delta, delta), 1e-8);
	float area = min(0.5, center_count.w * dot(cell_size, cell_size) / 12.0);
	return max(0.0, dot(delta, normal)) * inversesqrt(d2) * area / (area + 3.14159265 * d2);
}

vec3 sample_dynamic_bounce(vec3 grid_pos, vec3 normal, vec3 uvw, vec3 receiver, ivec2 ray_coord) {
	// Stable directional strata, independent of frame number and queue compaction.
	AyBounceEmitter source = vol.emitters[0];
	float scale = 1.0;
	if (vol.emitters[2].center_count.w > 0.0) {
		vec3 cell_size = (vol.local_max_inv_voxel.xyz - vol.local_min_voxel.xyz) / 48.0;
		vec3 origin = (grid_pos + normal * 0.65) * vol.local_min_voxel.w;
		vec4 weights = vec4(
				ay_emitter_importance(vol.emitters[0].center_count, cell_size, origin, normal),
				ay_emitter_importance(vol.emitters[1].center_count, cell_size, origin, normal),
				ay_emitter_importance(vol.emitters[2].center_count, cell_size, origin, normal),
				ay_emitter_importance(vol.emitters[3].center_count, cell_size, origin, normal));
		float total = dot(weights, vec4(1.0));
		if (total <= 1e-8) {
			return vec3(0.0);
		}
		// Bayer order spreads the 16 quantiles across neighboring directions.
		ivec2 bits = ivec2(ray_coord.x ^ ray_coord.y, ray_coord.y);
		int lane = ((bits.x & 1) << 3) | ((bits.y & 1) << 2) | (bits.x & 2) | ((bits.y & 2) >> 1);
		float target = total * ((float(lane) + 0.5) / 16.0);
		float selected = weights.x;
		if (target >= weights.x + weights.y + weights.z) {
			source = vol.emitters[3];
			selected = weights.w;
		} else if (target >= weights.x + weights.y) {
			source = vol.emitters[2];
			selected = weights.z;
		} else if (target >= weights.x) {
			source = vol.emitters[1];
			selected = weights.y;
		}
		scale = total / max(selected, 1e-8);
	} else if (vol.emitters[1].center_count.w > 0.0) {
		if (((ray_coord.x ^ ray_coord.y) & 1) != 0) {
			source = vol.emitters[1];
		}
		scale = 2.0;
	}
	vec3 incident = ay_sample_emitter(source, grid_pos, normal, receiver) * scale;
	if (all(equal(incident, vec3(0.0)))) {
		return vec3(0.0);
	}
	vec4 material = textureLod(sampler3D(bounce_material, linear_sampler), uvw, 0.0);
	vec3 albedo = material.rgb / max(material.a, 0.25);
	return albedo * incident;
}

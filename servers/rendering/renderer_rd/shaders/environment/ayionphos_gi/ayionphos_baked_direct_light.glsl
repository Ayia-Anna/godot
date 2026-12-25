#[compute]

#version 450

#VERSION_DEFINES

#define AY_NO_FRAME_UBO
#include "ayionphos_common_inc.glsl"
#include "ayionphos_rc_inc.glsl"
#include "ayionphos_baked_inc.glsl"

// Real-time direct lighting with baked SDF shadows and persistent Radiance Cache bounce lighting.
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

#define AY_MAX_DIR_LIGHTS 2
#define AY_LIGHT_TYPE_OMNI 1u
#define AY_LIGHT_TYPE_SPOT 2u

struct AyDirectionalLight {
	vec4 dir_energy; // xyz = direction light points toward (normalized), w = energy * exposure
	vec4 color_shadow; // rgb = linear color, w = shadow opacity
};

struct AyPositionalLight {
	vec4 pos_radius; // xyz = world pos, w = inv_range
	vec4 color_energy; // rgb = linear color, w = energy * exposure
	vec4 dir_attenuation; // xyz = spot direction, w = attenuation decay
	vec4 spot_info; // x = type (1=omni, 2=spot), y = cos_spot_angle, z = inv_spot_attenuation, w = has_shadow
};

layout(set = 0, binding = 0, std140) uniform AyionphosBakedLightUBO {
	AyBakedVolumeData vol;
	vec4 sky_color_energy;

	uint directional_count;
	uint positional_count;
	uint process_offset;
	uint process_count;

	float bounce_feedback;
	float exposure_normalization;
	uint has_sky_radiance;
	uint relight_flags;

	AyDirectionalLight dir_lights[AY_MAX_DIR_LIGHTS];
}
bdata;

layout(set = 0, binding = 1, std430) restrict readonly buffer BakedSurfaceVoxelsBuf {
	AyBakedSurfaceVoxel voxels[];
}
surface_voxels;

layout(set = 0, binding = 2, std430) restrict readonly buffer BakedIndirectionBuf {
	uint brick_ids[];
}
brick_indirection;

layout(set = 0, binding = 3, std430) restrict readonly buffer PositionalLightsBuf {
	AyPositionalLight data[];
}
pos_lights;

layout(set = 0, binding = 4, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};

layout(set = 0, binding = 5, std430) restrict readonly buffer RCIndirectionBuf {
	uint pool_idx[];
}
rc_indirection;

layout(set = 0, binding = 8, std430) restrict readonly buffer RCMetaBuf {
	AyRCProbeMeta meta[];
}
rc_meta;

layout(set = 0, binding = 6) uniform texture3D baked_coarse_sdf;
layout(set = 0, binding = 7) uniform texture3D baked_sdf_atlas;
layout(set = 0, binding = 9) uniform texture2D rc_radiance_atlas;
#ifdef USE_RADIANCE_OCTMAP_ARRAY
layout(set = 0, binding = 10) uniform texture2DArray sky_irradiance;
#else
layout(set = 0, binding = 10) uniform texture2D sky_irradiance;
#endif

layout(set = 0, binding = 11) uniform sampler linear_sampler;
layout(set = 0, binding = 12) uniform sampler linear_mipmap_sampler;
layout(set = 0, binding = 13, std430) restrict readonly buffer DynamicVoxelBuffer {
	uint words[];
}
dynamic_grid;

layout(rgba16f, set = 0, binding = 14) uniform restrict writeonly image3D dst_light_atlas;
layout(rgba8, set = 0, binding = 15) uniform restrict writeonly image3D dst_aniso0_atlas;
layout(rg8, set = 0, binding = 16) uniform restrict writeonly image3D dst_aniso1_atlas;

// Persistent per-voxel 6-face indirect (bounce) history, analogous to UE 5.9's Lumen Radiosity atlas which
// lives in the surface cache across camera motion. 2 x uvec4 per voxel:
// [0] = faces 0..3 RGB9E5, [1].xy = faces 4..5 RGB9E5, [1].z = six 3-bit accumulation counts, [1].w = static cavity state.
layout(set = 0, binding = 17, std430) restrict buffer BakedBounceHistoryBuf {
	uvec4 data[];
}
bounce_history;

layout(rgba8, set = 0, binding = 18) uniform restrict writeonly image3D dst_bounce_material;

float get_omni_attenuation(float p_dist, float p_inv_range, float p_decay) {
	float nd = p_dist * p_inv_range;
	nd *= nd;
	nd *= nd;
	nd = max(1.0 - nd, 0.0);
	nd *= nd;
	return nd * pow(max(p_dist, 0.0001), -p_decay);
}

vec3 sample_world_sky(vec3 p_dir) {
	if (bdata.has_sky_radiance != 0u) {
		vec2 oct_uv = ay_unit_vec_to_oct(normalize(p_dir));
#ifdef USE_RADIANCE_OCTMAP_ARRAY
		vec3 sky = textureLod(sampler2DArray(sky_irradiance, linear_mipmap_sampler), vec3(oct_uv, 0.0), 2.5).rgb;
#else
		vec3 sky = textureLod(sampler2D(sky_irradiance, linear_mipmap_sampler), oct_uv, 2.5).rgb;
#endif
		return sky * bdata.sky_color_energy.a;
	}
	return bdata.sky_color_energy.rgb * bdata.sky_color_energy.a;
}

// March through static geometry in volume space, independently of camera shadow cascades.
float trace_baked_sdf_shadow(vec3 p_local_origin, vec3 p_local_dir, float p_max_dist_m) {
	float inv_vox = bdata.vol.local_max_inv_voxel.w;
	vec3 gpos = (p_local_origin - bdata.vol.local_min_voxel.xyz) * inv_vox;
	vec3 grid_f = vec3(bdata.vol.grid_size.xyz);
	vec3 inv_brick_grid = 1.0 / vec3(bdata.vol.brick_grid_size.xyz);
	float max_vox = p_max_dist_m * inv_vox;

	float advance = 0.0;
	float min_vis = 1.0;
	for (int step = 0; step < 48 && advance < max_vox; step++) {
		vec3 cur = gpos + p_local_dir * advance;
		if (any(lessThan(cur, vec3(0.0))) || any(greaterThanEqual(cur, grid_f))) {
			return min_vis;
		}
		ivec3 bcell = ay_baked_grid_to_brick_cell(bdata.vol, cur);
		uint bid = brick_indirection.brick_ids[ay_baked_brick_linear_index(bdata.vol, bcell)];
		if (bid == AY_BAKED_INVALID_BRICK) {
			vec3 coarse_uvw = (cur * 0.25) * inv_brick_grid;
			float cd = textureLod(sampler3D(baked_coarse_sdf, linear_sampler), coarse_uvw, 0.0).r * 32.0 * float(AY_BAKED_BRICK_DIM);
			advance += max(cd * 0.75, 1.5);
		} else {
			vec3 uvw = ay_baked_voxel_to_atlas_uvw(bdata.vol, bid, cur, bcell);
			float d = ay_baked_decode_sdf(textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw, 0.0).r);
			if (d < 0.08) {
				return 0.0;
			}
			min_vis = min(min_vis, clamp(d * 0.65, 0.0, 1.0));
			advance += max(d * 0.85, 0.35);
		}
	}
	return min_vis;
}

// Fast occupied-AABB + 48^3 DDA shadow occlusion test against dynamic shadow-casting geometry.
float trace_dynamic_shadow(vec3 p_local_origin, vec3 p_local_dir, float p_max_dist_m) {
	const int dim = 48;
	vec3 inv_dir = vec3(
			abs(p_local_dir.x) > 1e-6 ? 1.0 / p_local_dir.x : 1e6,
			abs(p_local_dir.y) > 1e-6 ? 1.0 / p_local_dir.y : 1e6,
			abs(p_local_dir.z) > 1e-6 ? 1.0 / p_local_dir.z : 1e6);
	vec3 cell_size = (bdata.vol.local_max_inv_voxel.xyz - bdata.vol.local_min_voxel.xyz) / float(dim);
	ivec3 low = ay_baked_unpack_xyz10(dynamic_grid.words[0]);
	ivec3 high = ay_baked_unpack_xyz10(dynamic_grid.words[1]);
	float entry;
	float exit_t;
	if (!ay_baked_intersect_aabb(p_local_origin, inv_dir, bdata.vol.local_min_voxel.xyz + vec3(low) * cell_size,
			bdata.vol.local_min_voxel.xyz + vec3(high + 1) * cell_size, entry, exit_t)) {
		return 1.0;
	}
	float t = max(0.0, entry);
	float end_t = min(p_max_dist_m, exit_t);
	if (t >= end_t) {
		return 1.0;
	}
	vec3 grid_origin = (p_local_origin - bdata.vol.local_min_voxel.xyz) / cell_size;
	ivec3 cell = clamp(ivec3(floor(grid_origin + p_local_dir * t / cell_size)), low, high);
	ivec3 step_dir = ivec3(sign(p_local_dir));
	vec3 next_t = (vec3(cell + max(step_dir, ivec3(0))) - grid_origin) * cell_size * inv_dir;
	next_t = mix(next_t, vec3(1e20), lessThan(abs(p_local_dir), vec3(1e-6)));
	vec3 delta = cell_size * abs(inv_dir);
	for (int i = 0; i < 3 * dim && t < end_t; i++) {
		uint value = dynamic_grid.words[2 + cell.x + dim * (cell.y + dim * cell.z)];
		if (ay_baked_dyn_casts_shadow(value)) {
			return 0.0;
		}
		t = min(next_t.x, min(next_t.y, next_t.z));
		ivec3 advance = ivec3(lessThanEqual(next_t, vec3(t)));
		cell += advance * step_dir;
		if (any(lessThan(cell, low)) || any(greaterThan(cell, high))) {
			break;
		}
		next_t += vec3(advance) * delta;
	}
	return 1.0;
}

vec3 sample_rc_tap(uint p_pool_idx, vec3 dir) {
	vec2 uv = ay_rc_probe_oct_border_uv(p_pool_idx, dir);
	vec4 rc_val = textureLod(sampler2D(rc_radiance_atlas, linear_sampler), uv, 0.0);
	float sky_vis = clamp(rc_val.a, 0.0, 1.0);
	vec3 sky_contrib = (sky_vis > 0.001) ? (sample_world_sky(dir) * sky_vis) : vec3(0.0);
	return (rc_val.rgb * rc.prev_exposure_to_current + sky_contrib);
}

vec3 sample_rc_hemisphere_bounce(uint p_pool_idx, vec3 p_normal) {
	vec3 t1 = (abs(p_normal.y) < 0.9) ? normalize(cross(p_normal, vec3(0.0, 1.0, 0.0))) : vec3(1.0, 0.0, 0.0);
	vec3 t2 = cross(p_normal, t1);

	// Fixed taps keep the basis and weights in registers on drivers that leave indexed loops intact.
	vec3 irr = sample_rc_tap(p_pool_idx, p_normal) * 0.28;
	irr += sample_rc_tap(p_pool_idx, normalize(p_normal + t1 * 0.75)) * 0.18;
	irr += sample_rc_tap(p_pool_idx, normalize(p_normal - t1 * 0.75)) * 0.18;
	irr += sample_rc_tap(p_pool_idx, normalize(p_normal + t2 * 0.75)) * 0.18;
	irr += sample_rc_tap(p_pool_idx, normalize(p_normal - t2 * 0.75)) * 0.18;
	return ay_clamp_firefly(irr, 16.0);
}

// Trace the receiver-to-probe segment, not the light ray. Do not apply the soft
// shadow penumbra to probe weights: a near miss should still retain its energy.
bool bounce_probe_visible(vec3 p_query_pos, vec3 p_probe_pos) {
	vec3 origin = (bdata.vol.world_to_volume * vec4(p_query_pos, 1.0)).xyz;
	vec3 delta = mat3(bdata.vol.world_to_volume) * (p_probe_pos - p_query_pos);
	float distance = length(delta);
	float bias = bdata.vol.local_min_voxel.w;
	if (distance <= bias) {
		return true;
	}
	vec3 dir = delta / distance;
	return trace_baked_sdf_shadow(origin + dir * bias, dir, distance - bias) > 0.0;
}

// Fine probes undersample enclosed pockets. Identify them once from the
// static field, independently of camera-driven probe relocation. Open surfaces
// retain the broad diffuse interpolation instead of shadowing every tap.
bool bounce_in_cavity(vec3 p_local_pos) {
	// Radius from the centre of a fine probe cell to its corners.
	float range = 0.5 * sqrt(3.0) * rc.clipmap_spacing[0].x;
	float bias = 1.5 * bdata.vol.local_min_voxel.w;
	for (uint i = 0u; i < 8u; i++) {
		vec3 dir = normalize(vec3(ay_rc_corner_offset(i)) * 2.0 - 1.0);
		if (trace_baked_sdf_shadow(p_local_pos + dir * bias, dir, range - bias) > 0.0) {
			return false;
		}
	}
	// A clear line along one axis may only be a narrow slot. Test for
	// a wider opening when all eight diagonal directions hit geometry.
	int clear_axes = 0;
	for (int axis = 0; axis < 3; axis++) {
		vec3 step_dir = vec3(0.0);
		step_dir[axis] = 1.0;
		float length_left = 2.0 * range - bias;
		if (trace_baked_sdf_shadow(p_local_pos + step_dir * bias, step_dir, length_left) > 0.0 ||
				trace_baked_sdf_shadow(p_local_pos - step_dir * bias, -step_dir, length_left) > 0.0) {
			clear_axes++;
		}
	}
	return clear_axes < 2;
}

// Prefer well-covered fine clipmaps, keeping partial front-side coverage as a low-confidence fallback.
float sample_rc_trilinear_bounce(vec3 p_world_pos, vec3 p_face_normal, float p_query_offset, bool p_check_visibility, out vec3 o_irradiance) {
	o_irradiance = vec3(0.0);
	const float full_coverage = 0.15;
	float best_coverage = 0.015;
	vec3 query_pos = p_world_pos + p_face_normal * p_query_offset;
	// A coarser grid cannot resolve a pocket smaller than the finest cell.
	uint levels = p_check_visibility ? 1u : AY_RC_CLIPMAPS;
	for (uint c = 0u; c < levels; c++) {
		vec3 fcell = query_pos * rc.clipmap_spacing[c].y - vec3(rc.clipmap_origin_cell[c].xyz) - vec3(0.5);
		if (any(lessThan(fcell, vec3(0.0))) || any(greaterThanEqual(fcell, vec3(float(AY_RC_GRID_DIM) - 1.0)))) {
			continue;
		}
		ivec3 base_local = ivec3(floor(fcell));
		vec3 frac = clamp(fcell - vec3(base_local), vec3(0.0), vec3(1.0));
		ivec3 base_cell = rc.clipmap_origin_cell[c].xyz + base_local;

		vec3 irr_sum = vec3(0.0);
		float w_sum = 0.0;
		float sp = rc.clipmap_spacing[c].x;

		for (int dz = 0; dz < 2; dz++) {
			for (int dy = 0; dy < 2; dy++) {
				for (int dx = 0; dx < 2; dx++) {
					ivec3 wc = base_cell + ivec3(dx, dy, dz);
					uint raw = rc_indirection.pool_idx[ay_rc_toroidal_cell_index(c, wc)];
					if (!ay_rc_is_probe_ready(raw)) {
						continue;
					}
					float tw = ((dx == 0) ? (1.0 - frac.x) : frac.x) *
							((dy == 0) ? (1.0 - frac.y) : frac.y) *
							((dz == 0) ? (1.0 - frac.z) : frac.z);
					tw = max(tw, 1e-4);

					// Direct lighting runs before cache maintenance. Reject a slot owned by the previous clipmap origin.
					AyRCProbeMeta probe = rc_meta.meta[raw];
					if (probe.clipmap != int(c) || any(notEqual(ivec3(probe.cell_x, probe.cell_y, probe.cell_z), wc))) {
						continue;
					}
					vec3 probe_pos = ay_rc_cell_world_pos(rc, c, wc) + probe.world_offset.xyz;
					vec3 d = probe_pos - p_world_pos;
					float side_w = smoothstep(-0.02, sp * 0.20, dot(d, p_face_normal));
					if (side_w > 1e-3 && (!p_check_visibility || bounce_probe_visible(query_pos, probe_pos))) {
						irr_sum += sample_rc_hemisphere_bounce(raw, p_face_normal) * (tw * side_w);
						w_sum += tw * side_w;
					}
				}
			}
		}
		if (w_sum > best_coverage) {
			o_irradiance = irr_sum / w_sum;
			best_coverage = w_sum;
			if (w_sum >= full_coverage) {
				return 1.0;
			}
		}
	}
	return best_coverage > 0.015 ? best_coverage / full_coverage : 0.0;
}

void main() {
	uint work_index = gl_GlobalInvocationID.x;
	if (work_index >= bdata.process_count) {
		return;
	}
	uint vidx = bdata.process_offset + work_index;

	AyBakedSurfaceVoxel sv = surface_voxels.voxels[vidx];
	ivec3 grid_xyz = ay_baked_unpack_xyz10(sv.grid_atlas_meta.x);
	ivec3 atlas_xyz = ay_baked_unpack_xyz10(sv.grid_atlas_meta.y);
	uint valid_aniso = sv.grid_atlas_meta.z & 0x3Fu;
	uint emission_mask = (sv.grid_atlas_meta.z >> 8u) & 0x3Fu;

	float vox_size = bdata.vol.local_min_voxel.w;
	vec3 local_pos = bdata.vol.local_min_voxel.xyz + (vec3(grid_xyz) + vec3(0.5)) * vox_size;
	vec3 world_pos = (bdata.vol.volume_to_world * vec4(local_pos, 1.0)).xyz;
	mat3 vol_to_world_rot = mat3(bdata.vol.volume_to_world);
	mat3 world_to_vol_rot = mat3(bdata.vol.world_to_volume);

	// 6 independent per-face linear albedos (true thin-wall front/back color separation!)
	vec3 face_albedo[6];
	face_albedo[0] = ay_baked_unpack_rgb8(sv.albedo_0123.x);
	face_albedo[1] = ay_baked_unpack_rgb8(sv.albedo_0123.y);
	face_albedo[2] = ay_baked_unpack_rgb8(sv.albedo_0123.z);
	face_albedo[3] = ay_baked_unpack_rgb8(sv.albedo_0123.w);
	face_albedo[4] = ay_baked_unpack_rgb8(sv.albedo_45_em.x);
	face_albedo[5] = ay_baked_unpack_rgb8(sv.albedo_45_em.y);

	// Only on the initial full relight. Use a conservative common reflectance for two-sided texels.
	if ((bdata.relight_flags & 2u) != 0u) {
		vec3 reflectance = vec3(1.0);
		for (uint k = 0u; k < 6u; k++) {
			if ((valid_aniso & (1u << k)) != 0u) {
				reflectance = min(reflectance, face_albedo[k]);
			}
		}
		imageStore(dst_bounce_material, atlas_xyz, vec4(reflectance, 1.0));
	}

	const vec3 local_aniso_dir[6] = vec3[](
			vec3(1.0, 0.0, 0.0),
			vec3(0.0, 1.0, 0.0),
			vec3(0.0, 0.0, 1.0),
			vec3(-1.0, 0.0, 0.0),
			vec3(0.0, -1.0, 0.0),
			vec3(0.0, 0.0, -1.0));

	vec3 world_aniso_dir[6];
	for (uint k = 0u; k < 6u; k++) {
		world_aniso_dir[k] = normalize(vol_to_world_rot * local_aniso_dir[k]);
	}

	vec3 light_accum[6] = vec3[](vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0));

	// 1. Static Material Emission (per active face)
	vec3 emission = ay_baked_decode_rgbe9995(sv.albedo_45_em.z);
	if (emission_mask != 0u) {
		for (uint k = 0u; k < 6u; k++) {
			if ((emission_mask & (1u << k)) != 0u) {
				light_accum[k] += emission;
			}
		}
	}

	// 2. Directional lights and their static geometry shadows
	for (uint d = 0u; d < bdata.directional_count; d++) {
		vec3 to_light_w = -bdata.dir_lights[d].dir_energy.xyz;
		vec3 to_light_l = normalize(world_to_vol_rot * to_light_w);
		float energy = bdata.dir_lights[d].dir_energy.w;
		vec3 lcol = bdata.dir_lights[d].color_shadow.rgb * energy;
		float shadow_opacity = bdata.dir_lights[d].color_shadow.w;

		for (uint k = 0u; k < 6u; k++) {
			if ((valid_aniso & (1u << k)) == 0u) {
				continue;
			}
			float ndotl = dot(world_aniso_dir[k], to_light_w);
			if (ndotl <= 0.001) {
				continue;
			}

			float vis = 1.0;
			if (shadow_opacity > 0.0) {
				vec3 ray_start_l = local_pos + local_aniso_dir[k] * (vox_size * 0.85) + to_light_l * (vox_size * 0.55);
				float s_vis = trace_baked_sdf_shadow(ray_start_l, to_light_l, 128.0);
				if (s_vis > 0.001 && (bdata.vol.brick_grid_size.w & 2) != 0) {
					s_vis *= trace_dynamic_shadow(ray_start_l, to_light_l, 128.0);
				}
				vis = mix(1.0, s_vis, shadow_opacity);
			}
			light_accum[k] += face_albedo[k] * lcol * (ndotl * vis);
		}
	}

	// 3. Real-Time Positional Lights (Omni & Spot) with Exact Baked SDF Shadows
	for (uint i = 0u; i < bdata.positional_count; i++) {
		vec3 lpos = pos_lights.data[i].pos_radius.xyz;
		float inv_range = pos_lights.data[i].pos_radius.w;
		vec3 rel = lpos - world_pos;
		float dist = length(rel);
		if (dist < 1e-4 || dist * inv_range >= 1.0) {
			continue;
		}
		vec3 to_light_w = rel / dist;
		float atten = get_omni_attenuation(dist, inv_range, pos_lights.data[i].dir_attenuation.w);
		uint ltype = uint(pos_lights.data[i].spot_info.x + 0.5);
		if (ltype == AY_LIGHT_TYPE_SPOT) {
			float cos_spot = pos_lights.data[i].spot_info.y;
			float cos_ang = dot(-to_light_w, pos_lights.data[i].dir_attenuation.xyz);
			if (cos_ang < cos_spot) {
				continue;
			}
			float scos = max(cos_ang, cos_spot);
			float spot_rim = max(0.0001, (1.0 - scos) / max(1.0 - cos_spot, 1e-4));
			atten *= 1.0 - pow(spot_rim, pos_lights.data[i].spot_info.z);
		}
		if (atten < 0.001) {
			continue;
		}

		bool any_facing = false;
		for (uint k = 0u; k < 6u; k++) {
			if ((valid_aniso & (1u << k)) != 0u && dot(world_aniso_dir[k], to_light_w) > 0.001) {
				any_facing = true;
			}
		}
		if (!any_facing) {
			continue;
		}

		float vis = 1.0;
		if (pos_lights.data[i].spot_info.w > 0.5 && dist > vox_size * 1.5) {
			vec3 to_light_l = normalize(world_to_vol_rot * to_light_w);
			vec3 ray_start_l = local_pos + sign(to_light_l) * (vox_size * 0.55) + to_light_l * (vox_size * 0.50);
			float max_shadow_d = max(dist - vox_size * 1.2, 0.0);
			vis = trace_baked_sdf_shadow(ray_start_l, to_light_l, max_shadow_d);
			if (vis > 0.001 && (bdata.vol.brick_grid_size.w & 2) != 0) {
				vis *= trace_dynamic_shadow(ray_start_l, to_light_l, max_shadow_d);
			}
		}

		if (vis > 0.001) {
			vec3 base_l = pos_lights.data[i].color_energy.rgb * (pos_lights.data[i].color_energy.w * atten * vis);
			for (uint k = 0u; k < 6u; k++) {
				if ((valid_aniso & (1u << k)) != 0u) {
					float ndotl = max(0.0, dot(world_aniso_dir[k], to_light_w));
					light_accum[k] += face_albedo[k] * base_l * ndotl;
				}
			}
		}
	}

	// Accumulate indirect lighting per surface face, as Lumen Radiosity does per surface-cache tile.
	// Probe eviction or insufficient front-side coverage leaves the last valid lighting in place.
	if (rc.enabled != 0u && bdata.bounce_feedback > 0.001) {
		float exposure = max(bdata.exposure_normalization, 1e-6);
		uvec4 h0 = bounce_history.data[vidx * 2u];
		uvec4 h1 = bounce_history.data[vidx * 2u + 1u];
		uint packed[6] = uint[](h0.x, h0.y, h0.z, h0.w, h1.x, h1.y);
		uint face_counts = h1.z;
		uint cavity = h1.w;
		if (cavity == 0u) {
			cavity = bounce_in_cavity(local_pos) ? 2u : 1u;
		}
		for (uint k = 0u; k < 6u; k++) {
			if ((valid_aniso & (1u << k)) == 0u) {
				continue;
			}
			uint shift = k * 3u;
			uint count = (face_counts >> shift) & 7u;
			vec3 history = ay_baked_decode_rgbe9995(packed[k]);
			vec3 current;
			float confidence = sample_rc_trilinear_bounce(world_pos, world_aniso_dir[k], vox_size * 0.85, cavity == 2u, current);
			if (confidence > 0.0) {
				vec3 cur_unexp = current / exposure;
				float alpha = count == 0u ? 1.0 : confidence / float(min(count + 1u, 4u));
				float delta = length(ay_reinhard_tonemap(cur_unexp) - ay_reinhard_tonemap(history));
				if ((bdata.relight_flags & 1u) != 0u) {
					float dyn_shock = smoothstep(0.06, 0.22, delta);
					alpha = max(alpha, confidence * mix(0.25, 0.85, dyn_shock));
				}
				count = min(count + 1u, 4u);
				history = mix(history, cur_unexp, alpha);
				packed[k] = ay_baked_encode_rgbe9995(history);
				face_counts = (face_counts & ~(7u << shift)) | (count << shift);
			}
			light_accum[k] += face_albedo[k] * (bdata.bounce_feedback * exposure) * history;
		}
		if (face_counts != 0u || h1.w == 0u) {
			bounce_history.data[vidx * 2u] = uvec4(packed[0], packed[1], packed[2], packed[3]);
			bounce_history.data[vidx * 2u + 1u] = uvec4(packed[4], packed[5], face_counts, cavity);
		}
	}

	// 5. Pack 6-direction anisotropic radiance into RGBA16F + RGBA8 + RG8 Brick Atlases
	float lumas[6];
	vec3 light_total = vec3(0.0);
	for (uint k = 0u; k < 6u; k++) {
		light_total += light_accum[k];
		lumas[k] = max(light_accum[k].r, max(light_accum[k].g, light_accum[k].b));
	}
	float luma_total = max(max(light_total.r, max(light_total.g, light_total.b)), 1e-5);

	vec4 aniso0 = clamp(vec4(lumas[0], lumas[1], lumas[2], lumas[3]) / luma_total, vec4(0.0), vec4(1.0));
	vec4 aniso1 = vec4(clamp(vec2(lumas[4], lumas[5]) / luma_total, vec2(0.0), vec2(1.0)), 0.0, 0.0);

	imageStore(dst_light_atlas, atlas_xyz, vec4(clamp(light_total, vec3(0.0), vec3(65408.0)), 1.0));
	imageStore(dst_aniso0_atlas, atlas_xyz, aniso0);
	imageStore(dst_aniso1_atlas, atlas_xyz, aniso1);
}

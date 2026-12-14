#[compute]

#version 450

#VERSION_DEFINES

#define AY_NO_FRAME_UBO
#include "ayionphos_common_inc.glsl"
#include "ayionphos_rc_inc.glsl"
#include "ayionphos_baked_inc.glsl"

// Real-time direct lighting (CSM Directional Shadow Map + Omni/Spot + Exact Baked SDF Shadows)
// + O(1) World Radiance Cache infinite multi-bounce injection for Tier 2 Baked Bricks.
// Strictly WebGPU Core compliant: 5 sampled textures (<= 16), 3 storage textures (<= 4), 0 image atomics.
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

#define AY_MAX_DIR_LIGHTS 2
#define AY_LIGHT_TYPE_OMNI 1u
#define AY_LIGHT_TYPE_SPOT 2u

struct AyDirectionalLight {
	vec4 dir_energy; // xyz = direction light points toward (normalized), w = energy * exposure
	vec4 color_shadow; // rgb = linear color, w = has_shadow (>0.5)
	vec4 split_info; // x = split_count, y = shadow_opacity, z = shadow_texel_size, w = pad
	vec4 shadow_biases;
	vec4 atlas_rect[4];
	mat4 world_to_shadow[4];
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
	uint process_increment;

	float bounce_feedback;
	uint frame_index;
	uint has_sky_radiance;
	uint pad0;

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

// 5 sampled textures total (<= 16 WebGPU Core minimum)
layout(set = 0, binding = 6) uniform texture3D baked_coarse_sdf;
layout(set = 0, binding = 7) uniform texture3D baked_sdf_atlas;
layout(set = 0, binding = 8) uniform texture2D directional_shadow_depth;
layout(set = 0, binding = 9) uniform texture2D rc_radiance_atlas;
#ifdef USE_RADIANCE_OCTMAP_ARRAY
layout(set = 0, binding = 10) uniform texture2DArray sky_irradiance;
#else
layout(set = 0, binding = 10) uniform texture2D sky_irradiance;
#endif

layout(set = 0, binding = 11) uniform sampler linear_sampler;
layout(set = 0, binding = 12) uniform sampler linear_mipmap_sampler;
layout(set = 0, binding = 13) uniform sampler point_sampler;

layout(rgba16f, set = 0, binding = 14) uniform restrict writeonly image3D dst_light_atlas;
layout(rgba8, set = 0, binding = 15) uniform restrict writeonly image3D dst_aniso0_atlas;
layout(rg8, set = 0, binding = 16) uniform restrict writeonly image3D dst_aniso1_atlas;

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

bool sample_csm_shadow(uint p_light_idx, vec3 p_world_pos, out float o_visibility) {
	o_visibility = 1.0;
	int split_count = int(bdata.dir_lights[p_light_idx].split_info.x + 0.5);
	float texel = bdata.dir_lights[p_light_idx].split_info.z;

	for (int s = 0; s < 4; s++) {
		if (s >= split_count) {
			break;
		}
		vec4 sc = bdata.dir_lights[p_light_idx].world_to_shadow[s] * vec4(p_world_pos, 1.0);
		if (abs(sc.w) < 1e-6) {
			continue;
		}
		vec3 pssm = sc.xyz / sc.w;
		vec4 rect = bdata.dir_lights[p_light_idx].atlas_rect[s];
		vec2 margin = vec2(texel * 2.0);
		if (all(greaterThanEqual(pssm.xy, rect.xy + margin)) &&
				all(lessThanEqual(pssm.xy, rect.xy + rect.zw - margin)) &&
				pssm.z > 0.0005 && pssm.z < 0.9995) {
			float bias = bdata.dir_lights[p_light_idx].shadow_biases[s];
			float ref_z = pssm.z + bias;

			vec2 ofs = vec2(texel * 1.25);
			float lit = 0.0;
			lit += (ref_z > textureLod(sampler2D(directional_shadow_depth, point_sampler), pssm.xy + vec2(-ofs.x, -ofs.y), 0.0).r) ? 1.0 : 0.0;
			lit += (ref_z > textureLod(sampler2D(directional_shadow_depth, point_sampler), pssm.xy + vec2(ofs.x, -ofs.y), 0.0).r) ? 1.0 : 0.0;
			lit += (ref_z > textureLod(sampler2D(directional_shadow_depth, point_sampler), pssm.xy + vec2(-ofs.x, ofs.y), 0.0).r) ? 1.0 : 0.0;
			lit += (ref_z > textureLod(sampler2D(directional_shadow_depth, point_sampler), pssm.xy + vec2(ofs.x, ofs.y), 0.0).r) ? 1.0 : 0.0;
			float raw_vis = lit * 0.25;
			float opacity = bdata.dir_lights[p_light_idx].split_info.y;
			o_visibility = mix(1.0, raw_vis, opacity);
			return true;
		}
	}
	return false;
}

// Fast exact-SDF shadow march inside the Tier 2 sparse brick volume (used for Omni/Spot & out-of-CSM fallback)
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
		ivec3 bcell = clamp(ivec3(floor(cur * 0.25)), ivec3(0), bdata.vol.brick_grid_size.xyz - ivec3(1));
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

vec3 sample_rc_hemisphere_bounce(uint p_pool_idx, vec3 p_normal) {
	vec3 t1 = (abs(p_normal.y) < 0.9) ? normalize(cross(p_normal, vec3(0.0, 1.0, 0.0))) : vec3(1.0, 0.0, 0.0);
	vec3 t2 = cross(p_normal, t1);

	vec3 dirs[5] = vec3[](
			p_normal,
			normalize(p_normal + t1 * 0.75),
			normalize(p_normal - t1 * 0.75),
			normalize(p_normal + t2 * 0.75),
			normalize(p_normal - t2 * 0.75));
	const float weights[5] = float[](0.28, 0.18, 0.18, 0.18, 0.18);

	vec3 irr = vec3(0.0);
	for (int s = 0; s < 5; s++) {
		vec2 uv = ay_rc_probe_oct_border_uv(p_pool_idx, dirs[s]);
		vec4 rc_val = textureLod(sampler2D(rc_radiance_atlas, linear_sampler), uv, 0.0);
		float sky_vis = clamp(rc_val.a, 0.0, 1.0);
		vec3 sky_contrib = (sky_vis > 0.001) ? (sample_world_sky(dirs[s]) * sky_vis) : vec3(0.0);
		irr += (rc_val.rgb + sky_contrib) * weights[s];
	}
	return ay_clamp_firefly(irr, 16.0);
}

vec3 sample_rc_trilinear_bounce(vec3 p_world_pos, vec3 p_face_normal) {
	for (uint c = 0u; c < AY_RC_CLIPMAPS; c++) {
		vec3 fcell = p_world_pos * rc.clipmap_spacing[c].y - vec3(rc.clipmap_origin_cell[c].xyz) - vec3(0.5);
		if (any(lessThan(fcell, vec3(0.0))) || any(greaterThanEqual(fcell, vec3(float(AY_RC_GRID_DIM) - 1.0)))) {
			continue;
		}
		ivec3 base_local = ivec3(floor(fcell));
		vec3 frac = clamp(fcell - vec3(base_local), vec3(0.0), vec3(1.0));
		ivec3 base_cell = rc.clipmap_origin_cell[c].xyz + base_local;

		vec3 irr_sum = vec3(0.0);
		float w_sum = 0.0;
		vec3 fb_sum = vec3(0.0);
		float fb_w_sum = 0.0;
		float sp = rc.clipmap_spacing[c].x;

		for (int dz = 0; dz < 2; dz++) {
			for (int dy = 0; dy < 2; dy++) {
				for (int dx = 0; dx < 2; dx++) {
					ivec3 wc = base_cell + ivec3(dx, dy, dz);
					if (!ay_rc_world_cell_in_clipmap(rc, c, wc)) {
						continue;
					}
					uint raw = rc_indirection.pool_idx[ay_rc_toroidal_cell_index(c, wc)];
					if (!ay_rc_is_probe_ready(raw)) {
						continue;
					}
					float tw = ((dx == 0) ? (1.0 - frac.x) : frac.x) *
							((dy == 0) ? (1.0 - frac.y) : frac.y) *
							((dz == 0) ? (1.0 - frac.z) : frac.z);
					tw = max(tw, 1e-4);

					vec3 d = ay_rc_cell_world_pos(rc, c, wc) - p_world_pos;
					float side_w = smoothstep(-sp * 0.25, sp * 0.15, dot(d, p_face_normal));
					vec3 b = sample_rc_hemisphere_bounce(raw, p_face_normal);
					if (side_w > 1e-3) {
						irr_sum += b * (tw * side_w);
						w_sum += tw * side_w;
					}
					fb_sum += b * tw;
					fb_w_sum += tw;
				}
			}
		}
		// Require solid trilinear coverage in Clipmap 0; otherwise fall through smoothly to the 360-deg Clipmap 1 cage!
		if (w_sum > 0.15) {
			return irr_sum / w_sum;
		}
		if (c >= 1u && fb_w_sum > 1e-4) {
			return fb_sum / fb_w_sum;
		}
	}
	return vec3(0.0);
}

void main() {
	uint vidx = gl_GlobalInvocationID.x;
	if (bdata.process_increment > 1u) {
		vidx = vidx * bdata.process_increment + bdata.process_offset;
	}
	if (vidx >= uint(bdata.vol.grid_size.w)) {
		return;
	}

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

	// 2. Real-Time Directional Lights with CSM Shadow Map (4-tap PCF) + Baked SDF Fallback
	for (uint d = 0u; d < bdata.directional_count; d++) {
		vec3 to_light_w = -bdata.dir_lights[d].dir_energy.xyz;
		vec3 to_light_l = normalize(world_to_vol_rot * to_light_w);
		float energy = bdata.dir_lights[d].dir_energy.w;
		vec3 lcol = bdata.dir_lights[d].color_shadow.rgb * energy;
		bool has_shadow = bdata.dir_lights[d].color_shadow.w > 0.5;

		for (uint k = 0u; k < 6u; k++) {
			if ((valid_aniso & (1u << k)) == 0u) {
				continue;
			}
			float ndotl = dot(world_aniso_dir[k], to_light_w);
			if (ndotl <= 0.001) {
				continue;
			}

			float vis = 1.0;
			if (has_shadow) {
				vec3 face_world = world_pos + world_aniso_dir[k] * (vox_size * 0.70) + to_light_w * (vox_size * 0.35);
				if (!sample_csm_shadow(d, face_world, vis)) {
					vec3 ray_start_l = local_pos + local_aniso_dir[k] * (vox_size * 0.85) + to_light_l * (vox_size * 0.55);
					vis = trace_baked_sdf_shadow(ray_start_l, to_light_l, 128.0);
				}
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
			vis = trace_baked_sdf_shadow(ray_start_l, to_light_l, max(dist - vox_size * 1.2, 0.0));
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

	// 4. Infinite Multi-Bounce Injection via Trilinear World Radiance Cache (360-deg coverage)
	if (rc.enabled != 0u && bdata.bounce_feedback > 0.001) {
		float fb = min(bdata.bounce_feedback, 0.88);
		for (uint k = 0u; k < 6u; k++) {
			if ((valid_aniso & (1u << k)) == 0u) {
				continue;
			}
			vec3 face_query_pos = world_pos + world_aniso_dir[k] * (vox_size * 0.85);
			light_accum[k] += face_albedo[k] * fb * sample_rc_trilinear_bounce(face_query_pos, world_aniso_dir[k]);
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

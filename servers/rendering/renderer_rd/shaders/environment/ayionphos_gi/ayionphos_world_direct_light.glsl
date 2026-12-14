#[compute]

#version 450

#VERSION_DEFINES

#define AY_NO_FRAME_UBO
#include "ayionphos_common_inc.glsl"
#include "ayionphos_rc_inc.glsl"

layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

#define AY_MAX_DIR_LIGHTS 2
#define AY_LIGHT_TYPE_OMNI 1u
#define AY_LIGHT_TYPE_SPOT 2u

struct AyDirectionalLight {
	vec4 dir_energy; // xyz = direction light points toward (normalized), w = energy * exposure
	vec4 color_shadow; // rgb = linear color, w = has_shadow (>0.5)
	vec4 split_info; // x = split_count, y = shadow_opacity, z = shadow_texel_size, w = pad
	vec4 shadow_biases; // per-split depth bias
	vec4 atlas_rect[4]; // xy = origin, zw = size in directional_shadow_atlas UV
	mat4 world_to_shadow[4]; // world pos -> directional_shadow_atlas (u, v, z, 1)
};

struct AyPositionalLight {
	vec4 pos_radius; // xyz = world pos, w = inv_range (1 / radius)
	vec4 color_energy; // rgb = linear color, w = energy * exposure
	vec4 dir_attenuation; // xyz = spot direction, w = attenuation decay
	vec4 spot_info; // x = type (1=omni, 2=spot), y = cos_spot_angle, z = inv_spot_attenuation, w = has_shadow
};

layout(set = 0, binding = 0, std140) uniform AyionphosWorldLightData {
	vec4 cascade_offset_tocell[4]; // xyz = cascade world offset (y pre-scaled by y_mult), w = to_cell
	vec4 sky_color_energy; // rgb = sky ambient fallback, a = energy

	uint cascade_idx;
	uint cascade_count;
	uint directional_count;
	uint positional_count;

	float grid_size;
	float y_mult;
	float bounce_feedback;
	float pad0;

	uint process_offset;
	uint process_increment;
	uint frame_index;
	uint has_sky_radiance;

	AyDirectionalLight dir_lights[AY_MAX_DIR_LIGHTS];
}
wdata;

layout(set = 0, binding = 1, std430) restrict readonly buffer DispatchData {
	uint x;
	uint y;
	uint z;
	uint total_count;
}
dispatch_data;

struct ProcessVoxel {
	uint position;
	uint albedo;
	uint light;
	uint light_aniso;
};

layout(set = 0, binding = 2, std430) restrict readonly buffer ProcessVoxels {
	ProcessVoxel data[];
}
process_voxels;

layout(set = 0, binding = 3, std430) restrict readonly buffer PositionalLights {
	AyPositionalLight data[];
}
pos_lights;

layout(set = 0, binding = 4) uniform texture3D sdf_cascade_0;
layout(set = 0, binding = 5) uniform texture3D sdf_cascade_1;
layout(set = 0, binding = 6) uniform texture3D sdf_cascade_2;
layout(set = 0, binding = 7) uniform texture2D directional_shadow_depth;
layout(set = 0, binding = 8) uniform texture2D rc_radiance_atlas;
layout(set = 0, binding = 9, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};
layout(set = 0, binding = 10, std430) restrict readonly buffer RCIndirectionBuf {
	uint pool_idx[];
}
rc_indirection;
layout(set = 0, binding = 11) uniform sampler linear_sampler;
layout(set = 0, binding = 12) uniform sampler point_sampler;

#ifdef AY_NATIVE_LIGHT_STORAGE
layout(rgba16f, set = 0, binding = 13) uniform restrict writeonly image3D dst_light;
#else
layout(r32ui, set = 0, binding = 13) uniform restrict writeonly uimage3D dst_light;
#endif
layout(rgba8, set = 0, binding = 14) uniform restrict writeonly image3D dst_aniso0;
layout(rg8, set = 0, binding = 15) uniform restrict writeonly image3D dst_aniso1;
#ifdef USE_RADIANCE_OCTMAP_ARRAY
layout(set = 0, binding = 16) uniform texture2DArray sky_irradiance;
#else
layout(set = 0, binding = 16) uniform texture2D sky_irradiance;
#endif
layout(set = 0, binding = 17) uniform sampler linear_mipmap_sampler;

vec3 sample_world_sky(vec3 p_dir) {
	if (wdata.has_sky_radiance != 0u) {
		vec2 oct_uv = ay_unit_vec_to_oct(normalize(p_dir));
#ifdef USE_RADIANCE_OCTMAP_ARRAY
		vec3 sky = textureLod(sampler2DArray(sky_irradiance, linear_mipmap_sampler), vec3(oct_uv, 0.0), 2.5).rgb;
#else
		vec3 sky = textureLod(sampler2D(sky_irradiance, linear_mipmap_sampler), oct_uv, 2.5).rgb;
#endif
		return sky * wdata.sky_color_energy.a;
	}
	return wdata.sky_color_energy.rgb * wdata.sky_color_energy.a;
}

float sample_sdf_cascade(uint p_c, vec3 p_uvw) {
	if (p_c == 0u) {
		return textureLod(sampler3D(sdf_cascade_0, linear_sampler), p_uvw, 0.0).r;
	} else if (p_c == 1u) {
		return textureLod(sampler3D(sdf_cascade_1, linear_sampler), p_uvw, 0.0).r;
	}
	return textureLod(sampler3D(sdf_cascade_2, linear_sampler), p_uvw, 0.0).r;
}

float get_omni_attenuation(float p_dist, float p_inv_range, float p_decay) {
	float nd = p_dist * p_inv_range;
	nd *= nd;
	nd *= nd;
	nd = max(1.0 - nd, 0.0);
	nd *= nd;
	return nd * pow(max(p_dist, 0.0001), -p_decay);
}

// Trace SDF shadow ray across cascades starting at wdata.cascade_idx. Returns visibility in [0, 1].
float trace_sdf_shadow(vec3 p_origin_scaled, vec3 p_dir_scaled, float p_max_dist) {
	vec3 inv_dir = vec3(
			abs(p_dir_scaled.x) > 1e-6 ? 1.0 / p_dir_scaled.x : 1e6,
			abs(p_dir_scaled.y) > 1e-6 ? 1.0 / p_dir_scaled.y : 1e6,
			abs(p_dir_scaled.z) > 1e-6 ? 1.0 / p_dir_scaled.z : 1e6);

	float inv_grid = 1.0 / wdata.grid_size;
	vec3 ray_pos = p_origin_scaled;
	float remain_dist = p_max_dist;
	float min_occ = 1.0;

	for (uint c = wdata.cascade_idx; c < wdata.cascade_count; c++) {
		vec3 offset = wdata.cascade_offset_tocell[c].xyz;
		float to_cell = wdata.cascade_offset_tocell[c].w;
		vec3 pos = (ray_pos - offset) * to_cell;
		float local_max = remain_dist * to_cell;

		if (any(lessThan(pos, vec3(0.0))) || any(greaterThanEqual(pos, vec3(wdata.grid_size)))) {
			continue;
		}

		vec3 t0 = -pos * inv_dir;
		vec3 t1 = (vec3(wdata.grid_size) - pos) * inv_dir;
		vec3 tmax = max(t0, t1);
		float max_advance = min(local_max, min(tmax.x, min(tmax.y, tmax.z)));

		float advance = 0.0;
		for (int step = 0; step < 48 && advance < max_advance; step++) {
			vec3 uvw = (pos + p_dir_scaled * advance) * inv_grid;
			float d = sample_sdf_cascade(c, uvw) * 255.0 - 1.0;
			if (d < 0.05) {
				return 0.0;
			}
			min_occ = min(min_occ, clamp(d * 0.5, 0.0, 1.0));
			advance += max(d, 0.35);
		}

		if (advance >= local_max) {
			return min_occ;
		}

		pos += p_dir_scaled * max_advance;
		ray_pos = pos / to_cell + offset;
		remain_dist -= max_advance / to_cell;
		if (remain_dist <= 0.01) {
			return min_occ;
		}
	}

	return min_occ;
}

// Sample real Godot CSM Directional Shadow Map (Reverse-Z: lit when pssm.z > shadow_depth).
// Returns true if the world point fell inside a valid CSM split; false triggers SDF fallback.
bool sample_csm_shadow(uint p_light_idx, vec3 p_world_pos, out float o_visibility) {
	o_visibility = 1.0;
	int split_count = int(wdata.dir_lights[p_light_idx].split_info.x + 0.5);
	float texel = wdata.dir_lights[p_light_idx].split_info.z;

	for (int s = 0; s < 4; s++) {
		if (s >= split_count) {
			break;
		}
		vec4 sc = wdata.dir_lights[p_light_idx].world_to_shadow[s] * vec4(p_world_pos, 1.0);
		if (abs(sc.w) < 1e-6) {
			continue;
		}
		vec3 pssm = sc.xyz / sc.w;
		vec4 rect = wdata.dir_lights[p_light_idx].atlas_rect[s];
		vec2 margin = vec2(texel * 2.0);
		if (all(greaterThanEqual(pssm.xy, rect.xy + margin)) &&
				all(lessThanEqual(pssm.xy, rect.xy + rect.zw - margin)) &&
				pssm.z > 0.0005 && pssm.z < 0.9995) {
			float bias = wdata.dir_lights[p_light_idx].shadow_biases[s];
			float ref_z = pssm.z + bias;

			// 4-tap PCF in directional_shadow_atlas for smooth voxel-scale shadows
			vec2 ofs = vec2(texel * 1.25);
			float lit = 0.0;
			lit += (ref_z > textureLod(sampler2D(directional_shadow_depth, point_sampler), pssm.xy + vec2(-ofs.x, -ofs.y), 0.0).r) ? 1.0 : 0.0;
			lit += (ref_z > textureLod(sampler2D(directional_shadow_depth, point_sampler), pssm.xy + vec2(ofs.x, -ofs.y), 0.0).r) ? 1.0 : 0.0;
			lit += (ref_z > textureLod(sampler2D(directional_shadow_depth, point_sampler), pssm.xy + vec2(-ofs.x, ofs.y), 0.0).r) ? 1.0 : 0.0;
			lit += (ref_z > textureLod(sampler2D(directional_shadow_depth, point_sampler), pssm.xy + vec2(ofs.x, ofs.y), 0.0).r) ? 1.0 : 0.0;
			float raw_vis = lit * 0.25;
			float opacity = wdata.dir_lights[p_light_idx].split_info.y;
			o_visibility = mix(1.0, raw_vis, opacity);
			return true;
		}
	}
	return false;
}

// O(1) World Radiance Cache lookup for true infinite multi-bounce GI across ALL 3 cascades!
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

// Smooth 2x2x2 trilinear RC bounce gather with front-side & Cascade 0 wall visibility weighting.
// Falls through seamlessly from sparse Clipmap 0 to the permanent 360-deg Clipmap 1 camera cage.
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

					vec3 rc_pos = ay_rc_cell_world_pos(rc, c, wc);
					vec3 d = rc_pos - p_world_pos;
					float side_w = smoothstep(-sp * 0.25, sp * 0.15, dot(d, p_face_normal));
					float vis_w = 1.0;
					vec3 mid_p = mix(p_world_pos, rc_pos, 0.5);
					vec3 mid_g = (vec3(mid_p.x, mid_p.y * wdata.y_mult, mid_p.z) - wdata.cascade_offset_tocell[0].xyz) * wdata.cascade_offset_tocell[0].w;
					if (all(greaterThanEqual(mid_g, vec3(0.5))) && all(lessThan(mid_g, vec3(wdata.grid_size - 0.5)))) {
						float sd = sample_sdf_cascade(0u, mid_g / wdata.grid_size) * 255.0 - 1.0;
						vis_w = smoothstep(-0.1, 0.35, sd);
					}

					vec3 b = sample_rc_hemisphere_bounce(raw, p_face_normal);
					float w = tw * side_w * vis_w;
					if (w > 1e-4) {
						irr_sum += b * w;
						w_sum += w;
					}
					fb_sum += b * tw;
					fb_w_sum += tw;
				}
			}
		}
		if (w_sum > 0.15) {
			return irr_sum / w_sum;
		}
		if (c >= 1u && fb_w_sum > 1e-4) {
			return fb_sum / fb_w_sum;
		}
	}
	return vec3(0.0);
}

uint encode_rgbe9995(vec3 p_rgb) {
	const float pow2to9 = 512.0;
	const float B = 15.0;
	const float N = 9.0;
	const float LN2 = 0.6931471805599453;

	float cRed = clamp(p_rgb.r, 0.0, 65408.0);
	float cGreen = clamp(p_rgb.g, 0.0, 65408.0);
	float cBlue = clamp(p_rgb.b, 0.0, 65408.0);
	float cMax = max(cRed, max(cGreen, cBlue));
	if (cMax <= 1e-7) {
		return 0u;
	}

	float expp = max(-B - 1.0, floor(log(cMax) / LN2)) + 1.0 + B;
	float sMax = floor((cMax / pow(2.0, expp - B - N)) + 0.5);
	float exps = (0.0 <= sMax && sMax < pow2to9) ? expp : (expp + 1.0);

	float denom = pow(2.0, exps - B - N);
	float sRed = floor((cRed / denom) + 0.5);
	float sGreen = floor((cGreen / denom) + 0.5);
	float sBlue = floor((cBlue / denom) + 0.5);

	return (uint(sRed) & 0x1FFu) | ((uint(sGreen) & 0x1FFu) << 9u) | ((uint(sBlue) & 0x1FFu) << 18u) | ((uint(exps) & 0x1Fu) << 27u);
}

void main() {
	uint voxel_index = gl_GlobalInvocationID.x;
	if (wdata.process_increment > 1u) {
		voxel_index = voxel_index * wdata.process_increment + wdata.process_offset;
	}
	if (voxel_index >= dispatch_data.total_count) {
		return;
	}

	uint voxel_position = process_voxels.data[voxel_index].position;
	ivec3 positioni = ivec3((uvec3(voxel_position) >> uvec3(0u, 7u, 14u)) & uvec3(0x7Fu));

	uint c = wdata.cascade_idx;
	float to_cell = wdata.cascade_offset_tocell[c].w;
	float cell_size = 1.0 / to_cell;
	vec3 pos_scaled = (vec3(positioni) + vec3(0.5)) * cell_size + wdata.cascade_offset_tocell[c].xyz;
	vec3 world_pos = vec3(pos_scaled.x, pos_scaled.y / wdata.y_mult, pos_scaled.z);

	uint voxel_albedo = process_voxels.data[voxel_index].albedo;
	vec3 albedo = vec3((uvec3(voxel_albedo) >> uvec3(10u, 5u, 0u)) & uvec3(0x1Fu)) / 31.0;
	uint valid_aniso = (voxel_albedo >> 15u) & 0x3Fu;

	const vec3 aniso_dir[6] = vec3[](
			vec3(1.0, 0.0, 0.0),
			vec3(0.0, 1.0, 0.0),
			vec3(0.0, 0.0, 1.0),
			vec3(-1.0, 0.0, 0.0),
			vec3(0.0, -1.0, 0.0),
			vec3(0.0, 0.0, -1.0));

	vec3 light_accum[6] = vec3[](vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0));

	// 1. Base emission + static baked light from ProcessVoxel (RGBE8985 + 5-bit per-face aniso)
	{
		uint rgbe = process_voxels.data[voxel_index].light;
		float r = float((rgbe & 0xFFu) << 1u);
		float g = float((rgbe >> 8u) & 0x1FFu);
		float b = float(((rgbe >> 17u) & 0xFFu) << 1u);
		float e = float((rgbe >> 25u) & 0x1Fu);
		float m = pow(2.0, e - 24.0);
		vec3 base_l = vec3(r, g, b) * m;

		uint aniso = process_voxels.data[voxel_index].light_aniso;
		for (uint k = 0u; k < 6u; k++) {
			float strength = float((aniso >> (k * 5u)) & 0x1Fu) / 31.0;
			light_accum[k] += base_l * strength;
		}
	}

	// 2. Directional Lights with REAL CSM Shadow Map lookup (eliminates dark corners!) + SDF fallback outside CSM range
	for (uint d = 0u; d < wdata.directional_count; d++) {
		vec3 to_light = -wdata.dir_lights[d].dir_energy.xyz;
		float energy = wdata.dir_lights[d].dir_energy.w;
		vec3 lcol = wdata.dir_lights[d].color_shadow.rgb * energy;
		bool has_shadow = wdata.dir_lights[d].color_shadow.w > 0.5;

		for (uint k = 0u; k < 6u; k++) {
			if ((valid_aniso & (1u << k)) == 0u) {
				continue;
			}
			float ndotl = dot(aniso_dir[k], to_light);
			if (ndotl <= 0.001) {
				continue;
			}

			float vis = 1.0;
			if (has_shadow) {
				// Push sample point outward along the face normal so wall/floor corners never self-shadow in CSM!
				vec3 face_world = world_pos + aniso_dir[k] * (cell_size * 0.65) + to_light * (cell_size * 0.30);
				if (!sample_csm_shadow(d, face_world, vis)) {
					vec3 ray_start = pos_scaled + aniso_dir[k] * (cell_size * 0.65) + vec3(to_light.x, to_light.y * wdata.y_mult, to_light.z) * (cell_size * 0.55);
					vec3 dir_s = normalize(vec3(to_light.x, to_light.y * wdata.y_mult, to_light.z));
					vis = trace_sdf_shadow(ray_start, dir_s, 1e5);
				}
			}
			light_accum[k] += albedo * lcol * (ndotl * vis);
		}
	}

	// 3. Positional Lights (Omni & Spot) with normal-biased SDF shadow marching
	for (uint i = 0u; i < wdata.positional_count; i++) {
		vec3 lpos = pos_lights.data[i].pos_radius.xyz;
		float inv_range = pos_lights.data[i].pos_radius.w;
		vec3 rel = lpos - world_pos;
		float dist = length(rel);
		if (dist < 1e-4 || dist * inv_range >= 1.0) {
			continue;
		}
		vec3 to_light = rel / dist;
		float atten = get_omni_attenuation(dist, inv_range, pos_lights.data[i].dir_attenuation.w);
		uint ltype = uint(pos_lights.data[i].spot_info.x + 0.5);
		if (ltype == AY_LIGHT_TYPE_SPOT) {
			float cos_spot = pos_lights.data[i].spot_info.y;
			float cos_ang = dot(-to_light, pos_lights.data[i].dir_attenuation.xyz);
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

		// Quick check if any valid face faces this light
		bool any_facing = false;
		for (uint k = 0u; k < 6u; k++) {
			if ((valid_aniso & (1u << k)) != 0u && dot(aniso_dir[k], to_light) > 0.001) {
				any_facing = true;
			}
		}
		if (!any_facing) {
			continue;
		}

		float vis = 1.0;
		if (pos_lights.data[i].spot_info.w > 0.5 && dist > cell_size * 1.2) {
			vec3 dir_s = normalize(vec3(to_light.x, to_light.y * wdata.y_mult, to_light.z));
			vec3 ray_start = pos_scaled + sign(dir_s) * (cell_size * 0.48) + dir_s * (cell_size * 0.45);
			vis = trace_sdf_shadow(ray_start, dir_s, max(dist - cell_size * 1.1, 0.0));
		}

		if (vis > 0.001) {
			vec3 lcol = albedo * pos_lights.data[i].color_energy.rgb * (pos_lights.data[i].color_energy.w * atten * vis);
			for (uint k = 0u; k < 6u; k++) {
				if ((valid_aniso & (1u << k)) != 0u) {
					float ndotl = max(0.0, dot(aniso_dir[k], to_light));
					light_accum[k] += lcol * ndotl;
				}
			}
		}
	}

	// 4. Infinite Multi-Bounce Injection via Trilinear World Radiance Cache (360-deg coverage)
	if (rc.enabled != 0u && wdata.bounce_feedback > 0.001) {
		vec3 fb = albedo * min(wdata.bounce_feedback, 0.88);
		for (uint k = 0u; k < 6u; k++) {
			if ((valid_aniso & (1u << k)) == 0u) {
				continue;
			}
			vec3 face_query_pos = world_pos + aniso_dir[k] * (cell_size * 0.65);
			light_accum[k] += sample_rc_trilinear_bounce(face_query_pos, aniso_dir[k]) * fb;
		}
	}

	// 5. Pack 6-direction anisotropic radiance and write to dst_light + dst_aniso0 + dst_aniso1
	float lumas[6];
	vec3 light_total = vec3(0.0);
	for (uint k = 0u; k < 6u; k++) {
		light_total += light_accum[k];
		lumas[k] = max(light_accum[k].r, max(light_accum[k].g, light_accum[k].b));
	}
	float luma_total = max(max(light_total.r, max(light_total.g, light_total.b)), 1e-5);

	vec4 aniso0 = clamp(vec4(lumas[0], lumas[1], lumas[2], lumas[3]) / luma_total, vec4(0.0), vec4(1.0));
	vec4 aniso1 = vec4(clamp(vec2(lumas[4], lumas[5]) / luma_total, vec2(0.0), vec2(1.0)), 0.0, 0.0);

#ifdef AY_NATIVE_LIGHT_STORAGE
	vec4 out_light = vec4(clamp(light_total, vec3(0.0), vec3(65408.0)), 0.0);
	imageStore(dst_light, positioni, out_light);
#else
	uvec4 out_light = uvec4(encode_rgbe9995(light_total), 0u, 0u, 0u);
	imageStore(dst_light, positioni, out_light);
#endif
	imageStore(dst_aniso0, positioni, aniso0);
	imageStore(dst_aniso1, positioni, aniso1);

	// Fill empty adjacent neighbor voxels so hardware trilinear sampling during World Trace never blends with black air
	uint neighbors = (voxel_albedo >> 21u) | ((voxel_position >> 21u) << 11u) | ((process_voxels.data[voxel_index].light >> 30u) << 22u) | ((process_voxels.data[voxel_index].light_aniso >> 30u) << 24u);
	const ivec3 neighbour_positions[26] = ivec3[](
			ivec3(-1, -1, -1), ivec3(-1, -1, 0), ivec3(-1, -1, 1),
			ivec3(-1, 0, -1), ivec3(-1, 0, 0), ivec3(-1, 0, 1),
			ivec3(-1, 1, -1), ivec3(-1, 1, 0), ivec3(-1, 1, 1),
			ivec3(0, -1, -1), ivec3(0, -1, 0), ivec3(0, -1, 1),
			ivec3(0, 0, -1), ivec3(0, 0, 1),
			ivec3(0, 1, -1), ivec3(0, 1, 0), ivec3(0, 1, 1),
			ivec3(1, -1, -1), ivec3(1, -1, 0), ivec3(1, -1, 1),
			ivec3(1, 0, -1), ivec3(1, 0, 0), ivec3(1, 0, 1),
			ivec3(1, 1, -1), ivec3(1, 1, 0), ivec3(1, 1, 1));

	for (uint n = 0u; n < 26u; n++) {
		if ((neighbors & (1u << n)) != 0u) {
			ivec3 np = positioni + neighbour_positions[n];
			imageStore(dst_light, np, out_light);
			imageStore(dst_aniso0, np, aniso0);
			imageStore(dst_aniso1, np, aniso1);
		}
	}
}

// AyionphosGI Tier 2 Semi-Baked Sparse 4x4x4 (5x5x5 bordered) 6-Face Aniso-Brick shared definitions.
// Strictly WebGPU Core compliant: SSBO indirection (0 texture slots), 5x5x5 seamless trilinear bricks,
// narrow-band exact Euclidean SDF ([-2, +6] voxels in R8_UNORM), zero image atomics, zero subgroups.

#define AY_BAKED_BRICK_DIM 4u
#define AY_BAKED_BRICK_STRIDE 5u // 4 interior + 1 shared +X/+Y/+Z border for seamless hardware trilinear
#define AY_BAKED_INVALID_BRICK 0xFFFFFFFFu

#define AY_MAX_BOUNCE_EMITTERS 4
struct AyBounceEmitter {
	vec4 center_count;
	uvec4 material_bounds;
};

// std140 UBO matching C++ AyionphosGIWorldBaked::BakedVolumeUBO
struct AyBakedVolumeData {
	mat4 world_to_volume; // world pos -> volume local pos (centered at 0, inside [-half_ext, +half_ext])
	mat4 volume_to_world; // volume local pos -> world pos
	vec4 local_min_voxel; // xyz = local AABB min, w = voxel_size (meters)
	vec4 local_max_inv_voxel; // xyz = local AABB max, w = 1.0 / voxel_size
	ivec4 grid_size; // xyz = fine voxel grid dimensions (multiple of 4), w = total surface voxels
	ivec4 brick_grid_size; // xyz = grid_size / 4, w = enabled (1 or 0)
	ivec4 atlas_bricks; // xyz = brick atlas count along X/Y/Z, w = total allocated bricks
	vec4 inv_atlas_texels; // xyz = 1.0 / (atlas_bricks * 5), w = inv_coarse_max_dist
	vec4 dyn_ambient_irradiance; // rgb = fallback diffuse irradiance for non-emissive dynamic hits, w = unused
	AyBounceEmitter emitters[AY_MAX_BOUNCE_EMITTERS];
};

#define AY_BAKED_DYN_DIFFUSE_EXP 31u
#define AY_BAKED_DYN_SHADOW_BIT (1u << 24u)

bool ay_baked_dyn_is_diffuse(uint p_word) {
	return (p_word >> 27u) == AY_BAKED_DYN_DIFFUSE_EXP;
}

bool ay_baked_dyn_casts_shadow(uint p_word) {
	return ay_baked_dyn_is_diffuse(p_word) && ((p_word & AY_BAKED_DYN_SHADOW_BIT) != 0u);
}

// Compact 48-byte (3 x uvec4) static geometry surface voxel (ZERO lighting baked!)
struct AyBakedSurfaceVoxel {
	uvec4 grid_atlas_meta; // x = packed grid_xyz (10|10|10), y = packed atlas_xyz (10|10|10), z = valid_aniso (0..5) | emission_mask (8..13), w = flags
	uvec4 albedo_0123; // x = +X RGB8, y = +Y RGB8, z = +Z RGB8, w = -X RGB8
	uvec4 albedo_45_em; // x = -Y RGB8, y = -Z RGB8, z = emission RGB9E5, w = pad
};

vec3 ay_baked_unpack_rgb8(uint p_packed) {
	return vec3(
			float(p_packed & 0xFFu),
			float((p_packed >> 8u) & 0xFFu),
			float((p_packed >> 16u) & 0xFFu)) *
			(1.0 / 255.0);
}

vec3 ay_baked_decode_rgbe9995(uint p_rgbe) {
	int e = int((p_rgbe >> 27u) & 0x1Fu) - 15 - 9;
	float scale = exp2(float(e));
	return vec3(
			float(p_rgbe & 0x1FFu),
			float((p_rgbe >> 9u) & 0x1FFu),
			float((p_rgbe >> 18u) & 0x1FFu)) *
			scale;
}

ivec3 ay_baked_unpack_xyz10(uint p_packed) {
	return ivec3(
			int(p_packed & 0x3FFu),
			int((p_packed >> 10u) & 0x3FFu),
			int((p_packed >> 20u) & 0x3FFu));
}

// Convert brick_id -> 3D brick coord inside the atlas
ivec3 ay_baked_brick_id_to_coord(AyBakedVolumeData p_vol, uint p_brick_id) {
	uint ax = uint(max(p_vol.atlas_bricks.x, 1));
	uint ay = uint(max(p_vol.atlas_bricks.y, 1));
	uint bx = p_brick_id % ax;
	uint by = (p_brick_id / ax) % ay;
	uint bz = p_brick_id / (ax * ay);
	return ivec3(int(bx), int(by), int(bz));
}

// Voxel vx stores its sample at grid position (vx + 0.5) (voxel center) in brick texel (vx - brick*4).
// Brick b therefore covers grid positions [b*4 + 0.5, b*4 + 4.5] with its 5 texels (4 interior + shared border).
ivec3 ay_baked_grid_to_brick_cell(AyBakedVolumeData p_vol, vec3 p_grid_pos) {
	return clamp(ivec3(floor((p_grid_pos - vec3(0.5)) / float(AY_BAKED_BRICK_DIM))), ivec3(0), p_vol.brick_grid_size.xyz - ivec3(1));
}

// Convert fine voxel position (float in [0, grid_size]) + brick_id -> normalized 3D UV in 5x5x5 bordered atlas
vec3 ay_baked_voxel_to_atlas_uvw(AyBakedVolumeData p_vol, uint p_brick_id, vec3 p_grid_pos, ivec3 p_brick_cell) {
	ivec3 brick_coord = ay_baked_brick_id_to_coord(p_vol, p_brick_id);
	vec3 local_pos = clamp(p_grid_pos - vec3(0.5) - vec3(p_brick_cell * int(AY_BAKED_BRICK_DIM)), vec3(0.0), vec3(float(AY_BAKED_BRICK_DIM)));
	vec3 atlas_texel = vec3(brick_coord * int(AY_BAKED_BRICK_STRIDE)) + vec3(0.5) + local_pos;
	return atlas_texel * p_vol.inv_atlas_texels.xyz;
}

uint ay_baked_encode_rgbe9995(vec3 p_rgb) {
	vec3 c = clamp(p_rgb, vec3(0.0), vec3(65408.0));
	float c_max = max(c.r, max(c.g, c.b));
	if (c_max <= 1e-7) {
		return 0u;
	}
	float expp = max(-16.0, floor(log2(c_max))) + 16.0;
	float s_max = floor(c_max / exp2(expp - 24.0) + 0.5);
	if (s_max >= 512.0) {
		expp += 1.0;
	}
	vec3 s = floor(c / exp2(expp - 24.0) + 0.5);
	return (uint(s.r) & 0x1FFu) | ((uint(s.g) & 0x1FFu) << 9u) | ((uint(s.b) & 0x1FFu) << 18u) | ((uint(expp) & 0x1Fu) << 27u);
}

uint ay_baked_brick_linear_index(AyBakedVolumeData p_vol, ivec3 p_brick_cell) {
	return uint((p_brick_cell.z * p_vol.brick_grid_size.y + p_brick_cell.y) * p_vol.brick_grid_size.x + p_brick_cell.x);
}

// Decode narrow-band SDF stored as R8_UNORM over [-2.0, +6.0] voxels
float ay_baked_decode_sdf(float p_unorm) {
	return p_unorm * 8.0 - 2.0;
}

// Ray-AABB intersection in local volume coordinates. Returns true if ray overlaps [bmin, bmax] for t > 0.
bool ay_baked_intersect_aabb(vec3 p_origin, vec3 p_inv_dir, vec3 p_bmin, vec3 p_bmax, out float o_tmin, out float o_tmax) {
	vec3 t0 = (p_bmin - p_origin) * p_inv_dir;
	vec3 t1 = (p_bmax - p_origin) * p_inv_dir;
	vec3 tmin_v = min(t0, t1);
	vec3 tmax_v = max(t0, t1);
	o_tmin = max(max(tmin_v.x, tmin_v.y), tmin_v.z);
	o_tmax = min(min(tmax_v.x, tmax_v.y), tmax_v.z);
	return o_tmax >= max(o_tmin, 0.0);
}

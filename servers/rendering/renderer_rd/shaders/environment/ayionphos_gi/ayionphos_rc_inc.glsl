// AyionphosGI World Radiance Cache shared definitions & sampling helpers.
// 3 toroidal clipmaps (16x16x16 each) backed by a sparse GPU-driven pool of 4096 probes.
// 100% WebGPU Core compliant: buffer atomics only, zero image atomics, zero subgroups.

#define AY_RC_CLIPMAPS 3u
#define AY_RC_GRID_DIM 16u
#define AY_RC_CELLS_PER_CLIPMAP 4096u // 16 * 16 * 16
#define AY_RC_TOTAL_CELLS 12288u // 3 * 4096
#define AY_RC_POOL_SIZE 4096u // 64 x 64 probes in 2D atlas
#define AY_RC_ATLAS_GRID 64u
#define AY_RC_PROBE_RES 8u
#define AY_RC_BORDER_RES 10u // 8 + 2px wrapped octahedral border
#define AY_RC_MAX_UPDATES_PER_FRAME 512u
#define AY_RC_INVALID_PROBE 0xFFFFFFFFu
#define AY_RC_PENDING_BIT 0x80000000u

bool ay_rc_is_probe_ready(uint p_raw_pidx) {
	return (p_raw_pidx & AY_RC_PENDING_BIT) == 0u;
}

struct AyRCProbeMeta {
	int cell_x;
	int cell_y;
	int cell_z;
	int clipmap; // -1 = free, 0..2 = active clipmap (scalar for WebGPU WGSL atomic<i32>)
	uvec4 state; // x = last_used_frame, y = last_updated_frame, z = trace_count, w = flags
	vec4 world_offset; // xyz = UE 5.9 OFFSET_USING_GBUFFER / SDF indoor offset, w = 1.0 if G-buffer anchored
};

// UBO layout matching C++ AyionphosGIRadianceCache::RadianceCacheUBO (std140)
struct AyRCUniformData {
	ivec4 clipmap_origin_cell[4]; // xyz = integer origin cell of clipmap c, w = unused
	vec4 clipmap_spacing[4]; // x = cell_spacing (m), y = inv_cell_spacing, z = min_trace_dist, w = unused
	uint frame_index;
	uint enabled;
	uint max_updates;
	float prev_exposure_to_current;
	vec4 dyn_dirty_min; // xyz = world min of recently changed dynamic AABB, w = 1.0 if active
	vec4 dyn_dirty_max; // xyz = world max of recently changed dynamic AABB, w = dynamic_epoch
};

uint ay_rc_toroidal_cell_index(uint p_clipmap, ivec3 p_world_cell) {
	uvec3 wrapped = uvec3(p_world_cell & ivec3(15));
	return p_clipmap * AY_RC_CELLS_PER_CLIPMAP + (wrapped.z * 256u + wrapped.y * 16u + wrapped.x);
}

bool ay_rc_world_cell_in_clipmap(AyRCUniformData p_rc, uint p_clipmap, ivec3 p_world_cell) {
	ivec3 local = p_world_cell - p_rc.clipmap_origin_cell[p_clipmap].xyz;
	return all(greaterThanEqual(local, ivec3(0))) && all(lessThan(local, ivec3(int(AY_RC_GRID_DIM))));
}

vec3 ay_rc_cell_world_pos(AyRCUniformData p_rc, uint p_clipmap, ivec3 p_world_cell) {
	return (vec3(p_world_cell) + vec3(0.5)) * p_rc.clipmap_spacing[p_clipmap].x;
}

// Find finest clipmap whose interior (with 1-cell margin for trilinear) covers p_world_pos.
// Returns AY_RC_CLIPMAPS if outside all clipmaps.
uint ay_rc_find_clipmap(AyRCUniformData p_rc, vec3 p_world_pos) {
	for (uint c = 0u; c < AY_RC_CLIPMAPS; c++) {
		vec3 fcell = p_world_pos * p_rc.clipmap_spacing[c].y - vec3(p_rc.clipmap_origin_cell[c].xyz);
		if (all(greaterThanEqual(fcell, vec3(1.0))) && all(lessThan(fcell, vec3(float(AY_RC_GRID_DIM) - 1.0)))) {
			return c;
		}
	}
	return AY_RC_CLIPMAPS;
}

// Fade against the continuous camera position so scrolling the toroidal grid by a cell cannot
// move a fully weighted sample across the boundary. Leave room for the snap and the eight taps.
float ay_rc_clipmap_weight(AyRCUniformData p_rc, uint p_clip, vec3 p_world_pos, vec3 p_camera_pos) {
	vec3 delta = abs(p_world_pos - p_camera_pos) * p_rc.clipmap_spacing[p_clip].y;
	float edge_distance = float(AY_RC_GRID_DIM) * 0.5 - max(delta.x, max(delta.y, delta.z));
	return smoothstep(1.5, 3.5, edge_distance);
}

ivec3 ay_rc_corner_offset(uint p_corner) {
	return ivec3(int(p_corner & 1u), int((p_corner >> 1u) & 1u), int(p_corner >> 2u));
}

ivec2 ay_rc_pool_to_atlas_xy(uint p_pool_idx) {
	return ivec2(int(p_pool_idx & 63u), int(p_pool_idx >> 6u));
}

vec2 ay_rc_probe_oct_border_uv(uint p_pool_idx, vec3 p_dir) {
	ivec2 probe_xy = ay_rc_pool_to_atlas_xy(p_pool_idx);
	vec2 oct_uv = ay_unit_vec_to_oct(normalize(p_dir));
	vec2 atlas_px = vec2(probe_xy * int(AY_RC_BORDER_RES)) + vec2(1.0) + oct_uv * float(AY_RC_PROBE_RES);
	return atlas_px * (1.0 / float(AY_RC_ATLAS_GRID * AY_RC_BORDER_RES));
}

ivec2 ay_rc_probe_depth_texel(uint p_pool_idx, vec3 p_dir) {
	ivec2 probe_xy = ay_rc_pool_to_atlas_xy(p_pool_idx);
	vec2 oct_uv = ay_unit_vec_to_oct(normalize(p_dir));
	ivec2 local = clamp(ivec2(floor(oct_uv * float(AY_RC_PROBE_RES))), ivec2(0), ivec2(int(AY_RC_PROBE_RES) - 1));
	return probe_xy * int(AY_RC_PROBE_RES) + local;
}

// UE 5.9 LumenRadianceCacheInterpolation.ush (L359-366) analytical sphere parallax + solid-angle energy correction.
// Eliminates 8x8 depth-texel parallax aliasing and cancels grid-like brightness modulation across RC probes.
void ay_rc_sphere_parallax(
		vec3 p_query_pos,
		vec3 p_ray_dir,
		vec3 p_rc_pos,
		float p_reproj_radius,
		out vec3 o_sample_dir,
		out float o_correction_factor) {
	vec3 oc = p_query_pos - p_rc_pos;
	float b = dot(oc, p_ray_dir);
	float c = dot(oc, oc) - p_reproj_radius * p_reproj_radius;
	float disc = max(b * b - c, 0.0);
	float t = max(-b + sqrt(disc), p_reproj_radius * 0.25);
	vec3 reproj_vec = (p_query_pos + p_ray_dir * t) - p_rc_pos;
	float rlen = length(reproj_vec);
	o_sample_dir = (rlen > 1e-4) ? (reproj_vec / rlen) : p_ray_dir;
	float denom = p_reproj_radius * dot(reproj_vec, p_ray_dir);
	// Mild solid-angle correction avoids 1m cell brightness blotching when near-wall/roof probes are masked out
	o_correction_factor = (denom > 1e-4) ? clamp((t * t) / denom, 0.80, 1.25) : 1.0;
}

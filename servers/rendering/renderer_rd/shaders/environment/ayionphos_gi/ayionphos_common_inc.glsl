// AyionphosGI shared constants, UBO layout, encoding, and math helpers.
// Strictly WebGPU-compliant: no image atomics, no subgroup dependencies, no binding 120, no set 3.

#define AY_PI 3.14159265359
#define AY_TWO_PI 6.28318530718
#define AY_INV_PI 0.31830988618

#define AY_FLAG_USE_RADIANCE_CACHE (1u << 0u)
#define AY_FLAG_ORTHOGONAL (1u << 1u)
#define AY_FLAG_RESET_HISTORY (1u << 2u)
#define AY_FLAG_HALF_RES_INTEGRATE (1u << 3u)
#define AY_FLAG_HAS_SKY_RADIANCE (1u << 4u)
#define AY_FLAG_SKY_MODE_COLOR (1u << 5u)
#define AY_FLAG_HAS_WORLD_SCENE (1u << 6u)
#define AY_FLAG_EMITTER_SETTLING (1u << 8u)
#define AY_FLAG_DYNAMIC_CLEARED (1u << 7u)

#define AY_MAX_ADAPTIVE_PER_TILE 4u
#define AY_WORLD_CASCADES 3u

#define AY_DEBUG_NONE 0u
#define AY_DEBUG_DIFFUSE_INDIRECT 1u
#define AY_DEBUG_SPECULAR_INDIRECT 2u
#define AY_DEBUG_SHORT_RANGE_BENT_NORMAL 3u
#define AY_DEBUG_SCREEN_PROBES 4u
#define AY_DEBUG_TRACE_SOURCES 5u

#ifndef AY_NO_FRAME_UBO
#ifndef AY_FRAME_UBO_BINDING
#define AY_FRAME_UBO_BINDING 0
#endif
layout(set = 0, binding = AY_FRAME_UBO_BINDING, std140) uniform AyionphosFrameData {
	mat4 view_to_world;
	mat4 world_to_view;
	mat4 inv_projection;
	mat4 projection;
	mat4 world_to_clip;
	mat4 prev_world_to_clip;

	vec4 camera_position; // xyz = world pos, w = exposure_normalization
	vec4 prev_camera_position; // xyz = prev world pos, w = prev_exposure_to_current
	vec4 sky_color_energy; // rgb = fallback ambient/sky color, a = sky_energy

	ivec2 screen_size;
	ivec2 hiz_size;

	vec2 inv_screen_size;
	vec2 inv_hiz_size;

	vec2 hiz_uv_scale;
	ivec2 probe_grid_size;

	ivec2 probe_atlas_size;
	uint probe_downsample_factor;
	uint probe_trace_res;

	uint num_uniform_probes;
	uint max_adaptive_probes;
	uint frame_index;
	uint gi_mode;

	float energy;
	float bounce_feedback;
	float short_range_ao_strength;
	float short_range_gi_strength;

	float max_screen_trace_dist;
	float max_world_trace_dist;
	float relative_depth_thickness;
	float sky_leaking;

	float max_roughness_glossy;
	float max_ray_intensity;
	uint debug_mode;
	uint flags;

	vec4 taa_jitter_curr_prev; // xy = curr_taa_jitter (NDC), zw = prev_taa_jitter (NDC)
}
ay_frame;
#endif

// --- Noise & Low-Discrepancy Sequences ---

float ay_ign(vec2 p_pixel, uint p_frame) {
	vec2 p = p_pixel + 5.588238 * float(p_frame & 63u);
	return fract(52.9829189 * fract(0.06711056 * p.x + 0.00583715 * p.y));
}

vec2 ay_r2_sequence(uint p_index) {
	return fract(vec2(0.7548776662, 0.5698402909) * float(p_index + 1u));
}

// PCG3D hash with full cross-channel mixing (eliminates 1D row/column correlation & stripes)
vec2 ay_hash22(uvec2 p_coord, uint p_frame) {
	uvec3 v = uvec3(p_coord.x, p_coord.y, p_frame);
	v = v * 1664525u + 1013904223u;
	v.x += v.y * v.z;
	v.y += v.z * v.x;
	v.z += v.x * v.y;
	v ^= v >> 16u;
	v.x += v.y * v.z;
	v.y += v.z * v.x;
	v.z += v.x * v.y;
	return vec2(v.xy & 0x00FFFFFFu) * (1.0 / 16777216.0);
}

// 8-sample Hammersley low-discrepancy sequence (matches UE 5.9 LumenScreenProbeCommon.ush)
// Eliminates low-frequency "boiling water" drift on static scenes while remaining 100% stratified.
vec2 ay_hammersley8(uint p_index) {
	uint i = p_index & 7u;
	uint rev = ((i & 1u) << 2u) | (i & 2u) | ((i & 4u) >> 2u);
	return vec2((float(i) + 0.5) * 0.125, (float(rev) + 0.5) * 0.125);
}

ivec2 ay_screen_tile_jitter(uint p_frame_index, uint p_downsample) {
	vec2 h = ay_hammersley8(p_frame_index);
	return clamp(ivec2(floor(h * float(p_downsample))), ivec2(0), ivec2(int(p_downsample) - 1));
}

#ifndef AY_NO_FRAME_UBO
// --- Coordinate Reconstruction (Godot Reverse-Z: near = 1.0, far/sky = 0.0) ---

vec3 ay_reconstruct_view_pos(vec2 p_uv, float p_device_z) {
	vec4 clip = vec4(p_uv * 2.0 - 1.0, p_device_z, 1.0);
	vec4 view_h = ay_frame.inv_projection * clip;
	return view_h.xyz / max(abs(view_h.w), 1e-6) * (view_h.w < 0.0 ? -1.0 : 1.0);
}

vec3 ay_reconstruct_world_pos(vec2 p_uv, float p_device_z) {
	vec3 view_pos = ay_reconstruct_view_pos(p_uv, p_device_z);
	return (ay_frame.view_to_world * vec4(view_pos, 1.0)).xyz;
}

float ay_linearize_depth(vec2 p_uv, float p_device_z) {
	vec3 view_pos = ay_reconstruct_view_pos(p_uv, p_device_z);
	return -view_pos.z;
}

// Decode Godot Forward+ normal_roughness buffer:
// xyz = view-space normal * 0.5 + 0.5
// w > 0.5 encodes dynamic object flag + inverted roughness
void ay_decode_normal_roughness(vec4 p_nr, out vec3 o_world_normal, out float o_roughness, out bool o_is_dynamic) {
	vec3 view_n = p_nr.xyz * 2.0 - 1.0;
	float len_sq = dot(view_n, view_n);
	if (len_sq < 1e-4) {
		o_world_normal = vec3(0.0, 1.0, 0.0);
	} else {
		view_n *= inversesqrt(len_sq);
		o_world_normal = normalize(mat3(ay_frame.view_to_world) * view_n);
	}

	float r = p_nr.w;
	o_is_dynamic = r > 0.5;
	if (o_is_dynamic) {
		r = 1.0 - r;
	}
	o_roughness = clamp(r / (127.0 / 255.0), 0.0, 1.0);
}
#endif

// --- Octahedral Mapping (Unit Sphere <-> [0, 1]^2) ---

vec2 ay_oct_wrap(vec2 v) {
	return (1.0 - abs(v.yx)) * vec2(v.x >= 0.0 ? 1.0 : -1.0, v.y >= 0.0 ? 1.0 : -1.0);
}

vec2 ay_unit_vec_to_oct(vec3 n) {
	n /= max(abs(n.x) + abs(n.y) + abs(n.z), 1e-6);
	if (n.z < 0.0) {
		n.xy = ay_oct_wrap(n.xy);
	}
	return n.xy * 0.5 + 0.5;
}

vec3 ay_oct_to_unit_vec(vec2 uv) {
	vec2 f = uv * 2.0 - 1.0;
	vec3 n = vec3(f.x, f.y, 1.0 - abs(f.x) - abs(f.y));
	float t = clamp(-n.z, 0.0, 1.0);
	n.x += n.x >= 0.0 ? -t : t;
	n.y += n.y >= 0.0 ? -t : t;
	return normalize(n);
}

// Map border texel coordinates in [0, res + 1] back into interior [0, res - 1]
ivec2 ay_oct_wrap_border(ivec2 p_coord_with_border, int p_interior_res) {
	ivec2 c = p_coord_with_border - ivec2(1);
	bool ox = c.x < 0 || c.x >= p_interior_res;
	bool oy = c.y < 0 || c.y >= p_interior_res;
	if (ox && oy) {
		c.x = c.x < 0 ? p_interior_res - 1 : 0;
		c.y = c.y < 0 ? p_interior_res - 1 : 0;
	} else if (ox) {
		c.x = clamp(c.x, 0, p_interior_res - 1);
		c.y = (p_interior_res - 1) - c.y;
	} else if (oy) {
		c.y = clamp(c.y, 0, p_interior_res - 1);
		c.x = (p_interior_res - 1) - c.x;
	}
	return clamp(c, ivec2(0), ivec2(p_interior_res - 1));
}

// --- Bit Packing (UE 5.9 Lumen Compatible) ---

// Pack BentNormal * AO into R32UI (11-11-10 bits). Length encodes AO in [0, 1].
uint ay_pack_bent_normal_ao(vec3 p_bent_normal, float p_ao) {
	vec3 bn = normalize(p_bent_normal) * clamp(p_ao, 0.0, 1.0);
	vec3 enc = clamp(bn * 0.5 + 0.5, 0.0, 1.0);
	uint x = uint(enc.x * 2047.0 + 0.5) & 2047u;
	uint y = uint(enc.y * 2047.0 + 0.5) & 2047u;
	uint z = uint(enc.z * 1023.0 + 0.5) & 1023u;
	return (x << 21u) | (y << 10u) | z;
}

vec4 ay_unpack_bent_normal_ao(uint p_packed) {
	vec3 enc;
	enc.x = float((p_packed >> 21u) & 2047u) * (1.0 / 2047.0);
	enc.y = float((p_packed >> 10u) & 2047u) * (1.0 / 2047.0);
	enc.z = float(p_packed & 1023u) * (1.0 / 1023.0);
	vec3 bn = enc * 2.0 - 1.0;
	float ao = length(bn);
	vec3 dir = ao > 1e-4 ? (bn / ao) : vec3(0.0, 1.0, 0.0);
	return vec4(dir, clamp(ao, 0.0, 1.0));
}

// Encode trace hit distance + flags in R32UI:
// bit 0: bHit, bit 1: bMoving, bit 31: bReachedRadianceCache, bits 2..30: float HitDistance
uint ay_encode_probe_ray_hit(float p_hit_distance, bool p_hit, bool p_moving, bool p_reached_rc) {
	uint bits = floatBitsToUint(max(p_hit_distance, 0.0)) & 0x7FFFFFFCu;
	bits |= p_hit ? 1u : 0u;
	bits |= p_moving ? 2u : 0u;
	bits |= p_reached_rc ? 0x80000000u : 0u;
	return bits;
}

void ay_decode_probe_ray_hit(uint p_encoded, out float o_hit_distance, out bool o_hit, out bool o_moving, out bool o_reached_rc) {
	o_hit = (p_encoded & 1u) != 0u;
	o_moving = (p_encoded & 2u) != 0u;
	o_reached_rc = (p_encoded & 0x80000000u) != 0u;
	o_hit_distance = uintBitsToFloat(p_encoded & 0x7FFFFFFCu);
}

// --- Tone / Firefly / Color Utilities ---

float ay_luminance(vec3 c) {
	return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

vec3 ay_clamp_firefly(vec3 p_color, float p_max_intensity) {
	float m = max(p_color.r, max(p_color.g, p_color.b));
	if (m > p_max_intensity && m > 1e-5) {
		p_color *= p_max_intensity / m;
	}
	return max(p_color, vec3(0.0));
}

vec3 ay_reinhard_tonemap(vec3 c) {
	return c / (1.0 + max(ay_luminance(c), 0.0));
}

vec3 ay_reinhard_inverse(vec3 c) {
	return c / max(1.0 - ay_luminance(c), 1e-4);
}

// --- L1 Spherical Harmonics (4 coeffs per channel: Y00, Y1-1, Y10, Y11) ---
// Fast, ringing-free diffuse irradiance reconstruction with Bent Normal support.

vec4 ay_sh_basis_l1(vec3 n) {
	return vec4(0.28209479, -0.48860251 * n.y, 0.48860251 * n.z, -0.48860251 * n.x);
}

// Cosine-lobed convolution factors (A0 = pi, A1 = 2*pi/3), divided by pi for Godot diffuse irradiance units.
vec4 ay_sh_cosine_basis_l1(vec3 n) {
	vec4 y = ay_sh_basis_l1(n);
	return vec4(y.x * 1.0, y.yzw * 0.66666667);
}

float ay_eval_sh_l1_channel(vec4 p_sh, vec3 p_normal) {
	return max(0.0, dot(p_sh, ay_sh_cosine_basis_l1(p_normal)));
}

// --- Screen Vignette (UE 5.9 LumenScreenTracing style) ---

float ay_compute_screen_vignette(vec2 p_uv) {
	vec2 d = min(p_uv, 1.0 - p_uv);
	float edge = min(d.x, d.y);
	return smoothstep(0.0, 0.06, edge);
}

#ifndef AY_NO_FRAME_UBO
// --- Adaptive Probe Buffer Layout ---
// data[0] = adaptive_probe_count
// data[1..max_adaptive_probes] = packed screen coords (x | (y << 16))
// Tile adaptive lists start at offset: 1u + max_adaptive_probes
// Each tile stores 1 header count + 4 adaptive probe indices (5 uints per tile)

uint ay_tile_list_base(ivec2 p_tile_coord) {
	uint tile_idx = uint(p_tile_coord.y * ay_frame.probe_grid_size.x + p_tile_coord.x);
	return 1u + ay_frame.max_adaptive_probes + tile_idx * (1u + AY_MAX_ADAPTIVE_PER_TILE);
}

ivec2 ay_probe_index_to_atlas_coord(uint p_probe_index) {
	uint w = uint(ay_frame.probe_atlas_size.x);
	return ivec2(int(p_probe_index % w), int(p_probe_index / w));
}

ivec2 ay_uniform_probe_screen_pos(ivec2 p_tile_coord, uint p_frame_index) {
	ivec2 jitter = ay_screen_tile_jitter(p_frame_index, ay_frame.probe_downsample_factor);
	ivec2 pos = p_tile_coord * int(ay_frame.probe_downsample_factor) + jitter;
	return clamp(pos, ivec2(0), ay_frame.screen_size - ivec2(1));
}
#endif

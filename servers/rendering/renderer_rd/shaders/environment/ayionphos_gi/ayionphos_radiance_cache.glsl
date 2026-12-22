#[compute]

#version 450

#VERSION_DEFINES

#ifdef MODE_TRACE_AND_FILTER
#define AY_FRAME_UBO_BINDING 9
#elif defined(MODE_TRACE_BAKED) || defined(MODE_TRACE_BAKED_HYBRID)
#define AY_FRAME_UBO_BINDING 10
#else
#define AY_NO_FRAME_UBO
#endif
#include "ayionphos_common_inc.glsl"
#include "ayionphos_rc_inc.glsl"
#include "ayionphos_baked_inc.glsl"

// 64-point Hammersley sequence for UE 5.9 OFFSET_USING_GBUFFER 16x16px probe visibility search
vec2 ay_rc_hammersley64(uint p_i) {
	uint b = p_i;
	b = ((b & 0x55555555u) << 1u) | ((b & 0xAAAAAAAAu) >> 1u);
	b = ((b & 0x33333333u) << 2u) | ((b & 0xCCCCCCCCu) >> 2u);
	b = ((b & 0x0F0F0F0Fu) << 4u) | ((b & 0xF0F0F0F0u) >> 4u);
	b = ((b & 0x00FF00FFu) << 8u) | ((b & 0xFF00FF00u) >> 8u);
	b = (b << 16u) | (b >> 16u);
	return vec2(float(p_i) * (1.0 / 64.0), float(b) * 2.3283064365386963e-10);
}

bool ay_rc_is_camera_cage_cell(uint p_c, ivec3 p_local_cell) {
	// Keep a 360-degree 7x5x7 Clipmap 1 (2m spacing = 14m x 10m x 14m) cage permanently alive around the camera
	// so off-screen walls reflected in mirrors always receive smooth multi-bounce GI and never flash black on camera turns.
	if (p_c != 1u) {
		return false;
	}
	ivec3 d = p_local_cell - ivec3(8, 8, 8);
	return abs(d.x) <= 3 && abs(d.y) <= 2 && abs(d.z) <= 3;
}

// ============================================================================
// Mode 0: MODE_MANAGE_POOL — Evict scrolled-out or stale (>48 frames) probes
// ============================================================================
#ifdef MODE_MANAGE_POOL
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

layout(set = 0, binding = 0, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};

layout(set = 0, binding = 1, std430) restrict buffer RCIndirectionBuf {
	uint pool_idx[];
}
rc_indirection;

layout(set = 0, binding = 2, std430) restrict readonly buffer RCCellMarkBuf {
	uint last_used[];
}
rc_cell_mark;

layout(set = 0, binding = 3, std430) restrict buffer RCProbeMetaBuf {
	AyRCProbeMeta meta[];
}
rc_meta;

layout(set = 0, binding = 4, std430) restrict writeonly buffer RCUpdateQueueBuf {
	uint data[];
}
rc_queue;

void main() {
	uint pool_idx = gl_GlobalInvocationID.x;
	if (pool_idx == 0u) {
		// Reset update_count for MODE_ALLOCATE_AND_SCHEDULE (preserve alloc_cursor in data[1])
		rc_queue.data[0] = 0u;
	}
	if (pool_idx >= AY_RC_POOL_SIZE) {
		return;
	}

	int clip = rc_meta.meta[pool_idx].clipmap;
	if (clip < 0) {
		return;
	}

	uint c = uint(clip);
	ivec3 world_cell = ivec3(rc_meta.meta[pool_idx].cell_x, rc_meta.meta[pool_idx].cell_y, rc_meta.meta[pool_idx].cell_z);
	bool in_bounds = (c < AY_RC_CLIPMAPS) && ay_rc_world_cell_in_clipmap(rc, c, world_cell);
	uint cell_idx = ay_rc_toroidal_cell_index(c, world_cell);
	uint cell_last_used = rc_cell_mark.last_used[cell_idx];
	uint age = (rc.frame_index >= cell_last_used) ? (rc.frame_index - cell_last_used) : 0u;
	bool keep_cage = in_bounds && ay_rc_is_camera_cage_cell(c, world_cell - rc.clipmap_origin_cell[c].xyz);

	if (!in_bounds || (!keep_cage && age > 48u)) {
		if (c < AY_RC_CLIPMAPS) {
			atomicCompSwap(rc_indirection.pool_idx[cell_idx], pool_idx, AY_RC_INVALID_PROBE);
			atomicCompSwap(rc_indirection.pool_idx[cell_idx], pool_idx | AY_RC_PENDING_BIT, AY_RC_INVALID_PROBE);
		}
		rc_meta.meta[pool_idx].cell_x = 0;
		rc_meta.meta[pool_idx].cell_y = 0;
		rc_meta.meta[pool_idx].cell_z = 0;
		rc_meta.meta[pool_idx].clipmap = -1;
		rc_meta.meta[pool_idx].state = uvec4(0u);
		rc_meta.meta[pool_idx].world_offset = vec4(0.0);
	}
}
#endif

// ============================================================================
// Mode 1: MODE_ALLOCATE_AND_SCHEDULE — Lock-free probe allocation & update queue
// ============================================================================
#ifdef MODE_ALLOCATE_AND_SCHEDULE
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

layout(set = 0, binding = 0, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};

layout(set = 0, binding = 1, std430) restrict buffer RCIndirectionBuf {
	uint pool_idx[];
}
rc_indirection;

layout(set = 0, binding = 2, std430) restrict readonly buffer RCCellMarkBuf {
	uint last_used[];
}
rc_cell_mark;

layout(set = 0, binding = 3, std430) restrict buffer RCProbeMetaBuf {
	AyRCProbeMeta meta[];
}
rc_meta;

layout(set = 0, binding = 4, std430) restrict buffer RCUpdateQueueBuf {
	uint data[];
}
rc_queue;

void main() {
	uint linear_cell = gl_GlobalInvocationID.x;
	if (linear_cell >= AY_RC_TOTAL_CELLS) {
		return;
	}

	uint c = linear_cell / AY_RC_CELLS_PER_CLIPMAP;
	uint rem = linear_cell - c * AY_RC_CELLS_PER_CLIPMAP;
	ivec3 local_cell = ivec3(int(rem & 15u), int((rem >> 4u) & 15u), int(rem >> 8u));
	ivec3 world_cell = rc.clipmap_origin_cell[c].xyz + local_cell;
	uint cell_idx = ay_rc_toroidal_cell_index(c, world_cell);

	uint marked_frame = rc_cell_mark.last_used[cell_idx];
	bool is_marked = (marked_frame != 0u) && (rc.frame_index <= marked_frame || (rc.frame_index - marked_frame) <= 4u);
	if (!is_marked && !ay_rc_is_camera_cage_cell(c, local_cell)) {
		return;
	}

	uint raw_pidx = rc_indirection.pool_idx[cell_idx];
	uint pidx = AY_RC_INVALID_PROBE;
	bool newly_allocated = false;

	if (raw_pidx == AY_RC_INVALID_PROBE) {
		// Lock-free probe slot claim via atomicCompSwap on scalar clipmap (-1 -> clipmap)
		uint start_slot = atomicAdd(rc_queue.data[1], 1u) & (AY_RC_POOL_SIZE - 1u);
		for (uint attempt = 0u; attempt < 16u; attempt++) {
			uint cand = (start_slot + attempt * 17u) & (AY_RC_POOL_SIZE - 1u);
			int prev_clip = atomicCompSwap(rc_meta.meta[cand].clipmap, -1, int(c));
			if (prev_clip == -1) {
				rc_meta.meta[cand].cell_x = world_cell.x;
				rc_meta.meta[cand].cell_y = world_cell.y;
				rc_meta.meta[cand].cell_z = world_cell.z;
				rc_meta.meta[cand].state = uvec4(rc.frame_index, 0u, 0u, 0u);
				rc_meta.meta[cand].world_offset = vec4(0.0);
				// Mark pending until first trace + border commit completes so readers never sample untraced black texels
				rc_indirection.pool_idx[cell_idx] = cand | AY_RC_PENDING_BIT;
				pidx = cand;
				newly_allocated = true;
				break;
			}
		}
	} else {
		pidx = raw_pidx & 0x7FFFFFFFu;
	}

	if (pidx == AY_RC_INVALID_PROBE) {
		return;
	}

	uint trace_count = rc_meta.meta[pidx].state.z;
	bool is_dyn_dirty = false;
	if (rc.dyn_dirty_min.w > 0.5) {
		vec3 p_world = ay_rc_cell_world_pos(rc, c, world_cell) + rc_meta.meta[pidx].world_offset.xyz;
		float pad = rc.clipmap_spacing[c].x * 3.0 + 2.5;
		if (all(greaterThanEqual(p_world, rc.dyn_dirty_min.xyz - vec3(pad))) &&
				all(lessThanEqual(p_world, rc.dyn_dirty_max.xyz + vec3(pad)))) {
			is_dyn_dirty = true;
			uint dyn_epoch = uint(rc.dyn_dirty_max.w + 0.5);
			uint st_w = rc_meta.meta[pidx].state.w;
			if ((st_w & 1u) != 0u && (st_w >> 1u) != dyn_epoch) {
				rc_meta.meta[pidx].state.w = (dyn_epoch << 1u) | 1u;
				rc_meta.meta[pidx].state.z = 0u;
				trace_count = 0u;
			}
		}
	}
	// Priority: newly allocated, untraced, or locally invalidated probes trace immediately; steady probes refresh round-robin every 8 frames
	bool is_priority = newly_allocated || (trace_count < 2u) || is_dyn_dirty;
	bool is_steady = (((pidx + rc.frame_index) & 7u) == 0u);
	if (is_priority || (is_steady && rc_queue.data[0] < ((rc.max_updates * 3u) >> 2u))) {
		uint slot = atomicAdd(rc_queue.data[0], 1u);
		if (slot < rc.max_updates) {
			rc_queue.data[4u + slot] = pidx;
		}
	}
}
#endif

// ============================================================================
// Mode 2: MODE_SETUP_INDIRECT — Fill DispatchIndirect args for trace & commit
// ============================================================================
#ifdef MODE_SETUP_INDIRECT
layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;

layout(set = 0, binding = 0, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};

layout(set = 0, binding = 1, std430) restrict readonly buffer RCUpdateQueueBuf {
	uint data[];
}
rc_queue;

layout(set = 0, binding = 2, std430) restrict writeonly buffer RCIndirectBuf {
	uint args[];
}
rc_indirect;

void main() {
	uint count = min(rc_queue.data[0], rc.max_updates);
	rc_indirect.args[0] = count;
	rc_indirect.args[1] = 1u;
	rc_indirect.args[2] = 1u;
	rc_indirect.args[3] = count;
}
#endif

// ============================================================================
#if defined(MODE_TRACE_AND_FILTER) || defined(MODE_TRACE_BAKED_HYBRID) || defined(MODE_TRACE_BAKED)
layout(set = 0, binding = 5) uniform sampler linear_sampler;
#endif

// Hybrid must determine the final origin before either tier traces any direction.
#if defined(MODE_TRACE_AND_FILTER) || defined(MODE_TRACE_BAKED_HYBRID)
#ifdef MODE_TRACE_BAKED_HYBRID
#define AY_WORLD_BINDING 16
#define AY_SDF_BINDING 5
#else
#define AY_WORLD_BINDING 1
#define AY_SDF_BINDING 0
#endif
layout(set = 0, binding = AY_WORLD_BINDING, std140) uniform WorldTraceInfoUBO {
	vec4 cascade_offset_tocell[4];
	uint cascade_count;
	float grid_size;
	float y_mult;
	float max_steps;
}
world_info;

layout(set = 1, binding = AY_SDF_BINDING + 0) uniform texture3D sdf_cascade_0;
layout(set = 1, binding = AY_SDF_BINDING + 1) uniform texture3D sdf_cascade_1;
layout(set = 1, binding = AY_SDF_BINDING + 2) uniform texture3D sdf_cascade_2;

float sample_sdf(uint p_c, vec3 p_uvw) {
	if (p_c == 0u) {
		return textureLod(sampler3D(sdf_cascade_0, linear_sampler), p_uvw, 0.0).r;
	} else if (p_c == 1u) {
		return textureLod(sampler3D(sdf_cascade_1, linear_sampler), p_uvw, 0.0).r;
	}
	return textureLod(sampler3D(sdf_cascade_2, linear_sampler), p_uvw, 0.0).r;
}

vec3 push_probe_out_of_wall(vec3 p_world_pos, float p_max_push) {
	float inv_grid = 1.0 / world_info.grid_size;
	vec3 p_scaled = vec3(p_world_pos.x, p_world_pos.y * world_info.y_mult, p_world_pos.z);

	for (uint c = 0u; c < world_info.cascade_count; c++) {
		vec3 offset = world_info.cascade_offset_tocell[c].xyz;
		float to_cell = world_info.cascade_offset_tocell[c].w;
		vec3 pos = (p_scaled - offset) * to_cell;
		if (all(greaterThanEqual(pos, vec3(2.0))) && all(lessThan(pos, vec3(world_info.grid_size - 2.0)))) {
			vec3 uvw = pos * inv_grid;
			float d = sample_sdf(c, uvw) * 255.0 - 1.0;
			if (d < 0.6) {
				const float eps = 1.5 / 128.0;
				vec3 grad = vec3(
						sample_sdf(c, uvw + vec3(eps, 0.0, 0.0)) - sample_sdf(c, uvw - vec3(eps, 0.0, 0.0)),
						sample_sdf(c, uvw + vec3(0.0, eps, 0.0)) - sample_sdf(c, uvw - vec3(0.0, eps, 0.0)),
						sample_sdf(c, uvw + vec3(0.0, 0.0, eps)) - sample_sdf(c, uvw - vec3(0.0, 0.0, eps)));
				float glen = length(grad);
				if (glen > 1e-4) {
					float push = min((0.75 - d) / to_cell, p_max_push);
					return p_world_pos + (grad / glen) * max(push, 0.0);
				}
			}
			break;
		}
	}
	return p_world_pos;
}
#endif

// Mode 3: MODE_TRACE_AND_FILTER — Trace 8x8 rays per scheduled world probe
// Writes to scratch_radiance (no read/write hazard with rc_radiance_atlas!)
// ============================================================================
#ifdef MODE_TRACE_AND_FILTER
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};

layout(set = 0, binding = 2, std430) restrict buffer RCProbeMetaBuf {
	AyRCProbeMeta meta[];
}
rc_meta;

layout(set = 0, binding = 3, std430) restrict readonly buffer RCUpdateQueueBuf {
	uint data[];
}
rc_queue;

layout(set = 0, binding = 4) uniform texture2D rc_radiance_atlas_prev;
layout(rgba16f, set = 0, binding = 6) uniform restrict writeonly image2D dst_scratch_radiance;
layout(r32f, set = 0, binding = 7) uniform restrict writeonly image2D dst_depth_atlas;
layout(set = 0, binding = 8, std430) restrict buffer RCIndirectionBuf {
	uint pool_idx[];
}
rc_indirection;
// binding 9 = ay_frame (AY_FRAME_UBO_BINDING 9)
layout(set = 0, binding = 10) uniform texture2D depth_buffer;
layout(set = 0, binding = 11) uniform texture2D normal_roughness_buffer;
layout(set = 0, binding = 12) uniform sampler point_sampler;
#ifdef MODE_TRACE_LIVE_HYBRID
layout(set = 0, binding = 13, std430) restrict readonly buffer RCHybridMaskBuf {
	uvec4 masks[];
}
rc_hybrid_mask;
#endif

// Set 1: 3 Live Clipmap Cascades (12 sampled textures -> total 15 <= 16 WebGPU Core minimum)
layout(set = 1, binding = 3) uniform texture3D light_cascade_0;
layout(set = 1, binding = 4) uniform texture3D light_cascade_1;
layout(set = 1, binding = 5) uniform texture3D light_cascade_2;

layout(set = 1, binding = 6) uniform texture3D aniso0_cascade_0;
layout(set = 1, binding = 7) uniform texture3D aniso0_cascade_1;
layout(set = 1, binding = 8) uniform texture3D aniso0_cascade_2;

layout(set = 1, binding = 9) uniform texture3D aniso1_cascade_0;
layout(set = 1, binding = 10) uniform texture3D aniso1_cascade_1;
layout(set = 1, binding = 11) uniform texture3D aniso1_cascade_2;

#ifdef AY_RAY_STATS
layout(set = 2, binding = 0, std430) restrict buffer AyRCStats {
	uint values[];
}
rc_stats;
bool ay_rc_stats_capture() {
	return (ay_frame.flags & 0x80000000u) != 0u;
}
#endif

vec3 sample_aniso_radiance(uint p_c, vec3 p_uvw, vec3 p_ray_dir) {
	const float eps = 1.0 / 128.0;
	vec3 grad = vec3(
			sample_sdf(p_c, p_uvw + vec3(eps, 0.0, 0.0)) - sample_sdf(p_c, p_uvw - vec3(eps, 0.0, 0.0)),
			sample_sdf(p_c, p_uvw + vec3(0.0, eps, 0.0)) - sample_sdf(p_c, p_uvw - vec3(0.0, eps, 0.0)),
			sample_sdf(p_c, p_uvw + vec3(0.0, 0.0, eps)) - sample_sdf(p_c, p_uvw - vec3(0.0, 0.0, eps)));
	float glen = length(grad);
	vec3 hit_normal = (glen > 1e-4) ? (grad / glen) : (-p_ray_dir);
	vec3 eval_n = normalize(mix(hit_normal, -p_ray_dir, 0.55));

	vec3 hit_light;
	vec4 aniso0;
	vec2 aniso1;
	if (p_c == 0u) {
		hit_light = textureLod(sampler3D(light_cascade_0, linear_sampler), p_uvw, 0.0).rgb;
		aniso0 = textureLod(sampler3D(aniso0_cascade_0, linear_sampler), p_uvw, 0.0);
		aniso1 = textureLod(sampler3D(aniso1_cascade_0, linear_sampler), p_uvw, 0.0).rg;
	} else if (p_c == 1u) {
		hit_light = textureLod(sampler3D(light_cascade_1, linear_sampler), p_uvw, 0.0).rgb;
		aniso0 = textureLod(sampler3D(aniso0_cascade_1, linear_sampler), p_uvw, 0.0);
		aniso1 = textureLod(sampler3D(aniso1_cascade_1, linear_sampler), p_uvw, 0.0).rg;
	} else {
		hit_light = textureLod(sampler3D(light_cascade_2, linear_sampler), p_uvw, 0.0).rgb;
		aniso0 = textureLod(sampler3D(aniso0_cascade_2, linear_sampler), p_uvw, 0.0);
		aniso1 = textureLod(sampler3D(aniso1_cascade_2, linear_sampler), p_uvw, 0.0).rg;
	}

	vec3 pos_w = max(eval_n, vec3(0.0));
	vec3 neg_w = max(-eval_n, vec3(0.0));
	return hit_light * (dot(pos_w, aniso0.rgb) + dot(neg_w, vec3(aniso0.a, aniso1.rg)));
}

// Push probes that land inside solid geometry outward along the SDF gradient so they don't go pitch black.


shared uint shared_off_x;
shared uint shared_off_y;
shared uint shared_off_z;
shared uint shared_off_w;
shared uint shared_probe_hidden;
shared uint shared_reset_history;
shared vec3 shared_final_probe_pos;

void main() {
	uint queue_idx = gl_WorkGroupID.x;
	uint update_count = min(rc_queue.data[0], rc.max_updates);
	ivec2 tid = ivec2(gl_LocalInvocationID.xy);
	uint lid = uint(tid.y * 8 + tid.x);

	bool active_probe = (queue_idx < update_count);
	uint pool_idx = 0u;
	uint clipmap = 0u;
	ivec3 world_cell = ivec3(0);
	float spacing = 1.0;
	uint trace_count = 0u;
	vec3 base_probe_pos = vec3(0.0);
	vec4 prev_offset = vec4(0.0);
	vec3 cur_probe_pos = vec3(0.0);

	if (active_probe) {
		pool_idx = rc_queue.data[4u + queue_idx];
		int clip = rc_meta.meta[pool_idx].clipmap;
		if (clip < 0) {
			active_probe = false;
		} else {
			clipmap = uint(clip);
			world_cell = ivec3(rc_meta.meta[pool_idx].cell_x, rc_meta.meta[pool_idx].cell_y, rc_meta.meta[pool_idx].cell_z);
			spacing = rc.clipmap_spacing[clipmap].x;
			trace_count = rc_meta.meta[pool_idx].state.z;
			base_probe_pos = ay_rc_cell_world_pos(rc, clipmap, world_cell);
			prev_offset = rc_meta.meta[pool_idx].world_offset;
			cur_probe_pos = base_probe_pos + prev_offset.xyz;
		}
	}

#ifdef MODE_TRACE_LIVE_HYBRID
	uvec4 hmask = active_probe ? rc_hybrid_mask.masks[queue_idx] : uvec4(0u);
	if (lid == 0u) {
		shared_reset_history = hmask.z;
		shared_final_probe_pos = cur_probe_pos;
#ifdef AY_RAY_STATS
		// Compare the recorded Baked ray origin with the position read by Live.
		if (active_probe && ay_rc_stats_capture() && (hmask.x | hmask.y) != 0u) {
			if ((hmask.x & hmask.y) != 0xffffffffu) {
				atomicAdd(rc_stats.values[8], 1u);
			}
			if (hmask.w != 0u) {
				atomicAdd(rc_stats.values[9], 1u);
			}
			uint slot = 12u + 3u * queue_idx;
			vec3 baked_pos = uintBitsToFloat(uvec3(rc_stats.values[slot], rc_stats.values[slot + 1u], rc_stats.values[slot + 2u]));
			float drift = distance(shared_final_probe_pos, baked_pos);
			if (drift > 1e-4) {
				atomicAdd(rc_stats.values[10], 1u);
			}
			atomicMax(rc_stats.values[11], uint(drift * 1e6 + 0.5));
		}
#endif
	}
	barrier();
#else
	// UE 5.9 LumenRadianceCache.usf (L158-246) OFFSET_USING_GBUFFER:
	// Pull probes that landed behind a roof/wall onto the camera-visible indoor side using scalar shared atomics (WebGPU-safe).
	// All barrier() calls stay in top-level uniform control flow for strict WGSL uniformity analysis.
	if (lid == 0u) {
		shared_off_x = 0u;
		shared_off_y = 0u;
		shared_off_z = 0u;
		shared_off_w = 0u;
		shared_probe_hidden = 0u;
		shared_reset_history = 0u;
		shared_final_probe_pos = cur_probe_pos;
	}
	barrier();

	float max_gb_off = 0.45 * spacing;
	if (active_probe) {
		vec4 proj_clip = ay_frame.world_to_clip * vec4(cur_probe_pos, 1.0);
		float probe_linear_z = -(ay_frame.world_to_view * vec4(cur_probe_pos, 1.0)).z;
		if (proj_clip.w > 0.05 && probe_linear_z > 0.05) {
			vec2 probe_uv = (proj_clip.xy / proj_clip.w) * 0.5 + 0.5;
			vec2 px_off = (lid == 0u) ? vec2(0.0) : (ay_rc_hammersley64(lid) - 0.5) * 16.0;
			ivec2 spx = ivec2(floor(probe_uv * vec2(ay_frame.screen_size) + px_off));
			if (all(greaterThanEqual(spx, ivec2(0))) && all(lessThan(spx, ay_frame.screen_size))) {
				float s_dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), spx, 0).r;
				if (s_dev_z > 0.0) {
					vec2 suv = (vec2(spx) + 0.5) * ay_frame.inv_screen_size;
					vec3 s_view = ay_reconstruct_view_pos(suv, s_dev_z);
					float s_lin_z = max(-s_view.z, 0.01);
					if (lid == 0u && probe_linear_z > s_lin_z) {
						shared_probe_hidden = 1u;
					}
					if (probe_linear_z > s_lin_z - 0.05 * spacing) {
						vec3 s_world = (ay_frame.view_to_world * vec4(s_view, 1.0)).xyz;
						vec4 s_nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), spx, 0);
						vec3 s_n;
						float s_r;
						bool s_dyn;
						ay_decode_normal_roughness(s_nr, s_n, s_r, s_dyn);
						vec3 v_to_cam = normalize(ay_frame.camera_position.xyz - s_world);
						vec3 ideal_pos = s_world + (s_n * 0.20 + v_to_cam * 0.80) * (0.20 * spacing);
						vec3 sample_off = ideal_pos - base_probe_pos;
						if (all(lessThan(abs(sample_off), vec3(max_gb_off)))) {
							atomicAdd(shared_off_w, 1u);
							vec3 q = clamp(round((sample_off / max_gb_off) * 64.0 + 64.0), vec3(0.0), vec3(128.0));
							atomicAdd(shared_off_x, uint(q.x));
							atomicAdd(shared_off_y, uint(q.y));
							atomicAdd(shared_off_z, uint(q.z));
						}
					}
				}
			}
		}
	}
	barrier();

	if (active_probe && lid == 0u) {
		if (shared_off_w > 0u) {
			vec3 avg_off = (vec3(float(shared_off_x), float(shared_off_y), float(shared_off_z)) / float(shared_off_w) - 64.0) * (max_gb_off / 64.0);
			rc_meta.meta[pool_idx].world_offset = vec4(avg_off, 1.0);
			shared_final_probe_pos = base_probe_pos + avg_off;
			// UE 5.9 L240: probe was behind a wall/roof and moved indoors — flush old outdoor sky history!
			if (shared_probe_hidden != 0u && length(avg_off - prev_offset.xyz) > 0.08 * spacing) {
				shared_reset_history = 1u;
			}
		} else if (prev_offset.w < 0.5) {
			vec3 pushed = push_probe_out_of_wall(base_probe_pos, spacing * 0.45);
			rc_meta.meta[pool_idx].world_offset = vec4(pushed - base_probe_pos, 0.0);
			shared_final_probe_pos = pushed;
		} else {
			shared_final_probe_pos = cur_probe_pos;
		}
	}
	barrier();
#endif

	if (!active_probe) {
		return;
	}

	if (shared_reset_history != 0u) {
		trace_count = 0u;
	}
	vec3 probe_world_pos = shared_final_probe_pos;

#ifdef MODE_TRACE_LIVE_HYBRID
	uint dir_word = (lid < 32u) ? hmask.x : hmask.y;
	bool already_resolved = (dir_word & (1u << (lid & 31u))) != 0u;
	if (!already_resolved) {
#endif

	// Deterministic texel centers (matches UE 5.9 LumenRadianceCache.usf JITTER_TRACE_DIRECTION=0).
	// Temporal direction jitter on amortized world probes creates low-frequency breathing across window/wall edges.
	vec2 oct_uv = (vec2(tid) + 0.5) / float(AY_RC_PROBE_RES);
	vec3 ray_dir = ay_oct_to_unit_vec(oct_uv);

	float inv_grid = 1.0 / world_info.grid_size;
	float cell0 = 1.0 / max(world_info.cascade_offset_tocell[0].w, 1e-4);
	float start_t = cell0 * 0.65;
	vec3 start_world = probe_world_pos + ray_dir * start_t;

	vec3 ray_pos = vec3(start_world.x, start_world.y * world_info.y_mult, start_world.z);
	vec3 ray_dir_scaled = normalize(vec3(ray_dir.x, ray_dir.y * world_info.y_mult, ray_dir.z));
	vec3 inv_dir = vec3(
			abs(ray_dir_scaled.x) > 1e-6 ? 1.0 / ray_dir_scaled.x : 1e6,
			abs(ray_dir_scaled.y) > 1e-6 ? 1.0 / ray_dir_scaled.y : 1e6,
			abs(ray_dir_scaled.z) > 1e-6 ? 1.0 / ray_dir_scaled.z : 1e6);

	float max_remain = 64.0;
	float traveled = start_t;
	bool b_hit = false;
	float max_sdf_seen = 0.0;
	uint hit_cascade = 0u;
	vec3 hit_uvw = vec3(0.0);
	uint last_cascade = 0u;
	vec3 last_uvw = vec3(0.5);
	float last_dist = 10.0;
	int total_steps = 0;
	int max_steps = int(world_info.max_steps);

	for (uint c = 0u; c < world_info.cascade_count && !b_hit && max_remain > 0.05 && total_steps < max_steps; c++) {
		vec3 offset = world_info.cascade_offset_tocell[c].xyz;
		float to_cell = world_info.cascade_offset_tocell[c].w;
		vec3 pos = (ray_pos - offset) * to_cell;

		if (any(lessThan(pos, vec3(0.5))) || any(greaterThanEqual(pos, vec3(world_info.grid_size - 0.5)))) {
			continue;
		}

		vec3 t0 = -pos * inv_dir;
		vec3 t1 = (vec3(world_info.grid_size) - pos) * inv_dir;
		vec3 tmax = max(t0, t1);
		float max_advance = min(max_remain * to_cell, min(tmax.x, min(tmax.y, tmax.z)));

		float advance = 0.0;
		while (advance < max_advance && total_steps < max_steps) {
			vec3 cur = pos + ray_dir_scaled * advance;
			vec3 uvw = cur * inv_grid;
			float dist = sample_sdf(c, uvw) * 255.0 - 1.0;
			total_steps++;
			last_cascade = c;
			last_uvw = uvw;
			last_dist = dist;

			float cur_traveled = traveled + advance / to_cell;
			max_sdf_seen = max(max_sdf_seen, dist);
			const float expand_dist = 0.25;
			float expand_time = max(max_sdf_seen, max(cur_traveled * to_cell - 0.75, 0.0));
			float expand_amount = expand_dist * clamp(expand_time / (2.0 * expand_dist), 0.0, 1.0);
			bool cleared_start = (max_sdf_seen >= 0.15) || (cur_traveled >= cell0 * 1.25);
			if (dist < expand_amount && cur_traveled >= cell0 * 0.65 && cleared_start) {
				b_hit = true;
				hit_cascade = c;
				hit_uvw = uvw;
				traveled = max(cur_traveled + (dist - expand_amount) / to_cell, 0.0);
				break;
			}
			float min_step = (cur_traveled < 2.0) ? 0.22 : 0.45;
			advance += max(dist * 0.90, min_step);
		}

		if (!b_hit) {
			float step_world = max_advance / to_cell;
			pos += ray_dir_scaled * max_advance;
			ray_pos = pos / to_cell + offset;
			traveled += step_world;
			max_remain -= step_world;
		}
	}

	// Never falsely classify a grazing step-limit timeout inside an enclosed room as outdoor sky!
	if (!b_hit && total_steps >= max_steps && last_dist < 1.5) {
		b_hit = true;
		hit_cascade = last_cascade;
		hit_uvw = last_uvw;
	}

#ifdef AY_RAY_STATS
	if (ay_rc_stats_capture()) {
		atomicAdd(rc_stats.values[0], 1u);
		atomicAdd(rc_stats.values[b_hit ? 1 : 6], 1u);
	}
#endif

	// Store hit radiance in rgb and independent SkyVisibility (0 = hit, 1 = sky) in alpha!
	vec3 new_rad = b_hit ? ay_clamp_firefly(sample_aniso_radiance(hit_cascade, hit_uvw, ray_dir), 24.0) : vec3(0.0);
	float new_sky_vis = b_hit ? 0.0 : 1.0;
	float hit_dist = b_hit ? clamp(traveled, spacing * 0.25, 64.0) : 64.0;

	vec4 out_val = vec4(new_rad, new_sky_vis);
	if (trace_count > 0u) {
		ivec2 probe_xy = ay_rc_pool_to_atlas_xy(pool_idx);
		vec2 prev_uv = (vec2(probe_xy * int(AY_RC_BORDER_RES) + ivec2(1) + tid) + 0.5) * (1.0 / float(AY_RC_ATLAS_GRID * AY_RC_BORDER_RES));
		vec4 prev_val = textureLod(sampler2D(rc_radiance_atlas_prev, linear_sampler), prev_uv, 0.0);
		prev_val.rgb *= rc.prev_exposure_to_current;
		float alpha = (trace_count < 4u) ? (1.0 / float(trace_count + 1u)) : 0.20;
		out_val = mix(prev_val, out_val, alpha);
	}

	// Write blended 8x8 interior to scratch texture (64x8 probe slots -> 512x64)
	ivec2 scratch_probe = ivec2(int(queue_idx & 63u), int(queue_idx >> 6u));
	imageStore(dst_scratch_radiance, scratch_probe * int(AY_RC_PROBE_RES) + tid, out_val);

	// Write parallax hit distance directly into rc_depth_atlas (no read/write hazard here)
	ivec2 depth_probe = ay_rc_pool_to_atlas_xy(pool_idx);
	imageStore(dst_depth_atlas, depth_probe * int(AY_RC_PROBE_RES) + tid, vec4(hit_dist, 0.0, 0.0, 0.0));
#ifdef MODE_TRACE_LIVE_HYBRID
	}
#endif

	if (tid.x == 0 && tid.y == 0) {
		rc_meta.meta[pool_idx].state.y = rc.frame_index;
		rc_meta.meta[pool_idx].state.z = min(trace_count + 1u, 1024u);
		rc_meta.meta[pool_idx].state.w |= 1u;
		uint cell_idx = ay_rc_toroidal_cell_index(clipmap, world_cell);
		atomicCompSwap(rc_indirection.pool_idx[cell_idx], pool_idx | AY_RC_PENDING_BIT, pool_idx);
	}
}
#endif

// ============================================================================
// Mode 4: MODE_COMMIT_BORDER — Copy 8x8 scratch -> 10x10 wrapped border atlas
// ============================================================================
#ifdef MODE_COMMIT_BORDER
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};

layout(set = 0, binding = 1, std430) restrict readonly buffer RCUpdateQueueBuf {
	uint data[];
}
rc_queue;

layout(set = 0, binding = 2) uniform texture2D src_scratch_radiance;
layout(set = 0, binding = 3) uniform sampler point_sampler;
layout(rgba16f, set = 0, binding = 4) uniform restrict writeonly image2D dst_radiance_atlas;

shared vec4 shared_octa[8][8];

void main() {
	uint queue_idx = gl_WorkGroupID.x;
	uint update_count = min(rc_queue.data[0], rc.max_updates);
	bool active_probe = (queue_idx < update_count);

	ivec2 tid = ivec2(gl_LocalInvocationID.xy);
	uint lid = uint(tid.y * 8 + tid.x);

	if (active_probe) {
		ivec2 scratch_probe = ivec2(int(queue_idx & 63u), int(queue_idx >> 6u));
		shared_octa[tid.y][tid.x] = texelFetch(sampler2D(src_scratch_radiance, point_sampler), scratch_probe * int(AY_RC_PROBE_RES) + tid, 0);
	} else {
		shared_octa[tid.y][tid.x] = vec4(0.0);
	}
	barrier();

	if (!active_probe) {
		return;
	}

	uint pool_idx = rc_queue.data[4u + queue_idx];
	ivec2 dst_base = ay_rc_pool_to_atlas_xy(pool_idx) * int(AY_RC_BORDER_RES);
	uint total_texels = AY_RC_BORDER_RES * AY_RC_BORDER_RES; // 100 texels, 64 threads do 2 iterations
	for (uint idx = lid; idx < total_texels; idx += 64u) {
		ivec2 bc = ivec2(int(idx % AY_RC_BORDER_RES), int(idx / AY_RC_BORDER_RES));
		ivec2 wrapped = ay_oct_wrap_border(bc, int(AY_RC_PROBE_RES));
		imageStore(dst_radiance_atlas, dst_base + bc, shared_octa[wrapped.y][wrapped.x]);
	}
}
#endif

// ============================================================================
// Mode 5/6: MODE_TRACE_BAKED / MODE_TRACE_BAKED_HYBRID
// Trace 8x8 rays per scheduled world probe against Tier 2 Sparse Baked Bricks.
// Only 6 sampled textures total (<= 16 WebGPU Core minimum).
// ============================================================================
#if defined(MODE_TRACE_BAKED) || defined(MODE_TRACE_BAKED_HYBRID)
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0, std140) uniform RadianceCacheUBO {
	AyRCUniformData rc;
};

layout(set = 0, binding = 1, std140) uniform BakedVolumeUBO {
	AyBakedVolumeData vol;
};

layout(set = 0, binding = 2, std430) restrict buffer RCProbeMetaBuf {
	AyRCProbeMeta meta[];
}
rc_meta;

layout(set = 0, binding = 3, std430) restrict readonly buffer RCUpdateQueueBuf {
	uint data[];
}
rc_queue;

layout(set = 0, binding = 4) uniform texture2D rc_radiance_atlas_prev;
layout(rgba16f, set = 0, binding = 6) uniform restrict writeonly image2D dst_scratch_radiance;
layout(r32f, set = 0, binding = 7) uniform restrict writeonly image2D dst_depth_atlas;
layout(set = 0, binding = 8, std430) restrict buffer RCIndirectionBuf {
	uint pool_idx[];
}
rc_indirection;
layout(set = 0, binding = 9, std430) restrict readonly buffer BakedIndirectionBuf {
	uint brick_ids[];
}
brick_indirection;
// binding 10 = ay_frame (AY_FRAME_UBO_BINDING 10)
layout(set = 0, binding = 11) uniform texture2D depth_buffer;
layout(set = 0, binding = 12) uniform texture2D normal_roughness_buffer;
layout(set = 0, binding = 13) uniform sampler point_sampler;
#ifdef MODE_TRACE_BAKED_HYBRID
layout(set = 0, binding = 14, std430) restrict writeonly buffer RCHybridMaskBuf {
	uvec4 masks[];
}
rc_hybrid_mask;
#endif

layout(set = 1, binding = 0) uniform texture3D baked_coarse_sdf;
layout(set = 1, binding = 1) uniform texture3D baked_sdf_atlas;
layout(set = 1, binding = 2) uniform texture3D baked_light_atlas;
layout(set = 1, binding = 3) uniform texture3D baked_aniso0_atlas;
layout(set = 1, binding = 4) uniform texture3D baked_aniso1_atlas;

#ifdef AY_RAY_STATS
layout(set = 2, binding = 0, std430) restrict buffer AyRCStats {
	uint values[];
}
rc_stats;
bool ay_rc_stats_capture() {
	return (ay_frame.flags & 0x80000000u) != 0u;
}
#endif

#include "ayionphos_baked_gradient_inc.glsl"

vec3 sample_baked_rc_radiance(uint p_bid, vec3 p_gpos, ivec3 p_bcell, vec3 p_local_dir) {
	vec3 uvw = ay_baked_voxel_to_atlas_uvw(vol, p_bid, p_gpos, p_bcell);
	vec3 grad = ay_baked_sdf_gradient(p_gpos, 0.75);
	float glen = length(grad);
	vec3 hit_n = (glen > 1e-4) ? (grad / glen) : (-p_local_dir);
	if (dot(hit_n, -p_local_dir) < 0.0) {
		hit_n = -hit_n;
	}
	vec3 eval_n = normalize(hit_n - p_local_dir);

	vec4 hit_l = textureLod(sampler3D(baked_light_atlas, linear_sampler), uvw, 0.0);
	vec4 aniso0 = textureLod(sampler3D(baked_aniso0_atlas, linear_sampler), uvw, 0.0);
	vec2 aniso1 = textureLod(sampler3D(baked_aniso1_atlas, linear_sampler), uvw, 0.0).rg;

	vec3 pos_w = max(eval_n, vec3(0.0));
	vec3 neg_w = max(-eval_n, vec3(0.0));
	float inv_cov = 1.0 / max(hit_l.a, 1e-4);
	float aniso_w = clamp((dot(pos_w, aniso0.rgb) + dot(neg_w, vec3(aniso0.a, aniso1.rg))) * inv_cov, 0.0, 1.0);
	return hit_l.rgb * inv_cov * aniso_w;
}

vec3 push_probe_out_of_baked_wall(vec3 p_local_pos, float p_max_push) {
	float vox_size = vol.local_min_voxel.w;
	vec3 gpos = (p_local_pos - vol.local_min_voxel.xyz) * vol.local_max_inv_voxel.w;
	vec3 grid_f = vec3(vol.grid_size.xyz);
	if (any(lessThan(gpos, vec3(1.0))) || any(greaterThanEqual(gpos, grid_f - vec3(1.0)))) {
		return p_local_pos;
	}
	ivec3 bcell = ay_baked_grid_to_brick_cell(vol, gpos);
	uint bid = brick_indirection.brick_ids[ay_baked_brick_linear_index(vol, bcell)];
	if (bid == AY_BAKED_INVALID_BRICK) {
		return p_local_pos;
	}
	vec3 uvw = ay_baked_voxel_to_atlas_uvw(vol, bid, gpos, bcell);
	float d = ay_baked_decode_sdf(textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw, 0.0).r);
	if (d < 0.6) {
		vec3 grad = ay_baked_sdf_gradient(gpos, 1.25);
		float glen = length(grad);
		if (glen > 1e-4) {
			float push = min((0.75 - d) * vox_size, p_max_push);
			return p_local_pos + (grad / glen) * max(push, 0.0);
		}
	}
	return p_local_pos;
}

shared uint shared_off_x;
shared uint shared_off_y;
shared uint shared_off_z;
shared uint shared_off_w;
shared uint shared_probe_hidden;
shared uint shared_reset_history;
shared vec3 shared_final_probe_pos;
#ifdef MODE_TRACE_BAKED_HYBRID
shared uint shared_hit_mask_lo;
shared uint shared_hit_mask_hi;
shared uint shared_outside_baked;
#endif

void main() {
	uint queue_idx = gl_WorkGroupID.x;
	uint update_count = min(rc_queue.data[0], rc.max_updates);
	ivec2 tid = ivec2(gl_LocalInvocationID.xy);
	uint lid = uint(tid.y * 8 + tid.x);

	bool active_probe = (queue_idx < update_count) && (vol.brick_grid_size.w != 0);
	uint pool_idx = 0u;
	uint clipmap = 0u;
	ivec3 world_cell = ivec3(0);
	float spacing = 1.0;
	uint trace_count = 0u;

	if (active_probe) {
		pool_idx = rc_queue.data[4u + queue_idx];
		int clip = rc_meta.meta[pool_idx].clipmap;
		if (clip < 0) {
			active_probe = false;
		} else {
			clipmap = uint(clip);
			world_cell = ivec3(rc_meta.meta[pool_idx].cell_x, rc_meta.meta[pool_idx].cell_y, rc_meta.meta[pool_idx].cell_z);
			spacing = rc.clipmap_spacing[clipmap].x;
			trace_count = rc_meta.meta[pool_idx].state.z;
		}
	}

	uint prev_trace_count = trace_count;
	vec3 base_probe_pos = active_probe ? ay_rc_cell_world_pos(rc, clipmap, world_cell) : vec3(0.0);
	vec4 prev_offset = active_probe ? rc_meta.meta[pool_idx].world_offset : vec4(0.0);
	vec3 cur_probe_pos = base_probe_pos + prev_offset.xyz;

	if (lid == 0u) {
		shared_off_x = 0u;
		shared_off_y = 0u;
		shared_off_z = 0u;
		shared_off_w = 0u;
		shared_probe_hidden = 0u;
		shared_reset_history = 0u;
		shared_final_probe_pos = cur_probe_pos;
#ifdef MODE_TRACE_BAKED_HYBRID
		shared_hit_mask_lo = 0u;
		shared_hit_mask_hi = 0u;
		shared_outside_baked = 0u;
#endif
	}
	barrier();

	float max_gb_off = 0.45 * spacing;
	if (active_probe) {
		vec4 proj_clip = ay_frame.world_to_clip * vec4(cur_probe_pos, 1.0);
		float probe_linear_z = -(ay_frame.world_to_view * vec4(cur_probe_pos, 1.0)).z;
		if (proj_clip.w > 0.05 && probe_linear_z > 0.05) {
			vec2 probe_uv = (proj_clip.xy / proj_clip.w) * 0.5 + 0.5;
			vec2 px_off = (lid == 0u) ? vec2(0.0) : (ay_rc_hammersley64(lid) - 0.5) * 16.0;
			ivec2 spx = ivec2(floor(probe_uv * vec2(ay_frame.screen_size) + px_off));
			if (all(greaterThanEqual(spx, ivec2(0))) && all(lessThan(spx, ay_frame.screen_size))) {
				float s_dev_z = texelFetch(sampler2D(depth_buffer, point_sampler), spx, 0).r;
				if (s_dev_z > 0.0) {
					vec2 suv = (vec2(spx) + 0.5) * ay_frame.inv_screen_size;
					vec3 s_view = ay_reconstruct_view_pos(suv, s_dev_z);
					float s_lin_z = max(-s_view.z, 0.01);
					if (lid == 0u && probe_linear_z > s_lin_z) {
						shared_probe_hidden = 1u;
					}
					if (probe_linear_z > s_lin_z - 0.05 * spacing) {
						vec3 s_world = (ay_frame.view_to_world * vec4(s_view, 1.0)).xyz;
						vec4 s_nr = texelFetch(sampler2D(normal_roughness_buffer, point_sampler), spx, 0);
						vec3 s_n;
						float s_r;
						bool s_dyn;
						ay_decode_normal_roughness(s_nr, s_n, s_r, s_dyn);
						vec3 v_to_cam = normalize(ay_frame.camera_position.xyz - s_world);
						vec3 ideal_pos = s_world + (s_n * 0.20 + v_to_cam * 0.80) * (0.20 * spacing);
						vec3 sample_off = ideal_pos - base_probe_pos;
						if (all(lessThan(abs(sample_off), vec3(max_gb_off)))) {
							atomicAdd(shared_off_w, 1u);
							vec3 q = clamp(round((sample_off / max_gb_off) * 64.0 + 64.0), vec3(0.0), vec3(128.0));
							atomicAdd(shared_off_x, uint(q.x));
							atomicAdd(shared_off_y, uint(q.y));
							atomicAdd(shared_off_z, uint(q.z));
						}
					}
				}
			}
		}
	}
	barrier();

	if (active_probe && lid == 0u) {
		if (shared_off_w > 0u) {
			vec3 avg_off = (vec3(float(shared_off_x), float(shared_off_y), float(shared_off_z)) / float(shared_off_w) - 64.0) * (max_gb_off / 64.0);
			rc_meta.meta[pool_idx].world_offset = vec4(avg_off, 1.0);
			shared_final_probe_pos = base_probe_pos + avg_off;
			if (shared_probe_hidden != 0u && length(avg_off - prev_offset.xyz) > 0.08 * spacing) {
				shared_reset_history = 1u;
			}
		} else if (prev_offset.w < 0.5) {
#ifdef MODE_TRACE_BAKED_HYBRID
			// Preserve the original Live placement rule, including inside the volume.
			vec3 pushed = push_probe_out_of_wall(base_probe_pos, spacing * 0.45);
			rc_meta.meta[pool_idx].world_offset = vec4(pushed - base_probe_pos, 0.0);
			shared_final_probe_pos = pushed;
#ifdef AY_RAY_STATS
			vec3 base_local = (vol.world_to_volume * vec4(base_probe_pos, 1.0)).xyz;
			bool inside = all(greaterThanEqual(base_local, vol.local_min_voxel.xyz)) && all(lessThan(base_local, vol.local_max_inv_voxel.xyz));
			shared_outside_baked = inside ? 0u : 1u;
#endif
#else
			vec3 base_local = (vol.world_to_volume * vec4(base_probe_pos, 1.0)).xyz;
			bool inside_baked = all(greaterThanEqual(base_local, vol.local_min_voxel.xyz)) && all(lessThan(base_local, vol.local_max_inv_voxel.xyz));
			if (inside_baked) {
				vec3 pushed_local = push_probe_out_of_baked_wall(base_local, spacing * 0.45);
				vec3 pushed_world = (vol.volume_to_world * vec4(pushed_local, 1.0)).xyz;
				rc_meta.meta[pool_idx].world_offset = vec4(pushed_world - base_probe_pos, 0.0);
				shared_final_probe_pos = pushed_world;
			} else {
				shared_final_probe_pos = base_probe_pos;
			}
#endif
		} else {
			shared_final_probe_pos = cur_probe_pos;
		}
	}
	barrier();

	if (shared_reset_history != 0u) {
		prev_trace_count = 0u;
		trace_count = 0u;
	}
	vec3 probe_world_pos = shared_final_probe_pos;
	vec3 local_origin = (vol.world_to_volume * vec4(probe_world_pos, 1.0)).xyz;

	bool probe_can_hit_baked = active_probe;
#ifdef MODE_TRACE_BAKED_HYBRID
	if (probe_can_hit_baked) {
		vec3 closest_local = clamp(local_origin, vol.local_min_voxel.xyz, vol.local_max_inv_voxel.xyz);
		probe_can_hit_baked = dot(local_origin - closest_local, local_origin - closest_local) < (64.0 * 64.0);
	}
	if (probe_can_hit_baked) {
#else
	if (!active_probe) {
		return;
	}
#endif

	vec2 oct_uv = (vec2(tid) + 0.5) / float(AY_RC_PROBE_RES);
	vec3 ray_dir = ay_oct_to_unit_vec(oct_uv);
	vec3 local_dir = normalize(mat3(vol.world_to_volume) * ray_dir);
	vec3 inv_local_dir = vec3(
			abs(local_dir.x) > 1e-6 ? 1.0 / local_dir.x : 1e6,
			abs(local_dir.y) > 1e-6 ? 1.0 / local_dir.y : 1e6,
			abs(local_dir.z) > 1e-6 ? 1.0 / local_dir.z : 1e6);

	float vox_size = vol.local_min_voxel.w;
	float inv_vox = vol.local_max_inv_voxel.w;
	float t_enter = 0.0;
	float t_exit = 0.0;
	bool b_hit = false;
	float hit_t = 64.0;
	uint hit_bid = AY_BAKED_INVALID_BRICK;
	vec3 hit_gpos = vec3(0.0);
	ivec3 hit_bcell = ivec3(0);

	if (ay_baked_intersect_aabb(local_origin, inv_local_dir, vol.local_min_voxel.xyz, vol.local_max_inv_voxel.xyz, t_enter, t_exit)) {
		float t_cur = max(t_enter, vox_size * 0.65);
		float t_end = min(t_exit, 64.0);
		vec3 grid_f = vec3(vol.grid_size.xyz);
		vec3 inv_brick_grid = 1.0 / vec3(vol.brick_grid_size.xyz);

		int steps = 0;
		const int max_steps = 72;
		float max_sdf_seen = 0.0;
		float last_d = 10.0;
		uint last_bid = AY_BAKED_INVALID_BRICK;
		vec3 last_gpos = vec3(0.0);
		ivec3 last_bcell = ivec3(0);

		while (t_cur < t_end && steps < max_steps) {
			vec3 lpos = local_origin + local_dir * t_cur;
			vec3 gpos = (lpos - vol.local_min_voxel.xyz) * inv_vox;
			if (any(lessThan(gpos, vec3(0.0))) || any(greaterThanEqual(gpos, grid_f))) {
				break;
			}
			ivec3 bcell = ay_baked_grid_to_brick_cell(vol, gpos);
			uint bid = brick_indirection.brick_ids[ay_baked_brick_linear_index(vol, bcell)];
			steps++;

			if (bid == AY_BAKED_INVALID_BRICK) {
				vec3 coarse_uvw = (gpos * 0.25) * inv_brick_grid;
				float coarse_vox = textureLod(sampler3D(baked_coarse_sdf, linear_sampler), coarse_uvw, 0.0).r * 32.0 * float(AY_BAKED_BRICK_DIM);
				max_sdf_seen = max(max_sdf_seen, 2.0);
				t_cur += max(coarse_vox * 0.72, 1.25) * vox_size;
			} else {
				vec3 uvw = ay_baked_voxel_to_atlas_uvw(vol, bid, gpos, bcell);
				float d = ay_baked_decode_sdf(textureLod(sampler3D(baked_sdf_atlas, linear_sampler), uvw, 0.0).r);
				last_d = d;
				last_bid = bid;
				last_gpos = gpos;
				last_bcell = bcell;

				max_sdf_seen = max(max_sdf_seen, d);
				const float expand_dist = 0.25;
				float expand_time = max(max_sdf_seen, max(t_cur * inv_vox - 0.75, 0.0));
				float expand_amount = expand_dist * clamp(expand_time / (2.0 * expand_dist), 0.0, 1.0);
				bool cleared_start = (max_sdf_seen >= 0.15) || (t_cur >= vox_size * 1.25);
				if (d < expand_amount && t_cur >= vox_size * 0.65 && cleared_start) {
					b_hit = true;
					hit_t = max(t_cur + (d - expand_amount) * vox_size, 0.0);
					hit_bid = bid;
					hit_gpos = gpos;
					hit_bcell = bcell;
					break;
				}
				float min_step = (t_cur < 2.0) ? 0.22 : 0.45;
				t_cur += max(d * 0.90, min_step) * vox_size;
			}
		}

		if (!b_hit && steps >= max_steps && last_bid != AY_BAKED_INVALID_BRICK && last_d < 1.25) {
			b_hit = true;
			hit_t = t_cur;
			hit_bid = last_bid;
			hit_gpos = last_gpos;
			hit_bcell = last_bcell;
		}
	}

	// Keep the directional cache coherent: its depth, radiance and visibility
	// all describe the static surface. Dynamic geometry is resolved on the
	// actual query ray, before handoff, not on a neighbouring probe direction.
#ifdef AY_RAY_STATS
	if (ay_rc_stats_capture()) {
		atomicAdd(rc_stats.values[2], 1u);
		if (b_hit) {
			atomicAdd(rc_stats.values[3], 1u);
		} else {
#ifndef MODE_TRACE_BAKED_HYBRID
			atomicAdd(rc_stats.values[5], 1u);
#endif
		}
	}
#endif

#ifdef MODE_TRACE_BAKED_HYBRID
	if (b_hit) {
		if (lid < 32u) {
			atomicOr(shared_hit_mask_lo, 1u << lid);
		} else {
			atomicOr(shared_hit_mask_hi, 1u << (lid - 32u));
		}
		vec3 new_rad = ay_clamp_firefly(sample_baked_rc_radiance(hit_bid, hit_gpos, hit_bcell, local_dir), 24.0);
		float hit_dist = clamp(hit_t, spacing * 0.25, 64.0);
		vec4 out_val = vec4(new_rad, 0.0);
		if (prev_trace_count > 0u) {
			ivec2 probe_xy = ay_rc_pool_to_atlas_xy(pool_idx);
			vec2 prev_uv = (vec2(probe_xy * int(AY_RC_BORDER_RES) + ivec2(1) + tid) + 0.5) * (1.0 / float(AY_RC_ATLAS_GRID * AY_RC_BORDER_RES));
			vec4 prev_val = textureLod(sampler2D(rc_radiance_atlas_prev, linear_sampler), prev_uv, 0.0);
			prev_val.rgb *= rc.prev_exposure_to_current;
			float alpha = (prev_trace_count < 4u) ? (1.0 / float(prev_trace_count + 1u)) : 0.20;
			out_val = mix(prev_val, out_val, alpha);
		}
		ivec2 scratch_probe = ivec2(int(queue_idx & 63u), int(queue_idx >> 6u));
		imageStore(dst_scratch_radiance, scratch_probe * int(AY_RC_PROBE_RES) + tid, out_val);
		ivec2 depth_probe = ay_rc_pool_to_atlas_xy(pool_idx);
		imageStore(dst_depth_atlas, depth_probe * int(AY_RC_PROBE_RES) + tid, vec4(hit_dist, 0.0, 0.0, 0.0));
	}
	}
	barrier();
	if (active_probe && lid == 0u) {
#ifdef AY_RAY_STATS
		if (ay_rc_stats_capture()) {
			uint slot = 12u + 3u * queue_idx;
			rc_stats.values[slot] = floatBitsToUint(probe_world_pos.x);
			rc_stats.values[slot + 1u] = floatBitsToUint(probe_world_pos.y);
			rc_stats.values[slot + 2u] = floatBitsToUint(probe_world_pos.z);
		}
#endif
		rc_hybrid_mask.masks[queue_idx] = uvec4(shared_hit_mask_lo, shared_hit_mask_hi, shared_reset_history, shared_outside_baked);
	}
#else
	vec3 new_rad = b_hit ? ay_clamp_firefly(sample_baked_rc_radiance(hit_bid, hit_gpos, hit_bcell, local_dir), 24.0) : vec3(0.0);
	float new_sky_vis = b_hit ? 0.0 : 1.0;
	float hit_dist = b_hit ? clamp(hit_t, spacing * 0.25, 64.0) : 64.0;

	vec4 out_val = vec4(new_rad, new_sky_vis);
	if (prev_trace_count > 0u) {
		ivec2 probe_xy = ay_rc_pool_to_atlas_xy(pool_idx);
		vec2 prev_uv = (vec2(probe_xy * int(AY_RC_BORDER_RES) + ivec2(1) + tid) + 0.5) * (1.0 / float(AY_RC_ATLAS_GRID * AY_RC_BORDER_RES));
		vec4 prev_val = textureLod(sampler2D(rc_radiance_atlas_prev, linear_sampler), prev_uv, 0.0);
		prev_val.rgb *= rc.prev_exposure_to_current;
		float alpha = (prev_trace_count < 4u) ? (1.0 / float(prev_trace_count + 1u)) : 0.20;
		out_val = mix(prev_val, out_val, alpha);
	}

	ivec2 scratch_probe = ivec2(int(queue_idx & 63u), int(queue_idx >> 6u));
	imageStore(dst_scratch_radiance, scratch_probe * int(AY_RC_PROBE_RES) + tid, out_val);

	ivec2 depth_probe = ay_rc_pool_to_atlas_xy(pool_idx);
	imageStore(dst_depth_atlas, depth_probe * int(AY_RC_PROBE_RES) + tid, vec4(hit_dist, 0.0, 0.0, 0.0));

	if (tid.x == 0 && tid.y == 0) {
		rc_meta.meta[pool_idx].state.y = rc.frame_index;
		rc_meta.meta[pool_idx].state.z = min(trace_count + 1u, 1024u);
		rc_meta.meta[pool_idx].state.w |= 1u;
		uint cell_idx = ay_rc_toroidal_cell_index(clipmap, world_cell);
		atomicCompSwap(rc_indirection.pool_idx[cell_idx], pool_idx | AY_RC_PENDING_BIT, pool_idx);
	}
#endif
}
#endif

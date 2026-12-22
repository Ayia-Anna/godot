/**************************************************************************/
/*  ayionphos_gi_radiance_cache.h                                         */
/**************************************************************************/
/*                         This file is part of:                          */
/*                             GODOT ENGINE                               */
/*                        https://godotengine.org                         */
/**************************************************************************/
/* Copyright (c) 2014-present Godot Engine contributors (see AUTHORS.md). */
/* Copyright (c) 2007-2014 Juan Linietsky, Ariel Manzur.                  */
/*                                                                        */
/* Permission is hereby granted, free of charge, to any person obtaining  */
/* a copy of this software and associated documentation files (the        */
/* "Software"), to deal in the Software without restriction, including    */
/* without limitation the rights to use, copy, modify, merge, publish,    */
/* distribute, sublicense, and/or sell copies of the Software, and to     */
/* permit persons to whom the Software is furnished to do so, subject to  */
/* the following conditions:                                              */
/*                                                                        */
/* The above copyright notice and this permission notice shall be         */
/* included in all copies or substantial portions of the Software.        */
/*                                                                        */
/* THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,        */
/* EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF     */
/* MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. */
/* IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY   */
/* CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,   */
/* TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE      */
/* SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.                 */
/**************************************************************************/

#pragma once

#include "servers/rendering/renderer_rd/environment/ayionphos_gi_world_baked.h"
#include "servers/rendering/renderer_rd/environment/gi.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_radiance_cache.glsl.gen.h"

namespace RendererRD {

// Sparse GPU-driven World Radiance Cache (3 toroidal 16x16x16 clipmaps, 4096-probe pool).
// Provides amortized far-field radiance (with Sphere Parallax & real-time SkyVisibility)
// and O(1) infinite multi-bounce GI injection for Tier 1/Tier 2 world scenes.
// Strictly WebGPU Core compliant: buffer atomics only, zero image atomics, zero read+write texture hazards.
class AyionphosGIRadianceCache {
public:
	static constexpr uint32_t CLIPMAPS = 3;
	static constexpr uint32_t GRID_DIM = 16;
	static constexpr uint32_t CELLS_PER_CLIPMAP = 4096;
	static constexpr uint32_t TOTAL_CELLS = CLIPMAPS * CELLS_PER_CLIPMAP; // 12288
	static constexpr uint32_t POOL_SIZE = 4096; // 64 x 64 atlas
	static constexpr uint32_t ATLAS_GRID = 64;
	static constexpr uint32_t PROBE_RES = 8;
	static constexpr uint32_t BORDER_RES = 10;
	static constexpr uint32_t MAX_UPDATES_PER_FRAME = 512;
#ifdef DEBUG_ENABLED
	static constexpr uint32_t RC_STATS_UINTS = 12;
#endif

	enum Mode {
		MODE_MANAGE_POOL,
		MODE_ALLOCATE_AND_SCHEDULE,
		MODE_SETUP_INDIRECT,
		MODE_TRACE_AND_FILTER,
		MODE_COMMIT_BORDER,
		MODE_TRACE_BAKED,
		MODE_TRACE_BAKED_HYBRID,
		MODE_TRACE_LIVE_HYBRID,
		MODE_MAX,
	};

	struct RadianceCacheUBO {
		int32_t clipmap_origin_cell[4][4];
		float clipmap_spacing[4][4];
		uint32_t frame_index;
		uint32_t enabled;
		uint32_t max_updates;
		float prev_exposure_to_current;
		float dyn_dirty_min[4];
		float dyn_dirty_max[4];
	};

	struct ProbeMetaGPU {
		int32_t world_cell_clip[4];
		uint32_t state[4];
		float world_offset[4];
	};

	struct State {
		RID ubo;
		RID indirection_buf;
		RID cell_mark_buf;
		RID probe_meta_buf;
		RID update_queue_buf;
		RID indirect_buf;
		RID hybrid_mask_buf; // MAX_UPDATES_PER_FRAME x uvec4 (64-bit Baked hit mask + reset/diagnostic flags for Hybrid RC)
		RID radiance_atlas; // 640x640 RGBA16F (64x64 probes x 10x10 bordered oct)
		RID depth_atlas; // 512x512 R32F (64x64 probes x 8x8 parallax hit dist)
		RID trace_scratch_tex; // 512x64 RGBA16F (512 updated probes x 8x8 interior)
#ifdef DEBUG_ENABLED
		RID rc_stats_buf;
#endif
		uint32_t rc_frame_index = 0;
		bool initialized = false;

		void free_data();
	};

private:
	bool initialized = false;
#ifdef DEBUG_ENABLED
	bool enable_ray_stats = false;
#endif
	AyionphosRadianceCacheShaderRD shader;
	RID shader_version;
	RID pipelines[MODE_MAX];

	void _ensure_initialized();
	void _clear_state_buffers(State &r_state);

public:
	void init(bool p_enable_ray_stats = false);
	void ensure_initialized() { _ensure_initialized(); }
	void free();

	void ensure_state(State &r_state);
	void prepare_frame(
			State &r_state,
			const Vector3 &p_cam_pos,
			bool p_enabled,
			bool p_reset,
			float p_prev_exposure_ratio,
			uint32_t p_max_updates,
			bool p_dyn_dirty = false,
			const AABB &p_dyn_dirty_aabb = AABB(),
			uint32_t p_dyn_epoch = 0u);

	void update_cache(
			RD::ComputeListID &r_cl,
			State &r_state,
			Ref<GI::SDFGI> p_live_world,
			const AyionphosGIWorldBaked::BakedVolume *p_baked_vol,
			RID p_world_trace_ubo,
			RID p_frame_ubo,
			RID p_depth_tex,
			RID p_normal_roughness_tex,
			RID p_linear_sampler,
			RID p_point_sampler,
			bool p_profile_stages = false);
};

} // namespace RendererRD

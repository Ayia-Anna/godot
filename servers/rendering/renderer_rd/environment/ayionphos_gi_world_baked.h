/**************************************************************************/
/*  ayionphos_gi_world_baked.h                                            */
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

#include "core/templates/local_vector.h"
#include "core/templates/rid_owner.h"
#include "servers/rendering/renderer_rd/environment/ayionphos_gi_world_live.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_baked_direct_light.glsl.gen.h"

class RenderDataRD;

namespace RendererRD {

// Tier 2 Semi-Baked World Scene Backend (Sparse 4x4x4 / 5x5x5-bordered 6-Face Aniso-Brick + Exact Narrow-Band SDF).
// Zero lighting is baked: static 6-face albedo, emission, and exact Euclidean SDF are uploaded from AyionphosGIData,
// while direct lighting, SDF shadows, and World Radiance Cache multi-bounce run in real time.
class AyionphosGIWorldBaked {
public:
	static constexpr uint32_t BRICK_DIM = 4;
	static constexpr uint32_t BRICK_STRIDE = 5;
	static constexpr uint32_t RELIGHT_PHASES = 8;
	static constexpr uint32_t MAX_DIR_LIGHTS = AyionphosGIWorldLive::MAX_DIR_LIGHTS;
	static constexpr uint32_t MAX_POS_LIGHTS = AyionphosGIWorldLive::MAX_POS_LIGHTS;

	static constexpr uint32_t MAX_BOUNCE_EMITTERS = 4;
	struct BounceEmitter {
		float center_count[4] = {};
		uint32_t material_bounds[4] = {}; // RGB9E5, packed minimum, packed maximum, padding.
	};

	struct BakedVolumeUBO {
		float world_to_volume[16];
		float volume_to_world[16];
		float local_min_voxel[4];
		float local_max_inv_voxel[4];
		int32_t grid_size[4];
		int32_t brick_grid_size[4];
		int32_t atlas_bricks[4];
		float inv_atlas_texels[4];
		float dyn_ambient_irradiance[4];
		BounceEmitter emitters[MAX_BOUNCE_EMITTERS];
	};

	struct BakedLightUBO {
		struct DirectionalLight {
			float dir_energy[4];
			float color_shadow[4];
		};

		BakedVolumeUBO vol;
		float sky_color_energy[4];

		uint32_t directional_count;
		uint32_t positional_count;
		uint32_t process_offset;
		uint32_t process_count;

		float bounce_feedback;
		float exposure_normalization;
		uint32_t has_sky_radiance;
		uint32_t relight_flags;

		DirectionalLight dir_lights[MAX_DIR_LIGHTS];
	};

	struct BakedVolume {
		RID self_rid;
		Transform3D transform;
		AABB local_bounds;
		Vector3i grid_size;
		Vector3i brick_grid_size;
		Vector3i atlas_bricks;
		float voxel_size = 0.08f;
		uint32_t surface_voxel_count = 0;
		uint32_t phase_offsets[RELIGHT_PHASES + 1] = {};
		uint32_t data_generation = 0;
		uint64_t last_lighting_hash = 0;
		uint32_t steady_frames = 0;
		uint32_t dynamic_epoch = 0;
		uint32_t last_relit_dynamic_epoch = 0;
		// Submissions in one frame share a slot. Each slot expires independently
		// even when a mesh moves every frame or multiple views share this volume.
		static constexpr uint32_t DIRTY_FRAMES = 6;
		struct DirtyRegion {
			uint64_t expires = 0;
			AABB bounds;
		};
		DirtyRegion recent[DIRTY_FRAMES];
		void refresh_dynamic_bounds();
		uint32_t dyn_dirty_frames_left = 0;
		uint32_t dyn_quiet_frames = 8;
		uint32_t dyn_full_relight_left = 0;
		bool has_prev_dyn_bounds = false;
		AABB prev_dyn_world_aabb;
		AABB dirty_dyn_world_aabb;
		bool enabled = false;
		bool has_data = false;
		bool lights_dirty = true;

		RID volume_ubo;
		RID indirection_buf;
		RID dynamic_voxels;
		RID bounce_material;
		LocalVector<uint64_t> emissive_rows;
		LocalVector<uint32_t> emission_words;
		LocalVector<uint32_t> component;
		BounceEmitter emitters[MAX_BOUNCE_EMITTERS];
		bool emission_dirty = false;
		void rebuild_emitters();
		void update_emission(uint32_t p_offset, const uint32_t *p_cells, uint32_t p_count);
		void clear_emission();
		RID surface_voxels_buf;
		RID bounce_history_buf; // Persistent per-voxel 6-face indirect history (2 x uvec4 per surface voxel).
		RID coarse_sdf_tex;
		RID sdf_atlas_tex;
		RID light_atlas_tex;
		RID aniso0_atlas_tex;
		RID aniso1_atlas_tex;

		void free_gpu_data();
	};

private:
	bool initialized = false;
	bool use_octmap_array = false;

	AyionphosBakedDirectLightShaderRD direct_light_shader;
	RID direct_light_version;
	RID direct_light_pipeline;

	bool dynamic_bounce = false;
	RID dummy_material;
	RID baked_light_ubo;
	RID pos_lights_ssbo;

	RID_Owner<BakedVolume, true> volume_owner;
	LocalVector<RID> volume_rids;

	void _ensure_initialized();
	void _fill_volume_ubo(const BakedVolume &p_vol, BakedVolumeUBO &r_ubo) const;

public:
#ifdef DEBUG_ENABLED
	struct DynamicUploadStats {
		uint64_t upload_calls = 0;
		uint64_t upload_bytes = 0;
		uint64_t clear_calls = 0;
		uint64_t last_upload_bytes = 0;
	};
	DynamicUploadStats consume_dynamic_upload_stats() {
		DynamicUploadStats out = dynamic_upload_stats;
		dynamic_upload_stats.upload_calls = 0;
		dynamic_upload_stats.upload_bytes = 0;
		dynamic_upload_stats.clear_calls = 0;
		return out;
	}

private:
	DynamicUploadStats dynamic_upload_stats;

public:
#endif
	void init(bool p_use_octmap_array);
	void ensure_initialized() { _ensure_initialized(); }
	void free();

	RID volume_create();
	void volume_allocate_data(
			RID p_volume,
			const AABB &p_local_bounds,
			const Vector3i &p_grid_size,
			const Vector3i &p_brick_grid_size,
			const Vector3i &p_atlas_bricks,
			float p_voxel_size,
			const PackedByteArray &p_indirection_data,
			const PackedByteArray &p_coarse_sdf_data,
			const PackedByteArray &p_sdf_atlas_data,
			const PackedByteArray &p_surface_voxels_data);
	void volume_set_transform(RID p_volume, const Transform3D &p_transform);
	void volume_set_enabled(RID p_volume, bool p_enabled);
	void volume_set_dynamic_voxels(RID p_volume, const PackedByteArray &p_voxels);
	void volume_free(RID p_volume);
	bool owns_volume(RID p_volume) const { return volume_owner.owns(p_volume); }

	// Selects the enabled baked volume containing p_cam_pos (or closest active volume). Returns nullptr if none ready.
	BakedVolume *select_active_volume(const Vector3 &p_cam_pos);

	// Updates the active baked volume's direct lighting and indirect history.
	void update_direct_light(
			BakedVolume *p_vol,
			const RenderDataRD *p_render_data,
			RID p_rc_ubo,
			RID p_rc_indirection_buf,
			RID p_rc_probe_meta_buf,
			RID p_rc_radiance_atlas,
			RID p_sky_tex,
			bool p_has_sky_radiance,
			RID p_linear_sampler,
			RID p_linear_mipmap_sampler,
			const Color &p_fallback_sky_color,
			float p_sky_energy,
			float p_exposure_norm,
			float p_bounce_feedback,
			uint32_t p_frame_index);
};

} // namespace RendererRD

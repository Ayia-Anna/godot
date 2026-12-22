/**************************************************************************/
/*  ayionphos_gi_radiance_cache.cpp                                       */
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

#include "ayionphos_gi_radiance_cache.h"

#include "servers/rendering/renderer_rd/environment/ayionphos_gi_world_live.h"
#include "servers/rendering/renderer_rd/uniform_set_cache_rd.h"
#ifdef DEBUG_ENABLED
#include "servers/rendering/rendering_server_globals.h"
#include "servers/rendering/storage/utilities.h"
#endif

using namespace RendererRD;

#ifdef DEBUG_ENABLED
static void _rc_profile_stage(RD::ComputeListID &r_cl, bool p_profile_stages, const char *p_name) {
	if (p_profile_stages && RSG::utilities->capturing_timestamps) {
		RD::get_singleton()->compute_list_end();
		RENDER_TIMESTAMP(p_name);
		r_cl = RD::get_singleton()->compute_list_begin();
	}
}
#endif

static _FORCE_INLINE_ void _rc_free_rid(RID &r_rid) {
	if (r_rid.is_valid()) {
		RD::get_singleton()->free_rid(r_rid);
		r_rid = RID();
	}
}

static _FORCE_INLINE_ void _rc_add_uniform(LocalVector<RD::Uniform> &r_uniforms, RD::UniformType p_type, uint32_t p_binding, RID p_id) {
	RD::Uniform u;
	u.uniform_type = p_type;
	u.binding = p_binding;
	u.append_id(p_id);
	r_uniforms.push_back(u);
}

static _FORCE_INLINE_ RID _rc_create_tex_2d(RD::DataFormat p_format, uint32_t p_width, uint32_t p_height) {
	RD::TextureFormat tf;
	tf.format = p_format;
	tf.width = p_width;
	tf.height = p_height;
	tf.mipmaps = 1;
	tf.usage_bits = RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_STORAGE_BIT;
	return RD::get_singleton()->texture_create(tf, RD::TextureView());
}

void AyionphosGIRadianceCache::State::free_data() {
	_rc_free_rid(ubo);
	_rc_free_rid(indirection_buf);
	_rc_free_rid(cell_mark_buf);
	_rc_free_rid(probe_meta_buf);
	_rc_free_rid(update_queue_buf);
	_rc_free_rid(indirect_buf);
	_rc_free_rid(hybrid_mask_buf);
	_rc_free_rid(radiance_atlas);
	_rc_free_rid(depth_atlas);
	_rc_free_rid(trace_scratch_tex);
#ifdef DEBUG_ENABLED
	_rc_free_rid(rc_stats_buf);
#endif
	rc_frame_index = 0;
	initialized = false;
}

void AyionphosGIRadianceCache::init(bool p_enable_ray_stats) {
#ifdef DEBUG_ENABLED
	enable_ray_stats = p_enable_ray_stats;
#else
	(void)p_enable_ray_stats;
#endif
}

void AyionphosGIRadianceCache::_ensure_initialized() {
	if (initialized) {
		return;
	}
	initialized = true;

	Vector<String> modes;
	modes.push_back("\n#define MODE_MANAGE_POOL\n");
	modes.push_back("\n#define MODE_ALLOCATE_AND_SCHEDULE\n");
	modes.push_back("\n#define MODE_SETUP_INDIRECT\n");
	modes.push_back("\n#define MODE_TRACE_AND_FILTER\n");
	modes.push_back("\n#define MODE_COMMIT_BORDER\n");
	modes.push_back("\n#define MODE_TRACE_BAKED\n");
	modes.push_back("\n#define MODE_TRACE_BAKED_HYBRID\n");
	modes.push_back("\n#define MODE_TRACE_AND_FILTER\n#define MODE_TRACE_LIVE_HYBRID\n");
	String defines;
#ifdef DEBUG_ENABLED
	if (enable_ray_stats) {
		defines += "\n#define AY_RAY_STATS\n";
	}
#endif
	shader.initialize(modes, defines);
	shader_version = shader.version_create();
	for (int i = 0; i < MODE_MAX; i++) {
		pipelines[i] = RD::get_singleton()->compute_pipeline_create(shader.version_get_shader(shader_version, i));
	}
}

void AyionphosGIRadianceCache::free() {
	if (!initialized) {
		return;
	}
	initialized = false;
	shader.version_free(shader_version);
}

void AyionphosGIRadianceCache::_clear_state_buffers(State &r_state) {
	LocalVector<uint32_t> inv_indirection;
	inv_indirection.resize(TOTAL_CELLS);
	for (uint32_t i = 0; i < TOTAL_CELLS; i++) {
		inv_indirection[i] = 0xFFFFFFFFu;
	}
	RD::get_singleton()->buffer_update(r_state.indirection_buf, 0, TOTAL_CELLS * sizeof(uint32_t), inv_indirection.ptr());

	LocalVector<uint32_t> zeros;
	zeros.resize(TOTAL_CELLS);
	memset(zeros.ptr(), 0, TOTAL_CELLS * sizeof(uint32_t));
	RD::get_singleton()->buffer_update(r_state.cell_mark_buf, 0, TOTAL_CELLS * sizeof(uint32_t), zeros.ptr());

	LocalVector<ProbeMetaGPU> init_meta;
	init_meta.resize(POOL_SIZE);
	for (uint32_t i = 0; i < POOL_SIZE; i++) {
		init_meta[i].world_cell_clip[0] = 0;
		init_meta[i].world_cell_clip[1] = 0;
		init_meta[i].world_cell_clip[2] = 0;
		init_meta[i].world_cell_clip[3] = -1;
		init_meta[i].state[0] = 0;
		init_meta[i].state[1] = 0;
		init_meta[i].state[2] = 0;
		init_meta[i].state[3] = 0;
		init_meta[i].world_offset[0] = 0.0f;
		init_meta[i].world_offset[1] = 0.0f;
		init_meta[i].world_offset[2] = 0.0f;
		init_meta[i].world_offset[3] = 0.0f;
	}
	RD::get_singleton()->buffer_update(r_state.probe_meta_buf, 0, POOL_SIZE * sizeof(ProbeMetaGPU), init_meta.ptr());

	uint32_t queue_hdr[4] = { 0u, 0u, 0u, 0u };
	RD::get_singleton()->buffer_update(r_state.update_queue_buf, 0, sizeof(queue_hdr), queue_hdr);

	r_state.rc_frame_index = 0;
}

void AyionphosGIRadianceCache::ensure_state(State &r_state) {
	if (r_state.initialized) {
		return;
	}

	r_state.ubo = RD::get_singleton()->uniform_buffer_create(sizeof(RadianceCacheUBO));
	r_state.indirection_buf = RD::get_singleton()->storage_buffer_create(TOTAL_CELLS * sizeof(uint32_t));
	r_state.cell_mark_buf = RD::get_singleton()->storage_buffer_create(TOTAL_CELLS * sizeof(uint32_t));
	r_state.probe_meta_buf = RD::get_singleton()->storage_buffer_create(POOL_SIZE * sizeof(ProbeMetaGPU));
	r_state.update_queue_buf = RD::get_singleton()->storage_buffer_create((4u + MAX_UPDATES_PER_FRAME) * sizeof(uint32_t));
	r_state.indirect_buf = RD::get_singleton()->storage_buffer_create(4u * sizeof(uint32_t), Vector<uint8_t>(), RD::STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT);
	r_state.hybrid_mask_buf = RD::get_singleton()->storage_buffer_create(MAX_UPDATES_PER_FRAME * 4u * sizeof(uint32_t));

	r_state.radiance_atlas = _rc_create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, ATLAS_GRID * BORDER_RES, ATLAS_GRID * BORDER_RES);
	r_state.depth_atlas = _rc_create_tex_2d(RD::DATA_FORMAT_R32_SFLOAT, ATLAS_GRID * PROBE_RES, ATLAS_GRID * PROBE_RES);
	r_state.trace_scratch_tex = _rc_create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, 64u * PROBE_RES, (MAX_UPDATES_PER_FRAME / 64u) * PROBE_RES);
#ifdef DEBUG_ENABLED
	if (enable_ray_stats) {
		r_state.rc_stats_buf = RD::get_singleton()->storage_buffer_create((RC_STATS_UINTS + 3u * MAX_UPDATES_PER_FRAME) * sizeof(uint32_t));
	}
#endif

	_clear_state_buffers(r_state);
	r_state.initialized = true;
}

void AyionphosGIRadianceCache::prepare_frame(
		State &r_state,
		const Vector3 &p_cam_pos,
		bool p_enabled,
		bool p_reset,
		float p_prev_exposure_ratio,
		uint32_t p_max_updates,
		bool p_dyn_dirty,
		const AABB &p_dyn_dirty_aabb,
		uint32_t p_dyn_epoch) {
	ensure_state(r_state);

	if (p_reset) {
		_clear_state_buffers(r_state);
	}

	if (p_enabled) {
		r_state.rc_frame_index++;
	}

	// 3 toroidal clipmaps: 1.0m / 2.0m / 4.0m cell spacing (covering 16m / 32m / 64m cubes around camera)
	static const float spacings[CLIPMAPS] = { 1.0f, 2.0f, 4.0f };
	static const float min_trace_dists[CLIPMAPS] = { 3.0f, 6.0f, 12.0f };

	RadianceCacheUBO ubo = {};
	for (uint32_t c = 0; c < CLIPMAPS; c++) {
		float sp = spacings[c];
		float inv_sp = 1.0f / sp;
		int32_t ox = int32_t(Math::floor(p_cam_pos.x * inv_sp)) - int32_t(GRID_DIM / 2);
		int32_t oy = int32_t(Math::floor(p_cam_pos.y * inv_sp)) - int32_t(GRID_DIM / 2);
		int32_t oz = int32_t(Math::floor(p_cam_pos.z * inv_sp)) - int32_t(GRID_DIM / 2);
		ubo.clipmap_origin_cell[c][0] = ox;
		ubo.clipmap_origin_cell[c][1] = oy;
		ubo.clipmap_origin_cell[c][2] = oz;
		ubo.clipmap_origin_cell[c][3] = 0;

		ubo.clipmap_spacing[c][0] = sp;
		ubo.clipmap_spacing[c][1] = inv_sp;
		ubo.clipmap_spacing[c][2] = min_trace_dists[c];
		ubo.clipmap_spacing[c][3] = 0.0f;
	}
	ubo.frame_index = r_state.rc_frame_index;
	ubo.enabled = p_enabled ? 1u : 0u;
	ubo.max_updates = CLAMP(p_max_updates, 64u, MAX_UPDATES_PER_FRAME);
	ubo.prev_exposure_to_current = CLAMP(p_prev_exposure_ratio, 0.1f, 10.0f);
	if (p_dyn_dirty) {
		Vector3 dmin = p_dyn_dirty_aabb.position;
		Vector3 dmax = p_dyn_dirty_aabb.position + p_dyn_dirty_aabb.size;
		ubo.dyn_dirty_min[0] = dmin.x;
		ubo.dyn_dirty_min[1] = dmin.y;
		ubo.dyn_dirty_min[2] = dmin.z;
		ubo.dyn_dirty_min[3] = 1.0f;
		ubo.dyn_dirty_max[0] = dmax.x;
		ubo.dyn_dirty_max[1] = dmax.y;
		ubo.dyn_dirty_max[2] = dmax.z;
		ubo.dyn_dirty_max[3] = float(p_dyn_epoch & 0x7FFFFFu);
	} else {
		ubo.dyn_dirty_min[3] = 0.0f;
		ubo.dyn_dirty_max[3] = 0.0f;
	}

	RD::get_singleton()->buffer_update(r_state.ubo, 0, sizeof(RadianceCacheUBO), &ubo);
}

void AyionphosGIRadianceCache::update_cache(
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
		bool p_profile_stages) {
	bool has_live = p_live_world.is_valid() && !p_live_world->cascades.is_empty();
	bool has_baked = (p_baked_vol != nullptr) && p_baked_vol->has_data;
	if (!r_state.initialized || (!has_live && !has_baked)) {
		return;
	}
	_ensure_initialized();

	UniformSetCacheRD *usc = UniformSetCacheRD::get_singleton();

#ifdef DEBUG_ENABLED
	_rc_profile_stage(r_cl, p_profile_stages, "AyionphosGI RC Manage");
#else
	(void)p_profile_stages;
#endif
	// Stage 1: Manage Pool (evict scrolled-out or stale probes, reset update_count)
	{
		RID s = shader.version_get_shader(shader_version, MODE_MANAGE_POOL);
		LocalVector<RD::Uniform> u;
		_rc_add_uniform(u, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, r_state.ubo);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, r_state.indirection_buf);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, r_state.cell_mark_buf);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, r_state.probe_meta_buf);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 4, r_state.update_queue_buf);

		RD::get_singleton()->compute_list_bind_compute_pipeline(r_cl, pipelines[MODE_MANAGE_POOL]);
		RD::get_singleton()->compute_list_bind_uniform_set(r_cl, usc->get_cache_vec(s, 0, u), 0);
		RD::get_singleton()->compute_list_dispatch(r_cl, POOL_SIZE / 64u, 1, 1);
		RD::get_singleton()->compute_list_add_barrier(r_cl);
	}

	// Stage 2: Allocate Marked Cells & Schedule Update Queue
	{
		RID s = shader.version_get_shader(shader_version, MODE_ALLOCATE_AND_SCHEDULE);
		LocalVector<RD::Uniform> u;
		_rc_add_uniform(u, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, r_state.ubo);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, r_state.indirection_buf);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, r_state.cell_mark_buf);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, r_state.probe_meta_buf);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 4, r_state.update_queue_buf);

		RD::get_singleton()->compute_list_bind_compute_pipeline(r_cl, pipelines[MODE_ALLOCATE_AND_SCHEDULE]);
		RD::get_singleton()->compute_list_bind_uniform_set(r_cl, usc->get_cache_vec(s, 0, u), 0);
		RD::get_singleton()->compute_list_dispatch(r_cl, TOTAL_CELLS / 64u, 1, 1);
		RD::get_singleton()->compute_list_add_barrier(r_cl);
	}

	// Stage 3: Setup Indirect Dispatch Args
	{
		RID s = shader.version_get_shader(shader_version, MODE_SETUP_INDIRECT);
		LocalVector<RD::Uniform> u;
		_rc_add_uniform(u, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, r_state.ubo);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, r_state.update_queue_buf);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, r_state.indirect_buf);

		RD::get_singleton()->compute_list_bind_compute_pipeline(r_cl, pipelines[MODE_SETUP_INDIRECT]);
		RD::get_singleton()->compute_list_bind_uniform_set(r_cl, usc->get_cache_vec(s, 0, u), 0);
		RD::get_singleton()->compute_list_dispatch(r_cl, 1, 1, 1);
		RD::get_singleton()->compute_list_add_barrier(r_cl);
	}

	// Stage 4A: Trace 8x8 Rays against Tier 2 Sparse Baked Bricks FIRST in HYBRID (and sole pass in SEMI_BAKED).
	// In HYBRID, Baked writes crisp interior hits and records a 64-bit hit mask per probe so Live skips already-resolved directions!
	if (has_baked) {
#ifdef DEBUG_ENABLED
		_rc_profile_stage(r_cl, p_profile_stages, "AyionphosGI RC Trace Baked");
#endif
		Mode trace_mode = has_live ? MODE_TRACE_BAKED_HYBRID : MODE_TRACE_BAKED;
		RID s = shader.version_get_shader(shader_version, trace_mode);
		LocalVector<RD::Uniform> u0;
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, r_state.ubo);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 1, p_baked_vol->volume_ubo);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, r_state.probe_meta_buf);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, r_state.update_queue_buf);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_TEXTURE, 4, r_state.radiance_atlas);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_SAMPLER, 5, p_linear_sampler);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_IMAGE, 6, r_state.trace_scratch_tex);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_IMAGE, 7, r_state.depth_atlas);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 8, r_state.indirection_buf);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 9, p_baked_vol->indirection_buf);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 10, p_frame_ubo);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_TEXTURE, 11, p_depth_tex);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_TEXTURE, 12, p_normal_roughness_tex);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_SAMPLER, 13, p_point_sampler);
		if (has_live) {
			_rc_add_uniform(u0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 14, r_state.hybrid_mask_buf);
			_rc_add_uniform(u0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 16, p_world_trace_ubo);
		}

		LocalVector<RD::Uniform> u1;
		_rc_add_uniform(u1, RD::UNIFORM_TYPE_TEXTURE, 0, p_baked_vol->coarse_sdf_tex);
		_rc_add_uniform(u1, RD::UNIFORM_TYPE_TEXTURE, 1, p_baked_vol->sdf_atlas_tex);
		_rc_add_uniform(u1, RD::UNIFORM_TYPE_TEXTURE, 2, p_baked_vol->light_atlas_tex);
		_rc_add_uniform(u1, RD::UNIFORM_TYPE_TEXTURE, 3, p_baked_vol->aniso0_atlas_tex);
		_rc_add_uniform(u1, RD::UNIFORM_TYPE_TEXTURE, 4, p_baked_vol->aniso1_atlas_tex);
		if (has_live) {
			const uint32_t count = p_live_world->cascades.size();
			for (uint32_t c = 0; c < AyionphosGIWorldLive::MAX_CASCADES; c++) {
				_rc_add_uniform(u1, RD::UNIFORM_TYPE_TEXTURE, 5u + c, p_live_world->cascades[MIN(c, count - 1u)].sdf_tex);
			}
		}

		RD::get_singleton()->compute_list_bind_compute_pipeline(r_cl, pipelines[trace_mode]);
		RD::get_singleton()->compute_list_bind_uniform_set(r_cl, usc->get_cache_vec(s, 0, u0), 0);
		RD::get_singleton()->compute_list_bind_uniform_set(r_cl, usc->get_cache_vec(s, 1, u1), 1);
#ifdef DEBUG_ENABLED
		if (enable_ray_stats && r_state.rc_stats_buf.is_valid()) {
			RD::Uniform stats(RD::UNIFORM_TYPE_STORAGE_BUFFER, 0, { r_state.rc_stats_buf });
			RD::get_singleton()->compute_list_bind_uniform_set(r_cl, usc->get_cache(s, 2, stats), 2);
		}
#endif
		RD::get_singleton()->compute_list_dispatch_indirect(r_cl, r_state.indirect_buf, 0);
		RD::get_singleton()->compute_list_add_barrier(r_cl);
	}

	// Stage 4B: Trace 8x8 Rays against Tier 1 Live Clipmap (LIVE full pass, or HYBRID unresolved-directions fallback)
	if (has_live) {
#ifdef DEBUG_ENABLED
		_rc_profile_stage(r_cl, p_profile_stages, "AyionphosGI RC Trace Live");
#endif
		Mode live_mode = has_baked ? MODE_TRACE_LIVE_HYBRID : MODE_TRACE_AND_FILTER;
		RID s = shader.version_get_shader(shader_version, live_mode);
		LocalVector<RD::Uniform> u0;
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, r_state.ubo);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 1, p_world_trace_ubo);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, r_state.probe_meta_buf);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, r_state.update_queue_buf);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_TEXTURE, 4, r_state.radiance_atlas);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_SAMPLER, 5, p_linear_sampler);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_IMAGE, 6, r_state.trace_scratch_tex);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_IMAGE, 7, r_state.depth_atlas);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 8, r_state.indirection_buf);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 9, p_frame_ubo);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_TEXTURE, 10, p_depth_tex);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_TEXTURE, 11, p_normal_roughness_tex);
		_rc_add_uniform(u0, RD::UNIFORM_TYPE_SAMPLER, 12, p_point_sampler);
		if (has_baked) {
			_rc_add_uniform(u0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 13, r_state.hybrid_mask_buf);
		}

		uint32_t cascade_count = MIN(uint32_t(p_live_world->cascades.size()), AyionphosGIWorldLive::MAX_CASCADES);
		LocalVector<RD::Uniform> u1;
		for (uint32_t c = 0; c < AyionphosGIWorldLive::MAX_CASCADES; c++) {
			uint32_t src = MIN(c, cascade_count - 1);
			_rc_add_uniform(u1, RD::UNIFORM_TYPE_TEXTURE, c, p_live_world->cascades[src].sdf_tex);
			_rc_add_uniform(u1, RD::UNIFORM_TYPE_TEXTURE, 3u + c, p_live_world->cascades[src].light_tex);
			_rc_add_uniform(u1, RD::UNIFORM_TYPE_TEXTURE, 6u + c, p_live_world->cascades[src].light_aniso_0_tex);
			_rc_add_uniform(u1, RD::UNIFORM_TYPE_TEXTURE, 9u + c, p_live_world->cascades[src].light_aniso_1_tex);
		}

		RD::get_singleton()->compute_list_bind_compute_pipeline(r_cl, pipelines[live_mode]);
		RD::get_singleton()->compute_list_bind_uniform_set(r_cl, usc->get_cache_vec(s, 0, u0), 0);
		RD::get_singleton()->compute_list_bind_uniform_set(r_cl, usc->get_cache_vec(s, 1, u1), 1);
#ifdef DEBUG_ENABLED
		if (enable_ray_stats && r_state.rc_stats_buf.is_valid()) {
			RD::Uniform stats(RD::UNIFORM_TYPE_STORAGE_BUFFER, 0, { r_state.rc_stats_buf });
			RD::get_singleton()->compute_list_bind_uniform_set(r_cl, usc->get_cache(s, 2, stats), 2);
		}
#endif
		RD::get_singleton()->compute_list_dispatch_indirect(r_cl, r_state.indirect_buf, 0);
		RD::get_singleton()->compute_list_add_barrier(r_cl);
	}

#ifdef DEBUG_ENABLED
	_rc_profile_stage(r_cl, p_profile_stages, "AyionphosGI RC Commit");
#endif
	// Stage 5: Commit 8x8 Scratch -> 10x10 Wrapped Octahedral Border in Radiance Atlas (DispatchIndirect)
	{
		RID s = shader.version_get_shader(shader_version, MODE_COMMIT_BORDER);
		LocalVector<RD::Uniform> u;
		_rc_add_uniform(u, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, r_state.ubo);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, r_state.update_queue_buf);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_TEXTURE, 2, r_state.trace_scratch_tex);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_SAMPLER, 3, p_point_sampler);
		_rc_add_uniform(u, RD::UNIFORM_TYPE_IMAGE, 4, r_state.radiance_atlas);

		RD::get_singleton()->compute_list_bind_compute_pipeline(r_cl, pipelines[MODE_COMMIT_BORDER]);
		RD::get_singleton()->compute_list_bind_uniform_set(r_cl, usc->get_cache_vec(s, 0, u), 0);
		RD::get_singleton()->compute_list_dispatch_indirect(r_cl, r_state.indirect_buf, 0);
		RD::get_singleton()->compute_list_add_barrier(r_cl);
	}
}

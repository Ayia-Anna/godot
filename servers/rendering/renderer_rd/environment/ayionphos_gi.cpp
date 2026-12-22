/**************************************************************************/
/*  ayionphos_gi.cpp                                                      */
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

#include "ayionphos_gi.h"

#include "ayionphos_gi_blue_noise.h"

#include "core/config/project_settings.h"
#include "servers/rendering/renderer_rd/effects/ss_effects.h"
#include "servers/rendering/renderer_rd/environment/gi.h"
#include "servers/rendering/renderer_rd/storage_rd/material_storage.h"
#include "servers/rendering/renderer_rd/storage_rd/texture_storage.h"
#include "servers/rendering/renderer_rd/uniform_set_cache_rd.h"
#ifdef DEBUG_ENABLED
#include "core/object/callable_mp.h"
#include "core/os/os.h"
#include "servers/rendering/rendering_server_globals.h"
#include "servers/rendering/storage/utilities.h"
#endif

using namespace RendererRD;

#ifdef DEBUG_ENABLED
static bool _ayionphos_ray_stats_enabled() {
	static int cached = -1;
	if (cached < 0) {
		cached = (OS::get_singleton() && OS::get_singleton()->get_cmdline_user_args().find("--ay-ray-stats") != nullptr) ? 1 : 0;
	}
	return cached == 1;
}

static bool _ayionphos_gi_profile_enabled() {
	static int cached = -1;
	if (cached < 0) {
		cached = (OS::get_singleton() && OS::get_singleton()->get_cmdline_user_args().find("--ay-gi-profile") != nullptr) ? 1 : 0;
	}
	return cached == 1;
}

static String _ayionphos_effective_mode_name(bool p_has_baked, bool p_has_live) {
	if (p_has_baked && p_has_live) {
		return "hybrid";
	}
	if (p_has_baked) {
		return "baked";
	}
	if (p_has_live) {
		return "live";
	}
	return "screen";
}

static void _ayionphos_bind_ray_stats(RD::ComputeListID p_list, RID p_shader, RID p_buffer) {
	if (_ayionphos_ray_stats_enabled() && p_buffer.is_valid()) {
		RD::Uniform stats(RD::UNIFORM_TYPE_STORAGE_BUFFER, 0, { p_buffer });
		RID set = UniformSetCacheRD::get_singleton()->get_cache(p_shader, 2, stats);
		RD::get_singleton()->compute_list_bind_uniform_set(p_list, set, 2);
	}
}

static void _ayionphos_ray_stats_result(const Vector<uint8_t> &p_bytes, const String &p_kind, const String &p_mode, int64_t p_frame, Vector2i p_size) {
	if (p_bytes.size() != int(AyionphosGI::RenderBuffersAyionphosGI::RAY_STATS_UINTS * sizeof(uint32_t))) {
		WARN_PRINT("AyionphosGI ray stats: incomplete asynchronous readback.");
		return;
	}
	uint32_t v[AyionphosGI::RenderBuffersAyionphosGI::RAY_STATS_UINTS] = {};
	memcpy(v, p_bytes.ptr(), sizeof(v));

	const uint32_t screen_valid = v[0];
	const uint32_t screen_hit = v[1];
	const uint32_t screen_sky = v[2];
	const uint32_t baked_dispatched = v[3];
	const uint32_t baked_hit = v[4];
	const uint32_t dynamic_hit = v[5];
	const uint32_t baked_rc_hit = v[6];
	const uint32_t baked_sky = v[7];
	const uint32_t handed_live = v[8];
	const uint32_t baked_rc_attempt = v[9];
	const uint32_t baked_rc_success = v[10];
	const uint32_t baked_timeout = v[11];
	const uint32_t baked_empty = v[12];
	const uint32_t baked_fine = v[13];
	const uint32_t live_dispatched = v[14];
	const uint32_t live_hit = v[15];
	const uint32_t live_rc_hit = v[16];
	const uint32_t live_sky = v[17];
	const uint32_t live_rc_attempt = v[18];
	const uint32_t live_rc_success = v[19];
	const uint32_t live_timeout = v[20];
	const uint32_t live_steps = v[21];
	const uint32_t queued = v[24];
	const uint32_t max_rays = v[25];
	const uint32_t overflow = (queued > max_rays) ? (queued - max_rays) : 0u;
	const uint32_t queued2 = v[28];
	const uint32_t max_rays2 = v[29];
	const uint32_t overflow2 = (queued2 > max_rays2) ? (queued2 - max_rays2) : 0u;

	const uint32_t rc_hit = baked_rc_hit + live_rc_hit;
	const uint32_t sky = screen_sky + baked_sky + live_sky;
	const uint32_t timeout = baked_timeout + live_timeout;
	const uint32_t rc_attempt = baked_rc_attempt + live_rc_attempt;
	const uint32_t rc_success = baked_rc_success + live_rc_success;

	const bool screen_ok = (screen_valid == screen_hit + screen_sky + queued);
	const bool baked_ok = (baked_dispatched == baked_hit + dynamic_hit + baked_rc_hit + baked_sky + handed_live);
	const bool live_ok = (live_dispatched == live_hit + live_rc_hit + live_sky);
	const uint32_t dispatched_q1 = MIN(queued, max_rays);
	bool queue_ok = true;
	if (p_mode == "baked") {
		queue_ok = (baked_dispatched == dispatched_q1) && (live_dispatched == 0u);
	} else if (p_mode == "live") {
		queue_ok = (live_dispatched == dispatched_q1) && (baked_dispatched == 0u);
	} else if (p_mode == "hybrid") {
		const uint32_t dispatched_q2 = MIN(queued2, max_rays2);
		queue_ok = (baked_dispatched == dispatched_q1) && (live_dispatched == dispatched_q2) && (handed_live == queued2);
	} else {
		queue_ok = (queued == 0u) && (baked_dispatched == 0u) && (live_dispatched == 0u);
	}
	const int conserved = (screen_ok && baked_ok && live_ok && queue_ok) ? 1 : 0;

	print_line(vformat(
			"AY_RAY_STATS kind=%s mode=%s frame=%d size=%dx%d screen_valid=%d screen_hit=%d queued=%d overflow=%d baked_hit=%d dynamic_hit=%d handed_live=%d queued2=%d overflow2=%d live_hit=%d rc_hit=%d sky=%d timeout=%d rc_attempt=%d rc_success=%d empty_steps=%d fine_steps=%d live_steps=%d conserved=%d",
			p_kind, p_mode, p_frame, p_size.x, p_size.y,
			screen_valid, screen_hit, queued, overflow,
			baked_hit, dynamic_hit, handed_live, queued2, overflow2,
			live_hit, rc_hit, sky, timeout,
			rc_attempt, rc_success, baked_empty, baked_fine, live_steps, conserved));
}

static void _ayionphos_rc_stats_rays_result(const Vector<uint8_t> &p_bytes, const String &p_mode, int64_t p_frame) {
	if (p_bytes.size() != int(AyionphosGIRadianceCache::RC_STATS_UINTS * sizeof(uint32_t))) {
		return;
	}
	uint32_t v[AyionphosGIRadianceCache::RC_STATS_UINTS] = {};
	memcpy(v, p_bytes.ptr(), sizeof(v));
	const uint32_t live_written = v[0];
	const uint32_t live_hit = v[1];
	const uint32_t baked_tested = v[2];
	const uint32_t baked_hit = v[3];
	const uint32_t hybrid_overwrote_live = v[4];
	const uint32_t baked_sky = v[5];
	const uint32_t live_sky = v[6];
	const uint32_t scheduled = v[7];
	if (p_mode == "hybrid") {
		print_line(vformat("AY_RC_ORIGIN frame=%d mixed=%d deferred=%d mismatch=%d max_um=%d", p_frame, v[8], v[9], v[10], v[11]));
	}
	const double overwrite_pct = (live_written > 0u) ? (100.0 * double(hybrid_overwrote_live) / double(live_written)) : 0.0;
	print_line(vformat(
			"AY_RC_STATS_RAYS mode=%s frame=%d scheduled=%d live_written=%d live_hit=%d live_sky=%d baked_tested=%d baked_hit=%d baked_sky=%d hybrid_overwrote_live=%d overwrite_pct=%.2f",
			p_mode, p_frame, scheduled, live_written, live_hit, live_sky, baked_tested, baked_hit, baked_sky, hybrid_overwrote_live, overwrite_pct));
}

static void _ayionphos_rc_stats_age_result(const Vector<uint8_t> &p_bytes, int64_t p_frame, int64_t p_rc_frame) {
	const uint32_t expected = AyionphosGIRadianceCache::POOL_SIZE * sizeof(AyionphosGIRadianceCache::ProbeMetaGPU);
	if (uint32_t(p_bytes.size()) != expected) {
		return;
	}
	const AyionphosGIRadianceCache::ProbeMetaGPU *meta = reinterpret_cast<const AyionphosGIRadianceCache::ProbeMetaGPU *>(p_bytes.ptr());
	uint32_t active = 0;
	uint32_t clip_counts[AyionphosGIRadianceCache::CLIPMAPS] = {};
	uint32_t untraced = 0;
	LocalVector<uint32_t> ages;
	ages.reserve(AyionphosGIRadianceCache::POOL_SIZE);
	uint64_t age_sum = 0;
	uint32_t age_max = 0;
	for (uint32_t i = 0; i < AyionphosGIRadianceCache::POOL_SIZE; i++) {
		int32_t clip = meta[i].world_cell_clip[3];
		if (clip < 0) {
			continue;
		}
		active++;
		if (uint32_t(clip) < AyionphosGIRadianceCache::CLIPMAPS) {
			clip_counts[clip]++;
		}
		if (meta[i].state[3] == 0u) {
			untraced++;
			continue;
		}
		uint32_t last_traced = meta[i].state[1];
		uint32_t age = (uint32_t(p_rc_frame) >= last_traced) ? (uint32_t(p_rc_frame) - last_traced) : 0u;
		ages.push_back(age);
		age_sum += age;
		age_max = MAX(age_max, age);
	}
	uint32_t age_p50 = 0;
	uint32_t age_p95 = 0;
	double age_mean = 0.0;
	if (!ages.is_empty()) {
		ages.sort();
		age_p50 = ages[ages.size() / 2];
		age_p95 = ages[MIN(uint32_t((uint64_t(ages.size()) * 95u) / 100u), ages.size() - 1u)];
		age_mean = double(age_sum) / double(ages.size());
	}
	print_line(vformat(
			"AY_RC_STATS_AGE frame=%d rc_frame=%d active=%d c0=%d c1=%d c2=%d untraced=%d age_p50=%d age_p95=%d age_max=%d age_mean=%.2f",
			p_frame, p_rc_frame, active, clip_counts[0], clip_counts[1], clip_counts[2], untraced, age_p50, age_p95, age_max, age_mean));
}

static void _ayionphos_log_gpu_profile(int64_t p_frame) {
	const uint32_t count = RSG::utilities->get_captured_timestamps_count();
	if (count < 2u) {
		return;
	}
	String out;
	double total_ms = 0.0;
	for (uint32_t i = 0; i + 1u < count; i++) {
		String name = RSG::utilities->get_captured_timestamp_name(i);
		if (!name.begins_with("AyionphosGI ") || name == "AyionphosGI End") {
			continue;
		}
		uint64_t t0 = RSG::utilities->get_captured_timestamp_gpu_time(i);
		uint64_t t1 = RSG::utilities->get_captured_timestamp_gpu_time(i + 1u);
		double ms = (t1 >= t0) ? (double(t1 - t0) / 1000000.0) : 0.0;
		total_ms += ms;
		String key = name.substr(12).to_lower().replace(" ", "_").replace("-", "_");
		out += vformat(" %s=%.3f", key, ms);
	}
	if (!out.is_empty()) {
		print_line(vformat("AY_GI_PROFILE frame=%d total_gpu_ms=%.3f%s", p_frame, total_ms, out));
	}
}

// Timestamps cannot be written inside a compute list. Only split lists while
// explicitly profiling (--ay-gi-profile), since splitting pass boundaries can affect timings.
static void _ayionphos_profile_stage(RD::ComputeListID &r_list, const char *p_name) {
	if (_ayionphos_gi_profile_enabled() && RSG::utilities->capturing_timestamps) {
		RD::get_singleton()->compute_list_end();
		RENDER_TIMESTAMP(p_name);
		r_list = RD::get_singleton()->compute_list_begin();
	}
}
static void _ayionphos_profile_mark(const char *p_name) {
	if (_ayionphos_gi_profile_enabled() && RSG::utilities->capturing_timestamps) {
		RENDER_TIMESTAMP(p_name);
	}
}
#define AYIONPHOS_PROFILE_STAGE(m_name) _ayionphos_profile_stage(cl, m_name)
#define AYIONPHOS_PROFILE_MARK(m_name) _ayionphos_profile_mark(m_name)
#else
#define AYIONPHOS_PROFILE_STAGE(m_name)
#define AYIONPHOS_PROFILE_MARK(m_name)
#endif

static _FORCE_INLINE_ RID _create_tex_2d(RD::DataFormat p_format, uint32_t p_width, uint32_t p_height, uint32_t p_mipmaps = 1) {
	RD::TextureFormat tf;
	tf.format = p_format;
	tf.width = MAX(p_width, 1u);
	tf.height = MAX(p_height, 1u);
	tf.mipmaps = MAX(p_mipmaps, 1u);
	tf.usage_bits = RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_STORAGE_BIT;
	return RD::get_singleton()->texture_create(tf, RD::TextureView());
}

static _FORCE_INLINE_ void _free_rid(RID &r_rid) {
	if (r_rid.is_valid()) {
		RD::get_singleton()->free_rid(r_rid);
		r_rid = RID();
	}
}

static _FORCE_INLINE_ void _add_uniform(LocalVector<RD::Uniform> &r_uniforms, RD::UniformType p_type, uint32_t p_binding, RID p_id) {
	RD::Uniform u;
	u.uniform_type = p_type;
	u.binding = p_binding;
	u.append_id(p_id);
	r_uniforms.push_back(u);
}

AyionphosGI::QualityConfig AyionphosGI::_get_quality_config(RSE::EnvironmentAyionphosGIQuality p_quality) {
	QualityConfig cfg;
	switch (p_quality) {
		case RSE::ENV_AYIONPHOS_GI_QUALITY_WEB_LOW: {
			cfg.probe_downsample_factor = 16;
			cfg.probe_trace_res = 6;
			cfg.srao_slices = 2;
			cfg.srao_steps = 4;
			cfg.hiz_iterations = 24;
			cfg.filter_passes = 1;
			cfg.rc_max_updates = 128;
			cfg.half_res_integrate = true;
		} break;
		case RSE::ENV_AYIONPHOS_GI_QUALITY_WEB_MEDIUM: {
			cfg.probe_downsample_factor = 16;
			cfg.probe_trace_res = 8;
			cfg.srao_slices = 2;
			cfg.srao_steps = 5;
			cfg.hiz_iterations = 32;
			cfg.filter_passes = 2;
			cfg.rc_max_updates = 256;
			cfg.half_res_integrate = false;
		} break;
		case RSE::ENV_AYIONPHOS_GI_QUALITY_HIGH: {
			cfg.probe_downsample_factor = 12;
			cfg.probe_trace_res = 8;
			cfg.srao_slices = 3;
			cfg.srao_steps = 5;
			cfg.hiz_iterations = 36;
			cfg.filter_passes = 2;
			cfg.rc_max_updates = 384;
			cfg.half_res_integrate = false;
		} break;
		case RSE::ENV_AYIONPHOS_GI_QUALITY_EPIC:
		default: {
			cfg.probe_downsample_factor = 8;
			cfg.probe_trace_res = 8;
			cfg.srao_slices = 3;
			cfg.srao_steps = 6;
			cfg.hiz_iterations = 44;
			cfg.filter_passes = 2;
			cfg.rc_max_updates = 512;
			cfg.half_res_integrate = false;
		} break;
	}
	return cfg;
}

void AyionphosGI::RenderBuffersAyionphosGI::free_data() {
	for (uint32_t i = 0; i < MAX_HIZ_MIPS; i++) {
		_free_rid(hiz_mip_views[i]);
	}
	_free_rid(hiz_texture);
	_free_rid(short_range_ao_tex);
	_free_rid(short_range_gi_tex);

	for (uint32_t i = 0; i < 2; i++) {
		_free_rid(probe_depth_tex[i]);
		_free_rid(probe_world_pos_tex[i]);
		_free_rid(probe_radiance_tex[i]);
		_free_rid(diffuse_history_tex[i]);
		_free_rid(specular_history_tex[i]);
		_free_rid(prev_depth_tex[i]);
	}

	_free_rid(probe_normal_tex);
	_free_rid(probe_filter_temp_tex);
	_free_rid(probe_sh_r_tex);
	_free_rid(probe_sh_g_tex);
	_free_rid(probe_sh_b_tex);
	_free_rid(probe_octa_border_tex);

	_free_rid(sis_ray_info_tex);
	_free_rid(trace_radiance_tex);
	_free_rid(trace_hit_tex);
	_free_rid(gather_hit_tex);

	_free_rid(raw_diffuse_tex);
	_free_rid(raw_specular_tex);
	free_glossy_buffers();

	_free_rid(adaptive_probe_buf);
	for (uint32_t i = 0; i < 4; i++) {
		_free_rid(compacted_count_buf[i]);
	}
	_free_rid(compacted_rays_buf);
	_free_rid(hybrid_miss_indices_buf);
#ifdef DEBUG_ENABLED
	_free_rid(ray_stats_diffuse);
	_free_rid(ray_stats_glossy);
#endif
	_free_rid(indirect_args_buf);
	_free_rid(frame_ubo);
	_free_rid(world_trace_ubo);
	rc_state.free_data();
	max_compacted_rays = 0;

	internal_size = Size2i();
	configured_quality = RSE::ENV_AYIONPHOS_GI_QUALITY_MAX;
	history_valid = false;
	prev_environment = RID();
	prev_baked_volume_rid = RID();
	prev_baked_volume_generation = 0;
	prev_mode = RSE::ENV_AYIONPHOS_GI_MODE_MAX;
	prev_use_radiance_cache = false;
	prev_live_world_rid = RID();
}

void AyionphosGI::RenderBuffersAyionphosGI::ensure_buffers(const Size2i &p_internal_size, RSE::EnvironmentAyionphosGIQuality p_quality, const QualityConfig &p_cfg) {
	if (internal_size == p_internal_size && configured_quality == p_quality && frame_ubo.is_valid()) {
		return;
	}

	free_data();

	internal_size = p_internal_size;
	configured_quality = p_quality;
	probe_downsample_factor = p_cfg.probe_downsample_factor;
	probe_trace_res = p_cfg.probe_trace_res;

	hiz_size = Size2i(MAX(internal_size.x / 2, 1), MAX(internal_size.y / 2, 1));
	srao_size = hiz_size;
	integrate_size = p_cfg.half_res_integrate ? hiz_size : internal_size;

	// Compute Hi-Z mip count (capped at MAX_HIZ_MIPS)
	uint32_t mips = 1;
	uint32_t mw = hiz_size.x;
	uint32_t mh = hiz_size.y;
	while ((mw > 1 || mh > 1) && mips < MAX_HIZ_MIPS) {
		mw = MAX(mw >> 1, 1u);
		mh = MAX(mh >> 1, 1u);
		mips++;
	}
	hiz_mip_count = mips;

	hiz_texture = _create_tex_2d(RD::DATA_FORMAT_R32G32_SFLOAT, hiz_size.x, hiz_size.y, hiz_mip_count);
	for (uint32_t m = 0; m < hiz_mip_count; m++) {
		hiz_mip_views[m] = RD::get_singleton()->texture_create_shared_from_slice(RD::TextureView(), hiz_texture, 0, m, 1, RD::TEXTURE_SLICE_2D);
	}

	short_range_ao_tex = _create_tex_2d(RD::DATA_FORMAT_R32_UINT, srao_size.x, srao_size.y);
	short_range_gi_tex = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, srao_size.x, srao_size.y);

	probe_grid_size = Size2i(
			(internal_size.x + int(probe_downsample_factor) - 1) / int(probe_downsample_factor),
			(internal_size.y + int(probe_downsample_factor) - 1) / int(probe_downsample_factor));
	uint32_t num_uniform = uint32_t(probe_grid_size.x * probe_grid_size.y);
	uint32_t adaptive_rows = MAX(uint32_t((probe_grid_size.y + 3) / 4), 4u);
	probe_atlas_size = Size2i(probe_grid_size.x, probe_grid_size.y + int(adaptive_rows));
	max_adaptive_probes = uint32_t(probe_atlas_size.x) * adaptive_rows;

	uint32_t trace_w = uint32_t(probe_atlas_size.x) * probe_trace_res;
	uint32_t trace_h = uint32_t(probe_atlas_size.y) * probe_trace_res;
	uint32_t border_res = probe_trace_res + 2;
	uint32_t border_w = uint32_t(probe_atlas_size.x) * border_res;
	uint32_t border_h = uint32_t(probe_atlas_size.y) * border_res;

	for (uint32_t i = 0; i < 2; i++) {
		probe_depth_tex[i] = _create_tex_2d(RD::DATA_FORMAT_R32_SFLOAT, probe_atlas_size.x, probe_atlas_size.y);
		probe_world_pos_tex[i] = _create_tex_2d(RD::DATA_FORMAT_R32G32B32A32_SFLOAT, probe_atlas_size.x, probe_atlas_size.y);
		probe_radiance_tex[i] = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, trace_w, trace_h);

		diffuse_history_tex[i] = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, internal_size.x, internal_size.y);
		specular_history_tex[i] = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, internal_size.x, internal_size.y);
		prev_depth_tex[i] = _create_tex_2d(RD::DATA_FORMAT_R32_SFLOAT, internal_size.x, internal_size.y);
	}

	probe_normal_tex = _create_tex_2d(RD::DATA_FORMAT_R8G8_UNORM, probe_atlas_size.x, probe_atlas_size.y);
	probe_filter_temp_tex = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, trace_w, trace_h);
	probe_sh_r_tex = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, probe_atlas_size.x, probe_atlas_size.y);
	probe_sh_g_tex = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, probe_atlas_size.x, probe_atlas_size.y);
	probe_sh_b_tex = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, probe_atlas_size.x, probe_atlas_size.y);
	probe_octa_border_tex = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, border_w, border_h);

	sis_ray_info_tex = _create_tex_2d(RD::DATA_FORMAT_R32_UINT, trace_w, trace_h);
	trace_radiance_tex = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, trace_w, trace_h);
	trace_hit_tex = _create_tex_2d(RD::DATA_FORMAT_R32_UINT, trace_w, trace_h);
	gather_hit_tex = _create_tex_2d(RD::DATA_FORMAT_R32_UINT, trace_w, trace_h);

	raw_diffuse_tex = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, integrate_size.x, integrate_size.y);
	raw_specular_tex = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, integrate_size.x, integrate_size.y);
	glossy_unused_frames = 0;

	uint32_t adaptive_uints = 1u + max_adaptive_probes + num_uniform * (1u + MAX_ADAPTIVE_PER_TILE);
	adaptive_probe_buf = RD::get_singleton()->storage_buffer_create(adaptive_uints * sizeof(uint32_t));
	uint32_t probe_rays = (num_uniform + max_adaptive_probes) * probe_trace_res * probe_trace_res;
	max_compacted_rays = probe_rays;
#ifdef DEBUG_ENABLED
	if (_ayionphos_ray_stats_enabled()) {
		ray_stats_diffuse = RD::get_singleton()->storage_buffer_create(RAY_STATS_UINTS * sizeof(uint32_t));
		ray_stats_glossy = RD::get_singleton()->storage_buffer_create(RAY_STATS_UINTS * sizeof(uint32_t));
	}
#endif
	for (uint32_t i = 0; i < 4; i++) {
		compacted_count_buf[i] = RD::get_singleton()->storage_buffer_create(4u * sizeof(uint32_t));
	}
	// Each AyCompactedRay is 3 x vec4 = 48 bytes
	compacted_rays_buf = RD::get_singleton()->storage_buffer_create(max_compacted_rays * 48u);
	indirect_args_buf = RD::get_singleton()->storage_buffer_create(16u * sizeof(uint32_t), Vector<uint8_t>(), RD::STORAGE_BUFFER_USAGE_DISPATCH_INDIRECT);
	frame_ubo = RD::get_singleton()->uniform_buffer_create(sizeof(FrameUBO));
	world_trace_ubo = RD::get_singleton()->uniform_buffer_create(sizeof(WorldTraceUBO));

	history_valid = false;
	frame_index = 0;
	ping_pong = 0;
}

void AyionphosGI::RenderBuffersAyionphosGI::ensure_glossy_buffers() {
	glossy_unused_frames = 0;
	if (!glossy_trace_radiance_tex.is_valid()) {
		glossy_trace_radiance_tex = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, hiz_size.x, hiz_size.y);
		glossy_trace_hit_tex = _create_tex_2d(RD::DATA_FORMAT_R32_UINT, hiz_size.x, hiz_size.y);
		glossy_ray_dir_pdf_tex = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, hiz_size.x, hiz_size.y);
		resolved_specular_tex = _create_tex_2d(RD::DATA_FORMAT_R16G16B16A16_SFLOAT, integrate_size.x, integrate_size.y);
		refl_hit_dist_tex = _create_tex_2d(RD::DATA_FORMAT_R32_SFLOAT, integrate_size.x, integrate_size.y);
	}
	uint32_t glossy_rays = uint32_t(hiz_size.x) * uint32_t(hiz_size.y);
	if (glossy_rays > max_compacted_rays) {
		max_compacted_rays = glossy_rays;
		_free_rid(compacted_rays_buf);
		compacted_rays_buf = RD::get_singleton()->storage_buffer_create(max_compacted_rays * 48u);
		if (hybrid_miss_indices_buf.is_valid()) {
			_free_rid(hybrid_miss_indices_buf);
			hybrid_miss_indices_buf = RD::get_singleton()->storage_buffer_create(max_compacted_rays * sizeof(uint32_t));
		}
	}
}

void AyionphosGI::RenderBuffersAyionphosGI::free_glossy_buffers() {
	_free_rid(glossy_trace_radiance_tex);
	_free_rid(glossy_trace_hit_tex);
	_free_rid(glossy_ray_dir_pdf_tex);
	_free_rid(resolved_specular_tex);
	_free_rid(refl_hit_dist_tex);
	glossy_unused_frames = 0;
}

void AyionphosGI::RenderBuffersAyionphosGI::ensure_hybrid_miss_buffer() {
	if (!hybrid_miss_indices_buf.is_valid() && max_compacted_rays > 0u) {
		hybrid_miss_indices_buf = RD::get_singleton()->storage_buffer_create(max_compacted_rays * sizeof(uint32_t));
	}
}

bool AyionphosGI::is_supported() {
	// The temporal denoiser writes two histories, two outputs and current depth.
	return RD::get_singleton() && RD::get_singleton()->limit_get(RD::LIMIT_MAX_STORAGE_IMAGES_PER_SHADER_STAGE) >= 5;
}

void AyionphosGI::init(SkyRD *p_sky) {
	sky = p_sky;
	bool use_octarr = sky && sky->sky_use_octmap_array;
	world_live.init(use_octarr);
	world_baked.init(use_octarr);
#ifdef DEBUG_ENABLED
	radiance_cache.init(_ayionphos_ray_stats_enabled());
#else
	radiance_cache.init(false);
#endif
	quality = RSE::EnvironmentAyionphosGIQuality(CLAMP(int(GLOBAL_GET("rendering/global_illumination/ayionphos_gi/quality")), 0, RSE::ENV_AYIONPHOS_GI_QUALITY_MAX - 1));
	debug_mode = RSE::EnvironmentAyionphosGIDebugMode(CLAMP(int(GLOBAL_GET("rendering/global_illumination/ayionphos_gi/debug_mode")), 0, RSE::ENV_AYIONPHOS_GI_DEBUG_MAX - 1));
	// Register all embedded ShaderRD versions upfront so ShaderBakerExportPlugin bakes 100% of AyionphosGI
	// variants even during headless CLI exports (WebGPU still defers pipeline compilation until first use).
	if (is_supported()) {
		_ensure_initialized();
		world_live.ensure_initialized();
		world_baked.ensure_initialized();
		radiance_cache.ensure_initialized();
	}
}

void AyionphosGI::_ensure_initialized() {
	if (initialized) {
		return;
	}
	initialized = true;

	RD::SamplerState sp;
	sp.mag_filter = RD::SAMPLER_FILTER_NEAREST;
	sp.min_filter = RD::SAMPLER_FILTER_NEAREST;
	sp.mip_filter = RD::SAMPLER_FILTER_NEAREST;
	sp.repeat_u = RD::SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE;
	sp.repeat_v = RD::SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE;
	sp.repeat_w = RD::SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE;
	point_sampler = RD::get_singleton()->sampler_create(sp);

	RD::SamplerState sl;
	sl.mag_filter = RD::SAMPLER_FILTER_LINEAR;
	sl.min_filter = RD::SAMPLER_FILTER_LINEAR;
	sl.mip_filter = RD::SAMPLER_FILTER_NEAREST;
	sl.repeat_u = RD::SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE;
	sl.repeat_v = RD::SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE;
	sl.repeat_w = RD::SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE;
	linear_sampler = RD::get_singleton()->sampler_create(sl);

	RD::SamplerState slm = sl;
	slm.mip_filter = RD::SAMPLER_FILTER_LINEAR;
	linear_mipmap_sampler = RD::get_singleton()->sampler_create(slm);

	// 64x64x16 2-channel Spatiotemporal Blue Noise (STBN, Wolfe et al. 2022) — 128 KB VRAM
	{
		RD::TextureFormat tf;
		tf.texture_type = RD::TEXTURE_TYPE_3D;
		tf.format = RD::DATA_FORMAT_R8G8_UNORM;
		tf.width = AyionphosGIBlueNoise::WIDTH;
		tf.height = AyionphosGIBlueNoise::HEIGHT;
		tf.depth = AyionphosGIBlueNoise::DEPTH;
		tf.mipmaps = 1;
		tf.usage_bits = RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_CAN_UPDATE_BIT;

		Vector<uint8_t> bn_bytes;
		bn_bytes.resize(sizeof(AyionphosGIBlueNoise::DATA_RG8));
		memcpy(bn_bytes.ptrw(), AyionphosGIBlueNoise::DATA_RG8, sizeof(AyionphosGIBlueNoise::DATA_RG8));
		Vector<Vector<uint8_t>> bn_data;
		bn_data.push_back(bn_bytes);
		blue_noise_tex = RD::get_singleton()->texture_create(tf, RD::TextureView(), bn_data);
	}

	// 1. Hi-Z Downsample
	{
		Vector<String> modes;
		modes.push_back("\n#define MODE_MIP0\n");
		modes.push_back("\n#define MODE_MIP0\n#define MODE_ODD_WIDTH\n");
		modes.push_back("\n#define MODE_MIP0\n#define MODE_ODD_HEIGHT\n");
		modes.push_back("\n#define MODE_MIP0\n#define MODE_ODD_WIDTH\n#define MODE_ODD_HEIGHT\n");
		modes.push_back("\n");
		modes.push_back("\n#define MODE_ODD_WIDTH\n");
		modes.push_back("\n#define MODE_ODD_HEIGHT\n");
		modes.push_back("\n#define MODE_ODD_WIDTH\n#define MODE_ODD_HEIGHT\n");
		shaders.hiz.initialize(modes);
		shaders.hiz_version = shaders.hiz.version_create();
		for (int i = 0; i < HIZ_MODE_MAX; i++) {
			shaders.hiz_pipelines[i] = RD::get_singleton()->compute_pipeline_create(shaders.hiz.version_get_shader(shaders.hiz_version, i));
		}
	}

	// 2. Short-Range Bent Normal + AO + GI
	{
		Vector<String> modes;
		modes.push_back("");
		shaders.srao.initialize(modes);
		shaders.srao_version = shaders.srao.version_create();
		shaders.srao_pipeline = RD::get_singleton()->compute_pipeline_create(shaders.srao.version_get_shader(shaders.srao_version, 0));
	}

	// 3. Probe Placement
	{
		Vector<String> modes;
		modes.push_back("\n#define MODE_UNIFORM\n");
		modes.push_back("\n#define MODE_ADAPTIVE\n");
		modes.push_back("\n#define MODE_SETUP_INDIRECT\n");
		shaders.placement.initialize(modes);
		shaders.placement_version = shaders.placement.version_create();
		for (int i = 0; i < PLACEMENT_MODE_MAX; i++) {
			shaders.placement_pipelines[i] = RD::get_singleton()->compute_pipeline_create(shaders.placement.version_get_shader(shaders.placement_version, i));
		}
	}

	// 3B. Structured Importance Sampling (World RC + History PDF -> Ray Subdivision)
	{
		String defines;
		if (sky && sky->sky_use_octmap_array) {
			defines += "\n#define USE_RADIANCE_OCTMAP_ARRAY\n";
		}
		Vector<String> modes;
		modes.push_back("");
		shaders.sis_generate.initialize(modes, defines);
		shaders.sis_generate_version = shaders.sis_generate.version_create();
		shaders.sis_generate_pipeline = RD::get_singleton()->compute_pipeline_create(shaders.sis_generate.version_get_shader(shaders.sis_generate_version, 0));
	}

	// 3C. Structured Importance Sampling Scatter Composite (Traced Rays -> Uniform Gather Octahedron)
	{
		Vector<String> modes;
		modes.push_back("");
		shaders.sis_composite.initialize(modes);
		shaders.sis_composite_version = shaders.sis_composite.version_create();
		shaders.sis_composite_pipeline = RD::get_singleton()->compute_pipeline_create(shaders.sis_composite.version_get_shader(shaders.sis_composite_version, 0));
	}

	// 4. Screen Trace (with Sky Octmap format define matching SkyRD)
	{
		String defines;
#ifdef DEBUG_ENABLED
		if (_ayionphos_ray_stats_enabled()) {
			defines += "\n#define AY_RAY_STATS\n";
		}
#endif
		if (sky && sky->sky_use_octmap_array) {
			defines += "\n#define USE_RADIANCE_OCTMAP_ARRAY\n";
		}
		Vector<String> modes;
		modes.push_back("");
		shaders.screen_trace.initialize(modes, defines);
		shaders.screen_trace_version = shaders.screen_trace.version_create();
		shaders.screen_trace_pipeline = RD::get_singleton()->compute_pipeline_create(shaders.screen_trace.version_get_shader(shaders.screen_trace_version, 0));
	}

	// 4B. Unhit Ray Compaction (Pure Shared Memory)
	{
		Vector<String> modes;
		modes.push_back("");
		modes.push_back("\n#define MODE_SETUP_WORLD_INDIRECT\n");
		shaders.compact.initialize(modes);
		shaders.compact_version = shaders.compact.version_create();
		for (int i = 0; i < COMPACT_MODE_MAX; i++) {
			shaders.compact_pipelines[i] = RD::get_singleton()->compute_pipeline_create(shaders.compact.version_get_shader(shaders.compact_version, i));
		}
	}

	// 4C. World Scene Trace (Tier 1 Live Clipmap SDF + 6-dir Aniso + Sky Fallback)
	{
		String defines;
#ifdef DEBUG_ENABLED
		if (_ayionphos_ray_stats_enabled()) {
			defines += "\n#define AY_RAY_STATS\n";
		}
#endif
		if (sky && sky->sky_use_octmap_array) {
			defines += "\n#define USE_RADIANCE_OCTMAP_ARRAY\n";
		}
		Vector<String> modes;
		modes.push_back("");
		modes.push_back("\n#define MODE_HYBRID_INDEXED\n");
		shaders.world_trace.initialize(modes, defines);
		shaders.world_trace_version = shaders.world_trace.version_create();
		for (int i = 0; i < WORLD_TRACE_MAX; i++) {
			shaders.world_trace_pipelines[i] = RD::get_singleton()->compute_pipeline_create(shaders.world_trace.version_get_shader(shaders.world_trace_version, i));
		}
	}

	// 4D. Tier 2 Semi-Baked Brick Trace (SEMI_BAKED final pass & HYBRID prepass)
	{
		String defines;
#ifdef DEBUG_ENABLED
		if (_ayionphos_ray_stats_enabled()) {
			defines += "\n#define AY_RAY_STATS\n";
		}
#endif
		if (sky && sky->sky_use_octmap_array) {
			defines += "\n#define USE_RADIANCE_OCTMAP_ARRAY\n";
		}
		Vector<String> modes;
		modes.push_back("");
		modes.push_back("\n#define MODE_HYBRID_PREPASS\n");
		shaders.baked_trace.initialize(modes, defines);
		shaders.baked_trace_version = shaders.baked_trace.version_create();
		for (int i = 0; i < BAKED_TRACE_MAX; i++) {
			shaders.baked_trace_pipelines[i] = RD::get_singleton()->compute_pipeline_create(shaders.baked_trace.version_get_shader(shaders.baked_trace_version, i));
		}
	}

	// 5. Probe Spatial & Temporal Filter
	{
		Vector<String> modes;
		modes.push_back("");
		shaders.probe_filter.initialize(modes);
		shaders.probe_filter_version = shaders.probe_filter.version_create();
		shaders.probe_filter_pipeline = RD::get_singleton()->compute_pipeline_create(shaders.probe_filter.version_get_shader(shaders.probe_filter_version, 0));
	}

	// 6. Probe Octa -> L1 SH + Border Wrap
	{
		Vector<String> modes;
		modes.push_back("");
		shaders.probe_to_sh.initialize(modes);
		shaders.probe_to_sh_version = shaders.probe_to_sh.version_create();
		shaders.probe_to_sh_pipeline = RD::get_singleton()->compute_pipeline_create(shaders.probe_to_sh.version_get_shader(shaders.probe_to_sh_version, 0));
	}

	// 7. Integrate
	{
		Vector<String> modes;
		modes.push_back("");
		shaders.integrate.initialize(modes);
		shaders.integrate_version = shaders.integrate.version_create();
		shaders.integrate_pipeline = RD::get_singleton()->compute_pipeline_create(shaders.integrate.version_get_shader(shaders.integrate_version, 0));
	}

	// 7B. Glossy Reflections Trace & Hybrid Compaction
	{
		String defines;
#ifdef DEBUG_ENABLED
		if (_ayionphos_ray_stats_enabled()) {
			defines += "\n#define AY_RAY_STATS\n";
		}
#endif
		if (sky && sky->sky_use_octmap_array) {
			defines += "\n#define USE_RADIANCE_OCTMAP_ARRAY\n";
		}
		Vector<String> modes;
		modes.push_back("");
		modes.push_back("\n#define MODE_COMPACT_HYBRID\n");
		shaders.glossy_trace.initialize(modes, defines);
		shaders.glossy_trace_version = shaders.glossy_trace.version_create();
		for (int i = 0; i < GLOSSY_TRACE_MAX; i++) {
			shaders.glossy_trace_pipelines[i] = RD::get_singleton()->compute_pipeline_create(shaders.glossy_trace.version_get_shader(shaders.glossy_trace_version, i));
		}
	}

	// 7C. Glossy Reflections Spatial BRDF/PDF Resolve & Combine
	{
		Vector<String> modes;
		modes.push_back("");
		shaders.glossy_resolve.initialize(modes);
		shaders.glossy_resolve_version = shaders.glossy_resolve.version_create();
		shaders.glossy_resolve_pipeline = RD::get_singleton()->compute_pipeline_create(shaders.glossy_resolve.version_get_shader(shaders.glossy_resolve_version, 0));
	}

	// 8. Temporal Denoise
	{
		Vector<String> modes;
		modes.push_back("");
		shaders.temporal.initialize(modes);
		shaders.temporal_version = shaders.temporal.version_create();
		shaders.temporal_pipeline = RD::get_singleton()->compute_pipeline_create(shaders.temporal.version_get_shader(shaders.temporal_version, 0));
	}
}

void AyionphosGI::free() {
	if (!initialized) {
		return;
	}
	initialized = false;

	_free_rid(point_sampler);
	_free_rid(linear_sampler);
	_free_rid(linear_mipmap_sampler);
	_free_rid(blue_noise_tex);

	world_live.free();
	world_baked.free();
	radiance_cache.free();

	shaders.hiz.version_free(shaders.hiz_version);
	shaders.srao.version_free(shaders.srao_version);
	shaders.placement.version_free(shaders.placement_version);
	shaders.sis_generate.version_free(shaders.sis_generate_version);
	shaders.sis_composite.version_free(shaders.sis_composite_version);
	shaders.screen_trace.version_free(shaders.screen_trace_version);
	shaders.compact.version_free(shaders.compact_version);
	shaders.world_trace.version_free(shaders.world_trace_version);
	shaders.baked_trace.version_free(shaders.baked_trace_version);
	shaders.probe_filter.version_free(shaders.probe_filter_version);
	shaders.probe_to_sh.version_free(shaders.probe_to_sh_version);
	shaders.integrate.version_free(shaders.integrate_version);
	shaders.glossy_trace.version_free(shaders.glossy_trace_version);
	shaders.glossy_resolve.version_free(shaders.glossy_resolve_version);
	shaders.temporal.version_free(shaders.temporal_version);
}

void AyionphosGI::set_quality(RSE::EnvironmentAyionphosGIQuality p_quality) {
	quality = RSE::EnvironmentAyionphosGIQuality(CLAMP(int(p_quality), 0, RSE::ENV_AYIONPHOS_GI_QUALITY_MAX - 1));
}

void AyionphosGI::set_debug_mode(RSE::EnvironmentAyionphosGIDebugMode p_mode) {
	debug_mode = RSE::EnvironmentAyionphosGIDebugMode(CLAMP(int(p_mode), 0, RSE::ENV_AYIONPHOS_GI_DEBUG_MAX - 1));
}

void AyionphosGI::process(
		Ref<RenderSceneBuffersRD> p_render_buffers,
		const RenderDataRD *p_render_data,
		Ref<GI::SDFGI> p_live_world,
		const RID *p_normal_roughness_slices,
		RID p_environment,
		uint32_t p_view_count,
		const Projection *p_projections,
		const Vector2 &p_taa_jitter,
		const Transform3D &p_cam_transform,
		float p_exposure_normalization,
		RSE::EnvironmentAyionphosGIMode p_mode,
		float p_energy,
		float p_bounce_feedback,
		float p_short_range_ao_strength,
		float p_short_range_gi_strength,
		float p_max_trace_distance,
		float p_sky_leaking,
		float p_max_roughness_glossy,
		bool p_use_radiance_cache,
		RID p_sky_rid,
		const Color &p_fallback_sky_color,
		float p_sky_energy) {
	ERR_FAIL_COND(p_render_buffers.is_null());
	_ensure_initialized();

	RD::get_singleton()->draw_command_begin_label("AyionphosGI");

	Size2i internal_size = p_render_buffers->get_internal_size();
	QualityConfig cfg = _get_quality_config(quality);

	// Ensure RenderBuffersGI ambient/reflection output textures exist at full internal resolution
	Ref<GI::RenderBuffersGI> rbgi = p_render_buffers->get_custom_data(RB_SCOPE_GI);
	if (rbgi.is_valid()) {
		if (rbgi->using_half_size_gi) {
			p_render_buffers->clear_context(RB_SCOPE_GI);
		}
		if (!p_render_buffers->has_texture(RB_SCOPE_GI, RB_TEX_AMBIENT)) {
			uint32_t usage_bits = RD::TEXTURE_USAGE_SAMPLING_BIT | RD::TEXTURE_USAGE_STORAGE_BIT;
			p_render_buffers->create_texture(RB_SCOPE_GI, RB_TEX_AMBIENT, RD::DATA_FORMAT_R16G16B16A16_SFLOAT, usage_bits, RD::TEXTURE_SAMPLES_1, internal_size);
			p_render_buffers->create_texture(RB_SCOPE_GI, RB_TEX_REFLECTION, RD::DATA_FORMAT_R16G16B16A16_SFLOAT, usage_bits, RD::TEXTURE_SAMPLES_1, internal_size);
			rbgi->using_half_size_gi = false;
		}
	}

	Ref<RenderBuffersAyionphosGI> rbay;
	if (!p_render_buffers->has_custom_data(RB_SCOPE_AYIONPHOS_GI)) {
		rbay.instantiate();
		p_render_buffers->set_custom_data(RB_SCOPE_AYIONPHOS_GI, rbay);
	} else {
		rbay = p_render_buffers->get_custom_data(RB_SCOPE_AYIONPHOS_GI);
	}

	rbay->ensure_buffers(internal_size, quality, cfg);
#ifdef DEBUG_ENABLED
	const bool gi_profile_enabled = _ayionphos_gi_profile_enabled();
	if (gi_profile_enabled) {
		RSG::utilities->capturing_timestamps = true;
		if (rbay->frame_index > 0u && (rbay->frame_index % 31u == 0u)) {
			_ayionphos_log_gpu_profile(int64_t(rbay->frame_index));
		}
	}
	// A period coprime to the 16-frame jitter cycle samples every jitter phase.
	const bool ray_stats_sample = _ayionphos_ray_stats_enabled() && (rbay->frame_index % 31u == 0u);
	if (ray_stats_sample) {
		RD::get_singleton()->buffer_clear(rbay->ray_stats_diffuse, 0, RenderBuffersAyionphosGI::RAY_STATS_UINTS * sizeof(uint32_t));
		RD::get_singleton()->buffer_clear(rbay->ray_stats_glossy, 0, RenderBuffersAyionphosGI::RAY_STATS_UINTS * sizeof(uint32_t));
	}
#endif

	uint32_t curr = rbay->ping_pong;
	uint32_t prev = 1u - curr;

	// Resolve sky radiance texture if available
	SkyRD::Sky *sky_ptr = (sky && p_sky_rid.is_valid()) ? sky->sky_owner.get_or_null(p_sky_rid) : nullptr;
	bool has_sky_radiance = sky_ptr && sky_ptr->radiance.is_valid();
	RID sky_tex = has_sky_radiance ? sky_ptr->radiance : RendererRD::TextureStorage::get_singleton()->texture_rd_get_default((sky && sky->sky_use_octmap_array) ? RendererRD::TextureStorage::DEFAULT_RD_TEXTURE_2D_ARRAY_BLACK : RendererRD::TextureStorage::DEFAULT_RD_TEXTURE_BLACK);

	// Detect camera teleport or large angle jump for screen-space history. World probes are
	// indexed by position, so rotating in place does not invalidate their lighting.
	bool reset_history = !rbay->history_valid;
	bool reset_world_cache = reset_history;
	if (!reset_history) {
		float cam_move = p_cam_transform.origin.distance_to(rbay->prev_cam_transform.origin);
		Vector3 curr_fwd = -p_cam_transform.basis.get_column(2).normalized();
		Vector3 prev_fwd = -rbay->prev_cam_transform.basis.get_column(2).normalized();
		reset_world_cache = cam_move > 5.0f;
		if (reset_world_cache || curr_fwd.dot(prev_fwd) < 0.25f) {
			reset_history = true;
		}
	}

	// Tier 1 (Live Clipmap) + Tier 2 (Semi-Baked Sparse Bricks) + World Radiance Cache preparation
	AyionphosGIWorldBaked::BakedVolume *active_baked = (p_mode == RSE::ENV_AYIONPHOS_GI_MODE_SEMI_BAKED || p_mode == RSE::ENV_AYIONPHOS_GI_MODE_HYBRID) ? world_baked.select_active_volume(p_cam_transform.origin) : nullptr;
	bool has_baked_world = (active_baked != nullptr);
	bool has_live_world = p_live_world.is_valid() && !p_live_world->cascades.is_empty() && (p_mode == RSE::ENV_AYIONPHOS_GI_MODE_LIVE || p_mode == RSE::ENV_AYIONPHOS_GI_MODE_HYBRID);
	bool has_any_world = has_live_world || has_baked_world;
	bool use_radiance_cache = has_any_world && p_use_radiance_cache;

	RID curr_baked_rid = has_baked_world ? active_baked->self_rid : RID();
	uint32_t curr_baked_gen = has_baked_world ? active_baked->data_generation : 0u;
	RID curr_live_rid = has_live_world ? p_live_world->cascades[0].sdf_tex : RID();
	if (rbay->history_valid) {
		const bool scene_changed = (p_environment != rbay->prev_environment) ||
				(curr_baked_rid != rbay->prev_baked_volume_rid) ||
				(curr_baked_gen != rbay->prev_baked_volume_generation);
		const bool world_backend_changed = (p_mode != rbay->prev_mode) ||
				(curr_live_rid != rbay->prev_live_world_rid) ||
				(!rbay->prev_use_radiance_cache && use_radiance_cache);
		if (scene_changed) {
			reset_world_cache = true;
			reset_history = true;
		} else if (world_backend_changed) {
			reset_world_cache = true;
		}
	}
	float prev_exp_ratio = (rbay->prev_exposure_normalization > 1e-6f) ? CLAMP(p_exposure_normalization / rbay->prev_exposure_normalization, 0.1f, 10.0f) : 1.0f;

	AYIONPHOS_PROFILE_MARK("AyionphosGI RC Prepare");
	if (has_baked_world) {
		active_baked->refresh_dynamic_bounds();
	}
	const bool rc_dyn_dirty = has_baked_world && active_baked->dyn_dirty_frames_left > 0u;
	uint32_t rc_budget = (reset_history || rbay->rc_state.rc_frame_index < 4u || rc_dyn_dirty) ? AyionphosGIRadianceCache::MAX_UPDATES_PER_FRAME : cfg.rc_max_updates;
	radiance_cache.prepare_frame(
			rbay->rc_state,
			p_cam_transform.origin,
			use_radiance_cache,
			reset_world_cache,
			reset_world_cache ? 1.0f : prev_exp_ratio,
			rc_budget,
			rc_dyn_dirty,
			rc_dyn_dirty ? active_baked->dirty_dyn_world_aabb : AABB(),
			has_baked_world ? active_baked->dynamic_epoch : 0u);
#ifdef DEBUG_ENABLED
	if (ray_stats_sample && rbay->rc_state.rc_stats_buf.is_valid()) {
		RD::get_singleton()->buffer_clear(rbay->rc_state.rc_stats_buf, 0, AyionphosGIRadianceCache::RC_STATS_UINTS * sizeof(uint32_t));
	}
#endif

	if (has_baked_world) {
		AYIONPHOS_PROFILE_MARK("AyionphosGI Baked Relight");
		world_baked.update_direct_light(
				active_baked,
				p_render_data,
				rbay->rc_state.ubo,
				rbay->rc_state.indirection_buf,
				rbay->rc_state.probe_meta_buf,
				rbay->rc_state.radiance_atlas,
				sky_tex,
				has_sky_radiance,
				linear_sampler,
				linear_mipmap_sampler,
				p_fallback_sky_color,
				p_sky_energy,
				p_exposure_normalization,
				p_bounce_feedback,
				rbay->frame_index);
	}

	if (has_live_world) {
		AYIONPHOS_PROFILE_MARK("AyionphosGI Live Relight");
		world_live.update_direct_light(
				p_live_world,
				p_render_data,
				rbay->rc_state.ubo,
				rbay->rc_state.indirection_buf,
				rbay->rc_state.radiance_atlas,
				sky_tex,
				has_sky_radiance,
				linear_sampler,
				linear_mipmap_sampler,
				point_sampler,
				p_fallback_sky_color,
				p_sky_energy,
				p_exposure_normalization,
				p_bounce_feedback,
				rbay->frame_index);

		WorldTraceUBO wt_ubo = {};
		uint32_t cascade_count = MIN(uint32_t(p_live_world->cascades.size()), AyionphosGIWorldLive::MAX_CASCADES);
		for (uint32_t c = 0; c < AyionphosGIWorldLive::MAX_CASCADES; c++) {
			uint32_t src = MIN(c, cascade_count - 1);
			const GI::SDFGI::Cascade &cas = p_live_world->cascades[src];
			Vector3 pos = Vector3((Vector3i(1, 1, 1) * -int32_t(p_live_world->cascade_size >> 1) + cas.position)) * cas.cell_size;
			wt_ubo.cascade_offset_tocell[c][0] = pos.x;
			wt_ubo.cascade_offset_tocell[c][1] = pos.y;
			wt_ubo.cascade_offset_tocell[c][2] = pos.z;
			wt_ubo.cascade_offset_tocell[c][3] = 1.0f / cas.cell_size;
		}
		wt_ubo.cascade_count = cascade_count;
		wt_ubo.grid_size = float(p_live_world->cascade_size);
		wt_ubo.y_mult = p_live_world->y_mult;
		wt_ubo.max_steps = (quality == RSE::ENV_AYIONPHOS_GI_QUALITY_WEB_LOW) ? 36.0f : 56.0f;
		RD::get_singleton()->buffer_update(rbay->world_trace_ubo, 0, sizeof(WorldTraceUBO), &wt_ubo);
	}

	// Process each view (mono = 1, stereo = 2)
	UniformSetCacheRD *usc = UniformSetCacheRD::get_singleton();
	for (uint32_t v = 0; v < p_view_count; v++) {
		RID depth_tex = p_render_buffers->get_depth_texture(v);
		RID normal_roughness_tex = p_normal_roughness_slices[v];
		RID ambient_out = p_render_buffers->get_texture_slice(RB_SCOPE_GI, RB_TEX_AMBIENT, v, 0);
		RID reflection_out = p_render_buffers->get_texture_slice(RB_SCOPE_GI, RB_TEX_REFLECTION, v, 0);

		RID prev_color_tex;
		if (p_render_buffers->has_texture(RB_SCOPE_SSLF, RB_LAST_FRAME)) {
			prev_color_tex = (p_view_count == 1) ? p_render_buffers->get_texture(RB_SCOPE_SSLF, RB_LAST_FRAME) : p_render_buffers->get_texture_slice(RB_SCOPE_SSLF, RB_LAST_FRAME, v, 0);
		} else {
			prev_color_tex = RendererRD::TextureStorage::get_singleton()->texture_rd_get_default(RendererRD::TextureStorage::DEFAULT_RD_TEXTURE_BLACK);
		}

		// Build Reverse-Z + TAA-jitter-matched projection so reconstructed world_pos & reprojection never wobble under TAA
		Projection correction;
		correction.set_depth_correction(true);
		correction.add_jitter_offset(p_taa_jitter);
		Projection proj = correction * p_projections[v];
		Projection inv_proj = proj.inverse();
		Transform3D world_to_view_xform = p_cam_transform.affine_inverse();
		Projection world_to_clip = proj * Projection(world_to_view_xform);
		Projection prev_world_to_clip = reset_history ? world_to_clip : rbay->prev_world_to_clip[v];

		FrameUBO ubo = {};
		MaterialStorage::store_transform(p_cam_transform, ubo.view_to_world);
		MaterialStorage::store_transform(world_to_view_xform, ubo.world_to_view);
		MaterialStorage::store_camera(inv_proj, ubo.inv_projection);
		MaterialStorage::store_camera(proj, ubo.projection);
		MaterialStorage::store_camera(world_to_clip, ubo.world_to_clip);
		MaterialStorage::store_camera(prev_world_to_clip, ubo.prev_world_to_clip);

		ubo.camera_position[0] = p_cam_transform.origin.x;
		ubo.camera_position[1] = p_cam_transform.origin.y;
		ubo.camera_position[2] = p_cam_transform.origin.z;
		ubo.camera_position[3] = p_exposure_normalization;

		ubo.prev_camera_position[0] = rbay->prev_cam_transform.origin.x;
		ubo.prev_camera_position[1] = rbay->prev_cam_transform.origin.y;
		ubo.prev_camera_position[2] = rbay->prev_cam_transform.origin.z;
		ubo.prev_camera_position[3] = reset_history ? 1.0f : prev_exp_ratio;

		ubo.sky_color_energy[0] = p_fallback_sky_color.r;
		ubo.sky_color_energy[1] = p_fallback_sky_color.g;
		ubo.sky_color_energy[2] = p_fallback_sky_color.b;
		ubo.sky_color_energy[3] = p_sky_energy * p_exposure_normalization;

		ubo.screen_size[0] = internal_size.x;
		ubo.screen_size[1] = internal_size.y;
		ubo.hiz_size[0] = rbay->hiz_size.x;
		ubo.hiz_size[1] = rbay->hiz_size.y;

		ubo.inv_screen_size[0] = 1.0f / float(internal_size.x);
		ubo.inv_screen_size[1] = 1.0f / float(internal_size.y);
		ubo.inv_hiz_size[0] = 1.0f / float(rbay->hiz_size.x);
		ubo.inv_hiz_size[1] = 1.0f / float(rbay->hiz_size.y);

		ubo.hiz_uv_scale[0] = float(internal_size.x) / float(rbay->hiz_size.x * 2);
		ubo.hiz_uv_scale[1] = float(internal_size.y) / float(rbay->hiz_size.y * 2);

		ubo.probe_grid_size[0] = rbay->probe_grid_size.x;
		ubo.probe_grid_size[1] = rbay->probe_grid_size.y;
		ubo.probe_atlas_size[0] = rbay->probe_atlas_size.x;
		ubo.probe_atlas_size[1] = rbay->probe_atlas_size.y;

		ubo.probe_downsample_factor = rbay->probe_downsample_factor;
		ubo.probe_trace_res = rbay->probe_trace_res;
		ubo.num_uniform_probes = uint32_t(rbay->probe_grid_size.x * rbay->probe_grid_size.y);
		ubo.max_adaptive_probes = rbay->max_adaptive_probes;
		ubo.frame_index = rbay->frame_index;
		ubo.gi_mode = uint32_t(p_mode);

		ubo.energy = p_energy;
		ubo.bounce_feedback = p_bounce_feedback;
		ubo.short_range_ao_strength = p_short_range_ao_strength;
		ubo.short_range_gi_strength = p_short_range_gi_strength;

		ubo.max_screen_trace_dist = MIN(p_max_trace_distance, has_any_world ? 12.0f : 24.0f);
		ubo.max_world_trace_dist = p_max_trace_distance;
		ubo.relative_depth_thickness = 0.055f;
		ubo.sky_leaking = p_sky_leaking;

		ubo.max_roughness_glossy = p_max_roughness_glossy;
		ubo.max_ray_intensity = 24.0f;
		ubo.debug_mode = uint32_t(debug_mode);

		uint32_t flags = 0;
		if (use_radiance_cache) {
			flags |= (1u << 0u);
		}
		if (p_projections[v].is_orthogonal()) {
			flags |= (1u << 1u);
		}
		if (reset_history) {
			flags |= (1u << 2u);
		}
		if (cfg.half_res_integrate) {
			flags |= (1u << 3u);
		}
		if (has_sky_radiance) {
			flags |= (1u << 4u);
		}
		if (has_any_world) {
			flags |= (1u << 6u);
		}
		// After the last changed upload, let the screen history catch up to the stationary source.
		if (has_baked_world && active_baked->emitters[0].center_count[3] > 0.0f && p_bounce_feedback > 0.001f &&
				active_baked->dyn_quiet_frames > 0 && active_baked->dyn_quiet_frames <= 16) {
			flags |= (1u << 8u); // AY_FLAG_EMITTER_SETTLING
		}
		if (rc_dyn_dirty && active_baked->dynamic_voxels.is_null()) {
			flags |= (1u << 7u); // AY_FLAG_DYNAMIC_CLEARED
		}
#ifdef DEBUG_ENABLED
		if (ray_stats_sample) {
			flags |= (1u << 31u);
		}
#endif
		ubo.flags = flags;

		Vector2 prev_jitter = reset_history ? p_taa_jitter : rbay->prev_taa_jitter;
		ubo.taa_jitter_curr_prev[0] = p_taa_jitter.x;
		ubo.taa_jitter_curr_prev[1] = p_taa_jitter.y;
		ubo.taa_jitter_curr_prev[2] = prev_jitter.x;
		ubo.taa_jitter_curr_prev[3] = prev_jitter.y;

		RD::get_singleton()->buffer_update(rbay->frame_ubo, 0, sizeof(FrameUBO), &ubo);

		const bool glossy_enabled = (quality != RSE::ENV_AYIONPHOS_GI_QUALITY_WEB_LOW) && (p_max_roughness_glossy > 0.01f);
		if (glossy_enabled) {
			rbay->ensure_glossy_buffers();
		} else if (rbay->glossy_trace_radiance_tex.is_valid()) {
			rbay->glossy_unused_frames++;
			if (rbay->glossy_unused_frames >= 32u) {
				rbay->free_glossy_buffers();
			}
		}
		if (has_baked_world && has_live_world) {
			rbay->ensure_hybrid_miss_buffer();
		}
		if (has_any_world) {
			uint32_t compact_init[4] = { 0u, rbay->max_compacted_rays, 0u, 0u };
			RD::get_singleton()->buffer_update(rbay->compacted_count_buf[0], 0, sizeof(compact_init), compact_init);
			if (has_baked_world && has_live_world) {
				RD::get_singleton()->buffer_update(rbay->compacted_count_buf[1], 0, sizeof(compact_init), compact_init);
			}
			if (glossy_enabled) {
				RD::get_singleton()->buffer_update(rbay->compacted_count_buf[2], 0, sizeof(compact_init), compact_init);
				if (has_baked_world && has_live_world) {
					RD::get_singleton()->buffer_update(rbay->compacted_count_buf[3], 0, sizeof(compact_init), compact_init);
				}
			}
		}

		RD::ComputeListID cl = RD::get_singleton()->compute_list_begin();

		AYIONPHOS_PROFILE_STAGE("AyionphosGI Hi-Z");
		// --- Pass 0: Closest + Furthest Hi-Z Pyramid ---
		{
			Size2i src_sz = internal_size;
			Size2i dst_sz = rbay->hiz_size;
			for (uint32_t m = 0; m < rbay->hiz_mip_count; m++) {
				bool odd_w = (src_sz.x & 1) != 0 && src_sz.x > 1;
				bool odd_h = (src_sz.y & 1) != 0 && src_sz.y > 1;
				int mode_idx = (m == 0 ? HIZ_MODE_MIP0 : HIZ_MODE_DOWNSAMPLE) + (odd_w ? 1 : 0) + (odd_h ? 2 : 0);

				RID shader = shaders.hiz.version_get_shader(shaders.hiz_version, mode_idx);
				LocalVector<RD::Uniform> uniforms;
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 0, m == 0 ? depth_tex : rbay->hiz_mip_views[m - 1]);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 1, point_sampler);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 2, rbay->hiz_mip_views[m]);

				HiZPushConstant pc;
				pc.dst_size[0] = dst_sz.x;
				pc.dst_size[1] = dst_sz.y;
				pc.src_size[0] = src_sz.x;
				pc.src_size[1] = src_sz.y;

				RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.hiz_pipelines[mode_idx]);
				RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
				RD::get_singleton()->compute_list_set_push_constant(cl, &pc, sizeof(pc));
				RD::get_singleton()->compute_list_dispatch_threads(cl, dst_sz.x, dst_sz.y, 1);
				RD::get_singleton()->compute_list_add_barrier(cl);

				src_sz = dst_sz;
				dst_sz = Size2i(MAX(dst_sz.x >> 1, 1), MAX(dst_sz.y >> 1, 1));
			}
		}

		AYIONPHOS_PROFILE_STAGE("AyionphosGI Short Range");
		// --- Pass 1: Short-Range Bent Normal + Horizon AO/GI ---
		{
			RID shader = shaders.srao.version_get_shader(shaders.srao_version, 0);
			LocalVector<RD::Uniform> uniforms;
			_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 1, depth_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 2, normal_roughness_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 3, rbay->hiz_texture);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 4, prev_color_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 5, rbay->prev_depth_tex[prev]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 6, point_sampler);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 7, linear_sampler);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 8, rbay->short_range_ao_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 9, rbay->short_range_gi_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 10, blue_noise_tex);

			ShortRangeAOPushConstant pc;
			pc.output_size[0] = rbay->srao_size.x;
			pc.output_size[1] = rbay->srao_size.y;
			pc.slice_count = cfg.srao_slices;
			pc.steps_per_slice = cfg.srao_steps;
			pc.max_screen_radius = 0.085f;
			pc.world_thickness = 0.35f;
			pc.pad0 = 0.0f;
			pc.pad1 = 0.0f;

			RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.srao_pipeline);
			RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
			RD::get_singleton()->compute_list_set_push_constant(cl, &pc, sizeof(pc));
			RD::get_singleton()->compute_list_dispatch_threads(cl, rbay->srao_size.x, rbay->srao_size.y, 1);
		}

		AYIONPHOS_PROFILE_STAGE("AyionphosGI Uniform Probes");
		// --- Pass 2A: Uniform Screen Probe Placement (also marks visible World Radiance Cache cells) ---
		{
			RID shader = shaders.placement.version_get_shader(shaders.placement_version, PLACEMENT_MODE_UNIFORM);
			LocalVector<RD::Uniform> uniforms;
			_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 1, depth_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 2, normal_roughness_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 3, point_sampler);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 4, rbay->probe_depth_tex[curr]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 5, rbay->probe_normal_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 6, rbay->probe_world_pos_tex[curr]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 7, rbay->adaptive_probe_buf);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 8, rbay->rc_state.ubo);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 9, rbay->rc_state.cell_mark_buf);

			RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.placement_pipelines[PLACEMENT_MODE_UNIFORM]);
			RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
			RD::get_singleton()->compute_list_dispatch_threads(cl, rbay->probe_grid_size.x, rbay->probe_grid_size.y, 1);
			RD::get_singleton()->compute_list_add_barrier(cl);
		}

		AYIONPHOS_PROFILE_STAGE("AyionphosGI Adaptive Probes");
		// --- Pass 2B: Adaptive Screen Probe Placement (reads depth_buffer directly; zero same-texture hazard in WebGPU) ---
		{
			RID shader = shaders.placement.version_get_shader(shaders.placement_version, PLACEMENT_MODE_ADAPTIVE);
			LocalVector<RD::Uniform> uniforms;
			_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 1, depth_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 2, normal_roughness_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 3, point_sampler);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 4, rbay->probe_depth_tex[curr]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 5, rbay->probe_normal_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 6, rbay->probe_world_pos_tex[curr]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 7, rbay->adaptive_probe_buf);

			RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.placement_pipelines[PLACEMENT_MODE_ADAPTIVE]);
			RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
			RD::get_singleton()->compute_list_dispatch_threads(cl, rbay->probe_grid_size.x * 2, rbay->probe_grid_size.y * 2, 1);
			RD::get_singleton()->compute_list_add_barrier(cl);
		}

		AYIONPHOS_PROFILE_STAGE("AyionphosGI Indirect Setup");
		// --- Pass 2C: Setup Indirect Dispatch Args ---
		{
			RID shader = shaders.placement.version_get_shader(shaders.placement_version, PLACEMENT_MODE_SETUP_INDIRECT);
			LocalVector<RD::Uniform> uniforms;
			_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 4, rbay->adaptive_probe_buf);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 5, rbay->indirect_args_buf);

			RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.placement_pipelines[PLACEMENT_MODE_SETUP_INDIRECT]);
			RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
			RD::get_singleton()->compute_list_dispatch(cl, 1, 1, 1);
			RD::get_singleton()->compute_list_add_barrier(cl);
		}

		// --- Pass 2D: World Radiance Cache Pool Management, Allocation, G-Buffer Offset, Trace & Border Commit ---
		if (use_radiance_cache && v == 0) {
			radiance_cache.update_cache(
					cl,
					rbay->rc_state,
					has_live_world ? p_live_world : Ref<GI::SDFGI>(),
					active_baked,
					rbay->world_trace_ubo,
					rbay->frame_ubo,
					depth_tex,
					normal_roughness_tex,
					linear_sampler,
					point_sampler,
#ifdef DEBUG_ENABLED
					gi_profile_enabled
#else
					false
#endif
			);
		}

		AYIONPHOS_PROFILE_STAGE("AyionphosGI SIS Generate");
		// --- Pass 2E: World RC + History Structured Importance Sampling (SIS) Ray Generator ---
		{
			RID shader = shaders.sis_generate.version_get_shader(shaders.sis_generate_version, 0);
			LocalVector<RD::Uniform> uniforms0;
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 1, rbay->probe_depth_tex[curr]);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 2, rbay->probe_normal_tex);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 3, rbay->probe_world_pos_tex[curr]);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 4, rbay->probe_depth_tex[prev]);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 5, rbay->probe_world_pos_tex[prev]);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 6, rbay->probe_radiance_tex[prev]);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 7, point_sampler);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 8, linear_sampler);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 9, rbay->adaptive_probe_buf);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 10, rbay->rc_state.ubo);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 11, rbay->rc_state.indirection_buf);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 12, rbay->rc_state.radiance_atlas);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 13, rbay->rc_state.probe_meta_buf);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 14, rbay->sis_ray_info_tex);

			LocalVector<RD::Uniform> uniforms1;
			_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 0, sky_tex);
			_add_uniform(uniforms1, RD::UNIFORM_TYPE_SAMPLER, 1, linear_mipmap_sampler);

			RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.sis_generate_pipeline);
			RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms0), 0);
			RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 1, uniforms1), 1);
			RD::get_singleton()->compute_list_dispatch_indirect(cl, rbay->indirect_args_buf, 0);
			RD::get_singleton()->compute_list_add_barrier(cl);
		}

		AYIONPHOS_PROFILE_STAGE("AyionphosGI Screen Trace");
		// --- Pass 3: Hi-Z Screen Space Ray Tracing (DispatchIndirect) ---
		{
			RID shader = shaders.screen_trace.version_get_shader(shaders.screen_trace_version, 0);
			LocalVector<RD::Uniform> uniforms0;
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 1, depth_tex);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 2, rbay->hiz_texture);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 3, prev_color_tex);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 4, rbay->prev_depth_tex[prev]);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 5, rbay->probe_depth_tex[curr]);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 6, rbay->probe_normal_tex);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 7, rbay->probe_world_pos_tex[curr]);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 8, point_sampler);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 9, linear_sampler);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 10, rbay->adaptive_probe_buf);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 11, rbay->trace_radiance_tex);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 12, rbay->trace_hit_tex);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 13, normal_roughness_tex);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 14, blue_noise_tex);
			_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 15, rbay->sis_ray_info_tex);

			LocalVector<RD::Uniform> uniforms1;
			_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 0, sky_tex);
			_add_uniform(uniforms1, RD::UNIFORM_TYPE_SAMPLER, 1, linear_mipmap_sampler);

			ScreenTracePushConstant pc;
			pc.max_hiz_iterations = cfg.hiz_iterations;
			pc.max_hiz_mip = rbay->hiz_mip_count - 1;
			pc.hiz_thickness_steps = 2.0f;
			pc.pad0 = 0.0f;

			RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.screen_trace_pipeline);
			RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms0), 0);
			RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 1, uniforms1), 1);
#ifdef DEBUG_ENABLED
			_ayionphos_bind_ray_stats(cl, shader, rbay->ray_stats_diffuse);
#endif
			RD::get_singleton()->compute_list_set_push_constant(cl, &pc, sizeof(pc));
			RD::get_singleton()->compute_list_dispatch_indirect(cl, rbay->indirect_args_buf, 0);
			RD::get_singleton()->compute_list_add_barrier(cl);
		}

		AYIONPHOS_PROFILE_STAGE("AyionphosGI Compact A");
		// --- Pass 3B & 3C: Compact Unhit Rays + World Scene Trace (Tier 2 Baked / Tier 1 Live / Hybrid) ---
		if (has_any_world) {
			auto setup_world_indirect = [&](RID p_count_buf) {
				RID shader = shaders.compact.version_get_shader(shaders.compact_version, COMPACT_MODE_SETUP_INDIRECT);
				LocalVector<RD::Uniform> uniforms;
				_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, p_count_buf);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, rbay->indirect_args_buf);

				RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.compact_pipelines[COMPACT_MODE_SETUP_INDIRECT]);
				RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
				RD::get_singleton()->compute_list_dispatch(cl, 1, 1, 1);
				RD::get_singleton()->compute_list_add_barrier(cl);
			};

			auto dispatch_compact = [&](RID p_count_buf) {
				{
					RID shader = shaders.compact.version_get_shader(shaders.compact_version, COMPACT_MODE_RAYS);
					LocalVector<RD::Uniform> uniforms;
					_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 1, rbay->trace_radiance_tex);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 2, rbay->trace_hit_tex);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 3, rbay->probe_depth_tex[curr]);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 4, rbay->probe_normal_tex);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 5, rbay->probe_world_pos_tex[curr]);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 6, point_sampler);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 7, rbay->adaptive_probe_buf);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 8, p_count_buf);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 9, rbay->compacted_rays_buf);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 10, blue_noise_tex);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 11, rbay->sis_ray_info_tex);

					RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.compact_pipelines[COMPACT_MODE_RAYS]);
					RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
					RD::get_singleton()->compute_list_dispatch_indirect(cl, rbay->indirect_args_buf, 0);
					RD::get_singleton()->compute_list_add_barrier(cl);
				}
				setup_world_indirect(p_count_buf);
			};

			// First compaction of Screen-Unhit rays
			dispatch_compact(rbay->compacted_count_buf[0]);

			// Pass 3C-Baked: Tier 2 Sparse 4x4x4 Brick SDF Trace (SEMI_BAKED final, or HYBRID prepass with inline miss compaction)
			if (has_baked_world) {
				AYIONPHOS_PROFILE_STAGE("AyionphosGI Baked Trace");
				BakedTraceMode bmode = has_live_world ? BAKED_TRACE_HYBRID_PREPASS : BAKED_TRACE_FINAL;
				RID shader = shaders.baked_trace.version_get_shader(shaders.baked_trace_version, bmode);
				LocalVector<RD::Uniform> uniforms0;
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 1, active_baked->volume_ubo);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, rbay->compacted_count_buf[0]);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, rbay->compacted_rays_buf);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 4, active_baked->indirection_buf);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 14, active_baked->dynamic_voxels.is_valid() ? active_baked->dynamic_voxels : active_baked->indirection_buf);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 5, linear_sampler);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 6, rbay->trace_radiance_tex);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 7, rbay->trace_hit_tex);
				if (bmode == BAKED_TRACE_FINAL) {
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 8, rbay->rc_state.ubo);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 9, rbay->rc_state.indirection_buf);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 10, rbay->rc_state.radiance_atlas);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 11, rbay->rc_state.depth_atlas);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 12, point_sampler);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 13, rbay->rc_state.probe_meta_buf);
				} else {
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 8, rbay->compacted_count_buf[1]);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 9, rbay->hybrid_miss_indices_buf);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 10, rbay->rc_state.ubo);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 11, rbay->rc_state.indirection_buf);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 12, rbay->rc_state.radiance_atlas);
				}

				LocalVector<RD::Uniform> uniforms1;
				_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 0, active_baked->coarse_sdf_tex);
				_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 1, active_baked->sdf_atlas_tex);
				_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 2, active_baked->light_atlas_tex);
				_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 3, active_baked->aniso0_atlas_tex);
				_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 4, active_baked->aniso1_atlas_tex);
				_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 7, active_baked->bounce_material.is_valid() ? active_baked->bounce_material : active_baked->aniso0_atlas_tex);
				if (bmode == BAKED_TRACE_FINAL) {
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 5, sky_tex);
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_SAMPLER, 6, linear_mipmap_sampler);
				}

				RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.baked_trace_pipelines[bmode]);
				RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms0), 0);
				RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 1, uniforms1), 1);
#ifdef DEBUG_ENABLED
				_ayionphos_bind_ray_stats(cl, shader, rbay->ray_stats_diffuse);
#endif
				RD::get_singleton()->compute_list_dispatch_indirect(cl, rbay->indirect_args_buf, 8u * sizeof(uint32_t));
				RD::get_singleton()->compute_list_add_barrier(cl);
			}

			// In HYBRID mode, Baked Prepass already compacted missed ray indices inline; only update indirect dispatch args.
			if (has_baked_world && has_live_world) {
				setup_world_indirect(rbay->compacted_count_buf[1]);
			}

			// Pass 3C-Live: Tier 1 Live Clipmap SDF + World Radiance Cache Trilinear Parallax + Sky Fallback
			if (has_live_world) {
				AYIONPHOS_PROFILE_STAGE("AyionphosGI Live Trace");
				WorldTraceMode wmode = has_baked_world ? WORLD_TRACE_HYBRID_INDEXED : WORLD_TRACE_DEFAULT;
				RID count_buf = has_baked_world ? rbay->compacted_count_buf[1] : rbay->compacted_count_buf[0];
				RID shader = shaders.world_trace.version_get_shader(shaders.world_trace_version, wmode);
				LocalVector<RD::Uniform> uniforms0;
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 1, rbay->world_trace_ubo);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, count_buf);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, rbay->compacted_rays_buf);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 4, linear_sampler);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 5, rbay->trace_radiance_tex);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 6, rbay->trace_hit_tex);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 7, rbay->rc_state.ubo);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 8, rbay->rc_state.indirection_buf);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 9, rbay->rc_state.radiance_atlas);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 10, rbay->rc_state.depth_atlas);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 11, point_sampler);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 12, rbay->rc_state.probe_meta_buf);
				if (wmode == WORLD_TRACE_HYBRID_INDEXED) {
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 13, rbay->hybrid_miss_indices_buf);
				}

				uint32_t cascade_count = MIN(uint32_t(p_live_world->cascades.size()), AyionphosGIWorldLive::MAX_CASCADES);
				LocalVector<RD::Uniform> uniforms1;
				for (uint32_t c = 0; c < AyionphosGIWorldLive::MAX_CASCADES; c++) {
					uint32_t src = MIN(c, cascade_count - 1);
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, c, p_live_world->cascades[src].sdf_tex);
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 3u + c, p_live_world->cascades[src].light_tex);
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 6u + c, p_live_world->cascades[src].light_aniso_0_tex);
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 9u + c, p_live_world->cascades[src].light_aniso_1_tex);
				}
				_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 12, sky_tex);
				_add_uniform(uniforms1, RD::UNIFORM_TYPE_SAMPLER, 13, linear_mipmap_sampler);

				RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.world_trace_pipelines[wmode]);
				RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms0), 0);
				RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 1, uniforms1), 1);
#ifdef DEBUG_ENABLED
				_ayionphos_bind_ray_stats(cl, shader, rbay->ray_stats_diffuse);
#endif
				RD::get_singleton()->compute_list_dispatch_indirect(cl, rbay->indirect_args_buf, 8u * sizeof(uint32_t));
				RD::get_singleton()->compute_list_add_barrier(cl);
			}
		}

		AYIONPHOS_PROFILE_STAGE("AyionphosGI SIS Composite");
		// --- Pass 3D: Structured Importance Sampling Scatter Composite (Traced Rays -> Uniform Gather Octahedron) ---
		{
			RID shader = shaders.sis_composite.version_get_shader(shaders.sis_composite_version, 0);
			LocalVector<RD::Uniform> uniforms;
			_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 1, rbay->sis_ray_info_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 2, rbay->trace_radiance_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 3, rbay->trace_hit_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 4, rbay->probe_depth_tex[curr]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 5, point_sampler);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 6, rbay->adaptive_probe_buf);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 7, rbay->probe_filter_temp_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 8, rbay->gather_hit_tex);

			RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.sis_composite_pipeline);
			RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
			RD::get_singleton()->compute_list_dispatch_indirect(cl, rbay->indirect_args_buf, 0);
			RD::get_singleton()->compute_list_add_barrier(cl);
		}

		AYIONPHOS_PROFILE_STAGE("AyionphosGI Probe Filter");
		// --- Pass 4A: Screen Probe Spatial Filter (1 or 2 passes Ping-Pong) ---
		{
			RID shader = shaders.probe_filter.version_get_shader(shaders.probe_filter_version, 0);
			for (uint32_t p = 0; p < cfg.filter_passes; p++) {
				RID src_rad = (p == 0) ? rbay->probe_filter_temp_tex : ((p % 2 == 1) ? rbay->trace_radiance_tex : rbay->probe_filter_temp_tex);
				RID dst_rad = (p == cfg.filter_passes - 1) ? rbay->probe_radiance_tex[curr] : ((p % 2 == 0) ? rbay->trace_radiance_tex : rbay->probe_filter_temp_tex);

				LocalVector<RD::Uniform> uniforms;
				_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 1, src_rad);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 2, rbay->gather_hit_tex);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 3, rbay->probe_depth_tex[curr]);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 4, rbay->probe_world_pos_tex[curr]);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 5, rbay->probe_depth_tex[prev]);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 6, rbay->probe_world_pos_tex[prev]);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 7, rbay->probe_radiance_tex[prev]);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 8, point_sampler);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 9, rbay->adaptive_probe_buf);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 10, dst_rad);

				ProbeFilterPushConstant pc;
				pc.max_radiance_hit_angle = 0.25f;
				pc.position_weight_scale = 250.0f;
				// Match UE 5.9 LumenScreenProbeGather.cpp (GLumenScreenProbeTemporalFilterProbes = 0):
				// keep probe filtering purely spatial so screen-edge disocclusions do not stamp temporal cliffs.
				pc.temporal_weight = 0.0f;
				pc.pass_index = p;

				RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.probe_filter_pipeline);
				RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
				RD::get_singleton()->compute_list_set_push_constant(cl, &pc, sizeof(pc));
				RD::get_singleton()->compute_list_dispatch_indirect(cl, rbay->indirect_args_buf, 4u * sizeof(uint32_t));
				RD::get_singleton()->compute_list_add_barrier(cl);
			}
		}

		AYIONPHOS_PROFILE_STAGE("AyionphosGI Probe SH");
		// --- Pass 4B: Probe Octa -> L1 SH & 1px Octahedral Border Wrap ---
		{
			RID shader = shaders.probe_to_sh.version_get_shader(shaders.probe_to_sh_version, 0);
			LocalVector<RD::Uniform> uniforms;
			_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 1, rbay->probe_radiance_tex[curr]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 2, rbay->probe_depth_tex[curr]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 3, rbay->probe_normal_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 4, point_sampler);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 5, rbay->adaptive_probe_buf);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 6, rbay->probe_sh_r_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 7, rbay->probe_sh_g_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 8, rbay->probe_sh_b_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 9, rbay->probe_octa_border_tex);

			RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.probe_to_sh_pipeline);
			RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
			RD::get_singleton()->compute_list_dispatch_indirect(cl, rbay->indirect_args_buf, 0);
			RD::get_singleton()->compute_list_add_barrier(cl);
		}

		AYIONPHOS_PROFILE_STAGE("AyionphosGI Integrate");
		// --- Pass 4C: Screen Probe Integrate (Plane-Weighting + Bent Normal + Rough Specular) ---
		{
			RID shader = shaders.integrate.version_get_shader(shaders.integrate_version, 0);
			LocalVector<RD::Uniform> uniforms;
			_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 1, depth_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 2, normal_roughness_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 3, rbay->short_range_ao_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 4, rbay->short_range_gi_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 5, rbay->probe_depth_tex[curr]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 6, rbay->probe_normal_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 7, rbay->probe_world_pos_tex[curr]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 8, rbay->probe_sh_r_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 9, rbay->probe_sh_g_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 10, rbay->probe_sh_b_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 11, rbay->probe_octa_border_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 12, point_sampler);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 13, linear_sampler);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 14, rbay->adaptive_probe_buf);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 15, rbay->raw_diffuse_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 16, rbay->raw_specular_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 17, blue_noise_tex);

			IntegratePushConstant pc;
			pc.output_size[0] = rbay->integrate_size.x;
			pc.output_size[1] = rbay->integrate_size.y;
			pc.srao_size[0] = rbay->srao_size.x;
			pc.srao_size[1] = rbay->srao_size.y;

			RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.integrate_pipeline);
			RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
			RD::get_singleton()->compute_list_set_push_constant(cl, &pc, sizeof(pc));
			RD::get_singleton()->compute_list_dispatch_threads(cl, rbay->integrate_size.x, rbay->integrate_size.y, 1);
			RD::get_singleton()->compute_list_add_barrier(cl);
		}

		// --- Pass 5A / 5B / 5C: Phase 5 Glossy & Mirror Reflections (VNDF GGX + Hi-Z Screen Trace + World Reuse + BRDF Resolve) ---
		if (glossy_enabled) {
			AYIONPHOS_PROFILE_STAGE("AyionphosGI Glossy Screen");
			// Pass 5A: Half-res VNDF GGX Ray Gen + Hi-Z Screen Trace + Shared-Memory Miss Compaction
			{
				RID shader = shaders.glossy_trace.version_get_shader(shaders.glossy_trace_version, GLOSSY_TRACE_SCREEN_COMPACT);
				LocalVector<RD::Uniform> uniforms0;
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 1, depth_tex);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 2, normal_roughness_tex);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 3, rbay->hiz_texture);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 4, prev_color_tex);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 5, rbay->prev_depth_tex[prev]);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 6, point_sampler);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 7, linear_sampler);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 8, rbay->glossy_trace_radiance_tex);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 9, rbay->glossy_trace_hit_tex);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 10, rbay->glossy_ray_dir_pdf_tex);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 11, rbay->compacted_count_buf[2]);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 12, rbay->compacted_rays_buf);
				_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 13, blue_noise_tex);

				LocalVector<RD::Uniform> uniforms1;
				_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 0, sky_tex);
				_add_uniform(uniforms1, RD::UNIFORM_TYPE_SAMPLER, 1, linear_mipmap_sampler);

				GlossyTracePushConstant pc;
				pc.trace_size[0] = rbay->hiz_size.x;
				pc.trace_size[1] = rbay->hiz_size.y;
				pc.max_hiz_iterations = cfg.hiz_iterations;
				pc.max_hiz_mip = rbay->hiz_mip_count - 1;

				RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.glossy_trace_pipelines[GLOSSY_TRACE_SCREEN_COMPACT]);
				RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms0), 0);
				RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 1, uniforms1), 1);
#ifdef DEBUG_ENABLED
				_ayionphos_bind_ray_stats(cl, shader, rbay->ray_stats_glossy);
#endif
				RD::get_singleton()->compute_list_set_push_constant(cl, &pc, sizeof(pc));
				RD::get_singleton()->compute_list_dispatch_threads(cl, rbay->hiz_size.x, rbay->hiz_size.y, 1);
				RD::get_singleton()->compute_list_add_barrier(cl);
			}

			// Pass 5B: Reuse existing Tier 2 Baked / Tier 1 Live World Trace directly into glossy_trace_radiance_tex!
			if (has_any_world) {
				auto setup_glossy_indirect = [&](RID p_count_buf) {
					RID shader = shaders.compact.version_get_shader(shaders.compact_version, COMPACT_MODE_SETUP_INDIRECT);
					LocalVector<RD::Uniform> uniforms;
					_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 1, p_count_buf);
					_add_uniform(uniforms, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, rbay->indirect_args_buf);

					RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.compact_pipelines[COMPACT_MODE_SETUP_INDIRECT]);
					RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
					RD::get_singleton()->compute_list_dispatch(cl, 1, 1, 1);
					RD::get_singleton()->compute_list_add_barrier(cl);
				};

				setup_glossy_indirect(rbay->compacted_count_buf[2]);

				if (has_baked_world) {
					AYIONPHOS_PROFILE_STAGE("AyionphosGI Glossy Baked");
					BakedTraceMode bmode = has_live_world ? BAKED_TRACE_HYBRID_PREPASS : BAKED_TRACE_FINAL;
					RID shader = shaders.baked_trace.version_get_shader(shaders.baked_trace_version, bmode);
					LocalVector<RD::Uniform> uniforms0;
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 1, active_baked->volume_ubo);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, rbay->compacted_count_buf[2]);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, rbay->compacted_rays_buf);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 4, active_baked->indirection_buf);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 14, active_baked->dynamic_voxels.is_valid() ? active_baked->dynamic_voxels : active_baked->indirection_buf);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 5, linear_sampler);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 6, rbay->glossy_trace_radiance_tex);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 7, rbay->glossy_trace_hit_tex);
					if (bmode == BAKED_TRACE_FINAL) {
						_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 8, rbay->rc_state.ubo);
						_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 9, rbay->rc_state.indirection_buf);
						_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 10, rbay->rc_state.radiance_atlas);
						_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 11, rbay->rc_state.depth_atlas);
						_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 12, point_sampler);
						_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 13, rbay->rc_state.probe_meta_buf);
					} else {
						_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 8, rbay->compacted_count_buf[3]);
						_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 9, rbay->hybrid_miss_indices_buf);
						_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 10, rbay->rc_state.ubo);
						_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 11, rbay->rc_state.indirection_buf);
						_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 12, rbay->rc_state.radiance_atlas);
					}

					LocalVector<RD::Uniform> uniforms1;
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 0, active_baked->coarse_sdf_tex);
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 1, active_baked->sdf_atlas_tex);
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 2, active_baked->light_atlas_tex);
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 3, active_baked->aniso0_atlas_tex);
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 4, active_baked->aniso1_atlas_tex);
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 7, active_baked->bounce_material.is_valid() ? active_baked->bounce_material : active_baked->aniso0_atlas_tex);
					if (bmode == BAKED_TRACE_FINAL) {
						_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 5, sky_tex);
						_add_uniform(uniforms1, RD::UNIFORM_TYPE_SAMPLER, 6, linear_mipmap_sampler);
					}

					RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.baked_trace_pipelines[bmode]);
					RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms0), 0);
					RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 1, uniforms1), 1);
#ifdef DEBUG_ENABLED
					_ayionphos_bind_ray_stats(cl, shader, rbay->ray_stats_glossy);
#endif
					RD::get_singleton()->compute_list_dispatch_indirect(cl, rbay->indirect_args_buf, 8u * sizeof(uint32_t));
					RD::get_singleton()->compute_list_add_barrier(cl);
				}

				if (has_baked_world && has_live_world) {
					setup_glossy_indirect(rbay->compacted_count_buf[3]);
				}

				if (has_live_world) {
					AYIONPHOS_PROFILE_STAGE("AyionphosGI Glossy Live");
					WorldTraceMode wmode = has_baked_world ? WORLD_TRACE_HYBRID_INDEXED : WORLD_TRACE_DEFAULT;
					RID count_buf = has_baked_world ? rbay->compacted_count_buf[3] : rbay->compacted_count_buf[2];
					RID shader = shaders.world_trace.version_get_shader(shaders.world_trace_version, wmode);
					LocalVector<RD::Uniform> uniforms0;
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 1, rbay->world_trace_ubo);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 2, count_buf);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 3, rbay->compacted_rays_buf);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 4, linear_sampler);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 5, rbay->glossy_trace_radiance_tex);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_IMAGE, 6, rbay->glossy_trace_hit_tex);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 7, rbay->rc_state.ubo);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 8, rbay->rc_state.indirection_buf);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 9, rbay->rc_state.radiance_atlas);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_TEXTURE, 10, rbay->rc_state.depth_atlas);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_SAMPLER, 11, point_sampler);
					_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 12, rbay->rc_state.probe_meta_buf);
					if (wmode == WORLD_TRACE_HYBRID_INDEXED) {
						_add_uniform(uniforms0, RD::UNIFORM_TYPE_STORAGE_BUFFER, 13, rbay->hybrid_miss_indices_buf);
					}

					uint32_t cascade_count = MIN(uint32_t(p_live_world->cascades.size()), AyionphosGIWorldLive::MAX_CASCADES);
					LocalVector<RD::Uniform> uniforms1;
					for (uint32_t c = 0; c < AyionphosGIWorldLive::MAX_CASCADES; c++) {
						uint32_t src = MIN(c, cascade_count - 1);
						_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, c, p_live_world->cascades[src].sdf_tex);
						_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 3u + c, p_live_world->cascades[src].light_tex);
						_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 6u + c, p_live_world->cascades[src].light_aniso_0_tex);
						_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 9u + c, p_live_world->cascades[src].light_aniso_1_tex);
					}
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_TEXTURE, 12, sky_tex);
					_add_uniform(uniforms1, RD::UNIFORM_TYPE_SAMPLER, 13, linear_mipmap_sampler);

					RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.world_trace_pipelines[wmode]);
					RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms0), 0);
					RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 1, uniforms1), 1);
#ifdef DEBUG_ENABLED
					_ayionphos_bind_ray_stats(cl, shader, rbay->ray_stats_glossy);
#endif
					RD::get_singleton()->compute_list_dispatch_indirect(cl, rbay->indirect_args_buf, 8u * sizeof(uint32_t));
					RD::get_singleton()->compute_list_add_barrier(cl);
				}
			}

			AYIONPHOS_PROFILE_STAGE("AyionphosGI Glossy Resolve");
			// Pass 5C: Full-Res BRDF/PDF Spatial Reconstruction + Combine with Rough Screen Probe Specular
			{
				RID shader = shaders.glossy_resolve.version_get_shader(shaders.glossy_resolve_version, 0);
				LocalVector<RD::Uniform> uniforms;
				_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 1, depth_tex);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 2, normal_roughness_tex);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 3, rbay->glossy_trace_radiance_tex);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 4, rbay->glossy_trace_hit_tex);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 5, rbay->glossy_ray_dir_pdf_tex);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 6, rbay->raw_specular_tex);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 7, point_sampler);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 8, linear_sampler);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 9, rbay->resolved_specular_tex);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 10, rbay->refl_hit_dist_tex);
				_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 11, blue_noise_tex);

				GlossyResolvePushConstant pc;
				pc.output_size[0] = rbay->integrate_size.x;
				pc.output_size[1] = rbay->integrate_size.y;
				pc.trace_size[0] = rbay->hiz_size.x;
				pc.trace_size[1] = rbay->hiz_size.y;

				RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.glossy_resolve_pipeline);
				RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
				RD::get_singleton()->compute_list_set_push_constant(cl, &pc, sizeof(pc));
				RD::get_singleton()->compute_list_dispatch_threads(cl, rbay->integrate_size.x, rbay->integrate_size.y, 1);
				RD::get_singleton()->compute_list_add_barrier(cl);
			}
		}

		AYIONPHOS_PROFILE_STAGE("AyionphosGI Temporal Denoise");
		// --- Pass 4D: Temporal Reprojection Denoise & Output to ambient/reflection buffers ---
		{
			RID shader = shaders.temporal.version_get_shader(shaders.temporal_version, 0);
			RID default_black = RendererRD::TextureStorage::get_singleton()->texture_rd_get_default(RendererRD::TextureStorage::DEFAULT_RD_TEXTURE_BLACK);
			LocalVector<RD::Uniform> uniforms;
			_add_uniform(uniforms, RD::UNIFORM_TYPE_UNIFORM_BUFFER, 0, rbay->frame_ubo);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 1, depth_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 2, normal_roughness_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 3, rbay->prev_depth_tex[prev]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 4, rbay->raw_diffuse_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 5, glossy_enabled ? rbay->resolved_specular_tex : rbay->raw_specular_tex);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 6, rbay->diffuse_history_tex[prev]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 7, rbay->specular_history_tex[prev]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 8, point_sampler);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_SAMPLER, 9, linear_sampler);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 10, rbay->diffuse_history_tex[curr]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 11, rbay->specular_history_tex[curr]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 12, ambient_out);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 13, reflection_out);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_IMAGE, 14, rbay->prev_depth_tex[curr]);
			_add_uniform(uniforms, RD::UNIFORM_TYPE_TEXTURE, 15, glossy_enabled ? rbay->refl_hit_dist_tex : default_black);

			TemporalPushConstant pc;
			pc.output_size[0] = internal_size.x;
			pc.output_size[1] = internal_size.y;
			pc.raw_size[0] = rbay->integrate_size.x;
			pc.raw_size[1] = rbay->integrate_size.y;

			RD::get_singleton()->compute_list_bind_compute_pipeline(cl, shaders.temporal_pipeline);
			RD::get_singleton()->compute_list_bind_uniform_set(cl, usc->get_cache_vec(shader, 0, uniforms), 0);
			RD::get_singleton()->compute_list_set_push_constant(cl, &pc, sizeof(pc));
			RD::get_singleton()->compute_list_dispatch_threads(cl, internal_size.x, internal_size.y, 1);
		}

		RD::get_singleton()->compute_list_end();
#ifdef DEBUG_ENABLED
		AYIONPHOS_PROFILE_MARK("AyionphosGI End");
		if (ray_stats_sample && v == 0) {
			const String mode_name = _ayionphos_effective_mode_name(has_baked_world, has_live_world);
			if (has_any_world) {
				RD::get_singleton()->buffer_copy(rbay->compacted_count_buf[0], rbay->ray_stats_diffuse, 0, 24u * sizeof(uint32_t), 4u * sizeof(uint32_t));
				if (has_baked_world && has_live_world) {
					RD::get_singleton()->buffer_copy(rbay->compacted_count_buf[1], rbay->ray_stats_diffuse, 0, 28u * sizeof(uint32_t), 4u * sizeof(uint32_t));
				}
				if (glossy_enabled) {
					RD::get_singleton()->buffer_copy(rbay->compacted_count_buf[2], rbay->ray_stats_glossy, 0, 24u * sizeof(uint32_t), 4u * sizeof(uint32_t));
					if (has_baked_world && has_live_world) {
						RD::get_singleton()->buffer_copy(rbay->compacted_count_buf[3], rbay->ray_stats_glossy, 0, 28u * sizeof(uint32_t), 4u * sizeof(uint32_t));
					}
				}
			}
			RD::get_singleton()->buffer_get_data_async(rbay->ray_stats_diffuse, callable_mp_static(_ayionphos_ray_stats_result).bind("diffuse", mode_name, int64_t(rbay->frame_index), internal_size));
			if (glossy_enabled) {
				RD::get_singleton()->buffer_get_data_async(rbay->ray_stats_glossy, callable_mp_static(_ayionphos_ray_stats_result).bind("glossy", mode_name, int64_t(rbay->frame_index), rbay->hiz_size));
			}
			if (use_radiance_cache && rbay->rc_state.rc_stats_buf.is_valid()) {
				RD::get_singleton()->buffer_copy(rbay->rc_state.update_queue_buf, rbay->rc_state.rc_stats_buf, 0, 7u * sizeof(uint32_t), sizeof(uint32_t));
				RD::get_singleton()->buffer_get_data_async(rbay->rc_state.rc_stats_buf, callable_mp_static(_ayionphos_rc_stats_rays_result).bind(mode_name, int64_t(rbay->frame_index)), 0, AyionphosGIRadianceCache::RC_STATS_UINTS * sizeof(uint32_t));
				RD::get_singleton()->buffer_get_data_async(rbay->rc_state.probe_meta_buf, callable_mp_static(_ayionphos_rc_stats_age_result).bind(int64_t(rbay->frame_index), int64_t(rbay->rc_state.rc_frame_index)));
			}
			AyionphosGIWorldBaked::DynamicUploadStats dyn = world_baked.consume_dynamic_upload_stats();
			print_line(vformat("AY_DYN_STATS frame=%d upload_calls=%d upload_bytes=%d clear_calls=%d last_bytes=%d", int64_t(rbay->frame_index), int64_t(dyn.upload_calls), int64_t(dyn.upload_bytes), int64_t(dyn.clear_calls), int64_t(dyn.last_upload_bytes)));
		}
#endif

		rbay->prev_world_to_clip[v] = world_to_clip;
	}

	rbay->prev_cam_transform = p_cam_transform;
	rbay->prev_taa_jitter = p_taa_jitter;
	rbay->prev_exposure_normalization = p_exposure_normalization;
	rbay->prev_environment = p_environment;
	rbay->prev_baked_volume_rid = curr_baked_rid;
	rbay->prev_baked_volume_generation = curr_baked_gen;
	rbay->prev_mode = p_mode;
	rbay->prev_use_radiance_cache = use_radiance_cache;
	rbay->prev_live_world_rid = curr_live_rid;
	rbay->history_valid = true;
	rbay->frame_index++;
	rbay->ping_pong = 1u - rbay->ping_pong;

	RD::get_singleton()->draw_command_end_label();
}

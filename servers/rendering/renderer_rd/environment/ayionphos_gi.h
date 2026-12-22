/**************************************************************************/
/*  ayionphos_gi.h                                                        */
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

#include "servers/rendering/renderer_rd/environment/ayionphos_gi_radiance_cache.h"
#include "servers/rendering/renderer_rd/environment/ayionphos_gi_world_baked.h"
#include "servers/rendering/renderer_rd/environment/ayionphos_gi_world_live.h"
#include "servers/rendering/renderer_rd/environment/gi.h"
#include "servers/rendering/renderer_rd/environment/sky.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_baked_trace.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_compact_traces.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_glossy_resolve.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_glossy_trace.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_hiz_downsample.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_integrate.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_probe_filter.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_probe_placement.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_probe_to_sh.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_screen_trace.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_short_range_ao.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_sis_composite.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_sis_generate.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_temporal_denoise.glsl.gen.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_world_trace.glsl.gen.h"
#include "servers/rendering/renderer_rd/storage_rd/render_buffer_custom_data_rd.h"
#include "servers/rendering/renderer_rd/storage_rd/render_scene_buffers_rd.h"
#include "servers/rendering/rendering_server_enums.h"

#define RB_SCOPE_AYIONPHOS_GI SNAME("rb_ayionphos_gi")

class RenderDataRD;

namespace RendererRD {

class AyionphosGI {
public:
	static constexpr uint32_t MAX_HIZ_MIPS = 6;
	static constexpr uint32_t MAX_ADAPTIVE_PER_TILE = 4;

	enum HiZMode {
		HIZ_MODE_MIP0,
		HIZ_MODE_MIP0_ODD_W,
		HIZ_MODE_MIP0_ODD_H,
		HIZ_MODE_MIP0_ODD_WH,
		HIZ_MODE_DOWNSAMPLE,
		HIZ_MODE_DOWNSAMPLE_ODD_W,
		HIZ_MODE_DOWNSAMPLE_ODD_H,
		HIZ_MODE_DOWNSAMPLE_ODD_WH,
		HIZ_MODE_MAX,
	};

	enum PlacementMode {
		PLACEMENT_MODE_UNIFORM,
		PLACEMENT_MODE_ADAPTIVE,
		PLACEMENT_MODE_SETUP_INDIRECT,
		PLACEMENT_MODE_MAX,
	};

	enum CompactMode {
		COMPACT_MODE_RAYS,
		COMPACT_MODE_SETUP_INDIRECT,
		COMPACT_MODE_MAX,
	};

	enum WorldTraceMode {
		WORLD_TRACE_DEFAULT,
		WORLD_TRACE_HYBRID_INDEXED,
		WORLD_TRACE_MAX,
	};

	enum BakedTraceMode {
		BAKED_TRACE_FINAL,
		BAKED_TRACE_HYBRID_PREPASS,
		BAKED_TRACE_MAX,
	};

	enum GlossyTraceMode {
		GLOSSY_TRACE_SCREEN_COMPACT,
		GLOSSY_TRACE_COMPACT_HYBRID,
		GLOSSY_TRACE_MAX,
	};

	struct WorldTraceUBO {
		float cascade_offset_tocell[4][4];
		uint32_t cascade_count;
		float grid_size;
		float y_mult;
		float max_steps;
	};

	struct FrameUBO {
		float view_to_world[16];
		float world_to_view[16];
		float inv_projection[16];
		float projection[16];
		float world_to_clip[16];
		float prev_world_to_clip[16];

		float camera_position[4];
		float prev_camera_position[4];
		float sky_color_energy[4];

		int32_t screen_size[2];
		int32_t hiz_size[2];

		float inv_screen_size[2];
		float inv_hiz_size[2];

		float hiz_uv_scale[2];
		int32_t probe_grid_size[2];

		int32_t probe_atlas_size[2];
		uint32_t probe_downsample_factor;
		uint32_t probe_trace_res;

		uint32_t num_uniform_probes;
		uint32_t max_adaptive_probes;
		uint32_t frame_index;
		uint32_t gi_mode;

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
		uint32_t debug_mode;
		uint32_t flags;

		float taa_jitter_curr_prev[4];
	};

	struct HiZPushConstant {
		int32_t dst_size[2];
		int32_t src_size[2];
	};

	struct ShortRangeAOPushConstant {
		int32_t output_size[2];
		uint32_t slice_count;
		uint32_t steps_per_slice;
		float max_screen_radius;
		float world_thickness;
		float pad0;
		float pad1;
	};

	struct ScreenTracePushConstant {
		uint32_t max_hiz_iterations;
		uint32_t max_hiz_mip;
		float hiz_thickness_steps;
		float pad0;
	};

	struct ProbeFilterPushConstant {
		float max_radiance_hit_angle;
		float position_weight_scale;
		float temporal_weight;
		uint32_t pass_index;
	};

	struct IntegratePushConstant {
		int32_t output_size[2];
		int32_t srao_size[2];
	};

	struct TemporalPushConstant {
		int32_t output_size[2];
		int32_t raw_size[2];
	};

	struct GlossyTracePushConstant {
		int32_t trace_size[2];
		uint32_t max_hiz_iterations;
		uint32_t max_hiz_mip;
	};

	struct GlossyResolvePushConstant {
		int32_t output_size[2];
		int32_t trace_size[2];
	};

	struct QualityConfig {
		uint32_t probe_downsample_factor = 16;
		uint32_t probe_trace_res = 8;
		uint32_t srao_slices = 2;
		uint32_t srao_steps = 5;
		uint32_t hiz_iterations = 20;
		uint32_t filter_passes = 1;
		uint32_t rc_max_updates = 256;
		bool half_res_integrate = false;
	};

	class RenderBuffersAyionphosGI : public RenderBufferCustomDataRD {
		GDCLASS(RenderBuffersAyionphosGI, RenderBufferCustomDataRD)

	public:
		Size2i internal_size;
		Size2i hiz_size;
		Size2i srao_size;
		Size2i integrate_size;
		Size2i probe_grid_size;
		Size2i probe_atlas_size;
		uint32_t hiz_mip_count = 0;
		uint32_t probe_downsample_factor = 0;
		uint32_t probe_trace_res = 0;
		uint32_t max_adaptive_probes = 0;
		RSE::EnvironmentAyionphosGIQuality configured_quality = RSE::ENV_AYIONPHOS_GI_QUALITY_MAX;

		uint32_t frame_index = 0;
		uint32_t ping_pong = 0;
		bool history_valid = false;

		Transform3D prev_cam_transform;
		Projection prev_world_to_clip[RendererSceneRender::MAX_RENDER_VIEWS];
		Vector2 prev_taa_jitter;
		float prev_exposure_normalization = 1.0f;
		RID prev_environment;
		RID prev_baked_volume_rid;
		uint32_t prev_baked_volume_generation = 0;
		RSE::EnvironmentAyionphosGIMode prev_mode = RSE::ENV_AYIONPHOS_GI_MODE_MAX;
		bool prev_use_radiance_cache = false;
		RID prev_live_world_rid;

		// Hi-Z pyramid
		RID hiz_texture;
		RID hiz_mip_views[MAX_HIZ_MIPS];

		// Short-range AO/GI
		RID short_range_ao_tex;
		RID short_range_gi_tex;

		// Screen probes (ping-pong for temporal probe filter)
		RID probe_depth_tex[2];
		RID probe_normal_tex;
		RID probe_world_pos_tex[2];
		RID probe_radiance_tex[2];
		RID probe_filter_temp_tex;
		RID probe_sh_r_tex;
		RID probe_sh_g_tex;
		RID probe_sh_b_tex;
		RID probe_octa_border_tex;

		// Trace & SIS buffers
		RID sis_ray_info_tex;
		RID trace_radiance_tex;
		RID trace_hit_tex;
		RID gather_hit_tex;

		// Integrate + Glossy Reflections + Temporal history (ping-pong)
		RID raw_diffuse_tex;
		RID raw_specular_tex;
		RID glossy_trace_radiance_tex;
		RID glossy_trace_hit_tex;
		RID glossy_ray_dir_pdf_tex;
		RID resolved_specular_tex;
		RID refl_hit_dist_tex;
		RID diffuse_history_tex[2];
		RID specular_history_tex[2];
		RID prev_depth_tex[2];

		// GPU-driven buffers (compacted_count_buf[0..1] = screen probes, [2..3] = glossy reflections)
		RID adaptive_probe_buf;
		RID compacted_count_buf[4];
		RID compacted_rays_buf;
		RID hybrid_miss_indices_buf;
		uint32_t max_compacted_rays = 0;
		uint32_t glossy_unused_frames = 0;
#ifdef DEBUG_ENABLED
		static constexpr uint32_t RAY_STATS_UINTS = 32;
		RID ray_stats_diffuse;
		RID ray_stats_glossy;
#endif
		RID indirect_args_buf;
		RID frame_ubo;
		RID world_trace_ubo;

		// World Radiance Cache state (persistent across resizes unless freed)
		AyionphosGIRadianceCache::State rc_state;

		void ensure_buffers(const Size2i &p_internal_size, RSE::EnvironmentAyionphosGIQuality p_quality, const QualityConfig &p_cfg);
		void ensure_glossy_buffers();
		void free_glossy_buffers();
		void ensure_hybrid_miss_buffer();
		void reset_history() { history_valid = false; }

		virtual void configure(RenderSceneBuffersRD *p_render_buffers) override {}
		virtual void free_data() override;
	};

private:
	SkyRD *sky = nullptr;
	bool initialized = false;

	RSE::EnvironmentAyionphosGIQuality quality = RSE::ENV_AYIONPHOS_GI_QUALITY_WEB_MEDIUM;
	RSE::EnvironmentAyionphosGIDebugMode debug_mode = RSE::ENV_AYIONPHOS_GI_DEBUG_NONE;

	RID point_sampler;
	RID linear_sampler;
	RID linear_mipmap_sampler;
	RID blue_noise_tex;

	struct Shaders {
		AyionphosHizDownsampleShaderRD hiz;
		RID hiz_version;
		RID hiz_pipelines[HIZ_MODE_MAX];

		AyionphosShortRangeAoShaderRD srao;
		RID srao_version;
		RID srao_pipeline;

		AyionphosProbePlacementShaderRD placement;
		RID placement_version;
		RID placement_pipelines[PLACEMENT_MODE_MAX];

		AyionphosSisGenerateShaderRD sis_generate;
		RID sis_generate_version;
		RID sis_generate_pipeline;

		AyionphosSisCompositeShaderRD sis_composite;
		RID sis_composite_version;
		RID sis_composite_pipeline;

		AyionphosScreenTraceShaderRD screen_trace;
		RID screen_trace_version;
		RID screen_trace_pipeline;

		AyionphosCompactTracesShaderRD compact;
		RID compact_version;
		RID compact_pipelines[COMPACT_MODE_MAX];

		AyionphosWorldTraceShaderRD world_trace;
		RID world_trace_version;
		RID world_trace_pipelines[WORLD_TRACE_MAX];

		AyionphosBakedTraceShaderRD baked_trace;
		RID baked_trace_version;
		RID baked_trace_pipelines[BAKED_TRACE_MAX];

		AyionphosProbeFilterShaderRD probe_filter;
		RID probe_filter_version;
		RID probe_filter_pipeline;

		AyionphosProbeToShShaderRD probe_to_sh;
		RID probe_to_sh_version;
		RID probe_to_sh_pipeline;

		AyionphosIntegrateShaderRD integrate;
		RID integrate_version;
		RID integrate_pipeline;

		AyionphosGlossyTraceShaderRD glossy_trace;
		RID glossy_trace_version;
		RID glossy_trace_pipelines[GLOSSY_TRACE_MAX];

		AyionphosGlossyResolveShaderRD glossy_resolve;
		RID glossy_resolve_version;
		RID glossy_resolve_pipeline;

		AyionphosTemporalDenoiseShaderRD temporal;
		RID temporal_version;
		RID temporal_pipeline;
	} shaders;

	AyionphosGIWorldLive world_live;
	AyionphosGIWorldBaked world_baked;
	AyionphosGIRadianceCache radiance_cache;

	static QualityConfig _get_quality_config(RSE::EnvironmentAyionphosGIQuality p_quality);
	void _ensure_initialized();

public:
	static bool is_supported();
	void init(SkyRD *p_sky);
	void free();

	void set_quality(RSE::EnvironmentAyionphosGIQuality p_quality);
	RSE::EnvironmentAyionphosGIQuality get_quality() const { return quality; }

	void set_debug_mode(RSE::EnvironmentAyionphosGIDebugMode p_mode);
	RSE::EnvironmentAyionphosGIDebugMode get_debug_mode() const { return debug_mode; }

	// Tier 2 Semi-Baked Volume management
	RID volume_create() { return world_baked.volume_create(); }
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
			const PackedByteArray &p_surface_voxels_data) {
		world_baked.volume_allocate_data(
				p_volume, p_local_bounds, p_grid_size, p_brick_grid_size, p_atlas_bricks, p_voxel_size,
				p_indirection_data, p_coarse_sdf_data, p_sdf_atlas_data, p_surface_voxels_data);
	}
	void volume_set_transform(RID p_volume, const Transform3D &p_transform) { world_baked.volume_set_transform(p_volume, p_transform); }
	void volume_set_enabled(RID p_volume, bool p_enabled) { world_baked.volume_set_enabled(p_volume, p_enabled); }
	void volume_set_dynamic_voxels(RID p_volume, const PackedByteArray &p_voxels) { world_baked.volume_set_dynamic_voxels(p_volume, p_voxels); }
	void volume_free(RID p_volume) { world_baked.volume_free(p_volume); }
	bool owns_volume(RID p_volume) const { return world_baked.owns_volume(p_volume); }

	void process(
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
			float p_sky_energy);
};

} // namespace RendererRD

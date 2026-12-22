/**************************************************************************/
/*  ayionphos_gi_world_live.h                                             */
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

#include "servers/rendering/renderer_rd/environment/gi.h"
#include "servers/rendering/renderer_rd/shaders/environment/ayionphos_gi/ayionphos_world_direct_light.glsl.gen.h"

class RenderDataRD;

namespace RendererRD {

// Tier 1 Real-Time Zero-Bake World Scene Backend (3-cascade Live Clipmap SDF + 6-dir anisotropic voxels).
// Uses Godot's real CSM Directional Shadow Map (eliminating dark voxel corners), Omni/Spot lights,
// and O(1) World Radiance Cache injection for infinite multi-bounce GI across all cascades.
class AyionphosGIWorldLive {
public:
	static constexpr uint32_t MAX_CASCADES = 3;
	static constexpr uint32_t MAX_DIR_LIGHTS = 2;
	static constexpr uint32_t MAX_POS_LIGHTS = 128;

	struct DirectionalLightGPU {
		float dir_energy[4];
		float color_shadow[4];
		float shadow_params[4];
	};

	struct PositionalLightGPU {
		float pos_radius[4];
		float color_energy[4];
		float dir_attenuation[4];
		float spot_info[4];
	};

	struct WorldLightUBO {
		float cascade_offset_tocell[4][4];
		float sky_color_energy[4];

		uint32_t cascade_idx;
		uint32_t cascade_count;
		uint32_t directional_count;
		uint32_t positional_count;

		float grid_size;
		float y_mult;
		float bounce_feedback;
		float pad0;

		uint32_t process_offset;
		uint32_t process_increment;
		uint32_t frame_index;
		uint32_t has_sky_radiance;

		DirectionalLightGPU dir_lights[MAX_DIR_LIGHTS];
	};

private:
	bool initialized = false;
	bool native_light_storage = false;
	bool use_octmap_array = false;

	AyionphosWorldDirectLightShaderRD direct_light_shader;
	RID direct_light_version;
	RID direct_light_pipelines[2];

	RID world_light_ubo;
	RID pos_lights_ssbo;

	RID last_sdfgi_key;
	uint64_t last_lighting_hash = 0;
	uint32_t steady_frames = 0;

	void _ensure_initialized();

public:
	void init(bool p_use_octmap_array);
	void ensure_initialized() { _ensure_initialized(); }
	void free();

	// Updates direct lighting (world-space shadows for directional, omni, and spot lights) and Radiance Cache infinite multi-bounce across all live cascades.
	void update_direct_light(
			Ref<GI::SDFGI> p_sdfgi,
			const RenderDataRD *p_render_data,
			RID p_rc_ubo,
			RID p_rc_indirection_buf,
			RID p_rc_radiance_atlas,
			RID p_sky_tex,
			bool p_has_sky_radiance,
			RID p_linear_sampler,
			RID p_linear_mipmap_sampler,
			RID p_point_sampler,
			const Color &p_fallback_sky_color,
			float p_sky_energy,
			float p_exposure_norm,
			float p_bounce_feedback,
			uint32_t p_frame_index);
};

} // namespace RendererRD
